package com.bcyz.moreclipboard

import android.content.Context
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.embedding.android.FlutterActivity
import io.flutter.plugin.common.MethodChannel

class MainActivity : FlutterActivity() {
    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)

        val prefs = getSharedPreferences("more_clipboard", Context.MODE_PRIVATE)
        MethodChannel(
            flutterEngine.dartExecutor.binaryMessenger,
            "more_clipboard/session_store",
        ).setMethodCallHandler { call, result ->
            when (call.method) {
                "readSession" -> result.success(prefs.getString("session", null))
                "writeSession" -> {
                    val raw = call.arguments as? String
                    if (raw == null) {
                        result.error("bad_argument", "session payload must be a string", null)
                    } else {
                        prefs.edit().putString("session", raw).apply()
                        result.success(null)
                    }
                }
                "clearSession" -> {
                    prefs.edit().remove("session").apply()
                    result.success(null)
                }
                else -> result.notImplemented()
            }
        }
    }
}
