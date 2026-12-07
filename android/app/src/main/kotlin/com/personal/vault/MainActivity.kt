package com.personal.vault

import android.content.ClipData
import android.content.ClipboardManager
import android.os.Bundle
import android.os.PersistableBundle
import android.view.WindowManager
import io.flutter.embedding.android.FlutterFragmentActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import io.flutter.plugin.common.StandardMethodCodec

import java.io.IOException
import java.net.SocketTimeoutException
import java.net.URL
import java.net.UnknownHostException
import javax.net.ssl.HttpsURLConnection
import javax.net.ssl.SSLException

class MainActivity : FlutterFragmentActivity() {
    override fun onCreate(savedInstanceState: Bundle?) {
        window.addFlags(WindowManager.LayoutParams.FLAG_SECURE)
        super.onCreate(savedInstanceState)
    }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "com.personal.vault/clipboard")
            .setMethodCallHandler { call, result ->
                val value = call.arguments as? String
                when {
                    call.method != "copy" -> result.notImplemented()
                    value == null -> result.error("invalid", "Expected a secret value", null)
                    else -> {
                        val clip = ClipData.newPlainText("Vault", value)
                        clip.description.extras = PersistableBundle().apply {
                            putBoolean("android.content.extra.IS_SENSITIVE", true)
                        }
                        getSystemService(ClipboardManager::class.java).setPrimaryClip(clip)
                        result.success(null)
                    }
                }
            }
        val messenger = flutterEngine.dartExecutor.binaryMessenger
        MethodChannel(
            messenger,
            "com.personal.vault/https",
            StandardMethodCodec.INSTANCE,
            messenger.makeBackgroundTaskQueue()
        ).setMethodCallHandler { call, result ->
            if (call.method != "send") {
                result.notImplemented()
                return@setMethodCallHandler
            }
            val address = call.argument<String>("url")
            val method = call.argument<String>("method")
            val headers = call.argument<Map<String, String>>("headers").orEmpty()
            val body = call.argument<ByteArray>("body")
            if (address == null || (method != "GET" && method != "POST")) {
                result.error("request", null, null)
                return@setMethodCallHandler
            }

            try {
                val url = URL(address)
                require(url.protocol == "https" && url.userInfo == null)
                val connection = url.openConnection() as HttpsURLConnection
                try {
                    connection.requestMethod = method
                    connection.instanceFollowRedirects = false
                    connection.useCaches = false
                    connection.connectTimeout = 12_000
                    connection.readTimeout = 12_000
                    headers.forEach { (name, value) ->
                        connection.setRequestProperty(name, value)
                    }
                    if (body != null) {
                        connection.doOutput = true
                        connection.setFixedLengthStreamingMode(body.size)
                        connection.outputStream.use { it.write(body) }
                    }
                    val status = connection.responseCode
                    val input = if (status >= 400) connection.errorStream else connection.inputStream
                    result.success(
                        mapOf(
                            "status" to status,
                            "body" to (input?.use { it.readBytes() } ?: byteArrayOf())
                        )
                    )
                } finally {
                    connection.disconnect()
                }
            } catch (_: SocketTimeoutException) {
                result.error("timeout", null, null)
            } catch (_: SSLException) {
                result.error("tls", null, null)
            } catch (_: UnknownHostException) {
                result.error("dns", null, null)
            } catch (_: IOException) {
                result.error("network", null, null)
            } catch (_: IllegalArgumentException) {
                result.error("request", null, null)
            }
        }
    }
}
