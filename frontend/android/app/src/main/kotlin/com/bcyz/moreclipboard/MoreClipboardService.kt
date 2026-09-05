package com.bcyz.moreclipboard

import android.app.Service
import android.content.Intent
import android.os.IBinder

class MoreClipboardService : Service() {
    private lateinit var daemon: AndroidDaemon

    override fun onCreate() {
        super.onCreate()
        daemon = AndroidDaemon.get(this)
        daemon.startEngine()
    }

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int = START_STICKY

    override fun onDestroy() {
        daemon.stopEngine()
        super.onDestroy()
    }

    override fun onBind(intent: Intent?): IBinder? = null
}
