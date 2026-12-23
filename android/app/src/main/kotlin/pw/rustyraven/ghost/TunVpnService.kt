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
import java.io.File
import java.lang.reflect.Method
import java.net.InetAddress

/**
 * Foreground [VpnService] hosting the sing-box engine on Android.
 *
 * Two modes share this service:
 *  - TUN (default): the config carries a tun inbound, libbox requests the
 *    platform tun through [establishTun] and the whole device is tunneled;
 *  - Proxy: the config carries only local proxy inbounds, libbox never calls
 *    [establishTun], and the service is started without the VPN consent
 *    dialog (see MainActivity.handleStart). The same foreground process keeps
 *    the box alive in the background.
 *
 * Lifecycle:
 *  1. The Flutter side calls the `ghost_proxy/vpn` MethodChannel (registered
 *     in [MainActivity]): `start(configJson, debug, tun)` ->
 *     [Companion.startVpn] launches this service with the config.
 *  2. [onStartCommand] goes foreground, then hands the config to
 *     [LibboxCore.start]. libbox requests the tun interface through the
 *     platform interface, which is mirrored into [establishTun] here
 *     (VpnService.Builder) - only in TUN mode.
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

        /** Intent extra carrying libbox's process debug flag (SetupOptions.Debug). */
        const val EXTRA_DEBUG = "ghost.proxy.extra.DEBUG"

        /**
         * Intent extra carrying the PATH of the JSON config file to load.
         *
         * The config itself must NEVER travel in an Intent: a large
         * subscription produces hundreds of KB/MB of JSON, and Intent extras
         * cross Binder (whose transaction buffer is shared and limited),
         * causing "Large outgoing transaction", TransactionTooLargeException
         * and a foreground-service start timeout. Only this small path string
         * goes through Binder; the file is read by the service worker.
         */
        const val EXTRA_CONFIG_PATH = "ghost.proxy.extra.CONFIG_PATH"

        /**
         * Intent extra carrying the monotonically increasing start session id
         * assigned by [startVpn]. A service start whose session is no longer
         * current must never publish connected, stop the global engine, or
         * touch a newer session's status/notification.
         */
        const val EXTRA_SESSION = "ghost.proxy.extra.SESSION"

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

        /**
         * Serializes session bookkeeping and the final
         * current-check-plus-publication step of a worker. [currentSession]
         * is 0 while no start owns the tunnel (idle, stopped, or between
         * sessions).
         */
        private val sessionLock = Any()

        /** Last session id handed out by [beginSession]; guarded by [sessionLock]. */
        private var nextSession: Long = 0L

        /**
         * Session currently allowed to publish, 0 when none. Guarded by
         * [sessionLock] for read-modify-write; volatile so [setStatus] can
         * compare it without blocking.
         */
        @Volatile
        private var currentSession: Long = 0L

        /** Starts a new session: increments the counter and makes it current. */
        private fun beginSession(): Long = synchronized(sessionLock) {
            val id = nextSession + 1
            nextSession = id
            currentSession = id
            id
        }

        /**
         * Invalidates whatever session is current (if any) and returns it.
         * A stop does this before any teardown, so every earlier start -
         * queued service creation, a blocking LibboxCore.start, or a pending
         * consent result - observes that it is stale.
         */
        private fun invalidateCurrentSession(): Long = synchronized(sessionLock) {
            val stopped = currentSession
            currentSession = 0L
            stopped
        }

        /**
         * Invalidates [session] only while it is still the current one.
         * Lifecycle paths (revoke, destroy, a worker's own error) use this
         * so they never touch a newer session's engine or status.
         */
        private fun invalidateSessionIfCurrent(session: Long): Boolean =
            synchronized(sessionLock) {
                if (session != 0L && currentSession == session) {
                    currentSession = 0L
                    true
                } else {
                    false
                }
            }

        /** True while [session] is the one allowed to publish. */
        private fun isCurrentSession(session: Long): Boolean =
            session != 0L && currentSession == session

        /**
         * Runs [block] while holding [sessionLock], only when [session] is
         * still current. A worker's final "is my session current?" check and
         * its status/notification publication therefore happen atomically: a
         * stop or newer start either happened first (block skipped) or
         * completes after this publication.
         */
        private fun runIfCurrentSession(session: Long, block: () -> Unit): Boolean =
            synchronized(sessionLock) {
                if (session == 0L || currentSession != session) {
                    false
                } else {
                    block()
                    true
                }
            }

        /**
         * Publishes [value] into [status] and the Dart sink. When [session]
         * is non-null the write is suppressed if a DIFFERENT session is
         * still current; `session = 0` means "the stop's session was
         * invalidated" and is allowed only until a newer start becomes
         * current. A null [session] keeps the old unconditional behavior for
         * callers that are not session-scoped.
         */
        private fun setStatus(value: String, session: Long? = null) {
            if (session != null) {
                val current = currentSession
                if (current != 0L && current != session) {
                    return
                }
            }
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
         *
         * The JSON is first written to an app-private, per-session file and
         * only its path is put into the service Intent. This keeps the Binder
         * transaction tiny no matter how many servers the subscription has.
         */
        fun startVpn(
            context: Context,
            configJson: String,
            debugLog: Boolean,
            result: MethodChannel.Result?,
        ) {
            // Begins the new session before the service intent exists: a stop
            // arriving between here and onCreate already marks this start
            // stale, and the queued service creation cannot publish later.
            val session = beginSession()
            // One file per session: a quick reconnect can never make the old
            // service read the NEW config while its own start is in flight.
            val configFile = File(context.filesDir, "active_profile_$session.json")
            try {
                configFile.writeText(configJson)
            } catch (error: Throwable) {
                invalidateSessionIfCurrent(session)
                setStatus("disconnected", session)
                result?.error(
                    "start_failed",
                    "failed to write the tunnel config: ${error.message ?: error}",
                    null,
                )
                return
            }
            val intent = Intent(context, TunVpnService::class.java).apply {
                putExtra(EXTRA_CONFIG_PATH, configFile.absolutePath)
                putExtra(EXTRA_DEBUG, debugLog)
                putExtra(EXTRA_SESSION, session)
            }
            try {
                // Starting the service and publishing 'connecting' are one
                // atomic step against [sessionLock]: a stop either
                // invalidates this session first (nothing is launched) or
                // happens after launch and cancels the queued service.
                val launched = runIfCurrentSession(session) {
                    setStatus("connecting", session)
                    if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                        context.startForegroundService(intent)
                    } else {
                        context.startService(intent)
                    }
                }
                if (launched) {
                    result?.success("ok")
                } else {
                    result?.error(
                        "vpn_cancelled",
                        "VPN start was superseded by stop",
                        null,
                    )
                }
            } catch (error: Throwable) {
                invalidateSessionIfCurrent(session)
                setStatus("disconnected", session)
                result?.error("start_failed", "failed to start VPN service: $error", null)
            }
        }

        /**
         * Real cancellation barrier: invalidates the current start (even
         * while the service instance is still null because its creation is
         * queued), cancels/closes any engine including a half-started one,
         * closes the current service's TUN, stops the service, and leaves the
         * status mirror at 'disconnected' for the stop's own session.
         *
         * A genuine stop failure is still reported through [result], but
         * never short-circuits the cancellation cleanup above.
         */
        fun stopVpn(context: Context, result: MethodChannel.Result?) {
            val stoppedSession = invalidateCurrentSession()
            // Snapshot the instance BEFORE the potentially blocking engine
            // stop: a newer service instance created while this runs must not
            // be mistaken for the one being stopped.
            val service = instance
            val wasRunning = stoppedSession != 0L || service != null
            setStatus("stopping", stoppedSession)
            var failure: Throwable? = null
            // Always request the engine stop: no instance only means the
            // service has not reached onCreate yet, or LibboxCore.start is
            // blocked - both still have something to cancel.
            try {
                LibboxCore.stop()
            } catch (error: Throwable) {
                failure = error
            }
            try {
                service?.closeTun()
                service?.stopSelf()
            } catch (error: Throwable) {
                if (failure == null) {
                    failure = error
                }
            }
            try {
                // Authoritative teardown even when instance was null.
                context.stopService(Intent(context, TunVpnService::class.java))
            } catch (error: Throwable) {
                if (failure == null) {
                    failure = error
                }
            }
            setStatus("disconnected", stoppedSession)
            if (failure != null) {
                result?.error("stop_failed", "failed to stop the engine: $failure", null)
            } else {
                result?.success(if (wasRunning) "ok" else "not_running")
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

    /**
     * Session this service instance most recently started, 0 before the
     * first valid start. Used by lifecycle paths to decide whether this
     * instance still owns the current engine/session.
     */
    @Volatile
    private var lastStartSession: Long = 0L

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        val session = intent?.getLongExtra(EXTRA_SESSION, 0L) ?: 0L
        val configPath = intent?.getStringExtra(EXTRA_CONFIG_PATH)
        val debugLog = intent?.getBooleanExtra(EXTRA_DEBUG, false) ?: false

        // Foreground FIRST and UNCONDITIONALLY, before session validation,
        // file I/O or libbox: Android kills the app with
        // ForegroundServiceDidNotStartInTimeException otherwise. Doing this
        // only for an accepted session left a crash window for stale starts.
        try {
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
        } catch (error: Throwable) {
            LibboxCore.publishError(
                "vpn service: startForeground failed: ${error.message ?: error}",
            )
            if (session > 0L) {
                runIfCurrentSession(session) {
                    invalidateSessionIfCurrent(session)
                    setStatus("disconnected", session)
                }
            }
            if (currentSession == 0L) {
                closeTun()
            }
            stopSelf(startId)
            return START_NOT_STICKY
        }

        if (intent == null || session <= 0L || configPath == null || !isCurrentSession(session)) {
            // Missing or superseded start: never touch the global engine or
            // a newer session's status/notification. Only this instance's own
            // tun is closed, and only when no newer session is current.
            val malformedCurrent = configPath == null && isCurrentSession(session)
            if (malformedCurrent) {
                invalidateSessionIfCurrent(session)
            }
            if (currentSession == 0L) {
                closeTun()
            }
            stopSelf(startId)
            if (malformedCurrent) {
                setStatus("disconnected", session)
            }
            return START_NOT_STICKY
        }

        // The acceptance ('connecting') stays atomic with session bookkeeping,
        // so a stop/newer start cannot leave a stale 'connecting' behind.
        val accepted = runIfCurrentSession(session) {
            setStatus("connecting", session)
        }
        if (!accepted) {
            // Superseded between the initial check and acceptance: clean
            // only this instance's tun, never a newer session's resources.
            if (currentSession == 0L) {
                closeTun()
            }
            stopSelf(startId)
            return START_NOT_STICKY
        }
        lastStartSession = session
        Thread {
            try {
                // The potentially huge JSON never entered the Intent; read it
                // here, OFF the main thread and AFTER startForeground.
                val configFile = File(configPath)
                val config = try {
                    configFile.readText()
                } finally {
                    // libbox already has the string; no reason to leave a
                    // second copy of the subscription on disk.
                    configFile.delete()
                }
                LibboxCore.start(
                    this,
                    config,
                    this,
                    debugLog,
                ) { !isCurrentSession(session) }
                // Publish connected/notification only while this is still the
                // current session, atomically with the check.
                runIfCurrentSession(session) {
                    setStatus("connected", session)
                    notify(buildNotification("Tunnel connected"))
                }
            } catch (error: Throwable) {
                if (!isCurrentSession(session)) {
                    // A stop or newer start superseded this worker while it
                    // was blocked. Its own server was already closed by the
                    // cancellation path; publish no error, no connected
                    // status, no notification, and never stop the global
                    // engine or touch the newer session.
                    android.util.Log.i(
                        TAG,
                        "ignoring stale tunnel start: ${error.message ?: error}",
                    )
                    return@Thread
                }
                android.util.Log.e(TAG, "tunnel start failed", error)
                // The MethodChannel answer went out long ago ("ok" from
                // startVpn), so without this the failure would never reach
                // the in-app Logs page; publish it into the log ring too.
                LibboxCore.publishError(
                    "vpn service: tunnel start failed: ${error.message ?: error}",
                )
                // Invalidate only THIS worker's session, then publish its
                // terminal status atomically: a newer session that begins
                // right after is free to publish its own status/notification.
                runIfCurrentSession(session) {
                    invalidateSessionIfCurrent(session)
                    setStatus("disconnected", session)
                    notify(buildNotification("Tunnel failed: ${error.message}"))
                    stopSelf()
                    if (instance === this) {
                        instance = null
                    }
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
        val session = lastStartSession
        // Only a destroy that still owns the CURRENT session (and is still
        // the live instance) may stop the global engine. A stale destroy
        // (stop already invalidated it, a newer session owns the tunnel, or a
        // newer instance replaced this one) cleans only this instance's own
        // TUN/service and never touches the newer engine or status.
        val ownedCurrentSession =
            wasLive && invalidateSessionIfCurrent(session)
        try {
            if (ownedCurrentSession) {
                // Engine may still be up if the system killed the service
                // without a stop call.
                LibboxCore.stop()
            } else {
                closeTun()
            }
        } catch (error: Throwable) {
            // Make the stop-path failure visible on the Logs page too;
            // teardown itself still continues (best effort).
            LibboxCore.publishError(
                "vpn service: engine stop failed: ${error.message ?: error}",
            )
        } finally {
            // The tunnel is gone by the time onDestroy runs, so a destroy
            // that owned the current session must leave the mirror at
            // 'disconnected' - even when LibboxCore.stop() threw. A stale
            // destroy stays silent (stop/newer start already published).
            if (ownedCurrentSession) {
                closeTun()
                setStatus("disconnected", session)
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

    /**
     * Orderly shutdown: close tun, stop libbox, stop the service.
     *
     * Only the session this instance still owns may reach the global engine;
     * a stale call (newer session current, or already invalidated) cleans
     * only this instance's own resources and publishes no status.
     */
    fun stopEngine() {
        val session = lastStartSession
        val ownedCurrentSession =
            instance === this && invalidateSessionIfCurrent(session)
        if (!ownedCurrentSession) {
            closeTun()
            stopSelf()
            return
        }
        // Mirror the in-flight state first, then guarantee a terminal
        // 'disconnected' even when libbox's stop throws: every teardown
        // path must leave the Dart-side status channel ended, or the UI
        // keeps showing "connected" over a dead tunnel.
        setStatus("stopping", session)
        try {
            LibboxCore.stop()
        } finally {
            closeTun()
            stopSelf()
            setStatus("disconnected", session)
        }
    }

    /** Emergency teardown used when the engine refuses to cooperate. */
    fun forceStop() {
        val session = lastStartSession
        val ownedCurrentSession =
            instance === this && invalidateSessionIfCurrent(session)
        if (ownedCurrentSession) {
            try {
                LibboxCore.stop()
            } catch (_: Throwable) {
                // Teardown must continue.
            }
        }
        closeTun()
        stopSelf()
        if (ownedCurrentSession) {
            setStatus("disconnected", session)
        }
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