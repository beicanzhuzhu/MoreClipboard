package com.bcyz.moreclipboard

import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent

class IslandActionReceiver : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent) {
        if (intent.action != ACTION_COPY_LATEST) return
        val daemon = AndroidDaemon.get(context)
        daemon.startService()
        val hash = daemon.latestCloudHash() ?: return
        daemon.handle(NativeMessage(
            "clipboard",
            "apply_cloud_to_local",
            mapOf("content_hash" to hash),
        ))
    }

    companion object {
        const val ACTION_COPY_LATEST = "com.bcyz.moreclipboard.action.COPY_LATEST"
    }
}
