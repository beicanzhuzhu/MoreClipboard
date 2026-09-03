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
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            manager.createNotificationChannel(NotificationChannel(
                CHANNEL_ID,
                "剪切板同步提醒",
                NotificationManager.IMPORTANCE_HIGH,
            ).apply { setShowBadge(false) })
        }
    }

    fun showRemoteClipboard(payload: Map<String, Any?>) {
        val type = payload["content_type"] as? String ?: "clipboard"
        val summary = summary(payload)
        post("收到云端剪切板", "$type · $summary", allowCopy = true)
    }

    fun showLocalSynced(payload: Map<String, Any?>) {
        post("剪切板已同步", summary(payload), allowCopy = false)
    }

    private fun post(title: String, content: String, allowCopy: Boolean) {
        val openIntent = PendingIntent.getActivity(
            context,
            3200,
            Intent(context, MainActivity::class.java),
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
        )
        val copyIntent = PendingIntent.getBroadcast(
            context,
            3201,
            Intent(context, IslandActionReceiver::class.java).setAction(IslandActionReceiver.ACTION_COPY_LATEST),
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
            .setCategory(Notification.CATEGORY_MESSAGE)
            .setVisibility(Notification.VISIBILITY_PRIVATE)
            .setOnlyAlertOnce(false)
        if (allowCopy) builder.addAction(android.R.drawable.ic_menu_set_as, "复制到本机", copyIntent)

        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.M) {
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
        notification.extras.putString("miui.focus.param", focusPayload(title, content, allowCopy))
        manager.notify(NOTIFICATION_ID, notification)
    }

    private fun focusPayload(title: String, content: String, allowCopy: Boolean): String {
        val picture = JSONObject().put("type", 1).put("pic", "miui.focus.pic_clipboard")
        val text = JSONObject()
            .put("type", 1)
            .put("picInfo", JSONObject().put("type", 1).put("pic", "miui.focus.pic_clipboard"))
            .put("miui.focus.paramtextInfo", JSONObject()
                .put("frontTitle", title)
                .put("title", "剪切板")
                .put("content", content.take(80))
                .put("useHighLight", true))
        val island = JSONObject()
            .put("islandProperty", 1)
            .put("islandTimeout", 30)
            .put("highlightColor", "#4F7FFF")
            .put("bigIslandArea", JSONObject().put("imageTextInfoLeft", text).put("picInfo", picture))
            .put("smallIslandArea", JSONObject().put("picInfo", picture))
        val param = JSONObject()
            .put("protocol", 1)
            .put("business", "clipboard_sync")
            .put("islandFirstFloat", true)
            .put("enableFloat", true)
            .put("updatable", true)
            .put("timeout", 10)
            .put("ticker", title)
            .put("aodTitle", title)
            .put("param_island", island)
            .put("baseInfo", JSONObject().put("title", title).put("content", content.take(120)).put("type", 2))
        if (allowCopy) param.put("hintInfo", JSONObject()
            .put("type", 1)
            .put("title", "复制")
            .put("actionInfo", JSONObject().put("action", "miui.focus.action_copy")))
        return JSONObject().put("param_v2", param).toString()
    }

    private fun summary(payload: Map<String, Any?>): String {
        val raw = payload["value"]?.toString().orEmpty().replace('\n', ' ')
        return if (raw.isBlank()) payload["filename"]?.toString() ?: "同步完成" else raw.take(80)
    }

    companion object {
        private const val CHANNEL_ID = "more_clipboard_island"
        private const val NOTIFICATION_ID = 3200
    }
}
