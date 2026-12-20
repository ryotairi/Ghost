// Copyright (C) 2026 rustyraven <rustyraven@extera.xyz>
// SPDX-License-Identifier: AGPL-3.0-only

package pw.rustyraven.ghost

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.content.Context
import android.content.Intent
import android.net.IpPrefix
import android.net.VpnService
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.os.ParcelFileDescriptor
import android.content.pm.ServiceInfo
import io.flutter.plugin.common.EventChannel
import io.flutter.plugin.common.MethodChannel
import java.lang.reflect.Method
import java.net.InetAddress

/**
 * Foreground [VpnService] hosting the sing-box tunnel on Android.
 *
 * Lifecycle:
 *  1. The Flutter side calls the `ghost_proxy/vpn` MethodChannel (registered
 *     in [MainActivity]): `start(configJson, debug)` ->
 *     [Companion.startVpn] launches this service with the config.
 *  2. [onStartCommand] goes foreground, then hands the config to
 *     [LibboxCore.start]. libbox requests the tun interface through the
 *     platform interface, which is mirrored into [establishTun] here
 *     (VpnService.Builder).
 *  3. `stop` -> [Companion.stopVpn] asks [LibboxCore] to shut down, which
 *     triggers [closeTun] and [stopSelf].
 *
 * Status is mirrored on the static [Companion.status] so `getStatus` can
 * answer from any thread without waiting for the service loop.
 */
class TunVpnService : VpnService() {
    companion object {
        const val NOTIFICATION_CHANNEL_ID = "ghost"
        const val NOTIFICATION_ID = 1

        /** Intent extra carrying the raw sing-box JSON config. */
        const val EXTRA_CONFIG = "ghost.proxy.extra.CONFIG"

        /** Intent extra carrying libbox's process debug flag (SetupOptions.Debug). */
        const val EXTRA_DEBUG = "ghost.proxy.extra.DEBUG"

        /** Running service instance, null when the tunnel is down. */
        @Volatile
        var instance: TunVpnService? = null
            private set

        /** Tunnel status mirror: idle / connecting / connected / stopping. */
        @get:JvmName("tunnelStatus")
        @Volatile
        var status: String = "disconnected"
            private set

        /**
         * Dart-side event sink while the `ghost_proxy/statusevents` channel
         * listens. Registered by [pw.rustyraven.ghost.MainActivity]; every
         * [setStatus] mirrors the new value into it (posted on the main
         * thread), so the Dart layer hears about tunnel deaths the platform
         * side discovered on its own (revoke, engine stop, service destroy)
         * - and can adopt a tunnel that outlived the engine, because the
         * current mirror is replayed on listen.
         */
        @Volatile
        internal var statusSink: EventChannel.EventSink? = null

        private fun setStatus(value: String) {
            status = value
            // EventSink callbacks belong on the main thread (the EventChannel
            // contract); setStatus itself runs from arbitrary threads (the
            // tunnel start worker, stop paths, system lifecycle callbacks).
            Handler(Looper.getMainLooper()).post { statusSink?.success(value) }
        }

        /**
         * Launches [TunVpnService] with [configJson]. Callers must have
         * checked [VpnService.prepare] (see MainActivity). Never throws:
         * failures are reported to [result] and mirrored in [status].
         */
        fun startVpn(
            context: Context,
            configJson: String,
            debugLog: Boolean,
            result: MethodChannel.Result?,
        ) {
            val intent = Intent(context, TunVpnService::class.java).apply {
                putExtra(EXTRA_CONFIG, configJson)
                putExtra(EXTRA_DEBUG, debugLog)
            }
            try {
                setStatus("connecting")
                if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                    context.startForegroundService(intent)
                } else {
                    context.startService(intent)
                }
                result?.success("ok")
            } catch (error: Throwable) {
                setStatus("disconnected")
                result?.error("start_failed", "failed to start VPN service: $error", null)
            }
        }

        /** Stops the running tunnel (no-op when already down). */
        fun stopVpn(context: Context, result: MethodChannel.Result?) {
            val service = instance
            if (service == null) {
                result?.success("not_running")
                return
            }
            setStatus("stopping")
            try {
                service.stopEngine()
                result?.success("ok")
            } catch (error: Throwable) {
                // Even on failure the service must come down.
                service.forceStop()
                result?.error("stop_failed", "failed to stop the engine: $error", null)
            } finally {
                context.stopService(Intent(context, TunVpnService::class.java))
            }
        }

        /** Current status for the `getStatus` channel method. */
        fun getStatus(): String = status

        /** True when the VpnService consent flow is already done. */
        fun isPrepared(context: Context): Boolean =
            VpnService.prepare(context, ) == null
    }

    /** Notification manager used for the foreground notification. */
    private fun ensureChannel() {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            val manager = getSystemService(NotificationManager::class.java)
            val channel = NotificationChannel(
                NOTIFICATION_CHANNEL_ID,
                "ghost VPN tunnel",
                NotificationManager.IMPORTANCE_LOW,
            )
            channel.description = "Shows while the sing-box tunnel is running"
            channel.setShowBadge(false)
            manager.createNotificationChannel(channel)
        }
    }

    private fun buildNotification(contentText: String): Notification {
        val launch = packageManager.getLaunchIntentForPackage(packageName)
        val contentIntent = if (launch != null)
            PendingIntent.getActivity(
                this,
                0,
                launch,
                PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
            )
        else null
        val builder = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            Notification.Builder(this, NOTIFICATION_CHANNEL_ID)
        } else {
            @Suppress("DEPRECATION")
            Notification.Builder(this)
        }
        return builder
            .setSmallIcon(android.R.drawable.ic_secure)
            .setContentTitle("ghost tunnel")
            .setContentText(contentText)
            .setContentIntent(contentIntent)
            .setOngoing(true)
            .build()
    }

    override fun onCreate() {
        super.onCreate()
        instance = this
    }

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        val config = intent?.getStringExtra(EXTRA_CONFIG)
        if (config == null) {
            // Redelivery without a payload: nothing we can run.
            forceStop()
            return START_NOT_STICKY
        }

        // Foreground first (within the 5s window) - starting libbox may block.
        ensureChannel()
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.UPSIDE_DOWN_CAKE) {
            startForeground(
                NOTIFICATION_ID,
                buildNotification("Starting tunnel..."),
                ServiceInfo.FOREGROUND_SERVICE_TYPE_SPECIAL_USE,
            )
        } else {
            startForeground(NOTIFICATION_ID, buildNotification("Starting tunnel..."))
        }

        setStatus("connecting")
        Thread {
            try {
                LibboxCore.start(
                    this,
                    config,
                    this,
                    intent.getBooleanExtra(EXTRA_DEBUG, false),
                )
                setStatus("connected")
                notify(buildNotification("Tunnel connected"))
            } catch (error: Throwable) {
                android.util.Log.e(TAG, "tunnel start failed", error)
                // The MethodChannel answer went out long ago ("ok" from
                // startVpn), so without this the failure would never reach
                // the in-app Logs page; publish it into the log ring too.
                LibboxCore.publishError(
                    "vpn service: tunnel start failed: ${error.message ?: error}",
                )
                setStatus("disconnected")
                notify(buildNotification("Tunnel failed: ${error.message}"))
                stopSelf()
                if (instance === this) {
                    instance = null
                }
            }
        }.start()
        return START_NOT_STICKY
    }

    override fun onDestroy() {
        // Capture whether THIS instance owned the static mirror slot: a
        // stale destroy racing a fresh startVpn must not clobber the new
        // service's already-mirrored 'connecting'.
        val wasLive = instance === this
        if (wasLive) {
            instance = null
        }
        // Engine may still be up if the system killed the service without a
        // stop call.
        try {
            LibboxCore.stop()
        } catch (error: Throwable) {
            // Make the stop-path failure visible on the Logs page too;
            // teardown itself still continues (best effort).
            LibboxCore.publishError(
                "vpn service: engine stop failed: ${error.message ?: error}",
            )
        } finally {
            // Belt and braces over [stopEngine]'s mirror reset: whatever
            // destroyed this service (stop call, system reclaim, engine
            // death), the tunnel is gone by the time onDestroy runs, so the
            // status mirror must end at 'disconnected' - even when the
            // LibboxCore.stop() above threw.
            if (wasLive) {
                setStatus("disconnected")
            }
        }
        super.onDestroy()
    }

    /**
     * The system revoked the VPN consent (the user toggled the VPN off from
     * system settings): run the same orderly teardown as an app-side stop so
     * the engine dies with the interface and the status mirror flips to
     * 'disconnected' on the Dart status channel, then let the superclass
     * stop the service.
     */
    override fun onRevoke() {
        android.util.Log.w(TAG, "vpn permission revoked; stopping the tunnel")
        stopEngine()
        super.onRevoke()
    }

    /**
     * Establishes the tun interface from libbox [tunOptions] (the real
     * io.nekohasekai.libbox.TunOptions object, read reflectively so a clean
     * checkout without the AAR still compiles - see LibboxCore).
     *
     * Real surface (javap on the bundled libbox.aar):
     *  - getMTU(): int
     *  - getInet4Address()/getInet6Address(): RoutePrefixIterator carrying
     *    the tunnel addresses (RoutePrefix.address():String + prefix():int)
     *  - getInet4RouteAddress()/getInet6RouteAddress(): RoutePrefixIterator
     *    carrying the claimed routes; libbox pre-computes these by
     *    subtracting excluded prefixes, so no per-family default route is
     *    needed when they yield data
     *  - getDNSServerAddress(): StringIterator (declared throws Exception)
     *  - getIncludePackage()/getExcludePackage(): StringIterator
     * gomobile iterators follow hasNext():boolean then next():value; the
     * older getInet4Addresses/getDNS/getRoutes/... getters this file used to
     * read do not exist on this libbox generation.
     * Readers fall back to the fixed 172.19.0.1/30 tunnel address, MTU 9000,
     * 0.0.0.0/0 + ::/0 default routes and the 127.0.0.1 DNS server ONLY when
     * their getter is absent or yields nothing.
     * Route exclusions (getInet4RouteExcludeAddress/getInet6RouteExcludeAddress)
     * are mirrored to the platform via VpnService.Builder.excludeRoute(IpPrefix)
     * on API 33+ (Tiramisu) only; older APIs skip them silently because
     * excludeRoute does not exist and libbox already honors those exclusions
     * itself at the Go layer when producing the claimed route ranges above.
     */
    fun establishTun(tunOptions: Any): Int? {
        try {
            val builder = Builder().setSession("ghost")

            // MTU: trust the real option; 9000 only when libbox yields none.
            val optionsMtu = readIntOption(tunOptions, "getMTU", 0)
            builder.setMtu(if (optionsMtu > 0) optionsMtu else 9000)

            // Tunnel addresses: one RoutePrefix per family iterator.
            var addresses = forEachRoutePrefix(tunOptions, "getInet4Address", builder::addAddress)
            addresses += forEachRoutePrefix(tunOptions, "getInet6Address", builder::addAddress)
            if (addresses == 0) {
                builder.addAddress("172.19.0.1", 30)
            }

            // Claimed routes: already exclusion-aware from libbox. The
            // default-route pair only kicks in when both getters yield
            // nothing, so establish() never produces an unrouted tunnel.
            var routes = forEachRoutePrefix(tunOptions, "getInet4RouteAddress", builder::addRoute)
            routes += forEachRoutePrefix(tunOptions, "getInet6RouteAddress", builder::addRoute)
            if (routes == 0) {
                builder.addRoute("0.0.0.0", 0)
                builder.addRoute("::", 0)
            }

            // Route exclusions: only mirrorable on API 33+ via
            // VpnService.Builder.excludeRoute(android.net.IpPrefix). On API 32
            // and below they are skipped silently - excludeRoute does not
            // exist there, and libbox already subtracts these exclusions at
            // the Go layer when computing the claimed route ranges above.
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
                for (excludeGetter in listOf(
                    "getInet4RouteExcludeAddress",
                    "getInet6RouteExcludeAddress",
                )) {
                    forEachRoutePrefix(tunOptions, excludeGetter) { address, bits ->
                        builder.excludeRoute(IpPrefix(InetAddress.getByName(address), bits))
                    }
                }
            }

            // DNS servers handed to the platform resolver.
            val dnsServers =
                forEachStringIterator(tunOptions, "getDNSServerAddress", builder::addDnsServer)
            if (dnsServers == 0) {
                builder.addDnsServer("127.0.0.1")
            }

            // Per-app split tunneling (packages only; route exclusions are
            // honored inside libbox, see the establishTun doc comment).
            forEachStringIterator(tunOptions, "getIncludePackage", builder::addAllowedApplication)
            forEachStringIterator(
                tunOptions, "getExcludePackage", builder::addDisallowedApplication,
            )

            // Self-exclusion is enforced upstream by the Dart config
            // merge: the app is always disallowed - its package is either
            // written into the tun entry's exclude_package or omitted from
            // include_package. This builder therefore never needs its own
            // self-handling, and cannot add one: calling
            // addDisallowedApplication after any addAllowedApplication
            // throws IllegalStateException, so a Kotlin-side net would
            // break proxy mode; the Dart layer is the single enforcement
            // point. The core's outbound sockets stay direct via the
            // per-fd VpnService.protect() callback
            // (autoDetectInterfaceControl in LibboxCore); a side effect is
            // that the app's own plain HTTP traffic (dashboard checks,
            // subscription fetches) now bypasses the tunnel. Safe because
            // the default tun stack is gvisor (userspace TCP termination
            // in this process); on the system/mixed stacks a kernel
            // listener owned by this uid would be routed out of tun0, so
            // those stacks are not recommended.

            val pfd = builder.establish() ?: return null
            val fd = pfd.detachFd() // raw fd; ownership tracked via closeTun()
            currentTunFd = fd
            return fd
        } catch (error: Throwable) {
            android.util.Log.e(TAG, "establishTun failed", error)
            return null
        }
    }

    /** Closes the tun file descriptor granted to libbox. */
    fun closeTun() {
        val fd = currentTunFd
        if (fd >= 0) {
            currentTunFd = -1
            try {
                ParcelFileDescriptor.adoptFd(fd).close()
            } catch (_: Throwable) {
                // Already closed.
            }
        }
        // Clear the "established" notification state only when stopping.
    }

    /** Orderly shutdown: close tun, stop libbox, stop the service. */
    fun stopEngine() {
        // Mirror the in-flight state first, then guarantee a terminal
        // 'disconnected' even when libbox's stop throws: every teardown
        // path must leave the Dart-side status channel ended, or the UI
        // keeps showing "connected" over a dead tunnel.
        setStatus("stopping")
        try {
            LibboxCore.stop()
        } finally {
            closeTun()
            stopSelf()
            setStatus("disconnected")
        }
    }

    /** Emergency teardown used when the engine refuses to cooperate. */
    fun forceStop() {
        try {
            LibboxCore.stop()
        } catch (_: Throwable) {
            // Teardown must continue.
        }
        closeTun()
        stopSelf()
        setStatus("disconnected")
        if (instance === this) {
            instance = null
        }
    }

    // Tun options reflection ------------------------------------------------

    private var currentTunFd: Int = -1

    private fun readIntOption(target: Any, getter: String, fallback: Int): Int =
        try {
            val method = target.javaClass.methods.firstOrNull { it.name == getter }
            val value = method?.invoke(target)
            when (value) {
                is Number -> value.toInt()
                else -> fallback
            }
        } catch (_: Throwable) {
            fallback
        }

    /**
     * Iterates the gomobile iterator returned by [getter] (confirmed protocol
     * on this libbox.aar: `hasNext(): boolean`, then `next()` advancing and
     * returning the value) and applies [add] to each RoutePrefix read as
     * `address(): String` + `prefix(): int` (RoutePrefix also carries a
     * `mask(): String` we do not need). Returns the number of entries
     * applied; an absent or mis-shaped getter counts as empty so the caller
     * fallback kicks in.
     */
    private fun forEachRoutePrefix(target: Any, getter: String, add: (String, Int) -> Unit): Int {
        val iterator = callGetter(target, getter) ?: return 0
        val hasNext = iteratorMethod(iterator, "hasNext") ?: return 0
        val next = iteratorMethod(iterator, "next") ?: return 0
        var count = 0
        try {
            while (hasNext.invoke(iterator) == true) {
                val prefix = next.invoke(iterator) ?: continue
                val address = callGetter(prefix, "address") as? String ?: continue
                val bits = (callGetter(prefix, "prefix") as? Number)?.toInt() ?: continue
                count++
                add(address, bits)
            }
        } catch (error: Throwable) {
            // gomobile proxies may throw mid-iteration (wrapped Go panic);
            // keep whatever was already applied.
            android.util.Log.w(TAG, "tun option '$getter' stopped after $count entries", error)
        }
        return count
    }

    /**
     * Iterates the gomobile StringIterator returned by [getter]
     * (`hasNext(): boolean`, `next(): String`) and applies [add] to each
     * value. Returns the number of values applied; an absent or mis-shaped
     * getter counts as empty so the caller fallback kicks in.
     */
    private fun forEachStringIterator(target: Any, getter: String, add: (String) -> Unit): Int {
        val iterator = callGetter(target, getter) ?: return 0
        val hasNext = iteratorMethod(iterator, "hasNext") ?: return 0
        val next = iteratorMethod(iterator, "next") ?: return 0
        var count = 0
        try {
            while (hasNext.invoke(iterator) == true) {
                val value = next.invoke(iterator) as? String ?: continue
                count++
                add(value)
            }
        } catch (error: Throwable) {
            android.util.Log.w(TAG, "tun option '$getter' stopped after $count entries", error)
        }
        return count
    }

    /** Reflects the no-arg getter [getter], or null when absent/failing. */
    private fun callGetter(target: Any, getter: String): Any? =
        try {
            target.javaClass.methods.firstOrNull {
                it.name == getter && it.parameterTypes.isEmpty()
            }?.invoke(target)
        } catch (_: Throwable) {
            null
        }

    /** Locates the no-arg [name] method for gomobile iterator steps. */
    private fun iteratorMethod(target: Any, name: String): Method? =
        target.javaClass.methods.firstOrNull { it.name == name && it.parameterTypes.isEmpty() }

    private fun notify(notification: Notification) {
        try {
            val manager = getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager
            manager.notify(NOTIFICATION_ID, notification)
        } catch (_: Throwable) {
            // Notification failures never take the tunnel down.
        }
    }

    private val TAG: String get() = "TunVpnService"
}