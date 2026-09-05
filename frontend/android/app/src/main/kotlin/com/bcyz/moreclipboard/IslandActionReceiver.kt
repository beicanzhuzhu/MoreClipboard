package com.bcyz.moreclipboard

import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent

class IslandActionReceiver : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent) {
        val daemon = AndroidDaemon.get(context)
        when (intent.action) {
            ACTION_COPY_LATEST -> {
                val hash = daemon.latestCloudHash() ?: return
                daemon.handle(NativeMessage(
                    "clipboard",
                    "apply_cloud_to_local",
                    mapOf("content_hash" to hash),
                ))
                daemon.ignoreLatestCloudNotification()
            }
            ACTION_IGNORE_LATEST -> daemon.ignoreLatestCloudNotification()
        }
    }

    companion object {
        const val ACTION_COPY_LATEST = "com.bcyz.moreclipboard.action.COPY_LATEST"
        const val ACTION_IGNORE_LATEST = "com.bcyz.moreclipboard.action.IGNORE_LATEST"
    }
}
