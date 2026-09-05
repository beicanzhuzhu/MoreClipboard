package com.bcyz.moreclipboard

import android.content.Context
import android.os.Build
import android.security.keystore.KeyGenParameterSpec
import android.security.keystore.KeyProperties
import android.util.Base64
import org.json.JSONObject
import java.security.KeyStore
import java.util.UUID
import javax.crypto.Cipher
import javax.crypto.KeyGenerator
import javax.crypto.SecretKey
import javax.crypto.spec.GCMParameterSpec

class AndroidStateStore(context: Context) {
    private val prefs = context.getSharedPreferences("more_clipboard_native", Context.MODE_PRIVATE)

    init {
        migrateLegacySession(context)
    }

    var baseUrl: String
        get() = prefs.getString(KEY_BASE_URL, DEFAULT_BASE_URL) ?: DEFAULT_BASE_URL
        set(value) { prefs.edit().putString(KEY_BASE_URL, value.trimEnd('/')).apply() }

    val deviceId: String
        get() {
            prefs.getString(KEY_DEVICE_ID, null)?.let { return it }
            val value = "kotlin-android-${UUID.randomUUID()}"
            prefs.edit().putString(KEY_DEVICE_ID, value).commit()
            return value
        }

    var session: CloudSession?
        get() = prefs.getString(KEY_SESSION, null)?.let {
            runCatching { CloudSession.fromStorage(JSONObject(decrypt(it))) }.getOrNull()
        }
        set(value) {
            val editor = prefs.edit()
            if (value == null) editor.remove(KEY_SESSION)
            else editor.putString(KEY_SESSION, encrypt(value.toJson().toString()))
            editor.apply()
        }

    var lastCloudHash: String?
        get() = prefs.getString(KEY_LAST_CLOUD_HASH, null)
        set(value) {
            val editor = prefs.edit()
            if (value == null) editor.remove(KEY_LAST_CLOUD_HASH)
            else editor.putString(KEY_LAST_CLOUD_HASH, value)
            editor.apply()
        }

    var ignoredCloudNotificationHash: String?
        get() = prefs.getString(KEY_IGNORED_CLOUD_NOTIFICATION_HASH, null)
        set(value) {
            val editor = prefs.edit()
            if (value == null) editor.remove(KEY_IGNORED_CLOUD_NOTIFICATION_HASH)
            else editor.putString(KEY_IGNORED_CLOUD_NOTIFICATION_HASH, value)
            editor.apply()
        }

    var lastLocalHash: String?
        get() = prefs.getString(KEY_LAST_LOCAL_HASH, null)
        set(value) { prefs.edit().putString(KEY_LAST_LOCAL_HASH, value).apply() }

    var lastAppliedRemoteHash: String?
        get() = prefs.getString(KEY_LAST_APPLIED_HASH, null)
        set(value) { prefs.edit().putString(KEY_LAST_APPLIED_HASH, value).apply() }

    var lastAppliedRemoteAt: Long
        get() = prefs.getLong(KEY_LAST_APPLIED_AT, 0)
        set(value) { prefs.edit().putLong(KEY_LAST_APPLIED_AT, value).apply() }

    var backgroundEnabled: Boolean
        get() = prefs.getBoolean(KEY_BACKGROUND_ENABLED, true)
        set(value) { prefs.edit().putBoolean(KEY_BACKGROUND_ENABLED, value).apply() }

    var syncCloudToLocalEnabled: Boolean
        get() = prefs.getBoolean(KEY_SYNC_CLOUD_TO_LOCAL_ENABLED, false)
        set(value) { prefs.edit().putBoolean(KEY_SYNC_CLOUD_TO_LOCAL_ENABLED, value).apply() }

    var syncLocalToCloudEnabled: Boolean
        get() = prefs.getBoolean(KEY_SYNC_LOCAL_TO_CLOUD_ENABLED, true)
        set(value) { prefs.edit().putBoolean(KEY_SYNC_LOCAL_TO_CLOUD_ENABLED, value).apply() }

    var notifyCloudUpdatesEnabled: Boolean
        get() = prefs.getBoolean(KEY_NOTIFY_CLOUD_UPDATES_ENABLED, true)
        set(value) { prefs.edit().putBoolean(KEY_NOTIFY_CLOUD_UPDATES_ENABLED, value).apply() }

    var useIslandNotificationEnabled: Boolean
        get() = prefs.getBoolean(KEY_USE_ISLAND_NOTIFICATION_ENABLED, true)
        set(value) { prefs.edit().putBoolean(KEY_USE_ISLAND_NOTIFICATION_ENABLED, value).apply() }

    companion object {
        const val DEFAULT_BASE_URL = "http://127.0.0.1:3100/api/v1"
        private const val KEY_BASE_URL = "cloud_base_url"
        private const val KEY_DEVICE_ID = "device_id"
        private const val KEY_SESSION = "cloud_session"
        private const val KEY_LAST_CLOUD_HASH = "last_cloud_item_hash"
        private const val KEY_IGNORED_CLOUD_NOTIFICATION_HASH = "ignored_cloud_notification_hash"
        private const val KEY_LAST_LOCAL_HASH = "last_local_hash"
        private const val KEY_LAST_APPLIED_HASH = "last_applied_remote_hash"
        private const val KEY_LAST_APPLIED_AT = "last_applied_remote_at"
        private const val KEY_BACKGROUND_ENABLED = "background_enabled"
        private const val KEY_SYNC_CLOUD_TO_LOCAL_ENABLED = "sync_cloud_to_local_enabled"
        private const val KEY_SYNC_LOCAL_TO_CLOUD_ENABLED = "sync_local_to_cloud_enabled"
        private const val KEY_NOTIFY_CLOUD_UPDATES_ENABLED = "notify_cloud_updates_enabled"
        private const val KEY_USE_ISLAND_NOTIFICATION_ENABLED = "use_island_notification_enabled"
        private const val KEY_ALIAS = "more_clipboard_session_key"
    }

    private fun migrateLegacySession(context: Context) {
        if (prefs.contains(KEY_SESSION)) return
        val legacyPrefs = context.getSharedPreferences("more_clipboard", Context.MODE_PRIVATE)
        val legacy = legacyPrefs.getString("session", null) ?: return
        runCatching {
            val root = JSONObject(legacy)
            root.optString("base_url").takeIf { it.isNotBlank() }?.let { baseUrl = it }
            root.optString("device_id").takeIf { it.isNotBlank() }?.let {
                prefs.edit().putString(KEY_DEVICE_ID, it).apply()
            }
            val rawSession = root.getJSONObject("session")
            val expiresAt = parseLegacyExpiry(rawSession.optString("expires_at"))
            val migrated = CloudSession(
                accessToken = rawSession.getString("access_token"),
                refreshToken = rawSession.getString("refresh_token"),
                expiresIn = 0,
                expiresAt = expiresAt,
                user = CloudUser.fromJson(rawSession.getJSONObject("user")),
            )
            session = migrated
            legacyPrefs.edit().remove("session").apply()
        }
    }

    private fun parseLegacyExpiry(value: String): Long {
        val patterns = listOf("yyyy-MM-dd'T'HH:mm:ss.SSSXXX", "yyyy-MM-dd'T'HH:mm:ssXXX")
        for (pattern in patterns) {
            try {
                return (java.text.SimpleDateFormat(pattern, java.util.Locale.US)
                    .parse(value)?.time ?: 0) / 1000
            } catch (_: Exception) {
                // Try the next RFC 3339 variant.
            }
        }
        return 0
    }

    private fun encrypt(raw: String): String {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.M) return raw
        return runCatching {
            val cipher = Cipher.getInstance("AES/GCM/NoPadding")
            cipher.init(Cipher.ENCRYPT_MODE, secretKey())
            val encrypted = cipher.doFinal(raw.toByteArray(Charsets.UTF_8))
            val combined = cipher.iv + encrypted
            "v1:" + Base64.encodeToString(combined, Base64.NO_WRAP)
        }.getOrDefault(raw)
    }

    private fun decrypt(stored: String): String {
        if (!stored.startsWith("v1:")) return stored
        check(Build.VERSION.SDK_INT >= Build.VERSION_CODES.M) { "encrypted session is unavailable" }
        val combined = Base64.decode(stored.removePrefix("v1:"), Base64.NO_WRAP)
        check(combined.size > 12) { "encrypted session is damaged" }
        val cipher = Cipher.getInstance("AES/GCM/NoPadding")
        cipher.init(
            Cipher.DECRYPT_MODE,
            secretKey(),
            GCMParameterSpec(128, combined.copyOfRange(0, 12)),
        )
        return String(cipher.doFinal(combined.copyOfRange(12, combined.size)), Charsets.UTF_8)
    }

    private fun secretKey(): SecretKey {
        val keyStore = KeyStore.getInstance("AndroidKeyStore").apply { load(null) }
        (keyStore.getKey(KEY_ALIAS, null) as? SecretKey)?.let { return it }
        val generator = KeyGenerator.getInstance(KeyProperties.KEY_ALGORITHM_AES, "AndroidKeyStore")
        generator.init(
            KeyGenParameterSpec.Builder(
                KEY_ALIAS,
                KeyProperties.PURPOSE_ENCRYPT or KeyProperties.PURPOSE_DECRYPT,
            )
                .setBlockModes(KeyProperties.BLOCK_MODE_GCM)
                .setEncryptionPaddings(KeyProperties.ENCRYPTION_PADDING_NONE)
                .build(),
        )
        return generator.generateKey()
    }
}
