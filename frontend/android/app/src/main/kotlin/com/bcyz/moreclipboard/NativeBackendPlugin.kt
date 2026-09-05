package com.bcyz.moreclipboard

import android.content.Context
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.EventChannel
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel

class NativeBackendPlugin(
    context: Context,
    flutterEngine: FlutterEngine,
) : MethodChannel.MethodCallHandler, EventChannel.StreamHandler {
    private val context = context.applicationContext
    private val daemon = AndroidDaemon.get(context)
    private val methods = MethodChannel(
        flutterEngine.dartExecutor.binaryMessenger,
        "more_clipboard/native_backend",
    )
    private val events = EventChannel(
        flutterEngine.dartExecutor.binaryMessenger,
        "more_clipboard/native_events",
    )
    private var sink: EventChannel.EventSink? = null
    private val listener: (NativeMessage) -> Unit = { sink?.success(it.toPlatform()) }

    init {
        methods.setMethodCallHandler(this)
        events.setStreamHandler(this)
    }

    override fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
        when (call.method) {
            "start" -> {
                daemon.startService()
                daemon.initialMessages { response ->
                    response.fold(
                        onSuccess = { result.success(it.map(NativeMessage::toPlatform)) },
                        onFailure = { result.error("native_start_failed", it.message, null) },
                    )
                }
            }
            "handle" -> {
                val message = runCatching { NativeMessage.fromPlatform(call.arguments) }
                    .getOrElse {
                        result.error("bad_message", it.message, null)
                        return
                    }
                daemon.handle(message) { response ->
                    response.fold(
                        onSuccess = { result.success(it.map(NativeMessage::toPlatform)) },
                        onFailure = { result.error("native_handle_failed", it.message, null) },
                    )
                }
            }
            "detach" -> result.success(null)
            "getAndroidSettings" -> {
                val config = LsposedConfig().snapshot()
                val state = AndroidStateStore(context)
                result.success(mapOf(
                    "module_active" to config.moduleActive,
                    "hook_enabled" to config.hookEnabled,
                    "shared_preferences_ready" to config.sharedPreferencesReady,
                    "background_enabled" to state.backgroundEnabled,
                    "background_listening" to daemon.isListening(),
                    "use_island_notification_enabled" to state.useIslandNotificationEnabled,
                    "sdk_int" to android.os.Build.VERSION.SDK_INT,
                    "framework_name" to config.frameworkName,
                    "framework_version" to config.frameworkVersion,
                    "system_scope_enabled" to config.systemScopeEnabled,
                ))
            }
            "setLsposedClipboardEnabled" -> {
                val enabled = call.argument<Boolean>("enabled") ?: false
                if (LsposedConfig().setHookEnabled(enabled)) result.success(true)
                else result.error(
                    "lsposed_preferences_unavailable",
                    "请先在 LSPosed 中启用模块并勾选 MoreClipboard 作用域，然后重启应用",
                    null,
                )
            }
            "setBackgroundSyncEnabled" -> {
                val enabled = call.argument<Boolean>("enabled") ?: false
                daemon.setBackgroundEnabled(enabled)
                result.success(true)
            }
            "setUseIslandNotificationEnabled" -> {
                val enabled = call.argument<Boolean>("enabled") ?: false
                AndroidStateStore(context).useIslandNotificationEnabled = enabled
                result.success(true)
            }
            else -> result.notImplemented()
        }
    }

    override fun onListen(arguments: Any?, events: EventChannel.EventSink) {
        sink = events
        daemon.addListener(listener)
    }

    override fun onCancel(arguments: Any?) {
        daemon.removeListener(listener)
        sink = null
    }
}
