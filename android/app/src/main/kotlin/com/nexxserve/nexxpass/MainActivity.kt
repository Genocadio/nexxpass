package com.nexxserve.nexxpass

import android.content.ClipData
import android.content.ClipDescription
import android.content.ClipboardManager
import android.os.Build
import android.os.Bundle
import android.os.PersistableBundle
import android.view.WindowManager
import androidx.annotation.NonNull
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

class MainActivity : FlutterActivity() {
    private var secureEnabled = true

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        // AGENTS2 §4 & AGENTS §19: Block screen capture and prevent switcher
        // leaks by default. Flutter can toggle this via the platform channel.
        applySecureFlag(true)
    }

    override fun configureFlutterEngine(@NonNull flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        MethodChannel(
            flutterEngine.dartExecutor.binaryMessenger,
            "com.nexxserve.nexxpass/platform"
        ).setMethodCallHandler { call, result ->
            when (call.method) {
                "setSecureFlag" -> {
                    secureEnabled = call.argument<Boolean>("enabled") ?: true
                    applySecureFlag(secureEnabled)
                    result.success(null)
                }
                "setSensitiveClip" -> {
                    val text = call.argument<String>("text")
                    if (text != null) setSensitiveClip(text)
                    result.success(null)
                }
                else -> result.notImplemented()
            }
        }
    }

    private fun applySecureFlag(enabled: Boolean) {
        runOnUiThread {
            val flags = WindowManager.LayoutParams.FLAG_SECURE
            if (enabled) {
                window.addFlags(flags)
            } else {
                window.clearFlags(flags)
            }
        }
    }

    // Writes to the clipboard with ClipDescription.EXTRA_IS_SENSITIVE so the
    // value is hidden from previews and insensitive consumers on Android 13+.
    private fun setSensitiveClip(text: String) {
        val clip = ClipData.newPlainText("NexxPass", text)
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
            clip.description.extras = PersistableBundle().apply {
                putBoolean(ClipDescription.EXTRA_IS_SENSITIVE, true)
            }
        }
        val clipboard = getSystemService(CLIPBOARD_SERVICE) as ClipboardManager
        clipboard.setPrimaryClip(clip)
    }
}