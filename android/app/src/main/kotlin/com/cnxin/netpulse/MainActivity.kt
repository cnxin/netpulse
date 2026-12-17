package com.cnxin.netpulse

import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import java.util.concurrent.ExecutorService
import java.util.concurrent.Executors
import java.util.concurrent.RejectedExecutionException

class MainActivity : FlutterActivity() {
    companion object {
        private const val CHANNEL = "com.cnxin.netpulse/icmp"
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
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, CHANNEL)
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

                try {
                    executor.execute {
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
                        runOnUiThread {
                            if (engineActive && !isDestroyed) {
                                result.success(map)
                            }
                        }
                    }
                } catch (_: RejectedExecutionException) {
                    result.success(mapOf("status" to "error", "message" to "shutting down"))
                }
            }
    }

    override fun cleanUpFlutterEngine(flutterEngine: FlutterEngine) {
        engineActive = false
        super.cleanUpFlutterEngine(flutterEngine)
    }

    override fun onDestroy() {
        engineActive = false
        executor.shutdownNow()
        super.onDestroy()
    }
}
