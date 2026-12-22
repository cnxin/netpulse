package com.cnxin.netpulse

import android.Manifest
import android.annotation.SuppressLint
import android.content.BroadcastReceiver
import android.content.ClipData
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.content.pm.PackageManager
import android.location.LocationManager
import android.net.ConnectivityManager
import android.net.NetworkCapabilities
import android.net.Uri
import android.net.wifi.ScanResult
import android.net.wifi.WifiInfo
import android.net.wifi.WifiManager
import android.os.Build
import android.provider.Settings
import androidx.core.content.FileProvider
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import java.io.File
import java.util.concurrent.CountDownLatch
import java.util.concurrent.ExecutorService
import java.util.concurrent.Executors
import java.util.concurrent.RejectedExecutionException
import java.util.concurrent.TimeUnit

class MainActivity : FlutterActivity() {
    companion object {
        private const val ICMP_CHANNEL = "com.cnxin.netpulse/icmp"
        private const val WIFI_CHANNEL = "com.cnxin.netpulse/wifi"
        private const val UPDATER_CHANNEL = "com.cnxin.netpulse/updater"
        private const val REQ_WIFI_PERM = 4021

        private val nativeLoaded: Boolean = try {
            System.loadLibrary("netpulse_icmp")
            true
        } catch (_: UnsatisfiedLinkError) {
            false
        }
    }

    private val executor: ExecutorService = Executors.newFixedThreadPool(8)
    @Volatile
    private var engineActive: Boolean = false
    private var pendingPermResult: MethodChannel.Result? = null

    private external fun nativeProbeHop(
        ip: String,
        ttl: Int,
        seq: Int,
        timeoutMs: Int,
        isIpv6: Boolean,
        isUdp: Boolean,
    ): String

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        engineActive = true
        registerIcmpChannel(flutterEngine)
        registerWifiChannel(flutterEngine)
        registerUpdaterChannel(flutterEngine)
    }

    private fun registerUpdaterChannel(flutterEngine: FlutterEngine) {
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, UPDATER_CHANNEL)
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "getUpdateCacheDir" -> {
                        val dir = File(cacheDir, "updates")
                        if (!dir.exists()) dir.mkdirs()
                        result.success(dir.absolutePath)
                    }
                    "getSystemProxy" -> {
                        try {
                            val cm = applicationContext.getSystemService(Context.CONNECTIVITY_SERVICE)
                                as? ConnectivityManager
                            val proxy = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.M) {
                                cm?.defaultProxy
                            } else {
                                null
                            }
                            val host = proxy?.host?.trim()?.takeIf { it.isNotEmpty() }
                                ?: System.getProperty("http.proxyHost")?.trim()?.takeIf { it.isNotEmpty() }
                                ?: System.getProperty("https.proxyHost")?.trim()?.takeIf { it.isNotEmpty() }
                            val port = when {
                                proxy != null && proxy.port > 0 -> proxy.port
                                else -> System.getProperty("http.proxyPort")?.toIntOrNull()
                                    ?: System.getProperty("https.proxyPort")?.toIntOrNull()
                                    ?: 0
                            }
                            val pacUrl = proxy?.pacFileUrl?.toString()
                                ?.trim()
                                ?.takeIf { it.isNotEmpty() && it != "null" }
                            val out = HashMap<String, Any?>()
                            if (host != null && port in 1..65535) {
                                out["host"] = host
                                out["port"] = port
                            }
                            if (pacUrl != null) {
                                out["pacUrl"] = pacUrl
                            }
                            result.success(out)
                        } catch (_: Throwable) {
                            result.success(emptyMap<String, Any?>())
                        }
                    }
                    "installApk" -> {
                        val rawPath = call.argument<String>("path")?.trim()
                        if (rawPath.isNullOrEmpty()) {
                            result.success(mapOf("status" to "error", "message" to "安装包路径为空"))
                            return@setMethodCallHandler
                        }
                        try {
                            val allowedDir = File(cacheDir, "updates").canonicalFile
                            val apkFile = File(rawPath).canonicalFile
                            val allowedPrefix = allowedDir.path + File.separator
                            if (!apkFile.path.startsWith(allowedPrefix) ||
                                !apkFile.name.lowercase().endsWith(".apk") ||
                                !apkFile.isFile
                            ) {
                                result.success(mapOf("status" to "error", "message" to "拦截到非法安装包路径"))
                                return@setMethodCallHandler
                            }

                            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O &&
                                !packageManager.canRequestPackageInstalls()
                            ) {
                                val permIntent = Intent(
                                    Settings.ACTION_MANAGE_UNKNOWN_APP_SOURCES,
                                    Uri.parse("package:$packageName")
                                ).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                                startActivity(permIntent)
                                result.success(
                                    mapOf(
                                        "status" to "permission_required",
                                        "message" to "请先在系统设置中允许 NetPulse 安装应用更新，返回后再次点击「立即安装」"
                                    )
                                )
                                return@setMethodCallHandler
                            }

                            val contentUri = FileProvider.getUriForFile(
                                this,
                                "$packageName.fileprovider",
                                apkFile
                            )
                            val installIntent = Intent(Intent.ACTION_VIEW).apply {
                                setDataAndType(contentUri, "application/vnd.android.package-archive")
                                clipData = ClipData.newRawUri("apk", contentUri)
                                addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
                                addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                            }
                            startActivity(installIntent)
                            result.success(mapOf("status" to "launched", "message" to "已调起系统安装器"))
                        } catch (e: Throwable) {
                            result.success(
                                mapOf(
                                    "status" to "error",
                                    "message" to "无法拉起系统安装器：${e.message ?: e.javaClass.simpleName}"
                                )
                            )
                        }
                    }
                    else -> result.notImplemented()
                }
            }
    }

    private fun registerIcmpChannel(flutterEngine: FlutterEngine) {
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, ICMP_CHANNEL)
            .setMethodCallHandler { call, result ->
                if (call.method != "probeHop") {
                    result.notImplemented()
                    return@setMethodCallHandler
                }
                if (!nativeLoaded) {
                    result.success(
                        mapOf(
                            "status" to "unsupported",
                            "message" to "native library not loaded",
                        )
                    )
                    return@setMethodCallHandler
                }
                val ip = call.argument<String>("ip")
                if (ip.isNullOrBlank()) {
                    result.success(mapOf("status" to "error", "message" to "empty ip"))
                    return@setMethodCallHandler
                }
                val ttl = call.argument<Int>("ttl") ?: 64
                val seq = call.argument<Int>("seq") ?: 1
                val timeoutMs = call.argument<Int>("timeoutMs") ?: 1500
                val isIpv6 = call.argument<Boolean>("isIpv6") ?: false
                val mode = call.argument<String>("mode") ?: "icmp"
                val isUdp = mode == "udp"

                runAsync(result, mapOf("status" to "error", "message" to "shutting down")) {
                    val raw = try {
                        nativeProbeHop(ip, ttl, seq, timeoutMs, isIpv6, isUdp)
                    } catch (e: Throwable) {
                        "error|||-1|${e.message ?: "probe exception"}"
                    }
                    val parts = raw.split("|", limit = 5)
                    val map = HashMap<String, Any?>()
                    map["status"] = parts.getOrNull(0)?.ifEmpty { "error" } ?: "error"
                    val replyIp = parts.getOrNull(1)
                    if (!replyIp.isNullOrEmpty()) map["ip"] = replyIp
                    val rtt = parts.getOrNull(2)?.toDoubleOrNull()
                    if (rtt != null) map["rttMs"] = rtt
                    val code = parts.getOrNull(3)?.toIntOrNull()
                    if (code != null) map["code"] = code
                    val msg = parts.getOrNull(4)
                    if (!msg.isNullOrEmpty()) map["message"] = msg
                    map
                }
            }
    }

    private fun registerWifiChannel(flutterEngine: FlutterEngine) {
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, WIFI_CHANNEL)
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "getCurrentWifi" -> {
                        runAsync(result, mapOf("supported" to true, "connected" to false)) {
                            readCurrentWifi()
                        }
                    }
                    "scanWifi" -> {
                        runAsync(result, mapOf("supported" to true, "networks" to emptyList<Any>())) {
                            performWifiScan()
                        }
                    }
                    "requestPermission" -> {
                        if (hasLocationPermission()) {
                            result.success(true)
                        } else {
                            pendingPermResult?.success(false)
                            pendingPermResult = result
                            val perms = mutableListOf(
                                Manifest.permission.ACCESS_FINE_LOCATION,
                                Manifest.permission.ACCESS_COARSE_LOCATION,
                            )
                            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
                                perms.add(Manifest.permission.NEARBY_WIFI_DEVICES)
                            }
                            requestPermissions(perms.toTypedArray(), REQ_WIFI_PERM)
                        }
                    }
                    "openLocationSettings" -> {
                        try {
                            val intent = Intent(Settings.ACTION_LOCATION_SOURCE_SETTINGS)
                            intent.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                            startActivity(intent)
                        } catch (_: Throwable) {
                        }
                        result.success(true)
                    }
                    else -> result.notImplemented()
                }
            }
    }

    private fun runAsync(
        result: MethodChannel.Result,
        rejectedFallback: Any,
        work: () -> Any,
    ) {
        try {
            executor.execute {
                val payload = try {
                    work()
                } catch (e: Throwable) {
                    mapOf("supported" to true, "note" to (e.message ?: "operation failed"))
                }
                runOnUiThread {
                    if (engineActive && !isDestroyed) {
                        result.success(payload)
                    }
                }
            }
        } catch (_: RejectedExecutionException) {
            result.success(rejectedFallback)
        }
    }

    private fun hasLocationPermission(): Boolean {
        return checkSelfPermission(Manifest.permission.ACCESS_FINE_LOCATION) ==
            PackageManager.PERMISSION_GRANTED
    }

    private fun isLocationEnabled(): Boolean {
        val lm = applicationContext.getSystemService(Context.LOCATION_SERVICE) as? LocationManager
            ?: return true
        return if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) {
            lm.isLocationEnabled
        } else {
            @Suppress("DEPRECATION")
            lm.isProviderEnabled(LocationManager.GPS_PROVIDER) ||
                lm.isProviderEnabled(LocationManager.NETWORK_PROVIDER)
        }
    }

    private fun wifiManager(): WifiManager? =
        applicationContext.getSystemService(Context.WIFI_SERVICE) as? WifiManager

    @SuppressLint("MissingPermission")
    private fun activeWifiInfo(wm: WifiManager): WifiInfo? {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
            val cm = applicationContext.getSystemService(Context.CONNECTIVITY_SERVICE)
                as? ConnectivityManager
            val caps = cm?.getNetworkCapabilities(cm.activeNetwork)
            if (caps != null && caps.hasTransport(NetworkCapabilities.TRANSPORT_WIFI)) {
                val ti = caps.transportInfo
                if (ti is WifiInfo) return ti
            }
        }
        @Suppress("DEPRECATION")
        return wm.connectionInfo
    }

    private fun cleanSsid(raw: String?): String? {
        if (raw.isNullOrBlank()) return null
        val stripped = if (raw.length >= 2 && raw.startsWith("\"") && raw.endsWith("\"")) {
            raw.substring(1, raw.length - 1)
        } else {
            raw
        }.trim()
        if (stripped.isEmpty() || stripped == "<unknown ssid>" || stripped == "0x") return null
        return stripped
    }

    private fun wifiStandardLabel(std: Int): String? = when (std) {
        1 -> "802.11a/b/g"
        4 -> "Wi-Fi 4 (802.11n)"
        5 -> "Wi-Fi 5 (802.11ac)"
        6 -> "Wi-Fi 6 (802.11ax)"
        7 -> "802.11ad"
        8 -> "Wi-Fi 7 (802.11be)"
        else -> null
    }

    private fun securityTypeLabel(sec: Int): String? = when (sec) {
        0 -> "Open"
        1 -> "WEP"
        2 -> "WPA/WPA2-PSK"
        3 -> "WPA/WPA2-Enterprise"
        4 -> "WPA3-SAE"
        5 -> "WPA3-Enterprise"
        6 -> "OWE"
        7 -> "WAPI-PSK"
        8 -> "WAPI-CERT"
        9 -> "WPA3-Enterprise"
        else -> null
    }

    private fun capabilitiesToSecurity(cap: String?): String {
        val c = cap?.uppercase() ?: return "Open"
        return when {
            c.contains("SAE") && (c.contains("PSK") || c.contains("WPA2")) -> "WPA2/WPA3-SAE"
            c.contains("SAE") -> "WPA3-SAE"
            c.contains("EAP_WPA3") -> "WPA3-Enterprise"
            c.contains("WPA2") && c.contains("EAP") -> "WPA2-Enterprise"
            c.contains("WPA2") && c.contains("WPA-") -> "WPA/WPA2-PSK"
            c.contains("WPA2") || c.contains("RSN") -> "WPA2-PSK"
            c.contains("WPA") -> "WPA-PSK"
            c.contains("OWE") -> "OWE"
            c.contains("WEP") -> "WEP"
            else -> "Open"
        }
    }

    private fun channelWidthMhz(w: Int): Int = when (w) {
        ScanResult.CHANNEL_WIDTH_40MHZ -> 40
        ScanResult.CHANNEL_WIDTH_80MHZ -> 80
        ScanResult.CHANNEL_WIDTH_160MHZ -> 160
        ScanResult.CHANNEL_WIDTH_80MHZ_PLUS_MHZ -> 160
        5 -> 320 // CHANNEL_WIDTH_320MHZ (API 33+)
        else -> 20
    }

    private fun readCurrentWifi(): Map<String, Any?> {
        val wm = wifiManager()
            ?: return mapOf("supported" to false, "connected" to false, "errorCode" to "no_interface")
        if (!wm.isWifiEnabled) {
            return mapOf(
                "supported" to true,
                "connected" to false,
                "errorCode" to "wifi_disabled",
                "source" to "Android WifiManager",
            )
        }
        val info = activeWifiInfo(wm)
        val hasPerm = hasLocationPermission()
        if (info == null || info.networkId == -1 && info.rssi <= -127 && info.frequency <= 0) {
            return mapOf(
                "supported" to true,
                "connected" to false,
                "needsLocationPermission" to !hasPerm,
                "source" to "Android WifiManager",
            )
        }
        val ssid = cleanSsid(info.ssid)
        val bssid = info.bssid?.uppercase()
            ?.takeIf { it != "02:00:00:00:00:00" && it != "00:00:00:00:00:00" }
        val map = HashMap<String, Any?>()
        map["supported"] = true
        map["connected"] = true
        map["source"] = "Android WifiManager"
        map["needsLocationPermission"] = (ssid == null && !hasPerm)
        map["isRedacted"] = (ssid == null && !hasPerm)
        if (ssid != null) map["ssid"] = ssid
        if (bssid != null) map["bssid"] = bssid
        if (info.rssi > -127 && info.rssi < 0) map["rssiDbm"] = info.rssi
        if (info.frequency > 0) map["frequencyMhz"] = info.frequency
        if (info.linkSpeed > 0) map["txRateMbps"] = info.linkSpeed
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q && info.rxLinkSpeedMbps > 0) {
            map["rxRateMbps"] = info.rxLinkSpeedMbps
        }
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
            wifiStandardLabel(info.wifiStandard)?.let { map["phyMode"] = it }
        }
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
            securityTypeLabel(info.currentSecurityType)?.let { map["security"] = it }
        }
        return map
    }

    @SuppressLint("MissingPermission")
    private fun performWifiScan(): Map<String, Any?> {
        val wm = wifiManager()
            ?: return mapOf("supported" to false, "networks" to emptyList<Any>(), "errorCode" to "no_interface")
        if (!wm.isWifiEnabled) {
            return mapOf(
                "supported" to true,
                "networks" to emptyList<Any>(),
                "errorCode" to "wifi_disabled",
                "source" to "Android WifiManager",
            )
        }
        if (!hasLocationPermission()) {
            return mapOf(
                "supported" to true,
                "networks" to emptyList<Any>(),
                "needsLocationPermission" to true,
                "source" to "Android WifiManager",
            )
        }
        if (!isLocationEnabled()) {
            return mapOf(
                "supported" to true,
                "networks" to emptyList<Any>(),
                "locationServiceDisabled" to true,
                "errorCode" to "location_disabled",
                "source" to "Android WifiManager",
            )
        }

        var throttled = false
        val latch = CountDownLatch(1)
        val receiver = object : BroadcastReceiver() {
            override fun onReceive(context: Context?, intent: Intent?) {
                latch.countDown()
            }
        }
        val filter = IntentFilter(WifiManager.SCAN_RESULTS_AVAILABLE_ACTION)
        var registered = false
        try {
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
                applicationContext.registerReceiver(receiver, filter, Context.RECEIVER_NOT_EXPORTED)
            } else {
                @Suppress("DEPRECATION")
                applicationContext.registerReceiver(receiver, filter)
            }
            registered = true
            @Suppress("DEPRECATION")
            val started = wm.startScan()
            if (!started) {
                throttled = true
            } else {
                latch.await(3500, TimeUnit.MILLISECONDS)
            }
        } catch (_: Throwable) {
            throttled = true
        } finally {
            if (registered) {
                try {
                    applicationContext.unregisterReceiver(receiver)
                } catch (_: Throwable) {
                }
            }
        }

        val currentBssid = activeWifiInfo(wm)?.bssid?.uppercase()
            ?.takeIf { it != "02:00:00:00:00:00" && it != "00:00:00:00:00:00" }
        val results: List<ScanResult> = try {
            wm.scanResults ?: emptyList()
        } catch (_: SecurityException) {
            return mapOf(
                "supported" to true,
                "networks" to emptyList<Any>(),
                "needsLocationPermission" to true,
                "source" to "Android WifiManager",
            )
        }

        val networks = ArrayList<Map<String, Any?>>(results.size)
        for (sr in results) {
            val rawSsid = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
                sr.wifiSsid?.bytes?.let { bytes ->
                    if (bytes.isEmpty()) null else String(bytes, Charsets.UTF_8)
                }
            } else {
                @Suppress("DEPRECATION")
                sr.SSID
            }
            val ssid = cleanSsid(rawSsid)
            val bssid = sr.BSSID?.uppercase()
            val item = HashMap<String, Any?>()
            if (ssid != null) item["ssid"] = ssid
            item["isHidden"] = (ssid == null)
            item["isRedacted"] = false
            if (!bssid.isNullOrEmpty()) item["bssid"] = bssid
            item["isCurrent"] = (currentBssid != null && bssid == currentBssid)
            item["rssiDbm"] = sr.level
            item["frequencyMhz"] = sr.frequency
            item["channelWidthMhz"] = channelWidthMhz(sr.channelWidth)
            item["security"] = capabilitiesToSecurity(sr.capabilities)
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
                wifiStandardLabel(sr.wifiStandard)?.let { item["phyMode"] = it }
            }
            networks.add(item)
        }

        val out = HashMap<String, Any?>()
        out["supported"] = true
        out["source"] = "Android WifiManager"
        out["isThrottled"] = throttled
        out["networks"] = networks
        if (currentBssid != null) out["currentBssid"] = currentBssid
        return out
    }

    @Suppress("DEPRECATION")
    override fun onRequestPermissionsResult(
        requestCode: Int,
        permissions: Array<out String>,
        grantResults: IntArray,
    ) {
        super.onRequestPermissionsResult(requestCode, permissions, grantResults)
        if (requestCode == REQ_WIFI_PERM) {
            val granted = hasLocationPermission()
            pendingPermResult?.success(granted)
            pendingPermResult = null
        }
    }

    override fun cleanUpFlutterEngine(flutterEngine: FlutterEngine) {
        engineActive = false
        super.cleanUpFlutterEngine(flutterEngine)
    }

    override fun onDestroy() {
        engineActive = false
        pendingPermResult = null
        executor.shutdownNow()
        super.onDestroy()
    }
}
