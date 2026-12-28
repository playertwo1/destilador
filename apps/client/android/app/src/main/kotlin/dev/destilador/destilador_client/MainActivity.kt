package dev.destilador.destilador_client

import android.content.Intent
import android.os.Bundle
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

class MainActivity : FlutterActivity() {
    companion object {
        private const val SHARE_CHANNEL = "dev.destilador/share"
    }

    private var shareChannel: MethodChannel? = null
    private var pendingSharedText: String? = null

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        handleShareIntent(intent, emitLive = false)
    }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        shareChannel = MethodChannel(
            flutterEngine.dartExecutor.binaryMessenger,
            SHARE_CHANNEL,
        ).apply {
            setMethodCallHandler { call, result ->
                when (call.method) {
                    "getInitialSharedText" -> {
                        val value = pendingSharedText
                        pendingSharedText = null
                        result.success(value)
                    }
                    else -> result.notImplemented()
                }
            }
        }
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        setIntent(intent)
        handleShareIntent(intent, emitLive = true)
    }

    private fun handleShareIntent(intent: Intent?, emitLive: Boolean) {
        if (intent?.action != Intent.ACTION_SEND) return
        val mime = intent.type ?: return
        if (!mime.startsWith("text/")) return
        val shared = intent.getStringExtra(Intent.EXTRA_TEXT)?.trim()
        if (shared.isNullOrEmpty()) return
        if (emitLive && shareChannel != null) {
            shareChannel?.invokeMethod("onSharedText", shared)
        } else {
            pendingSharedText = shared
        }
    }
}
