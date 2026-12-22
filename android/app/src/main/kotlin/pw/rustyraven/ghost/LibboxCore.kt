// Copyright (C) 2026 rustyraven <rustyraven@extera.xyz>
// SPDX-License-Identifier: AGPL-3.0-only

package pw.rustyraven.ghost

import android.content.Context
import android.net.ConnectivityManager
import android.net.DnsResolver
import android.net.LinkProperties
import android.net.Network
import android.net.NetworkCapabilities
import android.os.Build
import android.os.CancellationSignal
import android.os.Handler
import android.os.Looper
import android.system.ErrnoException
import io.flutter.plugin.common.EventChannel
import java.lang.reflect.InvocationTargetException
import java.lang.reflect.InvocationHandler
import java.lang.reflect.Method
import java.lang.reflect.Proxy
import java.net.InetAddress
import java.net.InetSocketAddress
import java.net.NetworkInterface
import java.util.concurrent.CountDownLatch
import java.util.concurrent.Executor
import java.util.concurrent.Executors
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicInteger
import java.util.concurrent.atomic.AtomicReference

/**
 * Reflection-only binding to `io.nekohasekai.libbox` (libbox, sing-box-extended
 * daemon-generation bindings).
 *
 * The app ships without the libbox AAR (see android/app/libs and
 * tool/build_libbox_android.sh). Direct imports would break compilation of a
 * clean checkout, so every libbox type is looked up reflectively at runtime.
 * When the AAR is missing, [available] is false and [start] fails with a
 * descriptive message that the Dart layer surfaces on the Logs page.
 *
 * This libbox generation has no `BoxOptions`/`newService`/`BoxService` API; the
 * box is run through the command-server flow (see experimental/libbox/
 * setup.go and command_server.go in sing-box-extended):
 *  - `Libbox.setup(SetupOptions)` once per process: BasePath/WorkingPath are
 *    filesDir (hosts the command unix socket, crash reports and config
 *    snapshots), TempPath is cacheDir, Debug is false.
 *  - `Libbox.newCommandServer(handler, platformInterface): CommandServer` with
 *    both arguments as dynamic proxies (no direct imports).
 *  - `CommandServer.start()` opens the local command listener.
 *  - `CommandServer.startOrReloadService(configJson, OverrideOptions())` builds
 *    and starts the box in-process and returns the startup error, if any.
 *  - Logs: after the box is up a local `CommandClient` (CommandClientHandler
 *    as a dynamic proxy, `options.addCommand(Libbox.CommandLog)`,
 *    `client.connect()`) subscribes to the command server's gRPC
 *    `SubscribeLog` stream over `<basePath>/command.sock` (see
 *    experimental/libbox/command_client.go `handleLogStream`); entries are
 *    published as `[level] message` lines to MainActivity's
 *    `ghost_proxy/logevents` EventChannel for the Dart Logs page.
 *
 * Reflection surface used (sing-box 1.x command-server bindings):
 *  - `PlatformInterface` with `openTun(TunOptions): Int` (a tun fd) and
 *    `findConnectionOwner(...)` (uid lookup backing per-app rules; real
 *    lookup via ConnectivityManager on Android 16 / API 36, unknown (-1)
 *    otherwise - Android < 36 cannot map a foreign app's socket to its uid,
 *    so per-app rules simply do not match there).
 *  - Outbound dialing needs `usePlatformAutoDetectInterfaceControl() == true`
 *    and `autoDetectInterfaceControl(fd)` -> `VpnService.protect(fd)`;
 *    without it sockets dialed by the Go stack are not protected and their
 *    packets loop back into the tun, breaking outbound traffic.
 *  - `interfaceMonitor` is a real ConnectivityManager-based default
 *    interface monitor ([DefaultInterfaceMonitor]): sing-box only learns
 *    the default interface through the listener's `updateDefaultInterface`
 *    callback (experimental/libbox/monitor.go keeps `defaultInterface` nil
 *    until the first update arrives), so the previous silent no-op answers
 *    to startDefaultInterfaceMonitor broke every
 *    `route.auto_detect_interface` outbound dial.
 *  - `useProcFS()` keeps the safe neutral answer libbox's Go side explicitly
 *    tolerates, while `getInterfaces()` is a real enumeration:
 *    ConnectivityManager owns the truth (allNetworks, plus activeNetwork as
 *    a safety net), each network contributes its LinkProperties interface
 *    name with the kernel index resolved through [interfaceIndexFor] (same
 *    order as the monitor), and a java.net.NetworkInterface sweep is a
 *    best-effort supplement that stays fully try/catch-isolated (SELinux
 *    denies the netlink dump to app uids on some ROMs). The result is
 *    published as gomobile iterators of generated `NetworkInterface`
 *    objects. The Go side rebuilds its InterfaceFinder from this on EVERY
 *    default-interface update (monitor.go -> networkManager
 *    .UpdateInterfaces -> platformInterfaceWrapper.NetworkInterfaces ->
 *    GetInterfaces), and dial strategy selection lists the same entries, so
 *    a null answer left every dial at "no available network interface".
 *    Notifications/shell/bridge methods keep neutral defaults so the
 *    service keeps running.
 *  - `localDNSTransport()` instead returns a real `LocalDNSTransport`
 *    dynamic proxy backed by android.net.DnsResolver (API 29+, raw
 *    exchange) or Network.getAllByName (API < 29 and resolver-plumbing
 *    fallback), powering the `local` DNS server with the device resolver -
 *    the previous null answer left it on the Go stdlib resolver, which has
 *    no /etc/resolv.conf backing on Android.
 *  - `CommandServerHandler` where `serviceStop()` is honored (libbox asks the
 *    app to stop the tunnel) and everything else degrades to neutral defaults.
 *  - `CommandClientHandler` (log pump only): `writeLogs(LogIterator)` /
 *    `clearLogs()` / `connected()` / `disconnected()` /
 *    `setDefaultLogLevel()` forward the stream to the app sink; the
 *    status/group/clash-mode callbacks stay neutral because no such
 *    stream is requested. `writeDebugMessage` on the CommandServerHandler
 *    keeps its neutral (ignored) default so messages are not duplicated:
 *    the gRPC subscription already delivers every leveled entry, which
 *    also means level filtering inside sing-box (config `log.level`) does
 *    not gate the platform stream in this fork.
 *
 * All reflection failures are reported as `LibboxError` so the caller can
 * show them instead of crashing.
 */
object LibboxCore {
    private const val LIBBOX_CLASS = "io.nekohasekai.libbox.Libbox"
    private const val SETUP_OPTIONS_CLASS = "io.nekohasekai.libbox.SetupOptions"
    private const val OVERRIDE_OPTIONS_CLASS = "io.nekohasekai.libbox.OverrideOptions"
    private const val COMMAND_SERVER_HANDLER_CLASS =
        "io.nekohasekai.libbox.CommandServerHandler"
    private const val PLATFORM_INTERFACE_CLASS =
        "io.nekohasekai.libbox.PlatformInterface"
    private const val SYSTEM_PROXY_STATUS_CLASS =
        "io.nekohasekai.libbox.SystemProxyStatus"
    private const val CONNECTION_OWNER_CLASS =
        "io.nekohasekai.libbox.ConnectionOwner"
    private const val COMMAND_CLIENT_CLASS =
        "io.nekohasekai.libbox.CommandClient"
    private const val COMMAND_CLIENT_HANDLER_CLASS =
        "io.nekohasekai.libbox.CommandClientHandler"
    private const val COMMAND_CLIENT_OPTIONS_CLASS =
        "io.nekohasekai.libbox.CommandClientOptions"
    private const val LOCAL_DNS_TRANSPORT_CLASS =
        "io.nekohasekai.libbox.LocalDNSTransport"
    private const val FUNC_CLASS = "io.nekohasekai.libbox.Func"
    private const val NETWORK_INTERFACE_CLASS =
        "io.nekohasekai.libbox.NetworkInterface"
    private const val NETWORK_INTERFACE_ITERATOR_CLASS =
        "io.nekohasekai.libbox.NetworkInterfaceIterator"
    private const val STRING_ITERATOR_CLASS = "io.nekohasekai.libbox.StringIterator"

    /** Kernel-side tun interface name shape ("tun0", "tun1", ...). */
    private val TUN_INTERFACE_NAME_PATTERN = Regex("tun[0-9]+")

    /**
     * Wall-clock cap for one platform DNS answer (the gomobile caller blocks
     * on it, [awaitDnsAnswer]); keeps a wedged platform resolver from pinning
     * the Go DNS goroutine forever.
     */
    private const val LOCAL_DNS_TIMEOUT_MS = 10_000L

    /**
     * Go-side log ring size (SetupOptions.LogMaxLines, daemon StartedService
     * `logLines`). The subscription below is attached only AFTER the box is
     * started (the gRPC log handler needs a ready instance), so this ring
     * carries the startup tail (config parse, inbound/tun, DNS) across the
     * subscribe gap and replays it with `Reset: true`.
     */
    private const val LIBBOX_LOG_RING_LINES = 300L

    /** App-side replay buffer: last N lines kept until a Dart listener attaches. */
    private const val APP_LOG_RING_LINES = 200

    /**
     * Sample cap for successful `VpnService.protect(fd)` debug lines per
     * session: only the first N successes are published. Failures are NEVER
     * sampled and are never swallowed either - a false/throwing protect is
     * logged and turned into a [LibboxError] so that dial is aborted instead
     * of leaking an unprotected socket. Reset in [stop].
     */
    private const val PROTECT_OK_DEBUG_LINES = 10

    /** Latest tun file descriptor handed to libbox, or -1 while no tun is up. */
    @Volatile
    var tunFd: Int = -1
        private set

    /**
     * Name of the tun interface libbox most recently established through
     * openTun ("tun0" style), null between runs (cleared on close/stop).
     *
     * Device-confirmed behavior: ConnectivityManager pins this process's
     * default to the VPN network itself while the tunnel is up, so the
     * default-interface monitor and the platform interface catalog must be
     * able to recognize the tunnel: the Go side excludes "my interfaces"
     * (the tun) from dial candidates, so reporting the tun as default or
     * leaving it in the platform interface list empties the dial candidate
     * set and every outbound dial fails with `no available network
     * interface`. Both consumers (DefaultInterfaceMonitor and
     * [collectInterfaceEntries]) also filter VPN networks by
     * TRANSPORT_VPN capability; this name is the belt-and-suspenders match
     * for probes whose capabilities cannot be resolved. Resolved
     * best-effort in [resolveTunInterfaceName] - a null answer (the name is
     * not discoverable right at establish time) degrades to the capability
     * filter alone.
     */
    @Volatile
    var tunInterfaceName: String? = null
        private set

    /** Cached libbox entry-point class, null when the AAR is not on the classpath. */
    private val libboxClass: Class<*>? by lazy {
        try {
            Class.forName(LIBBOX_CLASS)
        } catch (_: Throwable) {
            null
        }
    }

    /** True when libbox classes were found (AAR present on the classpath). */
    val available: Boolean
        get() = libboxClass != null

    private val setupLock = Any()

    @Volatile
    private var setupDone = false

    private val serviceRef = AtomicReference<Any?>(null)

    /**
     * Command server of the CURRENT start while it is still being built,
     * cleared once it is published into [serviceRef] or discarded. Tracked
     * immediately after construction so [stop] can close a start blocked in
     * `CommandServer.start()`/`startOrReloadService()` without waiting for
     * [startLock]. The handoff with [serviceRef] happens under [stateLock].
     */
    private val startingServiceRef = AtomicReference<Any?>(null)

    /**
     * Serializes START operations for the whole start, so a fresh start
     * waits for a cancelled older start to finish closing its local server.
     * [stop] deliberately never takes this lock: it must be able to
     * cancel/close promptly while a start is blocked in a libbox call.
     */
    private val startLock = Any()

    /**
     * Makes the [startingServiceRef]/[serviceRef] handoff between [start]
     * and [stop] atomic: a server is either still local to the start, or
     * published, and never both/neither while stop detaches.
     */
    private val stateLock = Any()

    /**
     * Real ConnectivityManager-based default interface monitor of the
     * active box, null between runs (see [DefaultInterfaceMonitor]).
     */
    @Volatile
    private var interfaceMonitor: DefaultInterfaceMonitor? = null

    /**
     * Successful `VpnService.protect(fd)` answers of the current session;
     * gates the sampled success debug lines (see [PROTECT_OK_DEBUG_LINES]).
     * Reset in [stop] - which [start] also calls before rebuilding the
     * command server - so every session re-samples from zero.
     */
    private val protectOkCount = AtomicInteger(0)

    // Log sink (libbox -> Dart) ------------------------------------------------

    /** Dart-side event sink while the `ghost_proxy/logevents` channel listens. */
    @Volatile
    private var logSink: EventChannel.EventSink? = null

    /** Replay buffer of the last [APP_LOG_RING_LINES] formatted log lines. */
    private val logRing = ArrayDeque<String>(APP_LOG_RING_LINES)

    /** Guards [logSink] and [logRing] (gomobile callbacks are worker-threaded). */
    private val logLock = Any()

    /** Monotonic sequence of published lines (guard: [logLock]). */
    private var logSeq: Long = 0

    /** Up to which [logSeq] an attach replay already delivered (logLock). */
    private var replayedSeq: Long = 0

    /** Reflective `CommandClient` pumping the log stream, null when not wired. */
    @Volatile
    private var logClient: Any? = null

    /**
     * True between the log client connect and the matching [stop]. The Go
     * stream handler reports EVERY stream break as `disconnected`
     * (including the deliberate context-cancel during teardown), so this
     * flag separates deliberate teardown from a real mid-run loss.
     */
    @Volatile
    private var logClientActive = false

    /**
     * Attaches the Dart [EventChannel.EventSink] for log lines and replays
     * the buffered ring. Registered by [pw.rustyraven.ghost.MainActivity] when
     * the `ghost_proxy/logevents` channel gets a listener.
     */
    fun attachLogSink(sink: EventChannel.EventSink) {
        synchronized(logLock) {
            logSink = sink
            for (line in logRing) {
                try {
                    sink.success(line)
                } catch (_: Throwable) {
                    // Engine may detach mid-replay; the ring stays valid.
                }
            }
            // Every line published up to now was just delivered by this
            // replay; already-queued main-thread deliveries for those lines
            // are duplicates and are suppressed via the watermark.
            replayedSeq = logSeq
        }
    }

    /** Clears the Dart event sink when the channel listener detaches. */
    fun detachLogSink() {
        synchronized(logLock) {
            logSink = null
        }
    }

    /**
     * Handler for the platform main thread, created on first use. Dart
     * EventSink callbacks belong on the main thread (the EventChannel
     * contract); gomobile and service threads hold no such guarantee.
     */
    private val mainHandler: Handler? by lazy {
        val looper = Looper.getMainLooper()
        if (looper == null) {
            null
        } else {
            Handler(looper)
        }
    }

    /**
     * Publishes a failure marker (`[error] (ghost) <message>`) from the host
     * components - VPN service lifecycle paths whose exceptions otherwise
     * only reach logcat - into the same ring/sink pipeline as the other
     * lines, so every failure is visible on the Logs page even when no
     * MethodChannel error can reach the Dart layer. Never throws.
     */
    fun publishError(message: String) {
        try {
            publishLogLine("[error] (ghost) $message")
        } catch (_: Throwable) {
            // Log surfacing must never crash its caller.
        }
    }

    /**
     * Publishes a debug marker (`[debug] (ghost) <message>`) from the host
     * components into the same ring/sink pipeline as [publishError]: the
     * VPN service establish path has no access to the private
     * [publishLogLine] and the public surface previously carried only the
     * error level, so a debug-level answer had no public API to use. Never
     * throws.
     */
    fun publishDebug(message: String) {
        try {
            publishLogLine("[debug] (ghost) $message")
        } catch (_: Throwable) {
            // Log surfacing must never crash its caller.
        }
    }

    /**
     * Starts a libbox command server and runs [configJson] inside it.
     *
     * After the box is up, a local `CommandClient` subscribes to the
     * command server's log stream and pumps every entry into the
     * `ghost_proxy/logevents` EventChannel (see the reflection-surface
     * notes above). Failures of that log pipe are reported as lines into
     * the local ring instead of failing the tunnel start.
     *
     * @param context any app context; used for the per-process setup paths
     *   and to build the default-interface monitor (ConnectivityManager).
     * @param configJson the sing-box JSON config to run.
     * @param vpnService the foreground [TunVpnService]; libbox asks its
     *   platform interface for a tun file descriptor when the profile uses
     *   tun inbound, and may ask the handler to stop the tunnel.
     * @param debugLog libbox's process debug flag (SetupOptions.Debug).
     *   Setup runs once per process, so only the first start in this
     *   process observes it. The log sink does not depend on it: the gRPC
     *   subscription streams leveled entries regardless.
     * @param isCancelled polled at entry and around every blocking stage. A
     *   true answer aborts this start with [StartCancelled] after closing
     *   only its local half-started server; the caller's session check turns
     *   that into a silent no-op instead of an error/connected status.
     * @throws LibboxError with a human-readable message on any failure.
     */
    fun start(
        context: Context,
        configJson: String,
        vpnService: TunVpnService,
        debugLog: Boolean = false,
        isCancelled: () -> Boolean = { false },
    ) {
        val libbox = libboxClass
            ?: throw LibboxError(
                "libbox AAR not found on the classpath. Build it with "
                    + "tool/build_libbox_android.sh (android/app/libs/libbox.aar)."
            )
        // Serialize the whole START so a fresh start waits for a cancelled
        // older start to close its local server. stop() does NOT take this
        // lock: it must cancel/close promptly while this is blocked.
        synchronized(startLock) {
            startLocked(libbox, context, configJson, vpnService, debugLog, isCancelled)
        }
    }

    /** Body of [start]; always called while holding [startLock]. */
    private fun startLocked(
        libbox: Class<*>,
        context: Context,
        configJson: String,
        vpnService: TunVpnService,
        debugLog: Boolean,
        isCancelled: () -> Boolean,
    ) {
        checkCancelled(isCancelled)
        // Tear down any previous server first (restart with a warm process);
        // a closed CommandServer cannot be restarted, so always build a new one.
        try {
            stop()
        } catch (_: Throwable) {
            // A stale half-closed server must not block the fresh start.
        }
        checkCancelled(isCancelled)
        var server: Any? = null
        try {
            ensureSetup(context, debugLog)
            checkCancelled(isCancelled)
            publishLogLine(
                "[info] (ghost) libbox setup ok " +
                    "(base=${context.filesDir.absolutePath})",
            )
            // --- PlatformInterface as a dynamic proxy: libbox calls openTun on
            // --- it when the config starts a tun inbound.
            // --- DefaultInterfaceMonitor (real implementation): the Go side
            // --- registers its gomobile InterfaceUpdateListener through the
            // --- startDefaultInterfaceMonitor/closeDefaultInterfaceMonitor
            // --- platform calls below. The monitor is owned by the object
            // --- so [stop] always unregisters the callbacks, even on the
            // --- half-started path where Go never reaches a service close.
            interfaceMonitor = DefaultInterfaceMonitor(context) { line ->
                publishLogLine(line)
            }
            checkCancelled(isCancelled)
            val platformInterfaceClass = try {
                Class.forName(PLATFORM_INTERFACE_CLASS)
            } catch (_: Throwable) {
                null
            } ?: throw LibboxError("libbox PlatformInterface not found on the classpath")
            val platformProxy = Proxy.newProxyInstance(
                platformInterfaceClass.classLoader,
                arrayOf(platformInterfaceClass),
            ) { _: Any?, method: Method, args: Array<Any?>? ->
                handlePlatformCall(vpnService, method, args ?: emptyArray())
            }

            // --- CommandServerHandler as a dynamic proxy: libbox may ask the
            // --- app to stop the tunnel via serviceStop().
            val handlerClass = try {
                Class.forName(COMMAND_SERVER_HANDLER_CLASS)
            } catch (_: Throwable) {
                null
            } ?: throw LibboxError("libbox CommandServerHandler not found on the classpath")
            val handlerProxy = Proxy.newProxyInstance(
                handlerClass.classLoader,
                arrayOf(handlerClass),
            ) { _: Any?, method: Method, args: Array<Any?>? ->
                handleCommandServerHandlerCall(vpnService, method, args ?: emptyArray())
            }

            // --- OverrideOptions() zero value: nil would panic on the Go side
            // --- (startOrReloadService dereferences the options unconditionally).
            val overrideOptions = try {
                Class.forName(OVERRIDE_OPTIONS_CLASS).getConstructor().newInstance()
            } catch (error: Throwable) {
                throw LibboxError("libbox OverrideOptions not found on the classpath: $error")
            }

            // --- Libbox.newCommandServer(handler, platformInterface): CommandServer
            val newCommandServer = libbox.methods.firstOrNull { method ->
                method.name == "newCommandServer" && method.parameterTypes.size == 2
            } ?: throw LibboxError(
                "libbox entry point newCommandServer(CommandServerHandler, PlatformInterface) " +
                    "not found"
            )
            val startedServer = newCommandServer.invoke(null, handlerProxy, platformProxy)
                ?: throw LibboxError("libbox newCommandServer returned null")
            server = startedServer
            // Register the local server under [stateLock] together with the
            // cancellation check: stop either detaches it here (and this
            // start observes the cancellation and closes only its local
            // server) or the start registers first and stop finds it through
            // startingServiceRef. This leaves no untracked/unchecked interval
            // after construction.
            val registered = synchronized(stateLock) {
                if (isCancelled()) {
                    false
                } else {
                    startingServiceRef.set(startedServer)
                    true
                }
            }
            if (!registered) {
                throw StartCancelled()
            }

            // --- CommandServer.start(): opens the command listener (unix
            // --- socket under basePath).
            val startServer = startedServer.javaClass.methods.firstOrNull { method ->
                method.name == "start" && method.parameterTypes.isEmpty()
            } ?: throw LibboxError("libbox CommandServer.start() not found")
            try {
                startServer.invoke(startedServer)
            } catch (error: InvocationTargetException) {
                throw LibboxError("libbox command server start failed: ${error.cause ?: error}")
            }
            checkCancelled(isCancelled)
            publishLogLine("[info] (ghost) command server started")

            publishLogLine(
                "[debug] (ghost) config bytes=" +
                    configJson.toByteArray(Charsets.UTF_8).size,
            )

            // --- CommandServer.startOrReloadService(config, overrides) builds
            // --- and starts the box synchronously and returns startup errors.
            val startService = startedServer.javaClass.methods.firstOrNull { method ->
                method.name == "startOrReloadService" && method.parameterTypes.size == 2
            } ?: throw LibboxError(
                "libbox CommandServer.startOrReloadService(String, OverrideOptions) not found"
            )
            checkCancelled(isCancelled)
            try {
                startService.invoke(startedServer, configJson, overrideOptions)
            } catch (error: InvocationTargetException) {
                throw LibboxError("libbox start failed: ${error.cause ?: error}")
            }
            checkCancelled(isCancelled)
            publishLogLine("[info] (ghost) service started")

            // Publish under [stateLock] together with the final cancellation
            // check: stop either detaches the server first (this start sees
            // the cancellation and never sets serviceRef) or this start
            // publishes first (stop then finds the server through
            // serviceRef). No check-then-set window can leave a closed
            // server published.
            val published = synchronized(stateLock) {
                if (isCancelled()) {
                    false
                } else {
                    serviceRef.set(startedServer)
                    startingServiceRef.compareAndSet(startedServer, null)
                    true
                }
            }
            if (!published) {
                throw StartCancelled()
            }

            // --- Log subscription: a CommandClient over the same unix
            // --- socket replays the server's log ring and streams new
            // --- leveled entries into the Dart side. Only wired AFTER the
            // --- box is up: the gRPC log handler (SubscribeLog +
            // --- GetDefaultLogLevel) needs a started instance, and a
            // --- premature subscribe kills the stream for good.
            checkCancelled(isCancelled)
            publishLogLine("[info] (ghost) attaching log stream...")
            if (!isCancelled() && attachLogClient(startedServer, libbox)) {
                if (isCancelled()) {
                    // The session was superseded while the stream connected:
                    // never leave a live log client behind for a cancelled
                    // start (stop may already have detached/short-circuited).
                    throw StartCancelled()
                }
                publishLogLine(
                    "[info] (ghost) log stream attached " +
                        "(ring replay up to $LIBBOX_LOG_RING_LINES lines)",
                )
            } else if (isCancelled()) {
                throw StartCancelled()
            }
        } catch (error: StartCancelled) {
            // Cancellation closes only this start's local server; a newer
            // session's engine/refs are never touched.
            discardServer(server)
            publishLogLine("[debug] (ghost) start cancelled")
            throw error
        } catch (error: LibboxError) {
            // Never leak a half-started command server (grpc goroutines, socket).
            discardServer(server)
            publishLogLine("[error] (ghost) start failed: ${error.message ?: error}")
            throw error
        } catch (error: InvocationTargetException) {
            discardServer(server)
            publishLogLine("[error] (ghost) start failed: ${error.cause ?: error}")
            throw LibboxError("libbox start failed: ${error.cause ?: error}")
        } catch (error: Throwable) {
            discardServer(server)
            publishLogLine("[error] (ghost) start failed: $error")
            throw LibboxError("libbox start failed: $error")
        } finally {
            if (server != null) {
                // compareAndSet so this start can never clear a marker that
                // belongs to another (newer) start.
                startingServiceRef.compareAndSet(server, null)
            }
        }
    }

    /**
     * Stops the running box (if any): closes the box instance and the command
     * server. Safe to call when nothing is running. Throws [LibboxError] when
     * libbox is present but the stop path fails.
     */
    fun stop() {
        tunFd = -1
        tunInterfaceName = null
        // Restart the sampled protect() success lines for the next session
        // (the always-on failure lines are unaffected).
        protectOkCount.set(0)
        // Detach the log pump first: closing the servers below breaks its
        // gRPC stream, which Go's handleLogStream reports via the handler's
        // disconnected() - swallowed by [logClientActive] being false. The
        // streamed history itself lives on in the ring for the next start.
        detachLogClientQuietly()
        // Tear the default-interface monitor down before the servers: this
        // explicit close is the reliable one (it also fires on the
        // half-started path above, where Go never gets to call
        // closeDefaultInterfaceMonitor through the handler); any later
        // Go-side close then finds no monitor and stays a harmless no-op.
        interfaceMonitor?.close()
        interfaceMonitor = null
        // Atomically detach BOTH the in-construction server and the
        // published one: a start publishing concurrently with this stop
        // either lands in serviceRef before the getAndSet (and is closed
        // below) or observes cancellation and never publishes.
        var starting: Any? = null
        var running: Any? = null
        synchronized(stateLock) {
            starting = startingServiceRef.getAndSet(null)
            running = serviceRef.getAndSet(null)
        }
        // Close both, keeping only the FIRST failure so one broken server
        // can never prevent the other from being torn down.
        var failure: Throwable? = null
        if (starting != null) {
            failure = closeServer(starting, failure)
        }
        if (running != null && running !== starting) {
            failure = closeServer(running, failure)
        }
        failure?.let { throw LibboxError("libbox stop failed: $it") }
    }

    /** Disconnects the log pump without touching the box/server refs. */
    private fun detachLogClientQuietly() {
        logClientActive = false
        val logPipe = logClient
        logClient = null
        if (logPipe != null) {
            try {
                logPipe.javaClass.methods.firstOrNull { method ->
                    method.name == "disconnect" && method.parameterTypes.isEmpty()
                }?.invoke(logPipe)
            } catch (_: Throwable) {
                // Teardown continues without the log pipe.
            }
        }
    }

    /**
     * Closes both service surfaces of one command server, returning the
     * first failure encountered (or [failure] when this server was clean).
     * Both closes always run, even when the first one throws.
     */
    private fun closeServer(server: Any, failure: Throwable?): Throwable? {
        var first = failure
        try {
            // Shuts the box instance down (equivalent of the old close()).
            server.javaClass.methods.firstOrNull { it.name == "closeService" }
                ?.invoke(server)
        } catch (error: InvocationTargetException) {
            if (first == null) {
                first = error.cause ?: error
            }
        } catch (error: Throwable) {
            if (first == null) {
                first = error
            }
        }
        try {
            // Shuts the command server itself down (listener, grpc, monitors).
            server.javaClass.methods.firstOrNull { method ->
                method.name == "close" && method.parameterTypes.isEmpty()
            }?.invoke(server)
        } catch (error: Throwable) {
            if (first == null) {
                first = error
            }
        }
        return first
    }

    /** Throws [StartCancelled] as soon as this start's session is superseded. */
    private fun checkCancelled(isCancelled: () -> Boolean) {
        if (isCancelled()) {
            throw StartCancelled()
        }
    }

    /**
     * Clears any refs still pointing at [server] and closes it. Used by the
     * start catch paths: a cancelled start must never leave a closed server
     * published in [serviceRef] for a later stop to pick up.
     */
    private fun discardServer(server: Any?) {
        if (server == null) {
            return
        }
        startingServiceRef.compareAndSet(server, null)
        synchronized(stateLock) {
            serviceRef.compareAndSet(server, null)
        }
        detachLogClientQuietly()
        closeQuietly(server)
    }

    // Setup ------------------------------------------------------------------

    /**
     * Runs `Libbox.setup(SetupOptions)` once per process. Repeat calls are
     * harmless upstream but pointless; a failed setup must be retried, so the
     * flag is only set on success. [debugLog] therefore only lands on the
     * first setup of the process (SetupOptions.Debug is process-global and
     * the only place it is consumed is the daemon's WriteDebugMessage hook
     * and debug-crash triggers - not the streamed log pipe).
     */
    private fun ensureSetup(context: Context, debugLog: Boolean) {
        val libbox = libboxClass
            ?: throw LibboxError(
                "libbox AAR not found on the classpath. Build it with "
                    + "tool/build_libbox_android.sh (android/app/libs/libbox.aar)."
            )
        if (setupDone) {
            return
        }
        synchronized(setupLock) {
            if (setupDone) {
                return
            }
            try {
                val options = Class.forName(SETUP_OPTIONS_CLASS)
                    .getConstructor()
                    .newInstance()
                // BasePath hosts command.sock and is written to at every start.
                invokeRequired(options, "setBasePath", context.filesDir.absolutePath)
                // WorkingPath hosts crash reports and the config snapshot.
                invokeRequired(options, "setWorkingPath", context.filesDir.absolutePath)
                invokeRequired(options, "setTempPath", context.cacheDir.absolutePath)
                // Ring for SubscribeLog replay (see LIBBOX_LOG_RING_LINES);
                // without it the box's startup lines are streamed to exactly
                // nobody, because the log client can only attach after the
                // box instance exists.
                invokeRequired(options, "setLogMaxLines", LIBBOX_LOG_RING_LINES)
                invokeRequired(options, "setDebug", debugLog)
                val setup = libbox.methods.firstOrNull { method ->
                    method.name == "setup" && method.parameterTypes.size == 1
                } ?: throw LibboxError("libbox setup(SetupOptions) entry point not found")
                try {
                    setup.invoke(null, options)
                } catch (error: InvocationTargetException) {
                    throw LibboxError("libbox setup failed: ${error.cause ?: error}")
                }
                setupDone = true
            } catch (error: LibboxError) {
                throw error
            } catch (error: Throwable) {
                throw LibboxError("libbox setup failed: $error")
            }
        }
    }

    // Platform interface ---------------------------------------------------

    /**
     * Dispatches libbox platform-interface calls to [vpnService]. The
     * behavior-carrying methods are: `openTun` (returns the tun fd), the
     * auto-detect interface control pair (protecting outbound sockets),
     * `findConnectionOwner` (uid lookup backing per-app routing rules) and
     * `localDNSTransport` (a real LocalDNSTransport proxy powering the
     * `local` DNS server, see [localDnsTransport]). `getInterfaces` is the
     * real ConnectivityManager enumeration ([interfacesResponse]); `useProcFS`
     * keeps the tolerant neutral answer; the
     * default interface monitor pair is the real ConnectivityManager-based
     * monitor ([DefaultInterfaceMonitor]); every remaining
     * (version dependent) method falls back to [neutralReturn] so the
     * service keeps running.
     */
    private fun handlePlatformCall(
        vpnService: TunVpnService,
        method: Method,
        args: Array<Any?>,
    ): Any? {
        val name = method.name
        return when {
            name == "openTun" -> {
                val tunOptions = args.firstOrNull()
                    ?: throw LibboxError("libbox openTun called without options")
                val fd = vpnService.establishTun(tunOptions)
                    ?: throw LibboxError(
                        "VPN establish failed: the user revoked VPN permission "
                            + "or the tun options were rejected"
                    )
                tunFd = fd
                // Record the freshly created tun interface's name so the
                // monitor and the interface catalog can filter the VPN
                // network this establish just created (see
                // [tunInterfaceName] and [resolveTunInterfaceName]).
                tunInterfaceName = resolveTunInterfaceName(vpnService)
                publishLogLine(
                    "[debug] (ghost) openTun: tun interface " +
                        (tunInterfaceName ?: "name unresolved (vpn filter fallback)"),
                )
                fd
            }
            name == "close" -> {
                vpnService.closeTun()
                tunFd = -1
                tunInterfaceName = null
                null
            }
            name == "usePlatformAutoDetectInterfaceControl" -> {
                // javap: `boolean usePlatformAutoDetectInterfaceControl()`.
                // libbox marks every outbound socket with
                // `autoDetectInterfaceControl` only when this is true
                // (experimental/libbox/service.go
                // platformInterfaceWrapper.UsePlatformAutoDetectInterfaceControl
                // forwards it straight to the app answer). Upstream
                // sing-box-for-android also answers true; without it the Go
                // stack dials with plain binds and the unprotected sockets
                // loop back into the tun, so HTTP through the tunnel dies.
                true
            }
            name == "autoDetectInterfaceControl" -> {
                // javap: `void autoDetectInterfaceControl(int fd) throws
                // Exception`. libbox calls this for every outbound socket fd
                // right before dialing; the Android answer is
                // `VpnService.protect(fd)` - same as upstream.
                //
                // Fail closed: the proxy method is declared `throws
                // Exception`, so throwing [LibboxError] propagates into Go
                // and aborts THIS dial. That is strictly better than letting
                // an unprotected socket escape: such a socket loops back
                // into the tun and the dial fails anyway, while the thrown
                // error keeps the failure attributable. A missing,
                // non-numeric or negative fd is likewise an error (never a
                // silent success). Successful protects keep the sampled
                // debug line (first [PROTECT_OK_DEBUG_LINES] per session,
                // counter reset in [stop]); false/throwing protects are
                // always logged before the error is thrown.
                // [vpnService] cannot be null at protect time: it is the
                // non-null TunVpnService captured when [start] built this
                // dynamic proxy (non-null Kotlin parameter carried straight
                // into [handlePlatformCall]).
                val fd = (args.getOrNull(0) as? Number)?.toInt()
                    ?: throw LibboxError(
                        "libbox autoDetectInterfaceControl called without a numeric fd",
                    )
                if (fd < 0) {
                    throw LibboxError(
                        "libbox autoDetectInterfaceControl got invalid fd $fd",
                    )
                }
                val protected = try {
                    vpnService.protect(fd)
                } catch (error: Throwable) {
                    publishLogLine(
                        "[error] (ghost) protect(fd=$fd) threw: ${error.message ?: error}",
                    )
                    throw LibboxError(
                        "VpnService.protect(fd=$fd) failed: ${error.message ?: error}",
                    )
                }
                if (!protected) {
                    publishLogLine(
                        "[error] (ghost) protect(fd=$fd) returned false",
                    )
                    throw LibboxError(
                        "VpnService.protect(fd=$fd) returned false; aborting the dial",
                    )
                }
                val count = protectOkCount.incrementAndGet()
                if (count <= PROTECT_OK_DEBUG_LINES) {
                    publishLogLine("[debug] (ghost) protect(fd=$fd) ok")
                }
                null
            }
            name == "useProcFS" -> {
                // libbox scrapes /proc/net for the socket owner only when
                // this is true (experimental/libbox/service.go:198). On
                // Android 10 (API 29)+ SELinux blocks reading other apps'
                // /proc entries, so the scrape can only answer "procfs: not
                // found" there - upstream sing-box-for-android therefore
                // answers `Build.VERSION.SDK_INT < Build.VERSION_CODES.Q`,
                // which we mirror: false hardcoded on API >= 29, true on
                // older APIs where procfs still works.
                Build.VERSION.SDK_INT < 29
            }
            name == "localDNSTransport" -> {
                // javap: `LocalDNSTransport localDNSTransport()`. libbox
                // replaces the `local` DNS server's transport with the
                // platform transport built around whatever this answers when
                // it is non-null (experimental/libbox/config.go:31 +
                // experimental/libbox/dns.go newPlatformTransport), so a real
                // transport is returned instead of null: upstream apps
                // (SagerNet/sing-box-for-android PlatformInterfaceWrapper /
                // LocalResolver, hiddify-app) hand libbox the device resolver
                // the same way, and the Go stdlib resolver this replaces has
                // no /etc/resolv.conf backing on Android. Full contract in
                // [localDnsTransport]; null stays possible only when the
                // interface class is missing from this libbox generation
                // (the Go consumption site's nil-guard tolerates that shape).
                localDnsTransport(vpnService)
            }
            name == "getInterfaces" -> {
                // javap: `NetworkInterfaceIterator getInterfaces() throws
                // Exception` (gomobile iterator: hasNext()/next()). REAL
                // enumeration (mirror of upstream sing-box-for-android):
                // ConnectivityManager networks -> LinkProperties interface
                // names + capabilities -> gomobile NetworkInterface objects.
                // Consumers on the Go side (all of experimental/libbox
                // service.go NetworkInterfaces() -> route/network.go
                // UpdateInterfaces): the InterfaceFinder list the
                // default-interface monitor resolves ByIndex through, the
                // r.networkInterfaces snapshot selectInterfaces filters by
                // FlagUp/Type for network_strategy dialing, and the
                // Addresses (netip.MustParsePrefix - hence the strict CIDR
                // formatting below). A null/empty answer is exactly what
                // produced `connection no available network interface` on
                // every outbound dial. Java null stays tolerated (gomobile
                // maps it to a Go nil interface and iteratorToArray's
                // nil-guard yields an empty list) - that path is now only
                // for missing gomobile bindings, and it logs why.
                interfacesResponse(vpnService)
            }
            name == "startDefaultInterfaceMonitor" -> {
                // javap: `void startDefaultInterfaceMonitor(
                // InterfaceUpdateListener) throws Exception`. The listener
                // argument is a gomobile-backed Go object; hand it to the
                // real ConnectivityManager-based monitor
                // (DefaultInterfaceMonitor.kt), which registers network
                // callbacks and synchronously pushes the current default
                // interface. Registration failures stream into the Logs
                // ring from the monitor; this call itself stays
                // non-throwing like the tolerant no-op it replaces, so the
                // surrounding contract is unchanged.
                interfaceMonitor?.start(args.firstOrNull())
                null
            }
            name == "closeDefaultInterfaceMonitor" -> {
                // javap: `void closeDefaultInterfaceMonitor(
                // InterfaceUpdateListener) throws Exception`. Idempotent
                // unregister + listener reset (DefaultInterfaceMonitor
                // .close() swallows already-unregistered races); answered
                // with null exactly like the no-op it replaces so close()
                // never fails.
                interfaceMonitor?.close()
                null
            }
            name == "findConnectionOwner" -> findConnectionOwner(vpnService, args)
            else -> neutralReturn(method)
        }
    }

    /**
     * Best-effort name of the freshly established tun interface, null when
     * neither probe yields it.
     *
     * The platform does not hand an interface name out of
     * `VpnService.Builder.establish()`: it returns the raw file descriptor
     * only, and [TunVpnService.establishTun] currently carries no interface
     * state, so the name is recovered right after that establish. Two
     * probes, in order:
     *  1. ConnectivityManager: the VPN network created by the establish just
     *     above appears in this uid's tracked set with TRANSPORT_VPN, and
     *     its LinkProperties interface name is the tun.
     *  2. a java.net.NetworkInterface sweep for tun-style kernel names
     *     (same guarded sweep as [collectSupplementalInterfaces]).
     *
     * Every failure mode is swallowed: a null answer degrades the VPN
     * filtering to the TRANSPORT_VPN capability probe alone.
     */
    private fun resolveTunInterfaceName(vpnService: TunVpnService): String? {
        // 1. ConnectivityManager: the fresh VPN network's LinkProperties name.
        try {
            val connectivityManager = vpnService.getSystemService(Context.CONNECTIVITY_SERVICE)
                as? ConnectivityManager
            if (connectivityManager != null) {
                @Suppress("DEPRECATION")
                val networks = try {
                    connectivityManager.allNetworks
                } catch (_: Throwable) {
                    null
                }
                if (!networks.isNullOrEmpty()) {
                    for (network in networks) {
                        try {
                            val capabilities =
                                connectivityManager.getNetworkCapabilities(network)
                                    ?: continue
                            if (!capabilities.hasTransport(NetworkCapabilities.TRANSPORT_VPN)) {
                                continue
                            }
                            val name =
                                connectivityManager.getLinkProperties(network)?.interfaceName
                            if (!name.isNullOrEmpty()) {
                                return name
                            }
                        } catch (_: Throwable) {
                            // Probe failure: try the next tracked network.
                        }
                    }
                }
            }
        } catch (_: Throwable) {
        }
        // 2. java.net sweep: the kernel names the establish creates are
        //    always tun-style ("tun<i>").
        try {
            val javaInterfaces = NetworkInterface.getNetworkInterfaces() ?: return null
            while (javaInterfaces.hasMoreElements()) {
                val name = try {
                    javaInterfaces.nextElement().name
                } catch (_: Throwable) {
                    null
                }
                if (name != null && TUN_INTERFACE_NAME_PATTERN.matches(name)) {
                    return name
                }
            }
        } catch (_: Throwable) {
        }
        return null
    }

    // Network interface enumeration -----------------------------------------

    /**
     * Go-side `C.InterfaceType` enum values `adapter.NetworkInterface.Type`
     * is compared against (constant/network.go: `type InterfaceType uint8`
     * with a plain iota - WIFI=0, Cellular=1, Ethernet=2, Other=3; the
     * javap'd `Libbox.InterfaceType*` int constants mirror them). Network
     * strategy dialing matches configured `network_type` strings against
     * these, so the honest transport mapping matters; there is NO dedicated
     * VPN enum value, so that transport (like every unmatched transport)
     * maps to "other".
     */
    private const val IFACE_TYPE_WIFI = 0
    private const val IFACE_TYPE_CELLULAR = 1
    private const val IFACE_TYPE_ETHERNET = 2
    private const val IFACE_TYPE_OTHER = 3

    /**
     * Unix IFF_* flag bits of the `Flags` field. libbox's
     * experimental/libbox/link_flags_unix.go converts them back to
     * `net.Flags` (IFF_UP->FlagUp, IFF_RUNNING->FlagRunning - positions
     * already agree - and the rest into the net.Flag* bit positions), and
     * route/network.go filters the dialable list on `Flags&net.FlagUp`,
     * so a zero/unset Flags value would hide every interface from
     * strategy dialing. These constants are the syscall layout, NOT the
     * java.net.NetworkInterface FLAG_* constants (whose bit positions
     * differ for loopback/broadcast).
     */
    private const val SYS_IFF_UP = 0x1
    private const val SYS_IFF_RUNNING = 0x2
    private const val SYS_IFF_BROADCAST = 0x4
    private const val SYS_IFF_LOOPBACK = 0x10
    private const val SYS_IFF_POINTOPOINT = 0x20
    private const val SYS_IFF_MULTICAST = 0x40

    /**
     * One collected interface entry in the exact shape the Go side reads
     * back (platformInterfaceWrapper.NetworkInterfaces): Index/MTU/Name,
     * Addresses as CIDR strings (Go `netip.MustParsePrefix` PANICS on
     * anything else, crashing the box - hence the strict formatting in
     * [cidrOf]), Flags in the IFF_* layout above, Type, DNSServer as plain
     * address strings, and Metered (Go: Expensive when the entry is the
     * tracked default). Gateways are never filled: Android exposes no
     * honest per-network gateway through the platform API, and the Go side
     * simply filters unparsable gateway strings out.
     */
    private class InterfaceEntry(
        val name: String,
        val index: Int,
        val type: Int,
        val flags: Int,
        val mtu: Int,
        val addresses: List<String>,
        val dnsServers: List<String>,
        val metered: Boolean,
    )

    /**
     * Builds the `getInterfaces()` answer for libbox: one
     * `NetworkInterfaceIterator` over the enumerated entries (or null when
     * the gomobile binding classes are missing - a tolerated nil on the Go
     * side, logged so the cause stays visible). The iterator proxy answers
     * `hasNext()`/`next()`; Go consumes it once via iteratorToArray. Every
     * construction failure skips only its entry - a partial list always
     * beats a failed call (the Go side would otherwise see the error and
     * keep an empty finder).
     */
    private fun interfacesResponse(vpnService: TunVpnService): Any? {
        val iteratorClass = libboxClassOf(NETWORK_INTERFACE_ITERATOR_CLASS)
        val entryClass = libboxClassOf(NETWORK_INTERFACE_CLASS)
        val stringIteratorClass = libboxClassOf(STRING_ITERATOR_CLASS)
        if (iteratorClass == null || entryClass == null || stringIteratorClass == null) {
            publishLogLine(
                "[warn] (ghost) getInterfaces unavailable: gomobile bindings missing " +
                    "(iterator=${iteratorClass != null}, interface=${entryClass != null}, " +
                    "stringIterator=${stringIteratorClass != null})",
            )
            return null
        }
        val entries = collectInterfaceEntries(vpnService)
        val built = ArrayList<Pair<InterfaceEntry, Any>>(entries.size)
        for (entry in entries) {
            try {
                built.add(Pair(entry, builtLibboxInterface(entryClass, stringIteratorClass, entry)))
            } catch (error: Throwable) {
                publishLogLine(
                    "[debug] (ghost) getInterfaces: skip ${entry.name}: ${error.message ?: error}",
                )
            }
        }
        publishLogLine(
            "[debug] (ghost) getInterfaces -> ${built.size} entries: " +
                (if (built.isEmpty()) "none" else built.joinToString(", ") { "${it.first.name}(idx ${it.first.index})" }),
        )
        return libboxInterfaceIterator(iteratorClass, built.map { it.second })
    }

    /** First libbox class named [className], null when not on the classpath. */
    private fun libboxClassOf(className: String): Class<*>? = try {
        Class.forName(className)
    } catch (_: Throwable) {
        null
    }

    /**
     * The ConnectivityManager-driven enumeration (primary truth), with the
     * java.net.NetworkInterface sweep added as a best-effort supplement.
     * Order is ConnectivityManager first, de-duplicated by index (and, for
     * the supplement, by name); each network probe failure skips only that
     * network, so one stale/hidden network cannot hide the rest.
     */
    private fun collectInterfaceEntries(vpnService: TunVpnService): List<InterfaceEntry> {
        val entries = LinkedHashMap<Int, InterfaceEntry>()
        val connectivityManager = try {
            vpnService.getSystemService(Context.CONNECTIVITY_SERVICE) as? ConnectivityManager
        } catch (_: Throwable) {
            null
        }
        if (connectivityManager == null) {
            publishLogLine("[warn] (ghost) getInterfaces: ConnectivityManager unavailable")
        } else {
            // allNetworks is the full tracked set for this uid (physical
            // networks + the VPN's own tun + vendor VPN networks);
            // activeNetwork is added in case a ROM omits it from allNetworks.
            val networks = LinkedHashSet<Network>()
            @Suppress("DEPRECATION")
            val allNetworks: Array<Network>? = try {
                connectivityManager.allNetworks
            } catch (_: Throwable) {
                null
            }
            if (!allNetworks.isNullOrEmpty()) {
                networks.addAll(allNetworks)
            }
            try {
                connectivityManager.activeNetwork?.let { networks.add(it) }
            } catch (_: Throwable) {
            }
            for (network in networks) {
                try {
                    val entry = connectivityInterfaceEntry(connectivityManager, network)
                    if (entry != null && !entries.containsKey(entry.index)) {
                        entries[entry.index] = entry
                    }
                } catch (_: Throwable) {
                    // Probe failure on one network must not hide the others.
                }
            }
        }
        collectSupplementalInterfaces(entries)
        return ArrayList(entries.values)
    }

    /** Builds the entry of one ConnectivityManager network, or null to skip it. */
    private fun connectivityInterfaceEntry(
        connectivityManager: ConnectivityManager,
        network: Network,
    ): InterfaceEntry? {
        val linkProperties = try {
            connectivityManager.getLinkProperties(network)
        } catch (_: Throwable) {
            null
        } ?: return null
        val name = try {
            linkProperties.interfaceName
        } catch (_: Throwable) {
            null
        }
        if (name.isNullOrEmpty()) {
            return null
        }
        val index = interfaceIndexFor(name)
        if (index == null || index <= 0) {
            // An unresolvable index cannot be matched by the Go side's
            // ByIndex either; skipping beats reporting a broken entry.
            return null
        }
        val capabilities = try {
            connectivityManager.getNetworkCapabilities(network)
        } catch (_: Throwable) {
            null
        }
        val isVpn = try {
            capabilities?.hasTransport(NetworkCapabilities.TRANSPORT_VPN) == true
        } catch (_: Throwable) {
            false
        }
        // Never publish a VPN network into the platform interface catalog:
        // the Go side excludes the tun from dial candidates by name
        // (registerMyInterface), so a listed tun buys nothing for dialing
        // and only survives as a ByIndex surprise; third-party VPN networks
        // are not this uid's dial candidates either. Same belt-and-suspenders
        // interface-name match as the monitor (see [tunInterfaceName]).
        val tunName = tunInterfaceName
        if (isVpn || (tunName != null && name == tunName)) {
            return null
        }
        val flags = SYS_IFF_UP or SYS_IFF_RUNNING or
            (if (isVpn) SYS_IFF_POINTOPOINT else SYS_IFF_BROADCAST or SYS_IFF_MULTICAST)
        return InterfaceEntry(
            name = name,
            index = index,
            type = interfaceTypeOf(capabilities),
            flags = flags,
            mtu = interfaceMtuFor(name) ?: 0,
            addresses = prefixAddressesOf(linkProperties),
            dnsServers = dnsServersOf(linkProperties),
            metered = interfaceMeteredOf(capabilities),
        )
    }

    /** Transport -> InterfaceType mapping (see the IFACE_TYPE_* constants). */
    private fun interfaceTypeOf(capabilities: NetworkCapabilities?): Int {
        if (capabilities == null) {
            return IFACE_TYPE_OTHER
        }
        return try {
            when {
                capabilities.hasTransport(NetworkCapabilities.TRANSPORT_WIFI) -> IFACE_TYPE_WIFI
                capabilities.hasTransport(NetworkCapabilities.TRANSPORT_CELLULAR) ->
                    IFACE_TYPE_CELLULAR
                capabilities.hasTransport(NetworkCapabilities.TRANSPORT_ETHERNET) ->
                    IFACE_TYPE_ETHERNET
                capabilities.hasTransport(NetworkCapabilities.TRANSPORT_VPN) -> IFACE_TYPE_OTHER
                else -> IFACE_TYPE_OTHER
            }
        } catch (_: Throwable) {
            IFACE_TYPE_OTHER
        }
    }

    /** Android metered state (Go: Expensive for the tracked default entry). */
    private fun interfaceMeteredOf(capabilities: NetworkCapabilities?): Boolean = try {
        capabilities?.hasCapability(NetworkCapabilities.NET_CAPABILITY_NOT_METERED)?.not()
            ?: false
    } catch (_: Throwable) {
        false
    }

    /** LinkProperties addresses as strict `address/prefixLength` CIDR strings. */
    private fun prefixAddressesOf(linkProperties: LinkProperties): List<String> {
        val addresses = LinkedHashSet<String>()
        try {
            for (linkAddress in linkProperties.linkAddresses) {
                val host = cidrHostOf(linkAddress.address ?: continue) ?: continue
                addresses.add("$host/${linkAddress.prefixLength}")
            }
        } catch (_: Throwable) {
            // Address probing is best effort; the Go side treats the field
            // as optional for every consumer except strategy dialing.
        }
        return ArrayList(addresses)
    }

    /** LinkProperties resolvers as plain address strings, scope stripped. */
    private fun dnsServersOf(linkProperties: LinkProperties): List<String> {
        val dnsServers = LinkedHashSet<String>()
        try {
            for (dnsServer in linkProperties.dnsServers) {
                val host = cidrHostOf(dnsServer) ?: continue
                dnsServers.add(host)
            }
        } catch (_: Throwable) {
        }
        return ArrayList(dnsServers)
    }

    /**
     * `InetAddress.getHostAddress` with the IPv6 scope (`fe80::1%wlan0`)
     * stripped: the Go side parses these as plain prefix addresses and
     * would reject/misparse a zoned literal. Returns null for unusable
     * entries. [address] is always a parsed IP here (framework-provided),
     * so [InetAddress.getByName] never resolves a hostname, and this is
     * the strictest available check that the string stays a literal IP.
     */
    private fun cidrHostOf(address: InetAddress): String? = try {
        address.hostAddress?.substringBefore('%')?.takeIf { host ->
            host.isNotEmpty() && try {
                InetAddress.getByName(host).hostAddress == host
            } catch (_: Throwable) {
                false
            }
        }
    } catch (_: Throwable) {
        null
    }

    /**
     * java.net.NetworkInterface sweep as a supplement. Kept strictly
     * non-fatal: it backs onto the same AF_NETLINK dump the getByName
     * resolver uses, which SELinux denies to app uids on some ROMs (so it
     * may throw or return an empty/partial enumeration) - every failure
     * mode above the loop AND inside it only shrinks the supplement, never
     * aborts the ConnectivityManager path.
     */
    private fun collectSupplementalInterfaces(entries: LinkedHashMap<Int, InterfaceEntry>) {
        val javaInterfaces = try {
            NetworkInterface.getNetworkInterfaces()
        } catch (_: Throwable) {
            return
        } ?: return
        try {
            while (javaInterfaces.hasMoreElements()) {
                try {
                    addSupplementalInterfaceEntry(entries, javaInterfaces.nextElement())
                } catch (_: Throwable) {
                    // One broken interface must not hide the rest.
                }
            }
        } catch (_: Throwable) {
            // Enumeration drift mid-loop (SELinux or ROM oddity): keep what
            // was collected so far and stop, exactly like an empty sweep.
        }
    }

    /** Adds one supplement entry when [networkInterface] is new and resolvable. */
    private fun addSupplementalInterfaceEntry(
        entries: LinkedHashMap<Int, InterfaceEntry>,
        networkInterface: NetworkInterface,
    ) {
        val name = try {
            networkInterface.name
        } catch (_: Throwable) {
            null
        }
        if (name.isNullOrEmpty() || entries.values.any { it.name == name }) {
            return
        }
        // The tun is deliberately absent from the ConnectivityManager-side
        // entries (see connectivityInterfaceEntry): the sweep must not
        // resurrect it under its kernel name.
        val tunName = tunInterfaceName
        if (tunName != null && name == tunName) {
            return
        }
        val index = try {
            networkInterface.index
        } catch (_: Throwable) {
            0
        }
        if (index <= 0 || entries.containsKey(index)) {
            return
        }
        val flags = baseSupplementFlags(networkInterface)
        val addresses = LinkedHashSet<String>()
        try {
            for (interfaceAddress in networkInterface.interfaceAddresses) {
                val host = cidrHostOf(interfaceAddress.address ?: continue) ?: continue
                addresses.add("$host/${interfaceAddress.networkPrefixLength}")
            }
        } catch (_: Throwable) {
        }
        val mtu = try {
            networkInterface.mtu
        } catch (_: Throwable) {
            0
        }
        entries[index] = InterfaceEntry(
            name = name,
            index = index,
            type = IFACE_TYPE_OTHER,
            flags = flags,
            mtu = if (mtu > 0) mtu else 0,
            addresses = ArrayList(addresses),
            dnsServers = emptyList(),
            metered = false,
        )
    }

    /** Flag bits for a java.net.NetworkInterface entry (IFF_* layout). */
    private fun baseSupplementFlags(networkInterface: NetworkInterface): Int {
        var flags = SYS_IFF_UP
        try {
            if (networkInterface.isUp) {
                flags = flags or SYS_IFF_RUNNING
            }
        } catch (_: Throwable) {
        }
        try {
            if (networkInterface.isLoopback) {
                flags = flags or SYS_IFF_LOOPBACK
            }
        } catch (_: Throwable) {
        }
        try {
            if (networkInterface.isPointToPoint) {
                flags = flags or SYS_IFF_POINTOPOINT
            }
        } catch (_: Throwable) {
        }
        try {
            if (networkInterface.supportsMulticast()) {
                flags = flags or SYS_IFF_MULTICAST
            }
        } catch (_: Throwable) {
        }
        return flags
    }

    /**
     * Reflectively builds one `io.nekohasekai.libbox.NetworkInterface` (the
     * generated gomobile struct; its public no-arg constructor allocates the
     * Go-side object - javap: `__New()` called from `<init>()`) and fills
     * every field the Go side reads. Index/Name are hard requirements (the
     * dial paths match by index and log by name): a generation missing those
     * setters fails the whole entry. The optional fields are individually
     * tolerated - a failed call leaves the field at its zero value, which
     * the Go side reads as "unset". Gateways stay unset (no honest Android
     * source; the Go side filters unparsable gateway strings anyway).
     */
    private fun builtLibboxInterface(
        entryClass: Class<*>,
        stringIteratorClass: Class<*>,
        entry: InterfaceEntry,
    ): Any {
        val target = entryClass.getConstructor().newInstance()
        invokeEntrySetter(target, "setIndex", Int::class.javaPrimitiveType!!, entry.index, true)
        invokeEntrySetter(target, "setName", String::class.java, entry.name, true)
        if (entry.mtu > 0) {
            invokeEntrySetter(target, "setMTU", Int::class.javaPrimitiveType!!, entry.mtu, false)
        }
        invokeEntrySetter(target, "setType", Int::class.javaPrimitiveType!!, entry.type, false)
        invokeEntrySetter(target, "setFlags", Int::class.javaPrimitiveType!!, entry.flags, false)
        if (entry.addresses.isNotEmpty()) {
            invokeEntrySetter(
                target,
                "setAddresses",
                stringIteratorClass,
                libboxStringIterator(stringIteratorClass, entry.addresses),
                false,
            )
        }
        if (entry.dnsServers.isNotEmpty()) {
            invokeEntrySetter(
                target,
                "setDNSServer",
                stringIteratorClass,
                libboxStringIterator(stringIteratorClass, entry.dnsServers),
                false,
            )
        }
        invokeEntrySetter(target, "setMetered", Boolean::class.javaPrimitiveType!!, entry.metered, false)
        return target
    }

    /**
     * Invokes the one-argument setter [name] on [target] by exact parameter
     * type. Required setters raise [LibboxError] when absent; optional ones
     * merely skip the field write.
     */
    private fun invokeEntrySetter(
        target: Any,
        name: String,
        parameterType: Class<*>,
        value: Any?,
        required: Boolean,
    ) {
        val method = target.javaClass.methods.firstOrNull { candidate ->
            candidate.name == name && candidate.parameterTypes.size == 1 &&
                candidate.parameterTypes[0] == parameterType
        }
        if (method == null) {
            if (required) {
                throw LibboxError("libbox NetworkInterface.$name not found")
            }
            return
        }
        try {
            method.invoke(target, value)
        } catch (error: Throwable) {
            if (required) {
                throw LibboxError("libbox NetworkInterface.$name failed: ${error.cause ?: error}")
            }
        }
    }

    /**
     * Builds a gomobile `StringIterator` dynamic proxy over [values].
     * javap protocol: `hasNext(): boolean`, `next(): String`,
     * `len(): int`; the Go side consumes it via iteratorToArray (HasNext/
     * Next), and `len` is kept for completeness of the bound interface.
     */
    private fun libboxStringIterator(stringIteratorClass: Class<*>, values: List<String>): Any {
        var position = 0
        return Proxy.newProxyInstance(
            stringIteratorClass.classLoader,
            arrayOf(stringIteratorClass),
        ) { _: Any?, method: Method, _: Array<Any?>? ->
            when (method.name) {
                "hasNext" -> position < values.size
                "next" -> if (position < values.size) values[position++] else null
                "len" -> values.size
                else -> null
            }
        }
    }

    /**
     * Wraps the built `NetworkInterface` objects into the gomobile
     * `NetworkInterfaceIterator` dynamic proxy `getInterfaces()` returns.
     * Same iterator protocol as every other gomobile iterator in this
     * file: `hasNext(): boolean` then `next(): NetworkInterface` (null
     * after exhaustion, which the Go consumer never requests - it loops
     * on HasNext only).
     */
    private fun libboxInterfaceIterator(
        iteratorClass: Class<*>,
        interfaces: List<Any>,
    ): Any {
        var position = 0
        return Proxy.newProxyInstance(
            iteratorClass.classLoader,
            arrayOf(iteratorClass),
        ) { _: Any?, method: Method, _: Array<Any?>? ->
            when (method.name) {
                "hasNext" -> position < interfaces.size
                "next" -> if (position < interfaces.size) interfaces[position++] else null
                else -> null
            }
        }
    }

    // Connection owner -------------------------------------------------------

    /**
     * Answers libbox's `findConnectionOwner` with the real uid owning the
     * connection (its package names attached for `package_name` route
     * rules), or an owner whose UserId is -1 ("unknown") when it cannot
     * be determined.
     *
     * gomobile signature (javap io.nekohasekai.libbox.PlatformInterface):
     * `ConnectionOwner findConnectionOwner(int, String, int, String, int)`
     * (protocol, source address, source port, destination address,
     * destination port) returning a connection owner object; its UserId is
     * the uid sing-box-extended consumes and -1 is its "no owner" sentinel
     * (per-app and user-id rules then simply do not match). Returning null
     * or throwing here would surface as a nil reference inside libbox's Go
     * runtime (platformInterfaceWrapper.FindConnectionOwner dereferences the
     * result unconditionally), so this never throws and never hands back a
     * zeroed owner (UserId 0 would read as a valid root uid).
     *
     * On the real-uid path the owner additionally carries the uid's package
     * names ([attachConnectionOwnerPackages]) so sing-box's `package_name`
     * rule matchers can match; a failed attach stays non-fatal (the owner
     * is answered with its uid only, `package_name` rules simply do not
     * match).
     *
     * Android API >= 36 (Baklava) exposes
     * `ConnectivityManager.getConnectionOwnerUid(protocol, source, dest)` -
     * called reflectively so compilation does not depend on compileSdk.
     * Android < 36 cannot determine the owner of another app's connection at
     * all (/proc access to other apps is blocked and no public API exists),
     * so unknown (-1) is reported and per-app rules simply do not match.
     */
    private fun findConnectionOwner(vpnService: TunVpnService, args: Array<Any?>): Any? {
        return try {
            val uid = connectionOwnerUid(vpnService, args)
            val owner = connectionOwnerWithUserId(if (uid >= 0) uid else -1)
            if (owner != null && uid >= 0) {
                attachConnectionOwnerPackages(vpnService, owner, uid)
            }
            owner
        } catch (_: Throwable) {
            // Never throw through the InvocationHandler: libbox would see a
            // wrong-shaped answer.
            null
        }
    }

    /**
     * Reflective `ConnectivityManager.getConnectionOwnerUid(ipProtocol,
     * InetSocketAddress, InetSocketAddress)` lookup (API 36 / Baklava):
     * returns the owner uid, or -1 when it cannot be determined (older API,
     * method absent, permission denied, or lookup miss).
     */
    private fun connectionOwnerUid(vpnService: TunVpnService, args: Array<Any?>): Int {
        if (Build.VERSION.SDK_INT < 36) {
            return -1
        }
        // gomobile arg order (see javap): protocol, source address, source
        // port, destination address, destination port. Types are matched
        // loosely so a future signature drift downgrades to "unknown" (-1)
        // instead of throwing.
        val ipProtocol = (args.getOrNull(0) as? Number)?.toInt() ?: return -1
        val sourceAddress = args.getOrNull(1) as? String ?: return -1
        val sourcePort = (args.getOrNull(2) as? Number)?.toInt() ?: return -1
        val destinationAddress = args.getOrNull(3) as? String ?: return -1
        val destinationPort = (args.getOrNull(4) as? Number)?.toInt() ?: return -1

        val connectivityManager = vpnService.getSystemService(Context.CONNECTIVITY_SERVICE)
            as? ConnectivityManager ?: return -1
        val getConnectionOwnerUid = try {
            ConnectivityManager::class.java.getMethod(
                "getConnectionOwnerUid",
                Int::class.javaPrimitiveType!!,
                InetSocketAddress::class.java,
                InetSocketAddress::class.java,
            )
        } catch (_: Throwable) {
            return -1
        }
        val uid = try {
            getConnectionOwnerUid.invoke(
                connectivityManager,
                ipProtocol,
                InetSocketAddress(sourceAddress, sourcePort),
                InetSocketAddress(destinationAddress, destinationPort),
            ) as? Int
        } catch (_: Throwable) {
            null
        }
        return if (uid != null && uid >= 0) uid else -1
    }

    /**
     * Builds a `io.nekohasekai.libbox.ConnectionOwner` (reflectively; this
     * file never imports libbox types directly) carrying [userId]. Returns
     * null when the object cannot be built or the UserId write-back cannot be
     * verified - the caller then degrades to the neutral null answer instead
     * of handing libbox a zeroed owner whose UserId 0 would read as a valid
     * root uid.
     */
    private fun connectionOwnerWithUserId(userId: Int): Any? {
        return try {
            val owner = Class.forName(CONNECTION_OWNER_CLASS).getConstructor().newInstance()
            val setter = owner.javaClass.methods.firstOrNull { method ->
                method.name == "setUserId" && method.parameterTypes.size == 1 &&
                    method.parameterTypes[0] == Int::class.javaPrimitiveType
            } ?: return null
            val getter = owner.javaClass.methods.firstOrNull { method ->
                method.name == "getUserId" && method.parameterTypes.isEmpty()
            } ?: return null
            setter.invoke(owner, userId)
            if ((getter.invoke(owner) as? Int) == userId) owner else null
        } catch (_: Throwable) {
            null
        }
    }

    /**
     * Best-effort attachment of the package names owning [uid] to [owner]
     * (reflectively; this file never imports libbox types directly),
     * backing sing-box's `package_name` route rules. Shares uids can map to
     * several packages, all of which are sent; a uid with no package names
     * (or a libbox generation without the binding) stays untouched.
     *
     * Mirror of [connectionOwnerWithUserId]'s reflect-verify style:
     * `setAndroidPackageNames(StringIterator)` is located by its exact
     * parameter type, invoked with a [libboxStringIterator] over the
     * packages, and verified by reading `androidPackageNames()` back and
     * comparing the stored iterator's `len()`. Every failure (missing
     * classes, missing methods, unreadable read-back) is non-fatal:
     * [findConnectionOwner] still answers with the owner, only its
     * `package_name` matchers then cannot match the connection.
     */
    private fun attachConnectionOwnerPackages(vpnService: TunVpnService, owner: Any, uid: Int) {
        try {
            val packages = vpnService.packageManager.getPackagesForUid(uid)?.toList()
            if (packages.isNullOrEmpty()) {
                return
            }
            val stringIteratorClass = Class.forName(STRING_ITERATOR_CLASS)
            val setter = owner.javaClass.methods.firstOrNull { method ->
                method.name == "setAndroidPackageNames" && method.parameterTypes.size == 1 &&
                    method.parameterTypes[0] == stringIteratorClass
            } ?: return
            val getter = owner.javaClass.methods.firstOrNull { method ->
                method.name == "androidPackageNames" && method.parameterTypes.isEmpty()
            }
            setter.invoke(owner, libboxStringIterator(stringIteratorClass, packages))
            // Write-back verify (mirror of connectionOwnerWithUserId): the
            // read-back iterator must hand the sent element count back. A
            // missing reader or null answer only skips the check (the setter
            // already ran); nothing here may ever throw through the
            // InvocationHandler.
            val stored = getter?.invoke(owner) ?: return
            val len = stored.javaClass.methods.firstOrNull { method ->
                method.name == "len" && method.parameterTypes.isEmpty()
            }?.invoke(stored) as? Int ?: return
            if (len != packages.size) {
                publishError(
                    "libbox ConnectionOwner.packageName attach failed: "
                        + "read-back len $len != ${packages.size} sent",
                )
            }
        } catch (_: Throwable) {
            // Non-fatal: the owner still carries its uid (see KDoc).
        }
    }

    // Local DNS transport ---------------------------------------------------

    /**
     * Blocking container for one platform DNS answer. Writer: a DnsResolver
     * callback on [dnsCallbackExecutor]; readers first await the latch,
     * whose countDown orders every volatile field.
     */
    private class DnsAnswer {
        val done = CountDownLatch(1)

        /** Lookup path: newline-separated host addresses (may be empty). */
        @Volatile
        var csv: String? = null

        /** Raw exchange path: the raw DNS response message, null until set. */
        @Volatile
        var bytes: ByteArray? = null

        /** Platform-reported DNS rcode, -1 when none arrived. */
        @Volatile
        var rcode: Int = -1

        /** errno of a failed platform query, null when none was reported. */
        @Volatile
        var errno: Int? = null

        /** Failure without a code (parse/resolver error), null when none. */
        @Volatile
        var failure: Throwable? = null
    }

    /**
     * Executor pinning DnsResolver callback delivery OFF the blocked gomobile
     * caller thread: a pool thread delivers the answer and releases the
     * awaiting call below (mirror of upstream SFA LocalResolver passing
     * `Dispatchers.IO.asExecutor()` into the DnsResolver calls).
     */
    private val dnsCallbackExecutor: Executor by lazy {
        Executors.newCachedThreadPool { runnable: Runnable ->
            Thread(runnable, "ghost-dns-callback").apply { isDaemon = true }
        }
    }

    /**
     * Builds the `io.nekohasekai.libbox.LocalDNSTransport` handed to libbox
     * for the `local` DNS server. Semantics confirmed against this
     * generation's Go side (experimental/libbox):
     *
     *  - config.go:31 (baseContext) replaces the C.DNSTypeLocal transport
     *    constructor with platformTransport when this answers non-null.
     *  - dns.go platformTransport.Exchange: `raw()` true makes Go pack the
     *    DNS message and call `exchange(ctx, message)`; the answer is
     *    delivered via `ctx.rawSuccess(bytes)`. `raw()` false restricts Go
     *    to IP queries and it calls `lookup(ctx, network, domain)` with
     *    network "ip4"/"ip6" and the FQDN as domain; the answer is delivered
     *    via `ctx.success(csv)` where csv is a newline-separated list of IP
     *    address strings.
     *  - `ctx.errorCode(rcode)` / `ctx.errnoCode(errno)` are the coded error
     *    paths (dns.RcodeError / syscall.Errno upstream); every Java
     *    exception thrown out of the proxy surfaces as the Go exchange
     *    error, so failures propagate upstream instead of answers being
     *    poisoned with empty/false data.
     *  - `ctx.onCancel(Func)` links the Go query context to a platform
     *    CancellationSignal ([registerCancelHook]).
     *
     * Mirror of upstream SagerNet/sing-box-for-android (PlatformInterfaceWrapper
     * / LocalResolver) and hiddify-app. The proxy answers null only when the
     * interface class itself is missing from this libbox generation - the Go
     * nil-guard then keeps the stdlib `local` transport, the pre-change
     * behavior.
     */
    private fun localDnsTransport(vpnService: TunVpnService): Any? {
        val interfaceClass = try {
            Class.forName(LOCAL_DNS_TRANSPORT_CLASS)
        } catch (_: Throwable) {
            null
        } ?: run {
            publishLogLine(
                "[warn] (ghost) libbox LocalDNSTransport not found; " +
                    "local dns stays on the go resolver",
            )
            return null
        }
        return Proxy.newProxyInstance(
            interfaceClass.classLoader,
            arrayOf(interfaceClass),
        ) { _: Any?, method: Method, args: Array<Any?>? ->
            handleLocalDnsTransportCall(vpnService, method, args ?: emptyArray())
        }
    }

    /**
     * Dispatches the three LocalDNSTransport methods of the javap'd interface
     * (`raw(): boolean`, `void lookup(ExchangeContext, String, String)
     * throws Exception`, `void exchange(ExchangeContext, byte[]) throws
     * Exception`); anything else (generation drift, Object methods) falls
     * back to [neutralReturn].
     */
    private fun handleLocalDnsTransportCall(
        vpnService: TunVpnService,
        method: Method,
        args: Array<Any?>,
    ): Any? {
        return when (method.name) {
            // Q+ (API 29) is where DnsResolver.rawQuery can honestly carry
            // raw byte exchanges; older APIs answer false so the Go side
            // keeps using lookup() only.
            "raw" -> Build.VERSION.SDK_INT >= 29
            "exchange" -> {
                // Reached only on API 29+ (raw() above refuses earlier).
                val context = args.getOrNull(0)
                val message = args.getOrNull(1) as? ByteArray ?: throw LibboxError(
                    "ghost libbox local dns exchange: missing raw dns message",
                )
                if (context == null) {
                    throw LibboxError(
                        "ghost libbox local dns exchange: missing exchange context",
                    )
                }
                rawDnsExchange(vpnService, context, message)
                null
            }
            "lookup" -> {
                // network is "ip4"/"ip6" (dns.go maps TypeA/TypeAAAA query
                // records; other query types error on the Go side already).
                val context = args.getOrNull(0)
                val network = args.getOrNull(1) as? String
                val domain = args.getOrNull(2) as? String
                if (context == null || network.isNullOrEmpty() || domain.isNullOrEmpty()) {
                    throw LibboxError("ghost libbox local dns lookup: invalid arguments")
                }
                dnsLookup(vpnService, context, network, domain)
                null
            }
            else -> neutralReturn(method)
        }
    }

    /**
     * `lookup` entry: resolves [domain] on the device's active underlying
     * network. API 29+ asks DnsResolver for exactly the requested family
     * (A/AAAA); resolver plumbing that fails before any callback (overload
     * drift on a vendor build, rejected executor, ...) defers to the classic
     * blocking lookup, which is also the direct path on API < 29.
     */
    private fun dnsLookup(
        vpnService: TunVpnService,
        context: Any,
        network: String,
        domain: String,
    ) {
        val isIp4 = network.endsWith("4")
        val isIp6 = network.endsWith("6")
        if (!isIp4 && !isIp6) {
            throw LibboxError(
                "ghost libbox local dns lookup: unsupported network '$network'",
            )
        }
        if (Build.VERSION.SDK_INT < 29) {
            // No DnsResolver below Q (API 29): classic blocking resolution.
            legacyLookup(vpnService, context, domain, null)
            return
        }
        val answer = DnsAnswer()
        try {
            val signal = CancellationSignal()
            registerCancelHook(context, signal)
            DnsResolver.getInstance().query(
                underlyingNetwork(vpnService) ?: throw LibboxError(
                    "ghost libbox local dns lookup: no active network to resolve on",
                ),
                domain,
                if (isIp4) DnsResolver.TYPE_A else DnsResolver.TYPE_AAAA,
                DnsResolver.FLAG_NO_RETRY,
                dnsCallbackExecutor,
                signal,
                addressCallback(answer),
            )
        } catch (setupError: Throwable) {
            if (answer.done.count == 0L) {
                // A callback already decided the outcome; honor it.
                publishDnsAnswer(context, answer, domain)
                return
            }
            // Resolver plumbing unusable before any answer: defer to the
            // classic blocking lookup instead of failing the exchange.
            legacyLookup(vpnService, context, domain, setupError)
            return
        }
        awaitDnsAnswer(answer, "local dns lookup", domain)
        publishDnsAnswer(context, answer, domain)
    }

    /**
     * `exchange` entry (only reached on API 29+, matching `raw()`): the
     * packed DNS message is forwarded verbatim to DnsResolver.rawQuery and
     * the raw response message goes back through
     * ExchangeContext.rawSuccess - all query types, exactly what raw()
     * promised the Go side. There is no honest API < 29 raw byte path
     * (InetAddress cannot carry DNS message bytes), so that part defers to
     * raw() answering false on old APIs; a call despite that is refused
     * with an error instead of faked.
     */
    private fun rawDnsExchange(
        vpnService: TunVpnService,
        context: Any,
        message: ByteArray,
    ) {
        if (Build.VERSION.SDK_INT < 29) {
            throw LibboxError(
                "ghost libbox local dns raw exchange needs API 29+ (DnsResolver)",
            )
        }
        val answer = DnsAnswer()
        try {
            val signal = CancellationSignal()
            registerCancelHook(context, signal)
            DnsResolver.getInstance().rawQuery(
                underlyingNetwork(vpnService) ?: throw LibboxError(
                    "ghost libbox local dns raw exchange: no active network to resolve on",
                ),
                message,
                DnsResolver.FLAG_NO_RETRY,
                dnsCallbackExecutor,
                signal,
                rawCallback(answer),
            )
        } catch (setupError: Throwable) {
            if (answer.done.count == 0L) {
                publishRawAnswer(context, answer)
                return
            }
            // No fallback can honestly serve a raw byte exchange: the query
            // fails loudly upstream instead of returning fake data.
            throw LibboxError(
                "ghost libbox local dns raw exchange failed before the query ran: $setupError",
            )
        }
        awaitDnsAnswer(answer, "local dns raw exchange", null)
        publishRawAnswer(context, answer)
    }

    /** Builds the DnsResolver.query (address list) callback for [answer]. */
    private fun addressCallback(
        answer: DnsAnswer,
    ): DnsResolver.Callback<MutableList<InetAddress?>> {
        return object : DnsResolver.Callback<MutableList<InetAddress?>> {
            override fun onAnswer(result: MutableList<InetAddress?>, rcode: Int) {
                answer.rcode = rcode
                answer.csv = result
                    .filterNotNull()
                    .joinToString("\n") { address -> address.hostAddress ?: "" }
                answer.done.countDown()
            }

            override fun onError(error: DnsResolver.DnsException) {
                // Upstream mapping: getaddrinfo-style failures keep their
                // errno (Go side: syscall.Errno); anything else is thrown
                // below, surfacing as the raw Go exchange error.
                val cause = error.cause
                if (cause is ErrnoException) {
                    answer.errno = cause.errno
                } else {
                    answer.failure = cause ?: error
                }
                answer.done.countDown()
            }
        }
    }

    /** Builds the DnsResolver.rawQuery (raw message) callback for [answer]. */
    private fun rawCallback(answer: DnsAnswer): DnsResolver.Callback<ByteArray> {
        return object : DnsResolver.Callback<ByteArray> {
            override fun onAnswer(response: ByteArray, rcode: Int) {
                answer.rcode = rcode
                answer.bytes = response
                answer.done.countDown()
            }

            override fun onError(error: DnsResolver.DnsException) {
                val cause = error.cause
                if (cause is ErrnoException) {
                    answer.errno = cause.errno
                } else {
                    answer.failure = cause ?: error
                }
                answer.done.countDown()
            }
        }
    }

    /**
     * Blocks up to [LOCAL_DNS_TIMEOUT_MS] for the platform answer; the cap
     * keeps a wedged query from pinning the gomobile caller thread forever
     * (Go abandons the exchange on its own context deadline meanwhile, and
     * the late answer is dropped by the response object).
     */
    private fun awaitDnsAnswer(answer: DnsAnswer, operation: String, domain: String?) {
        if (answer.done.await(LOCAL_DNS_TIMEOUT_MS, TimeUnit.MILLISECONDS)) {
            return
        }
        val subject = if (domain.isNullOrEmpty()) "" else "'$domain' "
        throw LibboxError(
            "ghost libbox $operation: ${subject}timed out after " +
                "${LOCAL_DNS_TIMEOUT_MS / 1000}s",
        )
    }

    /**
     * Translates a completed lookup answer into ExchangeContext results:
     * coded errors (rcode/errno) follow libbox's own semantics
     * (dns.go ErrorCode -> dns.RcodeError, ErrnoCode -> syscall.Errno),
     * rcode 0 delivers the csv address list (possibly empty: the name
     * resolved but held no records of the requested family, upstream does
     * the same), and anything without a code is thrown so the Go side sees
     * the real resolution error.
     */
    private fun publishDnsAnswer(context: Any, answer: DnsAnswer, domain: String) {
        val errno = answer.errno
        if (errno != null) {
            ctxCall(context, "errnoCode", errno)
            return
        }
        val rcode = answer.rcode
        if (rcode >= 0) {
            if (rcode != 0) {
                ctxCall(context, "errorCode", rcode)
            } else {
                ctxCall(context, "success", answer.csv ?: "")
            }
            return
        }
        answer.failure?.let { failure -> throw failure }
        throw LibboxError(
            "ghost libbox local dns lookup: '$domain' answered with no data",
        )
    }

    /** Same translation for the raw exchange path (raw message answer). */
    private fun publishRawAnswer(context: Any, answer: DnsAnswer) {
        val errno = answer.errno
        if (errno != null) {
            ctxCall(context, "errnoCode", errno)
            return
        }
        val rcode = answer.rcode
        if (rcode >= 0 && rcode != 0) {
            ctxCall(context, "errorCode", rcode)
            return
        }
        val response = answer.bytes
        if (response == null) {
            answer.failure?.let { failure -> throw failure }
            throw LibboxError(
                "ghost libbox local dns raw exchange answered with no data",
            )
        }
        ctxCall(context, "rawSuccess", response)
    }

    /**
     * Classic blocking resolution for API < 29 and for the DnsResolver
     * plumbing deferring there: getaddrinfo through the device's active
     * network ([Network.getAllByName] goes to that network's DNS servers,
     * bypassing any VPN routing) or the plain system resolver when no
     * network object is available. Failures throw (UnknownHostException
     * included) so the Go side reports the real resolution error.
     */
    private fun legacyLookup(
        vpnService: TunVpnService,
        context: Any,
        domain: String,
        resolverFailure: Throwable?,
    ) {
        val addresses = try {
            underlyingNetwork(vpnService)?.getAllByName(domain) ?: InetAddress.getAllByName(domain)
        } catch (error: Throwable) {
            if (resolverFailure != null) {
                throw LibboxError(
                    "ghost libbox local dns lookup: resolver unusable ($resolverFailure); " +
                        "fallback failed: $error",
                )
            }
            throw error
        }
        ctxCall(
            context,
            "success",
            addresses.joinToString("\n") { address -> address.hostAddress ?: "" },
        )
    }

    /**
     * The device's active underlying network for DNS: the VPN app itself is
     * not routed into its own tun by the system, so the app's active network
     * is the physical network (mirror of upstream's DefaultNetworkMonitor
     * default network); null when there is none right now (airplane mode
     * mid-query and friends) - the caller then reports a real DNS error.
     */
    private fun underlyingNetwork(vpnService: Context): Network? = try {
        (vpnService.getSystemService(Context.CONNECTIVITY_SERVICE) as? ConnectivityManager)
            ?.activeNetwork
    } catch (_: Throwable) {
        null
    }

    /**
     * Best-effort link of the Go exchange context to the platform
     * [CancellationSignal]: when the DNS query context dies, libbox invokes
     * the registered `io.nekohasekai.libbox.Func` callback
     * (`ExchangeContext.onCancel`, dns.go `OnCancel`), cancelling the pending
     * DnsResolver query instead of leaving it running until its internal
     * timeout. Absent wiring on an odd libbox generation, or any reflection
     * failure, degrades to no cancellation; the await cap still bounds
     * every call.
     */
    private fun registerCancelHook(context: Any, signal: CancellationSignal) {
        try {
            val funcClass = try {
                Class.forName(FUNC_CLASS)
            } catch (_: Throwable) {
                return
            }
            val funcProxy = Proxy.newProxyInstance(
                funcClass.classLoader,
                arrayOf(funcClass),
            ) { _: Any?, method: Method, _: Array<Any?>? ->
                if (method.name == "invoke") {
                    try {
                        signal.cancel()
                    } catch (_: Throwable) {
                        // Cancellation stays best effort.
                    }
                }
                null
            }
            val onCancel = context.javaClass.methods.firstOrNull { method ->
                method.name == "onCancel" && method.parameterTypes.size == 1 &&
                    method.parameterTypes[0] == funcClass
            } ?: return
            onCancel.invoke(context, funcProxy)
        } catch (_: Throwable) {
            // Cancellation is an optimization only.
        }
    }

    /**
     * Reflective one-argument `ExchangeContext.<name>` call (the file never
     * imports libbox types). Throws when the method is absent (generation
     * drift) or the call fails - both surface as the Go exchange error
     * instead of a silently dropped answer.
     */
    private fun ctxCall(context: Any, name: String, argument: Any?) {
        val method = context.javaClass.methods.firstOrNull {
            it.name == name && it.parameterTypes.size == 1
        } ?: throw LibboxError(
            "ghost libbox ExchangeContext.$name unavailable on this libbox generation",
        )
        try {
            method.invoke(context, argument)
        } catch (error: InvocationTargetException) {
            throw LibboxError(
                "ghost libbox ExchangeContext.$name failed: ${error.cause ?: error}",
            )
        }
    }

    // Command server handler -------------------------------------------------

    /**
     * Dispatches libbox command-server-handler calls. `serviceStop` is honored
     * off-thread (libbox asked the app to stop the tunnel, e.g. a managed
     * service shutdown); everything else degrades to neutral defaults.
     */
    private fun handleCommandServerHandlerCall(
        vpnService: TunVpnService,
        method: Method,
        args: Array<Any?>,
    ): Any? {
        return when (method.name) {
            "serviceStop" -> {
                Thread {
                    try {
                        vpnService.stopEngine()
                    } catch (_: Throwable) {
                        // Best effort; the service tears itself down anyway.
                    }
                }.start()
                null
            }
            "connectSSHAgent" -> {
                // Report an invalid fd instead of handing over stdin (fd 0).
                -1
            }
            "getSystemProxyStatus" -> {
                // libbox dereferences this object; answer disabled/unavailable.
                try {
                    val status = Class.forName(SYSTEM_PROXY_STATUS_CLASS)
                        .getConstructor()
                        .newInstance()
                    invokeOptional(status, "setEnabled", false)
                    invokeOptional(status, "setAvailable", false)
                    status
                } catch (_: Throwable) {
                    null
                }
            }
            else -> neutralReturn(method)
        }
    }

    // Log pipeline ------------------------------------------------------------

    /**
     * Subscribes to the running command server's log stream reflectively:
     *
     *  - fresh `CommandClientOptions` + `addCommand(Libbox.CommandLog)`
     *  - `newCommandClient(handlerProxy, options)` (a Java constructor on
     *    this generation), handler proxy implementing `writeLogs`
     *    (leveled `LogIterator` batches), `clearLogs`, `connected`,
     *    `disconnected` and `setDefaultLogLevel`
     *  - `client.connect()` dials `<basePath>/command.sock` over gRPC and
     *    spawns `handleLogStream` (SubscribeLog: ring replay with
     *    `Reset: true`, then the live stream)
     *
     * Called after the box is up. Only the PIPE is built here: any failure
     * publishes a diagnostic line into [logRing] and returns false, leaving
     * the tunnel running - a broken log surface must never take the service
     * down. Returns true only when the pipe is live.
     */
    private fun attachLogClient(server: Any, libbox: Class<*>): Boolean {
        val fail = { reason: String ->
            publishLogLine("[error] (ghost) tunnel log pipe unavailable: $reason")
            false
        }
        try {
            val handlerClass = try {
                Class.forName(COMMAND_CLIENT_HANDLER_CLASS)
            } catch (_: Throwable) {
                null
            }
            val optionsClass = try {
                Class.forName(COMMAND_CLIENT_OPTIONS_CLASS)
            } catch (_: Throwable) {
                null
            }
            val commandClientClass = try {
                Class.forName(COMMAND_CLIENT_CLASS)
            } catch (_: Throwable) {
                null
            }
            if (handlerClass == null || optionsClass == null || commandClientClass == null) {
                return fail("libbox CommandClient binding not found")
            }
            val commandLog = try {
                libbox.getField("CommandLog").get(null) as? Int
            } catch (_: Throwable) {
                null
            }
            if (commandLog == null) {
                return fail("Libbox.CommandLog constant not found")
            }
            val clientHandler = Proxy.newProxyInstance(
                handlerClass.classLoader,
                arrayOf(handlerClass),
            ) { _: Any?, method: Method, args: Array<Any?>? ->
                handleCommandClientHandlerCall(method, args ?: emptyArray())
            }
            val options = optionsClass.getConstructor().newInstance()
            val addCommand = optionsClass.methods.firstOrNull { method ->
                method.name == "addCommand" && method.parameterTypes.size == 1
            }
            if (addCommand == null) {
                return fail("CommandClientOptions.addCommand not found")
            }
            addCommand.invoke(options, commandLog)
            logClientActive = true
            val client = commandClientClass
                .getConstructor(handlerClass, optionsClass)
                .newInstance(clientHandler, options)
            logClient = client
            val connect = commandClientClass.methods.firstOrNull { method ->
                method.name == "connect" && method.parameterTypes.isEmpty()
            }
            if (connect == null) {
                return fail("CommandClient.connect not found")
            }
            try {
                connect.invoke(client)
            } catch (error: InvocationTargetException) {
                throw LibboxError("log client connect failed: ${error.cause ?: error}")
            }
            return true
        } catch (error: LibboxError) {
            logClientActive = false
            logClient = null
            return fail(error.message ?: "$error")
        } catch (error: Throwable) {
            logClientActive = false
            logClient = null
            return fail("$error")
        }
    }

    /**
     * Dispatches libbox CommandClientHandler callbacks. `writeLogs` is the
     * real pipe; the connection-scoped callbacks are surfaced as self-owned
     * lines (tagged `(ghost)`) so the Logs page shows why the stream is
     * quiet. Everything else (status/groups/clash-mode/conns) stays
     * neutral: those streams are never requested here.
     */
    private fun handleCommandClientHandlerCall(
        method: Method,
        args: Array<Any?>,
    ): Any? {
        return when (method.name) {
            "writeLogs" -> {
                drainLogEntries(args.getOrNull(0))
                null
            }
            "clearLogs" -> {
                synchronized(logLock) { logRing.clear() }
                null
            }
            "connected" -> {
                publishLogLine("[info] (ghost) sing-box log stream subscribed")
                null
            }
            "disconnected" -> {
                val message = args.getOrNull(0) as? String ?: ""
                if (logClientActive) {
                    publishLogLine("[error] (ghost) sing-box log stream lost: $message")
                }
                null
            }
            "setDefaultLogLevel" -> {
                // Emitted by the subscription once per attach; knowing the
                // core's configured level is useful on the Logs page.
                val level = (args.getOrNull(0) as? Number)?.toInt()
                publishLogLine(
                    "[info] (ghost) sing-box core log level: " +
                        logLevelName(level),
                )
                null
            }
            else -> neutralReturn(method)
        }
    }

    /**
     * Reads one gomobile `LogIterator` batch (confirmed protocol per javap:
     * `hasNext(): boolean` then `next()`; entries expose `getLevel()` and
     * `getMessage()`) and publishes each entry via [publishLogLine]. The
     * guard caps a misbehaving iterator so a callback can never spin a
     * worker thread forever.
     */
    private fun drainLogEntries(iterator: Any?) {
        if (iterator == null) {
            return
        }
        val hasNext = methodOf(iterator, "hasNext") ?: return
        val next = methodOf(iterator, "next") ?: return
        try {
            var guard = 0
            while (guard++ < 100_000 && hasNext.invoke(iterator) == true) {
                val entry = next.invoke(iterator) ?: break
                val message =
                    methodOf(entry, "getMessage")?.invoke(entry) as? String
                        ?: continue
                val level =
                    (methodOf(entry, "getLevel")?.invoke(entry) as? Number)
                        ?.toInt()
                publishLogLine(formatLogLine(level, message))
            }
        } catch (_: Throwable) {
            // gomobile proxies may throw mid-iteration; keep what was drained.
        }
    }

    /** First no-arg method named [name] on [target], null when absent. */
    private fun methodOf(target: Any, name: String): Method? =
        target.javaClass.methods.firstOrNull {
            it.name == name && it.parameterTypes.isEmpty()
        }

    /**
     * Formats one entry as `[level] message`. The streamed message already
     * carries sing-box's platform prefix - `INFO[0003] tag: text`, with the
     * level label wrapped in ANSI color codes in this generation (the
     * `DisableColors` platform hook is commented out in log/observable.go) -
     * so both are stripped and the label is rebuilt from the separate
     * entry level (protobuf LogLevel: panic, fatal, error, warn, notice,
     * info, debug, trace).
     */
    private fun formatLogLine(level: Int?, message: String): String {
        val plain = ansiEscape.replace(message, "")
        val body = platformLogPrefix.replaceFirst(plain, "").trim()
        return "[${logLevelName(level)}] $body"
    }

    /** Strips ANSI CSI sequences (aurora colors on the level labels). */
    private val ansiEscape = Regex("\u001B\\[[0-9;]*[a-zA-Z]")

    /** The `LEVEL[+seconds] ` prefix of the platform formatter (log/format.go). */
    private val platformLogPrefix = Regex(
        "^(PANIC|FATAL|ERROR|WARN|NOTICE|INFO|DEBUG|TRACE|UNKNOWN)\\[\\d+\\] ",
    )

    /** Name for a protobuf `LogLevel` value (daemon/started_service.proto). */
    private fun logLevelName(level: Int?): String = when (level) {
        0 -> "panic"
        1 -> "fatal"
        2 -> "error"
        3 -> "warn"
        4 -> "notice"
        5 -> "info"
        6 -> "debug"
        7 -> "trace"
        null -> "unknown"
        else -> "level$level"
    }

    /**
     * Buffers one formatted line into the ring (capped at
     * [APP_LOG_RING_LINES]) and, when a Dart listener is attached, forwards
     * it to the EventChannel sink. Called from gomobile callback threads
     * and from [attachLogSink] replays.
     *
     * The ring append stays synchronous on the caller thread; the live
     * EventSink delivery is marshalled to the platform main thread
     * ([mainHandler]) because `EventSink.success` is a main-thread API - a
     * direct delivery from gomobile's worker threads is off-contract and
     * can silently drop events.
     */
    private fun publishLogLine(line: String) {
        synchronized(logLock) {
            logSeq++
            val seq = logSeq
            logRing.addLast(line)
            if (logRing.size > APP_LOG_RING_LINES) {
                logRing.removeFirst()
            }
            val sink = logSink ?: return
            val handler = mainHandler
            if (handler == null) {
                // No main looper (shouldn't happen on Android): keep the
                // legacy direct delivery instead of dropping the line.
                try {
                    sink.success(line)
                } catch (_: Throwable) {
                    // Engine detach races the sink; the ring holds the line.
                }
                return
            }
            // The listener-attached [sink] is captured: if the channel is
            // detaching/reattaching meanwhile, the next listener picks the
            // line back up from the ring replay (logRing already holds it).
            // The [seq] check suppresses a queued post whose line a
            // concurrent attach replay already delivered (no duplicates),
            // while preserving the producer's FIFO order on the main thread.
            try {
                handler.post {
                    synchronized(logLock) {
                        if (seq <= replayedSeq) {
                            return@synchronized
                        }
                        try {
                            sink.success(line)
                        } catch (_: Throwable) {
                            // Engine detach races the sink; ring holds the line.
                        }
                    }
                }
            } catch (_: Throwable) {
                // Handler/looper shutdown races; the ring holds the line.
            }
        }
    }

    // Reflection helpers -----------------------------------------------------

    /**
     * Neutral default answer for a libbox callback: false for booleans, -1
     * for ints where zero is a valid value (get/find/resolve/lookup/open
     * named methods are fd/port/uid shaped so zero would read as a valid
     * answer, e.g. fd 0 is stdin and uid 0 is root), 0 for the remaining
     * plain ints (sizes, counters, enum-ish values), empty iterator-like
     * proxies for interface returns (a fresh hasNext()==false iterator is
     * the cleanest empty answer), null otherwise.
     */
    private fun neutralReturn(method: Method): Any? {
        val type = method.returnType
        return when {
            type == Void.TYPE -> null
            type == Boolean::class.javaPrimitiveType -> false
            type == Int::class.javaPrimitiveType ->
                // -1 is libbox's unknown/absent sentinel for fd/uid-shaped
                // results; 0 would read as a valid value (root uid, stdin fd,
                // port 0). Only size/counter ints keep the zero default.
                if (method.name.startsWith("get") ||
                    method.name.startsWith("find") ||
                    method.name.startsWith("resolve") ||
                    method.name.startsWith("lookup") ||
                    method.name.startsWith("open")
                ) -1 else 0
            type == Long::class.javaPrimitiveType -> 0L
            type == java.lang.String::class.java -> null
            type.isInterface -> neutralProxy(type)
            else -> null
        }
    }

    /** Dynamic proxy answering every method with [neutralReturn]-style defaults. */
    private fun neutralProxy(interfaceClass: Class<*>): Any = Proxy.newProxyInstance(
        interfaceClass.classLoader,
        arrayOf(interfaceClass),
    ) { _: Any?, method: Method, _: Array<Any?>? -> neutralReturn(method) }

    /** Invokes the first method named [name] accepting ([value]) or a supertype. */
    private fun invokeOptional(target: Any, name: String, value: Any?) {
        val method = target.javaClass.methods.firstOrNull { method ->
            method.name == name && method.parameterTypes.size == 1 &&
                (value == null || wrapperOf(method.parameterTypes[0]).isInstance(value))
        }
        if (method != null) {
            try {
                method.invoke(target, value)
            } catch (_: Throwable) {
                // Setter mismatch across libbox versions is non-fatal.
            }
        }
    }

    /**
     * Same as [invokeOptional] but fails loudly: used for the setup paths and
     * options libbox dereferences, where silently skipping an unset field
     * would surface as a confusing Go-side failure later.
     */
    private fun invokeRequired(target: Any, name: String, value: Any?) {
        val method = target.javaClass.methods.firstOrNull { method ->
            method.name == name && method.parameterTypes.size == 1 &&
                (value == null || wrapperOf(method.parameterTypes[0]).isInstance(value))
        } ?: throw LibboxError(
            "libbox ${target.javaClass.simpleName}.$name setter not found"
        )
        try {
            method.invoke(target, value)
        } catch (error: InvocationTargetException) {
            throw LibboxError(
                "libbox ${target.javaClass.simpleName}.$name failed: ${error.cause ?: error}"
            )
        }
    }

    /** Closes a half-started CommandServer without spreading secondary errors. */
    private fun closeQuietly(server: Any?) {
        if (server == null) {
            return
        }
        closeServer(server, null)
    }

    /** Boxes a primitive parameter type so [isInstance] checks succeed. */
    private fun wrapperOf(type: Class<*>): Class<*> = when (type) {
        Boolean::class.javaPrimitiveType -> java.lang.Boolean::class.java
        Int::class.javaPrimitiveType -> java.lang.Integer::class.java
        Long::class.javaPrimitiveType -> java.lang.Long::class.java
        Double::class.javaPrimitiveType -> java.lang.Double::class.java
        Float::class.javaPrimitiveType -> java.lang.Float::class.java
        else -> type
    }

    /** Raised for every libbox interaction failure; message is user-facing. */
    class LibboxError(message: String) : Exception(message)

    /**
     * Internal signal that a start observed its session was superseded. The
     * service worker recognizes it through its stale-session check, so a
     * cancelled start never reports an error or connected status.
     */
    private class StartCancelled : Exception("libbox start cancelled")
}
