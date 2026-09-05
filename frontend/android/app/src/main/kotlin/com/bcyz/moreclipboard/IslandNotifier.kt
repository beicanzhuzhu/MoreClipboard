package com.bcyz.moreclipboard

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.content.Context
import android.content.Intent
import android.graphics.Color
import android.graphics.drawable.Icon
import android.os.Build
import android.os.Bundle
import org.json.JSONObject

class IslandNotifier(private val context: Context) {
    private val manager = context.getSystemService(NotificationManager::class.java)

    init {
        manager.cancel(LEGACY_ISLAND_NOTIFICATION_ID)
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            manager.createNotificationChannel(NotificationChannel(
                CHANNEL_ID,
                "剪切板同步提醒",
                NotificationManager.IMPORTANCE_HIGH,
            ).apply { setShowBadge(false) })
        }
    }

    fun showRemoteClipboard(payload: Map<String, Any?>, useIsland: Boolean) {
        val type = payload["content_type"] as? String ?: "clipboard"
        val summary = summary(payload)
        post("收到云端剪切板", "$type · $summary", allowCopy = true, useIsland = useIsland)
    }

    fun cancel() {
        manager.cancel(NOTIFICATION_ID)
        manager.cancel(LEGACY_ISLAND_NOTIFICATION_ID)
    }

    private fun post(title: String, content: String, allowCopy: Boolean, useIsland: Boolean) {
        manager.notify(NOTIFICATION_ID, buildNotification(title, content, allowCopy, useIsland))
    }

    private fun buildNotification(
        title: String,
        content: String,
        allowCopy: Boolean,
        useIsland: Boolean,
    ): Notification {
        val openIntent = PendingIntent.getActivity(
            context,
            REQUEST_OPEN,
            Intent(context, MainActivity::class.java),
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
        )
        val copyIntent = PendingIntent.getBroadcast(
            context,
            REQUEST_COPY,
            Intent(context, IslandActionReceiver::class.java).setAction(
                IslandActionReceiver.ACTION_COPY_LATEST,
            ),
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
        )
        val ignoreIntent = PendingIntent.getBroadcast(
            context,
            REQUEST_IGNORE,
            Intent(context, IslandActionReceiver::class.java).setAction(
                IslandActionReceiver.ACTION_IGNORE_LATEST,
            ),
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
        )
        val builder = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            Notification.Builder(context, CHANNEL_ID)
        } else {
            @Suppress("DEPRECATION") Notification.Builder(context)
        }
        builder
            .setSmallIcon(android.R.drawable.ic_menu_set_as)
            .setContentTitle(title)
            .setContentText(content.take(160))
            .setContentIntent(openIntent)
            .setAutoCancel(true)
            .setColor(Color.rgb(79, 127, 255))
            .setCategory("progress")
            .setVisibility(Notification.VISIBILITY_PRIVATE)
            .setOnlyAlertOnce(!useIsland)
            .setOngoing(false)
            .setTimeoutAfter(10 * 60 * 1000L)
        if (allowCopy) {
            builder.addAction(android.R.drawable.ic_menu_close_clear_cancel, "忽略", ignoreIntent)
            builder.addAction(android.R.drawable.ic_menu_set_as, "复制到本机", copyIntent)
        }

        if (useIsland && Build.VERSION.SDK_INT >= Build.VERSION_CODES.M) {
            val icon = Icon.createWithResource(context, android.R.drawable.ic_menu_set_as)
            val actions = Bundle().apply {
                putParcelable(
                    "miui.focus.action_open",
                    Notification.Action.Builder(icon, "打开", openIntent).build(),
                )
                if (allowCopy) putParcelable(
                    "miui.focus.action_copy",
                    Notification.Action.Builder(icon, "复制到本机", copyIntent).build(),
                )
            }
            builder.addExtras(Bundle().apply {
                putBundle("miui.focus.actions", actions)
                putBundle("miui.focus.pics", Bundle().apply {
                    putParcelable("miui.focus.pic_clipboard", icon)
                })
            })
        }

        val notification = builder.build()
        if (useIsland) {
            notification.extras.putString(
                "miui.focus.param",
                focusPayload(title, content, allowCopy),
            )
        }
        return notification
    }

    private fun focusPayload(title: String, content: String, allowCopy: Boolean): String {
        val picture = focusIcon()
        val bigIsland = JSONObject()
            .put("imageTextInfoLeft", focusText(title, "剪切板", content.take(80), picture))
            .put("picInfo", picture)
        val island = JSONObject()
            .put("islandProperty", 1)
            .put("islandTimeout", 600)
            .put("highlightColor", "#4F7FFF")
            .put("bigIslandArea", bigIsland)
            .put("smallIslandArea", JSONObject().put("picInfo", picture))
            .put("shareData", JSONObject().put("title", title))
        val param = JSONObject()
            .put("protocol", 1)
            .put("business", "clipboard_sync")
            .put("islandFirstFloat", true)
            .put("enableFloat", true)
            .put("updatable", true)
            .put("filterWhenNoPermission", false)
            .put("reopen", "reopen")
            .put("orderId", "more_clipboard_remote")
            .put("sequence", System.currentTimeMillis())
            .put("timeout", 10)
            .put("ticker", title)
            .put("tickerPic", FOCUS_ICON_KEY)
            .put("aodTitle", title)
            .put("aodPic", FOCUS_ICON_KEY)
            .put("param_island", island)
            .put("baseInfo", JSONObject()
                .put("title", title)
                .put("content", content.take(120))
                .put("colorTitle", "#4F7FFF")
                .put("type", 2))
        if (allowCopy) param.put(
            "hintInfo",
            JSONObject()
                .put("type", 1)
                .put("title", "复制到本机")
                .put("actionInfo", JSONObject().put("action", "miui.focus.action_copy")),
        )
        return JSONObject().put("param_v2", param).toString()
    }

    private fun focusIcon(): JSONObject = JSONObject()
        .put("type", 1)
        .put("pic", FOCUS_ICON_KEY)

    private fun focusText(
        frontTitle: String,
        title: String,
        content: String,
        picture: JSONObject,
    ): JSONObject = JSONObject()
        .put("type", 1)
        .put("picInfo", picture)
        .put("miui.focus.paramtextInfo", JSONObject()
            .put("frontTitle", frontTitle)
            .put("title", title)
            .put("content", content)
            .put("useHighLight", true))

    private fun summary(payload: Map<String, Any?>): String {
        val raw = payload["value"]?.toString().orEmpty().replace('\n', ' ')
        return if (raw.isBlank()) payload["filename"]?.toString() ?: "同步完成" else raw.take(80)
    }

    companion object {
        private const val CHANNEL_ID = "more_clipboard_island"
        const val NOTIFICATION_ID = 3100
        private const val REQUEST_OPEN = 3100
        private const val REQUEST_COPY = 3102
        private const val REQUEST_IGNORE = 3103
        private const val LEGACY_ISLAND_NOTIFICATION_ID = 3200
        private const val FOCUS_ICON_KEY = "miui.focus.pic_clipboard"
    }
}
