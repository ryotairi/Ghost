// Copyright (C) 2026 rustyraven <rustyraven@extera.xyz>
// SPDX-License-Identifier: AGPL-3.0-only

package pw.rustyraven.ghost

import android.content.Context
import android.net.ConnectivityManager
import android.net.LinkProperties
import android.net.Network
import android.net.NetworkCapabilities
import android.net.NetworkRequest
import android.os.Build
import java.io.File
import java.net.NetworkInterface

/**
 * Real Android default-network-interface monitor backing libbox's
 * `PlatformInterface.startDefaultInterfaceMonitor` /
 * `closeDefaultInterfaceMonitor` (wired in [LibboxCore.handlePlatformCall]).
 *
 * Why this must be real: sing-box's `route.auto_detect_interface` dialing
 * needs the Go side to know the current default interface. On this libbox
 * generation (sing-box-extended daemon bindings) that knowledge comes ONLY
 * from `UpdateDefaultInterface` callbacks - experimental/libbox/monitor.go
 * keeps `defaultInterface` nil and `defaultInterfaceInitialized == false`
 * until the first `UpdateDefaultInterface` arrives - so a platform interface
 * that answers the monitor calls with a no-op leaves every
 * `autoDetectInterface` outbound dial without a bind interface and no
 * connection passes. Upstream sing-box-for-android fills the same pair with
 * ConnectivityManager network callbacks (its Connectivity.kt); this class
 * mirrors that behavior on the reflection-only binding.
 *
 * Go consumption semantics (sing-box-extended/experimental/libbox):
 *  - platform.go:91 `InterfaceUpdateListener.UpdateDefaultInterface(
 *    interfaceName string, interfaceIndex int32, isExpensive bool,
 *    isConstrained bool)`; the listener is the `platformDefaultInterfaceMonitor`
 *    itself, passed into the app as a gomobile-backed object.
 *  - The interface is resolved by INDEX (monitor.go:
 *    `m.networkManager.InterfaceFinder().ByIndex(int(interfaceIndex32))`),
 *    the name feeds the power-report recorder only - so the index is taken
 *    from [interfaceIndexFor]: first
 *    `java.net.NetworkInterface.getByName(name).index`, then the plain
 *    `/sys/class/net/<name>/ifindex` readback (getByName needs a netlink
 *    dump, which SELinux denies to app uids on some ROMs - logcat shows
 *    netlink_route_socket avc denials - while the sysfs read is allowed).
 *  - Index -1 means "lost the default": monitor.go
 *    `if interfaceIndex32 == -1 { m.defaultInterface = nil;
 *    m.defaultInterfaceInitialized = true; ... callback(nil, 0) }` and the
 *    recorder logs network type "none" (monitor.go: `if interfaceIndex32 == -1
 *    { networkType = "none" }`). onLost therefore reports `("", -1, ...)` for
 *    the tracked default.
 *  - `isExpensive` maps to the Android metered state
 *    (`ConnectivityManager.isActiveNetworkMetered`, the same mapping
 *    upstream uses). `isConstrained` is Apple's "low data mode"; Android has
 *    no honest per-network equivalent, so false is reported. `isExpensive`
 *    /`isConstrained` are only recorded on the Go side
 *    (`m.isExpensive`/`m.isConstrained`) and named in the power recorder.
 *  - `updateNetworkPath` is not forwarded: Go side it only feeds the power
 *    recorder and returns immediately without one (monitor.go:
 *    `if m.powerManager == nil { return }`), and this app never wires a
 *    power manager.
 *
 * VPN-network filter (device-confirmed root cause): ConnectivityManager pins
 * THIS process's default to the VPN network itself while the tunnel is up -
 * the first `updateDefaultInterface` it receives is `("tun0", 51, ...)`.
 * Reporting that would empty the Go side's dial candidates (sing-box
 * excludes "my interfaces" - the tun - from dialing), so every event path
 * ignores networks with the TRANSPORT_VPN capability or the established
 * tun's interface name ([LibboxCore.tunInterfaceName]), the initial
 * synchronous probe falls back to the first live non-VPN network, and a lost
 * tracked default also re-probes before reporting "lost". A live non-VPN
 * report always beats "none" for `auto_detect_interface` dialing.
 *
 * The stored listener is the `args[0]` object the Go side handed into our
 * java.lang.reflect.Proxy platform interface; it is invoked reflectively
 * (exact javap-probed signature `updateDefaultInterface(String, int, boolean,
 * boolean)`) and every invocation is wrapped in try/catch so a Go-side panic
 * can never crash the app.
 */
class DefaultInterfaceMonitor(
    context: Context,
    private val report: (String) -> Unit = {},
) {
    /** App singleton context: safe to hold past the VPN service lifecycle. */
    private val appContext: Context = context.applicationContext

    private val connectivityManager: ConnectivityManager? =
        appContext.getSystemService(Context.CONNECTIVITY_SERVICE) as? ConnectivityManager

    /** Guards all mutable state below (callback threads vs start/close). */
    private val stateLock = Any()

    /** gomobile-backed InterfaceUpdateListener stored at start (null when closed). */
    @Volatile
    private var listener: Any? = null

    /** Registered network callback, non-null from a successful start to close. */
    @Volatile
    private var callback: ConnectivityManager.NetworkCallback? = null

    /** Network the callbacks currently believe is the default (null after a loss). */
    @Volatile
    private var trackedNetwork: Network? = null

    /**
     * Deduplication key (name, index, isExpensive) of the last notification.
     * The Go side ignores identical (name, index) repeats itself (monitor.go
     * compares the old interface), but each notification still re-scrapes the
     * interface list there - onCapabilitiesChanged fires often (signal
     * strength etc.), so repeats are suppressed when nothing observable
     * changed. Reset on loss and per listener so a re-gain always re-reports.
     */
    @Volatile
    private var lastNotified: Triple<String, Int, Boolean>? = null

    /**
     * Label of the last VPN network skipped (dedup guard for the debug
     * skip line; onCapabilitiesChanged fires often while the VPN network is
     * the process default and these skips must not spam the log). Reset per
     * monitor cycle in [unregister].
     */
    @Volatile
    private var lastIgnoredVpn: String? = null

    /**
     * Registers the monitor for [listenerArg] (the gomobile-backed
     * InterfaceUpdateListener) and pushes the system's current default
     * interface synchronously. Repeat calls unregister any leftover
     * registration first, so start/close cycles across VPN restarts
     * re-register cleanly.
     */
    fun start(listenerArg: Any?) {
        if (listenerArg == null) {
            report("[error] (ghost) default interface monitor: listener missing")
            return
        }
        synchronized(stateLock) {
            unregister()
            listener = listenerArg
            val connectivityManager = connectivityManager
            if (connectivityManager == null) {
                report("[error] (ghost) default interface monitor: ConnectivityManager unavailable")
                return
            }
            val networkCallback = object : ConnectivityManager.NetworkCallback() {
                override fun onAvailable(network: Network) {
                    onDefaultNetworkEvent(network)
                }

                override fun onLinkPropertiesChanged(network: Network, linkProperties: LinkProperties) {
                    onDefaultNetworkEvent(network)
                }

                override fun onCapabilitiesChanged(network: Network, networkCapabilities: NetworkCapabilities) {
                    onDefaultNetworkEvent(network)
                }

                override fun onLost(network: Network) {
                    onDefaultNetworkLost(network)
                }
            }
            // registerDefaultNetworkCallback reports exactly the default
            // network for this uid. Device-confirmed behavior on this
            // generation: while OUR OWN VPN tunnel is up, that "default" is
            // the VPN network itself (its tun interface), never the
            // underlying wifi/cellular - so every event path below filters
            // VPN networks out, and the default-of-record stays on a
            // non-VPN network. It exists since API 26 (the Handler overload
            // since 29); minSdk is 24, so the fallback keeps
            // INTERNET-capable default tracking on API 24/25 devices.
            var registered = false
            if (Build.VERSION.SDK_INT >= 26) {
                try {
                    connectivityManager.registerDefaultNetworkCallback(networkCallback)
                    registered = true
                } catch (error: Throwable) {
                    report("[error] (ghost) default interface monitor registration failed: $error")
                }
            } else {
                val request = try {
                    NetworkRequest.Builder()
                        .addCapability(NetworkCapabilities.NET_CAPABILITY_INTERNET)
                        .build()
                } catch (error: Throwable) {
                    report("[error] (ghost) default interface monitor request build failed: $error")
                    null
                }
                if (request != null) {
                    try {
                        connectivityManager.registerNetworkCallback(request, networkCallback)
                        registered = true
                    } catch (error: Throwable) {
                        report("[error] (ghost) default interface monitor registration failed: $error")
                    }
                }
            }
            if (registered) {
                callback = networkCallback
            }
            // Push the pre-existing default right away: registration
            // callbacks arrive asynchronously, but sing-box wants the
            // default known before the first outbound dial; upstream does
            // the same synchronous active-network report after registering.
            // Kept independent of the registration outcome - even without
            // live updates a static default beats the nil one.
            pushCurrentDefault()
        }
    }

    /**
     * Unregisters the network callback and forgets the listener. Idempotent;
     * the Go-side close call and the explicit teardown in [LibboxCore.stop]
     * both route here.
     */
    fun close() {
        synchronized(stateLock) {
            unregister()
            listener = null
        }
    }

    /** Must hold [stateLock]. */
    private fun unregister() {
        val registeredCallback = callback
        callback = null
        trackedNetwork = null
        lastNotified = null
        lastIgnoredVpn = null
        if (registeredCallback == null) {
            return
        }
        try {
            connectivityManager?.unregisterNetworkCallback(registeredCallback)
        } catch (_: Throwable) {
            // "NetworkCallback was not registered" IllegalArgumentException
            // races are harmless: the monitor is torn down either way.
        }
    }

    /**
     * NetworkCallback dispatch: [network] became (or changed as) the default.
     *
     * The pre-VPN gate (ignore events for a network that is not the
     * process's activeNetwork) is gone: with the tunnel up, the process's
     * activeNetwork IS the VPN network, so gating on it would discard the
     * real wifi/cellular events this monitor is meant to catch. New rule:
     * an evented non-VPN network becomes the default-of-record - on
     * API >= 26 the default callback only reports THE default, but with the
     * VPN network reported as that default it cannot be trusted, and
     * preferring any live non-VPN network over no report is strictly better
     * for outbound dialing; the dedup in [pushDefaultOf] bounds repeats.
     * VPN networks are ignored entirely (no state change).
     */
    private fun onDefaultNetworkEvent(network: Network) {
        synchronized(stateLock) {
            if (isVpnNetwork(network)) {
                logIgnoredVpnOnce(network)
                return
            }
            trackedNetwork = network
            pushDefaultOf(network)
        }
    }

    /**
     * NetworkCallback dispatch: a network disappeared or stopped being
     * default. VPN networks are never tracked here, so their loss (our own
     * tun teardown included) must never push a "lost". When the tracked
     * non-VPN default itself is lost, a quick re-probe prefers the next
     * live non-VPN network over dropping the default to "none"
     * (wifi->cellular handoff, VPN-network event noise).
     */
    private fun onDefaultNetworkLost(network: Network) {
        synchronized(stateLock) {
            if (isVpnNetwork(network)) {
                logIgnoredVpnOnce(network)
                return
            }
            if (network != trackedNetwork) {
                // Not the tracked default (a secondary network on the
                // API 24/25 fallback, or already superseded): ignore.
                return
            }
            trackedNetwork = null
            val connectivityManager = connectivityManager
            if (connectivityManager != null) {
                val replacement =
                    firstNonVpnNetworkWithInterface(connectivityManager, network)
                if (replacement != null) {
                    trackedNetwork = replacement
                    pushDefaultOf(replacement)
                    return
                }
            }
            pushLost()
        }
    }

    /** Report label for a skipped VPN network: interface name or netId. */
    private fun vpnNetworkLabel(network: Network): String {
        val name = try {
            connectivityManager?.getLinkProperties(network)?.interfaceName
        } catch (_: Throwable) {
            null
        }
        return name?.takeIf { it.isNotEmpty() } ?: network.toString()
    }

    /**
     * Debug-logs a skipped VPN network event, once per distinct label per
     * monitor cycle (reset in [unregister]). Must hold [stateLock].
     */
    private fun logIgnoredVpnOnce(network: Network) {
        val label = vpnNetworkLabel(network)
        if (lastIgnoredVpn == label) {
            return
        }
        lastIgnoredVpn = label
        report("[debug] (ghost) monitor: ignoring VPN network $label")
    }

    /**
     * True when [network] is a VPN network: it carries
     * [NetworkCapabilities.TRANSPORT_VPN] (an unresolvable capability probe
     * counts as non-VPN by itself), OR its LinkProperties interface name
     * equals [LibboxCore.tunInterfaceName] - the interface this process
     * established - when that name is known. Filtered on every event path
     * so the process's own tunnel can never become (or lose) the
     * default-of-record.
     */
    private fun isVpnNetwork(network: Network): Boolean {
        val connectivityManager = connectivityManager ?: return false
        val isVpnTransport = try {
            connectivityManager.getNetworkCapabilities(network)
                ?.hasTransport(NetworkCapabilities.TRANSPORT_VPN) == true
        } catch (_: Throwable) {
            false
        }
        if (isVpnTransport) {
            return true
        }
        val tunName = LibboxCore.tunInterfaceName ?: return false
        val name = try {
            connectivityManager.getLinkProperties(network)?.interfaceName
        } catch (_: Throwable) {
            null
        }
        return name != null && name == tunName
    }

    /**
     * The first live non-VPN network with a resolvable interface name, in
     * [ConnectivityManager.getAllNetworks] order (wifi and cellular are both
     * acceptable - any live non-VPN network beats no default), or null when
     * no such network exists right now (only the VPN network remains).
     * [except] (typically the network just lost, which can linger in the
     * tracked set while its onLost callback runs) is never re-reported.
     */
    private fun firstNonVpnNetworkWithInterface(
        connectivityManager: ConnectivityManager,
        except: Network? = null,
    ): Network? {
        @Suppress("DEPRECATION")
        val networks = try {
            connectivityManager.allNetworks
        } catch (_: Throwable) {
            null
        }
        if (networks.isNullOrEmpty()) {
            return null
        }
        for (network in networks) {
            if (network == except || isVpnNetwork(network)) {
                continue
            }
            val name = try {
                connectivityManager.getLinkProperties(network)?.interfaceName
            } catch (_: Throwable) {
                null
            }
            if (!name.isNullOrEmpty()) {
                return network
            }
        }
        return null
    }

    /**
     * Reports the system's current default interface synchronously from
     * [ConnectivityManager.activeNetwork]: a non-VPN active network is
     * trusted as-is. When the active network is the VPN network (the
     * process's own tunnel reports as the process default while it is up),
     * the first live non-VPN network with a resolvable interface name is
     * reported instead; when none is found the call stays silent - no
     * "lost" report at start. Must hold [stateLock].
     */
    private fun pushCurrentDefault() {
        val connectivityManager = connectivityManager ?: return
        try {
            val active = connectivityManager.activeNetwork
            if (active != null && !isVpnNetwork(active)) {
                trackedNetwork = active
                pushDefaultOf(active)
                return
            }
            val fallback = firstNonVpnNetworkWithInterface(connectivityManager)
            if (fallback == null) {
                return
            }
            trackedNetwork = fallback
            pushDefaultOf(fallback)
        } catch (_: Throwable) {
            // activeNetwork/getLinkProperties probe failures are non-fatal:
            // the registration callbacks re-report on the next event.
        }
    }

    /** Must hold [stateLock]. */
    private fun pushDefaultOf(network: Network) {
        val connectivityManager = connectivityManager ?: return
        val name = try {
            connectivityManager.getLinkProperties(network)?.interfaceName
        } catch (_: Throwable) {
            null
        }
        if (name.isNullOrEmpty()) {
            // Transient: LinkProperties (and its interfaceName) arrive with
            // the following onLinkPropertiesChanged event.
            return
        }
        val index = interfaceIndexFor(name)
        val isExpensive = try {
            connectivityManager.isActiveNetworkMetered
        } catch (_: Throwable) {
            false
        }
        val key = Triple(name, index ?: -1, isExpensive)
        if (lastNotified == key) {
            return
        }
        lastNotified = key
        if (index == null) {
            // No index source left (getByName and the sysfs readback both
            // failed). The Go side only documents -1 as the "lost" sentinel
            // (monitor.go has no other: any other unusable value would fall
            // into ByIndex and error out there), so that exact sentinel is
            // reported - it makes Go drop the default cleanly - and the
            // error line keeps the root cause visible on the Logs page.
            // The dedup gate above bounds the noise to one line per
            // (name, state) change.
            report("[error] (ghost) cannot resolve interface index for $name; dial rules will fail")
            invokeListener(name, -1, isExpensive, false)
            return
        }
        invokeListener(name, index, isExpensive, false)
        report(
            "[info] (ghost) default interface: $name (index $index" +
                (if (isExpensive) ", metered" else "") + ")",
        )
    }

    /**
     * Reports the loss of the tracked default: `("", -1, false, false)`,
     * exactly the sentinel the Go side treats as "no default interface"
     * (monitor.go: `if interfaceIndex32 == -1 { m.defaultInterface = nil;
     * m.defaultInterfaceInitialized = true; ... }`, recorder network type
     * "none"). Must hold [stateLock].
     */
    private fun pushLost() {
        lastNotified = null
        invokeListener("", -1, false, false)
        report("[info] (ghost) default interface lost")
    }

    /**
     * Invokes the listener's `updateDefaultInterface(String, int, boolean,
     * boolean)` reflectively. Never throws: a Go-side panic surfaces as a
     * reflection failure and must never propagate into the callback thread.
     */
    private fun invokeListener(name: String, index: Int, isExpensive: Boolean, isConstrained: Boolean) {
        val target = listener ?: return
        val method = try {
            target.javaClass.methods.firstOrNull { candidate ->
                candidate.name == "updateDefaultInterface" &&
                    candidate.parameterTypes.size == 4 &&
                    candidate.parameterTypes[0] == String::class.java &&
                    candidate.parameterTypes[1] == Int::class.javaPrimitiveType &&
                    candidate.parameterTypes[2] == Boolean::class.javaPrimitiveType &&
                    candidate.parameterTypes[3] == Boolean::class.javaPrimitiveType
            }
        } catch (_: Throwable) {
            null
        } ?: return
        try {
            method.invoke(target, name, index, isExpensive, isConstrained)
        } catch (_: Throwable) {
            // Go-side panic or marshalling failure: swallowed, the monitor
            // keeps running and retries on the next event.
        }
    }
}

/**
 * Resolves the kernel interface index for [name], null when no source works.
 *
 * This is the shared resolver for both sides of the (name, index) contract:
 * sing-box's monitor.go resolves a reported default interface by INDEX
 * (`InterfaceFinder().ByIndex`), and the finder's list is rebuilt from the
 * app's `getInterfaces()` answers - so both call sites must agree on a
 * name's index for a dial bind to resolve.
 *
 * Order:
 *  1. `java.net.NetworkInterface.getByName(name).index` - the canonical
 *     source, but it backs onto an AF_NETLINK route dump which SELinux
 *     denies to app uids on some ROMs (logcat: netlink_route_socket avc
 *     denials). Every failure mode is swallowed.
 *  2. `/sys/class/net/<name>/ifindex` - the plain text sysfs readback
 *     (world-readable), parsed with [String.toIntOrNull] so odd contents
 *     cannot crash; anything unreadable or unparsable yields null.
 *
 * A returned index is always > 0: index 0 is "unassigned" and the Go side
 * cannot bind through it either.
 */
internal fun interfaceIndexFor(name: String): Int? {
    if (name.isEmpty()) {
        return null
    }
    val javaIndex = try {
        NetworkInterface.getByName(name)?.index
    } catch (_: Throwable) {
        null
    }
    if (javaIndex != null && javaIndex > 0) {
        return javaIndex
    }
    return sysfsInterfaceIndex(name)
}

/** [interfaceIndexFor] step 2: the `/sys/class/net/<name>/ifindex` readback. */
private fun sysfsInterfaceIndex(name: String): Int? = try {
    File("/sys/class/net/$name/ifindex").readText().trim().toIntOrNull()?.takeIf { it > 0 }
} catch (_: Throwable) {
    null
}

/**
 * Best-effort link MTU of [name], null when it cannot be resolved (also in
 * the SELinux-denied getByName case: no sysfs MTU fallback, the Go side
 * treats an unset MTU as "unspecified").
 */
internal fun interfaceMtuFor(name: String): Int? = try {
    NetworkInterface.getByName(name)?.mtu?.takeIf { it > 0 }
} catch (_: Throwable) {
    null
}