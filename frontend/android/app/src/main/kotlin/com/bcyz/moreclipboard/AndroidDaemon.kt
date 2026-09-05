package com.bcyz.moreclipboard

import android.content.ClipboardManager
import android.content.Context
import android.content.Intent
import android.os.Handler
import android.os.Looper
import org.json.JSONObject
import java.util.concurrent.CopyOnWriteArraySet
import java.util.concurrent.Executors
import java.util.concurrent.ScheduledFuture
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicInteger
import kotlin.math.min
import kotlin.random.Random

class AndroidDaemon private constructor(private val context: Context) {
    private val state = AndroidStateStore(context)
    private val cloud = CloudClient()
    private val clipboard = ClipboardGateway(context)
    private val store = ClipboardStore(context, state)
    private val dispatcher = MessageDispatcher(state, clipboard, store, cloud)
    private val island = IslandNotifier(context)
    private val commandExecutor = Executors.newSingleThreadScheduledExecutor()
    private val sseExecutor = Executors.newSingleThreadExecutor()
    private val mainHandler = Handler(Looper.getMainLooper())
    private val listeners = CopyOnWriteArraySet<(NativeMessage) -> Unit>()
    private val sseGeneration = AtomicInteger()

    @Volatile
    private var engineStarted = false
    private var pendingClipboardRead: ScheduledFuture<*>? = null
    private var pendingUploadRetry: ScheduledFuture<*>? = null

    private val clipboardListener = ClipboardManager.OnPrimaryClipChangedListener {
        pendingClipboardRead?.cancel(false)
        pendingClipboardRead = commandExecutor.schedule({
            runCatching { dispatcher.handleLocalClipboardChanged() }
                .onSuccess { messages ->
                    messages.forEach(::emit)
                }
                .onFailure { emit(NativeMessage.connection("error", it.message ?: "剪切板同步失败")) }
        }, 400, TimeUnit.MILLISECONDS)
    }

    fun startService() {
        if (!state.backgroundEnabled) return
        val intent = Intent(context, MoreClipboardService::class.java)
        context.startService(intent)
    }

    fun setBackgroundEnabled(enabled: Boolean) {
        state.backgroundEnabled = enabled
        if (enabled) {
            startService()
        } else {
            stopEngine()
            context.stopService(Intent(context, MoreClipboardService::class.java))
            island.cancel()
        }
    }

    @Synchronized
    fun startEngine() {
        if (engineStarted) return
        engineStarted = true
        clipboard.addListener(clipboardListener)
        pendingUploadRetry = commandExecutor.scheduleWithFixedDelay({
            runCatching { dispatcher.flushPendingUploads() }
                .onSuccess { messages ->
                    messages.forEach(::emit)
                }
        }, 5, 30, TimeUnit.SECONDS)
        restartSse()
    }

    @Synchronized
    fun stopEngine() {
        if (!engineStarted) return
        engineStarted = false
        clipboard.removeListener(clipboardListener)
        pendingUploadRetry?.cancel(false)
        pendingUploadRetry = null
        sseGeneration.incrementAndGet()
        cloud.closeEventStream()
    }

    fun initialMessages(callback: (Result<List<NativeMessage>>) -> Unit) {
        commandExecutor.execute {
            val result = runCatching { dispatcher.initialMessages() }
            mainHandler.post { callback(result) }
        }
    }

    fun handle(message: NativeMessage, callback: ((Result<List<NativeMessage>>) -> Unit)? = null) {
        commandExecutor.execute {
            val result = runCatching { dispatcher.handle(message) }
            if (callback == null) result.getOrNull()?.forEach(::emit)
            if ((message.domain == "auth" && message.action in setOf("login", "register", "logout")) ||
                (message.domain == "settings" && message.action == "set_server")
            ) {
                restartSse()
            }
            callback?.let { target -> mainHandler.post { target(result) } }
        }
    }

    fun addListener(listener: (NativeMessage) -> Unit) {
        listeners += listener
    }

    fun removeListener(listener: (NativeMessage) -> Unit) {
        listeners -= listener
    }

    fun latestCloudHash(): String? = state.lastCloudHash

    fun isListening(): Boolean = engineStarted

    fun ignoreLatestCloudNotification() {
        state.lastCloudHash?.let { state.ignoredCloudNotificationHash = it }
        island.cancel()
    }

    private fun restartSse() {
        val generation = sseGeneration.incrementAndGet()
        cloud.closeEventStream()
        if (!engineStarted || state.session == null) return
        sseExecutor.execute { runSseLoop(generation) }
    }

    private fun runSseLoop(generation: Int) {
        var failures = 0
        while (engineStarted && generation == sseGeneration.get()) {
            try {
                val (baseUrl, session) = dispatcher.sessionForSse()
                emit(NativeMessage.connection(if (failures == 0) "connected" else "reconnecting"))
                commandExecutor.submit<List<NativeMessage>> { dispatcher.reconcile() }
                    .get()
                    .forEach(::emit)
                cloud.streamEvents(baseUrl, session.accessToken) { event ->
                    if (generation != sseGeneration.get()) return@streamEvents
                    commandExecutor.execute {
                        runCatching { dispatcher.handleCloudEvent(event) }
                            .onSuccess { messages ->
                                messages.forEach(::emit)
                                if (state.notifyCloudUpdatesEnabled &&
                                    event.optString("type").startsWith("clipboard_")
                                ) {
                                    val remote = messages.firstOrNull {
                                        it.domain == "clipboard" && it.action == "cloud_updated"
                                    } ?: dispatcher.remoteClipboardNotification(event)
                                    remote
                                        ?.takeIf(::shouldNotifyCloudClipboard)
                                        ?.let {
                                            island.showRemoteClipboard(
                                                it.payload,
                                                useIsland = state.useIslandNotificationEnabled,
                                            )
                                        }
                                }
                            }
                            .onFailure {
                                emit(NativeMessage.connection("error", it.message ?: "云端事件处理失败"))
                            }
                    }
                }
                failures = 0
            } catch (error: Throwable) {
                if (!engineStarted || generation != sseGeneration.get()) break
                failures++
                emit(NativeMessage.connection("reconnecting", error.message))
                val baseDelay = min(60_000L, 1_000L shl min(failures - 1, 6))
                try {
                    Thread.sleep(baseDelay + Random.nextLong(0, 750))
                } catch (_: InterruptedException) {
                    break
                }
            }
        }
    }

    private fun emit(message: NativeMessage) {
        mainHandler.post { listeners.forEach { it(message) } }
    }

    private fun shouldNotifyCloudClipboard(message: NativeMessage): Boolean {
        val hash = message.payload["content_hash"] as? String ?: return true
        return state.ignoredCloudNotificationHash != hash
    }

    companion object {
        @Volatile
        private var instance: AndroidDaemon? = null

        fun get(context: Context): AndroidDaemon = instance ?: synchronized(this) {
            instance ?: AndroidDaemon(context.applicationContext).also { instance = it }
        }
    }
}
