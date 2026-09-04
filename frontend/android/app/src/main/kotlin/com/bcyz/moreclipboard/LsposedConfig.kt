package com.bcyz.moreclipboard

import io.github.libxposed.service.XposedService
import io.github.libxposed.service.XposedServiceHelper
import java.util.concurrent.atomic.AtomicBoolean

class LsposedConfig {
    data class Snapshot(
        val moduleActive: Boolean,
        val hookEnabled: Boolean,
        val sharedPreferencesReady: Boolean,
        val frameworkName: String?,
        val frameworkVersion: String?,
        val systemScopeEnabled: Boolean,
    )

    init {
        ServiceConnection.initialize()
    }

    fun snapshot(): Snapshot {
        val service = ServiceConnection.service
        val preferences = service?.let {
            runCatching { it.getRemotePreferences(PREFS_GROUP) }.getOrNull()
        }
        val scope = service?.let { runCatching { it.scope }.getOrDefault(emptyList()) }.orEmpty()
        return Snapshot(
            moduleActive = service != null,
            hookEnabled = preferences?.getBoolean(KEY_HOOK_ENABLED, false) == true,
            sharedPreferencesReady = preferences != null,
            frameworkName = service?.let { runCatching { it.frameworkName }.getOrNull() },
            frameworkVersion = service?.let { runCatching { it.frameworkVersion }.getOrNull() },
            systemScopeEnabled = SYSTEM_SCOPE in scope,
        )
    }

    fun setHookEnabled(enabled: Boolean): Boolean {
        val service = ServiceConnection.service ?: return false
        val preferences = runCatching { service.getRemotePreferences(PREFS_GROUP) }.getOrNull()
            ?: return false
        return preferences.edit().putBoolean(KEY_HOOK_ENABLED, enabled).commit()
    }

    private object ServiceConnection : XposedServiceHelper.OnServiceListener {
        private val initialized = AtomicBoolean(false)

        @Volatile
        var service: XposedService? = null
            private set

        fun initialize() {
            if (initialized.compareAndSet(false, true)) {
                XposedServiceHelper.registerListener(this)
            }
        }

        override fun onServiceBind(service: XposedService) {
            this.service = service
        }

        override fun onServiceDied(service: XposedService) {
            if (this.service === service) this.service = null
        }
    }

    companion object {
        private const val PREFS_GROUP = "clipboard_access"
        private const val KEY_HOOK_ENABLED = "clipboard_background_access"
        private const val SYSTEM_SCOPE = "system"
    }
}
