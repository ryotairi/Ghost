// Copyright (C) 2026 rustyraven <rustyraven@extera.xyz>
// SPDX-License-Identifier: AGPL-3.0-only

package pw.rustyraven.ghost

import android.app.Activity
import android.content.Intent
import android.content.pm.ApplicationInfo
import android.content.pm.PackageManager
import android.graphics.Bitmap
import android.net.Uri
import android.net.VpnService
import android.os.Build
import android.os.Bundle
import com.google.zxing.BarcodeFormat
import com.google.zxing.qrcode.QRCodeWriter
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.EventChannel
import io.flutter.plugin.common.MethodChannel
import java.io.ByteArrayOutputStream
import java.net.Authenticator
import java.net.HttpURLConnection
import java.net.InetSocketAddress
import java.net.PasswordAuthentication
import java.net.Proxy
import java.net.URL
import org.json.JSONObject

/**
 * Flutter entry activity. Registers the `ghost_proxy/vpn` MethodChannel the
 * Dart side uses to drive the tun tunnel:
 *
 *  - `start(config, debug, tun)` -> [TunVpnService.startVpn] (VPN consent is
 *    requested first because [VpnService.prepare] must be called from an
 *    Activity; `tun == false` runs proxy mode, skips the consent dialog and
 *    only hosts the local proxy inbounds); `debug` toggles libbox's process
 *    debug flag.
 *  - `stop()`        -> [handleStop]: cancels a start still waiting on VPN
 *    consent (its result is answered with `vpn_cancelled` exactly once),
 *    then [TunVpnService.stopVpn]
 *  - `getStatus()`   -> [TunVpnService.getStatus]
 *  - `listInstalledApps()` -> every installed (enabled) application as
 *    `{packageName, label, isSystem}` maps, non-system first, then by
 *    lowercased label (the Dart split-tunnel picker's listing source, see
 *    VpnServiceBridge.listInstalledApps).
 *
 * It also registers the `ghost_proxy/logevents` EventChannel streaming
 * sing-box/libbox output ([LibboxCore.logClient] gRPC subscription); the
 * static sink lives in [LibboxCore] so worker threads can publish lines,
 * with the last lines replayed from the ring buffer on listen.
 *
 * It also registers the `ghost_proxy/statusevents` EventChannel mirroring
 * [TunVpnService.status] into Dart: the static sink
 * ([TunVpnService.statusSink]) lets any thread's status change - engine
 * death, revoke, service destroy - reach the Dart status listener, and the
 * current mirror is replayed immediately on listen so a fresh engine can
 * adopt a tunnel that outlived it (see VpnServiceBridge.statusStream).
 *
 * It also registers the `ghost_proxy/systemui` MethodChannel answering
 * `getAccentColor` with the Material You accent color
 * (`android.R.color.system_accent1_500`, Android 12+; null below): the ARGB
 * int seeds the Dart theme's `system` accent palette (see
 * backend/system_accent.dart). Never errors - failures answer null - so the
 * Dart side keeps treating null as "no system accent".
 *
 * The same `ghost_proxy/systemui` channel additionally answers
 * `getDeviceInfo` with the real device attributes
 * (`{model, os, osVersion}`: Build.MODEL, the constant "Android",
 * Build.VERSION.RELEASE, null on failure) that seed the Dart device
 * identity's overrides (see backend/device_identity.dart), and `openUrl`
 * (http/https URL string) which fires ACTION_VIEW in the system browser
 * and answers true/false - never an error - so the Dart URL opener can
 * treat false as "did not open" (see backend/url_opener.dart).
 */
class MainActivity : FlutterActivity() {
    companion object {
        const val CHANNEL = "ghost_proxy/vpn"

        /** EventChannel streaming libbox/sing-box log lines into Dart. */
        const val LOG_EVENTS_CHANNEL = "ghost_proxy/logevents"

        /** EventChannel streaming the [TunVpnService.status] mirror into Dart. */
        const val STATUS_EVENTS_CHANNEL = "ghost_proxy/statusevents"

        /** MethodChannel answering the Material You accent color. */
        const val SYSTEM_UI_CHANNEL = "ghost_proxy/systemui"
        const val SHARING_CHANNEL = "ghost_proxy/sharing"

        /** EventChannel replaying `ghost://add/...` launch/deep links. */
        const val DEEP_LINK_CHANNEL = "ghost_proxy/deeplinks"
        const val REQUEST_VPN_PERMISSION = 1001

        /** Latest `ghost://add/...` intent not yet delivered to Dart. */
        @Volatile
        private var pendingDeepLink: String? = null

        /** Active Dart listener for [DEEP_LINK_CHANNEL], if any. */
        @Volatile
        private var deepLinkSink: EventChannel.EventSink? = null
    }

    /** Config queued while the system VPN consent dialog is on screen. */
    private var pendingConfig: String? = null

    /** Debug flag queued together with [pendingConfig]. */
    private var pendingDebugLog: Boolean = false

    /** Result object queued with [pendingConfig]; delivered after consent. */
    private var pendingStartResult: MethodChannel.Result? = null

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        val messenger = flutterEngine.dartExecutor.binaryMessenger
        MethodChannel(
            messenger,
            CHANNEL,
        ).setMethodCallHandler { call, result ->
            when (call.method) {
                "start" -> handleStart(
                    call.argument<String>("config"),
                    call.argument<Boolean>("debug") ?: false,
                    call.argument<Boolean>("tun") ?: true,
                    result,
                )
                "stop" -> handleStop(result)
                "getStatus" -> result.success(TunVpnService.getStatus())
                "listInstalledApps" -> listInstalledApps(result)
                else -> result.notImplemented()
            }
        }
        // Log surface: every line published by [LibboxCore] (live during the
        // tunnel's life, or replayed from its ring) flows to the Dart side
        // as a plain string event; null stays unused.
        EventChannel(
            messenger,
            LOG_EVENTS_CHANNEL,
        ).setStreamHandler(object : EventChannel.StreamHandler {
            override fun onListen(arguments: Any?, events: EventChannel.EventSink?) {
                if (events != null) {
                    LibboxCore.attachLogSink(events)
                }
            }

            override fun onCancel(arguments: Any?) {
                LibboxCore.detachLogSink()
            }
        })
        // Status surface: the [TunVpnService.status] mirror pushes every
        // status change to Dart as a plain string event (a tunnel dying on
        // its own - revoke, system kill, libbox stop - must still reach the
        // UI); the current mirror is replayed immediately on listen, so a
        // fresh engine adopting a surviving tunnel sees 'connected' at once.
        // The sink lives on the companion so start/stop worker threads
        // mirror into it too; it is touched only on the main thread here.
        EventChannel(
            messenger,
            STATUS_EVENTS_CHANNEL,
        ).setStreamHandler(object : EventChannel.StreamHandler {
            override fun onListen(arguments: Any?, events: EventChannel.EventSink?) {
                if (events != null) {
                    TunVpnService.statusSink = events
                    events.success(TunVpnService.getStatus())
                }
            }

            override fun onCancel(arguments: Any?) {
                TunVpnService.statusSink = null
            }
        })
        // Deep links: `ghost://add/...` is buffered from the launch intent
        // (or onNewIntent) and replayed when Dart starts listening. The
        // Dart side unwraps the payload and opens the add-profile dialog.
        EventChannel(
            messenger,
            DEEP_LINK_CHANNEL,
        ).setStreamHandler(object : EventChannel.StreamHandler {
            override fun onListen(arguments: Any?, events: EventChannel.EventSink?) {
                deepLinkSink = events
                deliverPendingDeepLink()
            }

            override fun onCancel(arguments: Any?) {
                deepLinkSink = null
            }
        })
        // System accent surface: answers Dart's `getAccentColor` with the
        // Material You accent (`system_accent1_500`) as an ARGB int on
        // Android 12+, null below. Never answers an error: the Dart side
        // treats null as "no system accent" and falls back to the brand
        // violet.
        // The same channel answers `getDeviceInfo` (real device attributes
        // for the Dart device identity) and `openUrl` (system-browser
        // hand-off for the Dart URL opener); both follow the same
        // never-error contract: failures answer null/false.
        MethodChannel(
            messenger,
            SYSTEM_UI_CHANNEL,
        ).setMethodCallHandler { call, result ->
            when (call.method) {
                "getAccentColor" -> {
                    try {
                        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
                            result.success(resources.getColor(android.R.color.system_accent1_500, theme))
                        } else {
                            result.success(null)
                        }
                    } catch (error: Throwable) {
                        result.success(null)
                    }
                }
                "getDeviceInfo" -> {
                    try {
                        result.success(
                            mapOf(
                                "model" to Build.MODEL,
                                "os" to "Android",
                                "osVersion" to Build.VERSION.RELEASE,
                            ),
                        )
                    } catch (error: Throwable) {
                        result.success(null)
                    }
                }
                "openUrl" -> handleOpenUrl(call.argument<String>("url"), result)
                else -> result.notImplemented()
            }
        }
        MethodChannel(messenger, SHARING_CHANNEL).setMethodCallHandler { call, result ->
            when (call.method) {
                "shareText" -> shareText(call.argument<String>("text"), result)
                "qrPng" -> qrPng(
                    call.argument<String>("text"),
                    call.argument<Int>("size") ?: 768,
                    result,
                )
                "probeConnection" -> probeConnection(
                    call.argument<String>("type"),
                    call.argument<String>("host"),
                    call.argument<Int>("port"),
                    call.argument<String>("username") ?: "",
                    call.argument<String>("password") ?: "",
                    result,
                )
                else -> result.notImplemented()
            }
        }
    }

    /**
     * Handles the cold-start launch intent once. [configureFlutterEngine]
     * runs inside [super.onCreate], so the deep-link channel is registered
     * before this buffers the link; Dart receives it on first listen.
     * Recreations (a non-null [savedInstanceState]) must not replay it.
     */
    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        if (savedInstanceState == null) {
            handleDeepLinkIntent(intent)
        }
    }

    /**
     * Warm-start deep links. `launchMode="singleTop"` keeps the activity
     * alive, so a tapped `ghost://add/...` arrives here instead of in a new
     * instance; push it to the live Dart listener.
     */
    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        setIntent(intent)
        handleDeepLinkIntent(intent)
    }

    /**
     * Buffers one `ghost://add/...` intent and delivers it when Dart is
     * listening. Only `ghost://add/...` reaches this method: the manifest
     * intent filter restricts the scheme to `ghost` and the host to `add`.
     */
    private fun handleDeepLinkIntent(intent: Intent?) {
        val data = intent?.data ?: return
        if (!"ghost".equals(data.scheme, ignoreCase = true)) return
        if (!"add".equals(data.host, ignoreCase = true)) return
        pendingDeepLink = data.toString()
        deliverPendingDeepLink()
    }

    /** Sends the buffered deep link exactly once, when a sink is attached. */
    private fun deliverPendingDeepLink() {
        val sink = deepLinkSink ?: return
        val link = pendingDeepLink ?: return
        try {
            sink.success(link)
            pendingDeepLink = null
        } catch (_: Throwable) {
            // Keep the link buffered; a re-attached engine replays it.
        }
    }

    /** Opens Android's chooser for a plain-text profile/subscription link. */
    private fun shareText(text: String?, result: MethodChannel.Result) {
        if (text.isNullOrBlank()) {
            result.success(false)
            return
        }
        try {
            val send = Intent(Intent.ACTION_SEND).apply {
                type = "text/plain"
                putExtra(Intent.EXTRA_TEXT, text)
            }
            startActivity(Intent.createChooser(send, null))
            result.success(true)
        } catch (_: Throwable) {
            result.success(false)
        }
    }

    /** Encodes [text] as a high-contrast PNG. Generation stays local and is
     * bounded because QRCodeWriter rejects payloads beyond QR capacity. */
    private fun qrPng(text: String?, requestedSize: Int, result: MethodChannel.Result) {
        if (text.isNullOrBlank()) {
            result.success(null)
            return
        }
        try {
            val size = requestedSize.coerceIn(256, 1536)
            val matrix = QRCodeWriter().encode(text, BarcodeFormat.QR_CODE, size, size)
            val pixels = IntArray(size * size)
            for (y in 0 until size) {
                for (x in 0 until size) {
                    pixels[y * size + x] = if (matrix[x, y]) 0xff000000.toInt() else 0xffffffff.toInt()
                }
            }
            val bitmap = Bitmap.createBitmap(size, size, Bitmap.Config.ARGB_8888)
            bitmap.setPixels(pixels, 0, size, 0, 0, size, size)
            val stream = ByteArrayOutputStream()
            bitmap.compress(Bitmap.CompressFormat.PNG, 100, stream)
            bitmap.recycle()
            result.success(stream.toByteArray())
        } catch (_: Throwable) {
            result.success(null)
        }
    }

    /** Queries the public egress identity through an EXPLICIT local HTTP or
     * SOCKS proxy by trying providers sequentially: ipinfo.io (JSON, IP +
     * country), then ip-api.com (JSON, IP + country code, plain http on its
     * free endpoint), then api.ipify.org (plain text, IP only, no geo data).
     * Ghost excludes its own process from the VPN, so a normal app request
     * would bypass the tunnel; java.net.Proxy makes every request enter the
     * sing-box local inbound first and therefore leave through the tunnel.
     * Proxy authentication applies to every attempt. The first provider
     * returning a usable answer wins; a transport, HTTP-status, parse,
     * provider-failure or missing-field problem on one provider falls
     * through to the next one, and when ALL providers fail the LAST
     * provider's failure is reported through `probe_failed` (never a
     * silently partial answer). */
    private fun probeConnection(
        type: String?,
        host: String?,
        port: Int?,
        username: String,
        password: String,
        result: MethodChannel.Result,
    ) {
        if (host.isNullOrBlank() || port == null || port !in 1..65535) {
            result.error("invalid_proxy", "A valid local proxy is required", null)
            return
        }
        Thread {
            try {
                if (username.isNotEmpty()) {
                    Authenticator.setDefault(object : Authenticator() {
                        override fun getPasswordAuthentication(): PasswordAuthentication? {
                            return if (requestorType == RequestorType.PROXY) {
                                PasswordAuthentication(username, password.toCharArray())
                            } else {
                                null
                            }
                        }
                    })
                }
                val proxyType = if (type == "socks") Proxy.Type.SOCKS else Proxy.Type.HTTP
                val proxy = Proxy(proxyType, InetSocketAddress(host, port))
                val answer = probeProviders(proxy)
                runOnUiThread { result.success(answer) }
            } catch (error: Throwable) {
                val message = error.message ?: error.toString()
                runOnUiThread { result.error("probe_failed", message, null) }
            } finally {
                if (username.isNotEmpty()) {
                    // Android exposes setDefault but (unlike the desktop JDK
                    // API surface) not getDefault, so there is no previous
                    // instance to restore. The probe is the app's only user
                    // of java.net.Authenticator and its UI prevents parallel
                    // probes; clear it immediately after this request.
                    Authenticator.setDefault(null)
                }
            }
        }.start()
    }

    /** Runs the probe chain in provider order (ipinfo, ip-api, ipify) and
     * returns the `{ip, country}` answer of the FIRST provider that parses
     * and validates. Every other outcome on a provider - transport failure,
     * non-2xx status, unparsable body, provider-reported failure or a
     * missing required field - advances to the next provider; when the last
     * one also fails, its LAST failure is rethrown for the caller. Each
     * provider is attempted exactly once, sequentially. */
    private fun probeProviders(proxy: Proxy): Map<String, String> {
        var lastFailure: Throwable = IllegalStateException("No egress provider answered")
        try {
            return probeIpinfo(proxy)
        } catch (error: Throwable) {
            lastFailure = error
        }
        try {
            return probeIpApi(proxy)
        } catch (error: Throwable) {
            lastFailure = error
        }
        try {
            return probeIpify(proxy)
        } catch (error: Throwable) {
            lastFailure = error
        }
        throw lastFailure
    }

    /** Shared request/read step for one provider: opens the connection
     * through the explicit [proxy] with the 10-second connect/read timeouts,
     * `User-Agent: curl` and the given Accept header, and returns the body
     * text. A non-2xx status fails (so the caller advances to the next
     * provider). The connection is ALWAYS disconnected in finally - on
     * non-2xx, transport failure and success alike - so no connection can
     * leak between attempts. */
    private fun fetchThroughProxy(proxy: Proxy, url: String, accept: String): String {
        var connection: HttpURLConnection? = null
        try {
            connection = URL(url).openConnection(proxy) as HttpURLConnection
            connection.connectTimeout = 10_000
            connection.readTimeout = 10_000
            connection.setRequestProperty("User-Agent", "curl")
            connection.setRequestProperty("Accept", accept)
            val status = connection.responseCode
            if (status !in 200..299) {
                throw IllegalStateException("HTTP $status")
            }
            return connection.inputStream.bufferedReader().use { it.readText() }
        } finally {
            connection?.disconnect()
        }
    }

    /** ipinfo.io: JSON carrying both `ip` and `country`; the attempt only
     * succeeds when both fields are present and nonblank. */
    private fun probeIpinfo(proxy: Proxy): Map<String, String> {
        val json = JSONObject(
            fetchThroughProxy(
                proxy,
                "https://ipinfo.io/json",
                "application/json",
            ),
        )
        val ip = json.optString("ip")
        val country = json.optString("country")
        if (ip.isBlank() || country.isBlank()) {
            throw IllegalStateException("ipinfo response has no IP or country")
        }
        return mapOf("ip" to ip, "country" to country)
    }

    /** ip-api.com: JSON whose `status` must be "success"; `query` is the IP
     * and `countryCode` the country (both required). The plain http scheme
     * is intentional - the free endpoint does not serve TLS. A
     * provider-reported failure is surfaced, including its `message` when
     * the response carries one. */
    private fun probeIpApi(proxy: Proxy): Map<String, String> {
        val body = fetchThroughProxy(
            proxy,
            "http://ip-api.com/json/?fields=status,message,query,countryCode",
            "application/json",
        )
        val json = JSONObject(body)
        if (json.optString("status") != "success") {
            val message = json.optString("message")
            throw IllegalStateException(
                if (message.isBlank()) {
                    "ip-api reported failure"
                } else {
                    "ip-api reported failure: $message"
                },
            )
        }
        val ip = json.optString("query")
        val country = json.optString("countryCode")
        if (ip.isBlank() || country.isBlank()) {
            throw IllegalStateException("ip-api response has no IP or country")
        }
        return mapOf("ip" to ip, "country" to country)
    }

    /** api.ipify.org: the plain-text body IS the trimmed IP (text/plain
     * accept); the provider offers only the address, so the answer's
     * country is empty and the Dashboard must not append a country part. */
    private fun probeIpify(proxy: Proxy): Map<String, String> {
        val ip = fetchThroughProxy(proxy, "https://api.ipify.org", "text/plain")
            .trim()
        if (ip.isEmpty()) {
            throw IllegalStateException("ipify response has no IP")
        }
        return mapOf("ip" to ip, "country" to "")
    }

    /**
     * Answers Dart's `openUrl` with [url]: validates the URL is http/https
     * with a non-empty host (anything else - other schemes, relative refs,
     * unparseable junk - is refused with false so no non-http scheme can
     * ever reach the system browser), then fires ACTION_VIEW with
     * FLAG_ACTIVITY_NEW_TASK (the call may arrive while no regular
     * activity task is on top). Never answers an error: any failure -
     * invalid URL, no handler for the URL, ActivityNotFoundException -
     * answers false, which the Dart side models as "did not open".
     */
    private fun handleOpenUrl(url: String?, result: MethodChannel.Result) {
        if (url == null) {
            result.success(false)
            return
        }
        try {
            val uri = Uri.parse(url)
            val scheme = uri.scheme?.lowercase()
            if ((scheme == "http" || scheme == "https") && uri.host?.isNotEmpty() == true) {
                startActivity(
                    Intent(Intent.ACTION_VIEW, uri).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK),
                )
                result.success(true)
            } else {
                result.success(false)
            }
        } catch (error: Throwable) {
            result.success(false)
        }
    }

    /** Queues a start that is waiting on the system VPN consent dialog. */
    private fun handleStart(
        config: String?,
        debugLog: Boolean,
        useTun: Boolean,
        result: MethodChannel.Result,
    ) {
        if (config == null) {
            result.error("invalid_args", "start requires a 'config' string argument", null)
            return
        }
        if (!useTun) {
            // Proxy mode: the config carries no tun inbound, so libbox never
            // requests the platform interface and the VPN consent dialog must
            // not be shown. The service still hosts the box (and its local
            // proxy inbounds) in the same foreground process.
            TunVpnService.startVpn(applicationContext, config, debugLog, result)
            return
        }
        val consent = VpnService.prepare(this)
        if (consent != null) {
            // Consent not granted yet: queue the request and open the dialog.
            pendingConfig = config
            pendingDebugLog = debugLog
            pendingStartResult = result
            startActivityForResult(consent, REQUEST_VPN_PERMISSION)
            return
        }
        TunVpnService.startVpn(applicationContext, config, debugLog, result)
    }

    /**
     * Cancels any start still waiting on the consent dialog, then stops the
     * tunnel. The queued result is completed once here with `vpn_cancelled`;
     * clearing the pending fields first makes the later
     * [onActivityResult] delivery a no-op (even when it carries RESULT_OK),
     * so the old request is never answered twice. The stop's own result
     * always reaches [TunVpnService.stopVpn], which is the cancellation
     * barrier for starts already queued with the service.
     */
    private fun handleStop(result: MethodChannel.Result) {
        val cancelledResult = pendingStartResult
        pendingConfig = null
        pendingDebugLog = false
        pendingStartResult = null
        cancelledResult?.error(
            "vpn_cancelled",
            "VPN start was cancelled by stop",
            null,
        )
        TunVpnService.stopVpn(applicationContext, result)
    }

    /**
     * Answers Dart's `listInstalledApps` with every installed (ENABLED)
     * application as `{packageName, label, isSystem}` maps, sorted
     * non-system first then by lowercased label - the split-tunnel picker's
     * listing source (Android package visibility is granted through the
     * manifest's QUERY_ALL_PACKAGES permission).
     *
     * `getInstalledApplications` is a package scan that can take hundreds
     * of milliseconds: run off the main thread (same plain-[Thread] style
     * as TunVpnService's tunnel start) and deliver the result/error back on
     * it, because MethodChannel results may only leave the platform main
     * thread.
     */
    private fun listInstalledApps(result: MethodChannel.Result) {
        Thread {
            try {
                val applications = if (Build.VERSION.SDK_INT >= 33) {
                    // API 33+: typed flags object; 0 means "no extra flags".
                    packageManager.getInstalledApplications(
                        PackageManager.ApplicationInfoFlags.of(0L),
                    )
                } else {
                    packageManager.getInstalledApplications(0)
                }
                val apps = applications
                    .filter { it.enabled }
                    .map { appInfo ->
                        hashMapOf(
                            "packageName" to appInfo.packageName,
                            "label" to appInfo.loadLabel(packageManager).toString(),
                            "isSystem" to (appInfo.flags and ApplicationInfo.FLAG_SYSTEM != 0),
                        )
                    }
                    .sortedWith(
                        compareBy(
                            { app -> app["isSystem"] as Boolean },
                            { app -> (app["label"] as String).lowercase() },
                        ),
                    )
                runOnUiThread { result.success(ArrayList(apps)) }
            } catch (error: Throwable) {
                val message = error.message ?: error.toString()
                runOnUiThread { result.error("apps_failed", message, null) }
            }
        }.start()
    }

    @Deprecated("Deprecated in the platform; kept for the VPN consent flow")
    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
        super.onActivityResult(requestCode, resultCode, data)
        if (requestCode != REQUEST_VPN_PERMISSION) {
            return
        }
        val config = pendingConfig
        val debugLog = pendingDebugLog
        val result = pendingStartResult
        pendingConfig = null
        pendingDebugLog = false
        pendingStartResult = null
        if (resultCode == Activity.RESULT_OK && config != null && result != null) {
            TunVpnService.startVpn(applicationContext, config, debugLog, result)
        } else if (result != null) {
            result.error("vpn_denied", "VPN permission was not granted", null)
        }
    }
}
