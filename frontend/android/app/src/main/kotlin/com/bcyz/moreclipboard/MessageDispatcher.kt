package com.bcyz.moreclipboard

import org.json.JSONObject
import java.nio.charset.StandardCharsets

class MessageDispatcher(
    private val state: AndroidStateStore,
    private val clipboard: ClipboardGateway,
    private val store: ClipboardStore,
    private val cloud: CloudClient,
) {
    fun initialMessages(): List<NativeMessage> {
        val local = runCatching { clipboard.read() }.getOrElse {
            return listOf(errorMessage(it), authStatus(), settingsMessage())
        }
        return listOf(localMessage(local), authStatus(), settingsMessage())
    }

    fun handle(message: NativeMessage): List<NativeMessage> = try {
        when (message.domain to message.action) {
            "clipboard" to "sync_local" -> listOf(localMessage(clipboard.read()))
            "clipboard" to "sync_cloud" -> cloudRefreshMessages()
            "clipboard" to "upload_local_to_cloud" -> listOfNotNull(uploadLocalToCloud())
            "clipboard" to "apply_cloud_to_local" -> listOf(
                applyCloudToLocal(requiredString(message.payload, "content_hash")),
            )
            "clipboard" to "set_local" -> {
                val local = clipboard.withHash(LocalClipboard(mapOf(
                    "content_type" to "text",
                    "value" to (message.payload["value"] as? String ?: ""),
                )))
                markRemoteWrite(local.contentHash)
                clipboard.write(local)
                store.persistIfChanged(local)
                listOf(localMessage(local))
            }
            "clipboard" to "query_history" -> listOf(historyMessage(
                (message.payload["limit"] as? Number)?.toInt() ?: 20,
            ))
            "clipboard" to "fetch_history_image" -> listOf(historyImageMessage(
                requiredLong(message.payload, "id"),
            ))
            "auth" to "status" -> listOf(authStatus())
            "auth" to "login" -> listOf(login(message.payload))
            "auth" to "register" -> listOf(register(message.payload))
            "auth" to "logout" -> listOf(logout())
            "settings" to "set_server" -> {
                state.baseUrl = requiredString(message.payload, "base_url")
                listOf(
                    settingsMessage(),
                    authStatus(),
                )
            }
            "settings" to "status" -> listOf(settingsMessage())
            "settings" to "set_sync_settings" -> listOf(updateSyncSettings(message.payload))
            "social" to "refresh" -> listOf(socialState())
            "social" to "search_users" -> listOf(searchUsers(message.payload))
            "social" to "add_friend" -> listOf(addFriend(message.payload))
            "social" to "accept_friend" -> listOf(acceptFriend(message.payload))
            "social" to "reject_friend" -> listOf(rejectFriend(message.payload))
            "social" to "share_clipboard" -> listOf(shareClipboard(message.payload))
            "social" to "accept_share" -> acceptShare(message.payload)
            "social" to "reject_share" -> listOf(rejectShare(message.payload))
            else -> listOf(errorMessage("unsupported message: ${message.domain}/${message.action}"))
        }
    } catch (error: Throwable) {
        listOf(failureMessage(message, error))
    }

    fun handleLocalClipboardChanged(): List<NativeMessage> {
        val local = clipboard.read()
        if (isRecentRemoteWrite(local.contentHash)) {
            store.persistIfChanged(local)
            return listOf(localMessage(local))
        }
        val changed = store.persistIfChanged(local) != null
        if (!changed || local.contentType == "empty") return emptyList()
        if (!state.syncLocalToCloudEnabled) return listOf(localMessage(local))
        store.enqueueUpload(local)
        val messages = mutableListOf(localMessage(local))
        if (state.session != null) {
            runCatching { uploadLocal(local) }
                .onSuccess {
                    store.completeUpload(local.contentHash)
                    it?.let(messages::add)
                }
        }
        return messages
    }

    fun flushPendingUploads(): List<NativeMessage> {
        if (state.session == null || !state.syncLocalToCloudEnabled) return emptyList()
        val messages = mutableListOf<NativeMessage>()
        for (local in store.pendingUploads()) {
            val uploaded = runCatching { uploadLocal(local) }.getOrElse { break }
            store.completeUpload(local.contentHash)
            uploaded?.let(messages::add)
        }
        return messages
    }

    fun reconcile(): List<NativeMessage> {
        if (state.session == null) return emptyList()
        return flushPendingUploads() + cloudRefreshMessages().withCloudAutoApply()
    }

    fun handleCloudEvent(event: JSONObject): List<NativeMessage> {
        val type = event.optString("type")
        if (isLocalClipboardSource(event)) return emptyList()
        return when (type) {
            "clipboard_updated", "clipboard_deleted" -> cloudRefreshMessages().withCloudAutoApply()
            "share_received", "share_responded",
            "friend_request_received", "friendship_responded" -> listOf(socialState())
            else -> emptyList()
        }
    }

    fun remoteClipboardNotification(event: JSONObject): NativeMessage? {
        if (event.optString("type") != "clipboard_updated" || isLocalClipboardSource(event)) {
            return null
        }
        val (base, session) = freshSession()
        val item = cloud.current(base, session.accessToken) ?: return null
        return cloudItemMessage(base, session.accessToken, item)
    }

    fun sessionForSse(): Pair<String, CloudSession> = freshSession()

    private fun login(payload: Map<String, Any?>): NativeMessage {
        payload["base_url"]?.toString()?.trim()?.takeIf(String::isNotEmpty)?.let { state.baseUrl = it }
        val session = cloud.login(
            state.baseUrl,
            requiredString(payload, "username"),
            requiredString(payload, "password"),
            state.deviceId,
        )
        state.session = session
        state.lastCloudHash = null
        return authStatus("已登录: ${session.user.username}")
    }

    private fun register(payload: Map<String, Any?>): NativeMessage {
        payload["base_url"]?.toString()?.trim()?.takeIf(String::isNotEmpty)?.let { state.baseUrl = it }
        val username = requiredString(payload, "username")
        val password = requiredString(payload, "password")
        cloud.register(state.baseUrl, username, password)
        val session = cloud.login(state.baseUrl, username, password, state.deviceId)
        state.session = session
        state.lastCloudHash = null
        return authStatus("已注册并登录: $username")
    }

    private fun logout(): NativeMessage {
        state.session?.let { session ->
            runCatching { cloud.logout(state.baseUrl, session.accessToken, session.refreshToken) }
        }
        state.session = null
        state.lastCloudHash = null
        cloud.closeEventStream()
        return authStatus("已退出")
    }

    private fun authStatus(message: String? = null): NativeMessage {
        val session = state.session
        return NativeMessage("auth", "auth_updated", buildMap {
            put("authenticated", session != null)
            put("base_url", state.baseUrl)
            session?.let { put("user", it.user.toMap()) }
            message?.let { put("message", it) }
        })
    }

    private fun settingsMessage(): NativeMessage = NativeMessage(
        "settings",
        "settings_updated",
        mapOf(
            "base_url" to state.baseUrl,
            "sync_cloud_to_local_enabled" to state.syncCloudToLocalEnabled,
            "sync_local_to_cloud_enabled" to state.syncLocalToCloudEnabled,
            "notify_cloud_updates_enabled" to state.notifyCloudUpdatesEnabled,
        ),
    )

    private fun updateSyncSettings(payload: Map<String, Any?>): NativeMessage {
        payload["sync_cloud_to_local_enabled"]?.let {
            state.syncCloudToLocalEnabled = it == true
        }
        payload["sync_local_to_cloud_enabled"]?.let {
            state.syncLocalToCloudEnabled = it == true
        }
        payload["notify_cloud_updates_enabled"]?.let {
            state.notifyCloudUpdatesEnabled = it == true
        }
        return settingsMessage()
    }

    private fun freshSession(): Pair<String, CloudSession> {
        var session = state.session ?: error("请先在用户页登录云端账号")
        val now = System.currentTimeMillis() / 1000
        if (session.expiresAt <= now + 60) {
            session = cloud.refresh(state.baseUrl, session.refreshToken)
            state.session = session
        }
        return state.baseUrl to session
    }

    private fun cloudRefreshMessages(): List<NativeMessage> {
        val messages = mutableListOf<NativeMessage>()
        runCatching { syncCurrent() }
            .onSuccess { it?.let(messages::add) }
            .onFailure { messages += cloudMessage(mapOf(
                "content_type" to "text",
                "value" to "云端同步失败: ${cleanError(it)}",
            )) }
        runCatching { historyMessage(100) }
            .onSuccess(messages::add)
            .onFailure { messages += NativeMessage("clipboard", "history_updated", mapOf(
                "records" to emptyList<Any>(),
                "error" to "历史记录加载失败: ${cleanError(it)}",
            )) }
        return messages
    }

    private fun syncCurrent(): NativeMessage? {
        val (base, session) = freshSession()
        val item = cloud.current(base, session.accessToken)
            ?: run {
                state.lastCloudHash = null
                return cloudMessage(mapOf("content_type" to "empty", "value" to ""))
            }
        if (state.lastCloudHash == item.stableHash) return null
        return cloudItemMessage(base, session.accessToken, item).also {
            state.lastCloudHash = item.stableHash
        }
    }

    private fun isLocalClipboardSource(event: JSONObject): Boolean {
        val payload = event.optJSONObject("payload")
        val sourceDeviceId = payload?.optString("source_device_id").orEmpty()
        return sourceDeviceId == state.deviceId || sourceDeviceId.endsWith(":${state.deviceId}")
    }

    private fun uploadLocalToCloud(): NativeMessage? {
        val local = clipboard.read()
        if (local.contentType == "empty") error("本地剪切板为空")
        store.persistIfChanged(local)
        return uploadLocal(local)
    }

    private fun uploadLocal(local: LocalClipboard): NativeMessage? {
        val (base, session) = freshSession()
        val item = when (local.contentType) {
            "text" -> cloud.setCurrentText(
                base,
                session.accessToken,
                requiredString(local.payload, "value"),
            )
            "image", "binary" -> cloud.uploadCurrentBytes(
                base,
                session.accessToken,
                local.contentType,
                local.payload["filename"] as? String,
                local.payload["value"] as? String,
                local.binaryData ?: error("本地${local.contentType}剪切板为空"),
            )
            "file" -> {
                val uris = local.payload["uris"] as? List<*> ?: emptyList<Any>()
                if (uris.size != 1 || local.binaryData == null) return null
                cloud.uploadCurrentBytes(
                    base,
                    session.accessToken,
                    "file",
                    local.payload["filename"] as? String,
                    local.payload["value"] as? String,
                    local.binaryData,
                )
            }
            else -> error("暂不支持上传的剪切板类型: ${local.contentType}")
        }
        state.lastCloudHash = item.stableHash
        return cloudItemMessage(base, session.accessToken, item)
    }

    private fun applyCloudToLocal(hash: String): NativeMessage {
        store.loadByHash(hash)?.let { cached ->
            markRemoteWrite(hash)
            clipboard.write(cached)
            return localMessage(cached)
        }

        val (base, session) = freshSession()
        val item = cloud.current(base, session.accessToken)?.takeIf { it.stableHash == hash }
            ?: cloud.history(base, session.accessToken).firstOrNull { it.stableHash == hash }
            ?: error("云端未找到 hash=$hash 的剪切板对象")
        val bytes = cloud.download(base, session.accessToken, "/clipboard/items/${item.id}/content")
        val local = if (item.contentType == "text") {
            val text = String(bytes, StandardCharsets.UTF_8)
            if (text.isEmpty()) error("云端文本为空，拒绝覆盖本地剪切板")
            clipboard.withHash(LocalClipboard(mapOf(
                "id" to item.id,
                "content_hash" to item.stableHash,
                "content_type" to "text",
                "value" to text,
                "size" to bytes.size,
                "created_at" to item.createdAt,
            )))
        } else {
            clipboard.withHash(LocalClipboard(mapOf(
                "id" to item.id,
                "content_hash" to item.stableHash,
                "content_type" to item.contentType,
                "filename" to item.filename,
                "value" to (item.summary ?: "[${item.contentType} bytes=${bytes.size}]"),
                "size" to bytes.size,
                "created_at" to item.createdAt,
            ), bytes))
        }
        markRemoteWrite(local.contentHash)
        clipboard.write(local)
        store.persistIfChanged(local)
        return localMessage(local)
    }

    private fun List<NativeMessage>.withCloudAutoApply(): List<NativeMessage> {
        if (!state.syncCloudToLocalEnabled) return this
        val cloud = firstOrNull {
            it.domain == "clipboard" && it.action == "cloud_updated"
        } ?: return this
        val hash = cloud.payload["content_hash"] as? String ?: return this
        return this + applyCloudToLocal(hash)
    }

    private fun historyMessage(limit: Int): NativeMessage {
        val records = if (state.session != null) {
            val (base, session) = freshSession()
            cloud.history(base, session.accessToken).map(CloudItem::historyMap)
        } else {
            store.recent(limit)
        }
        return NativeMessage("clipboard", "history_updated", mapOf("records" to records))
    }

    private fun historyImageMessage(id: Long): NativeMessage {
        val bytes = if (state.session != null) {
            val (base, session) = freshSession()
            cloud.download(base, session.accessToken, "/clipboard/items/$id/thumbnail")
        } else {
            store.historyBinary(id) ?: error("history image not found: $id")
        }
        return NativeMessage(
            "clipboard",
            "history_image_loaded",
            mapOf("id" to id, "content_type" to "image", "size" to bytes.size),
            bytes,
        )
    }

    private fun searchUsers(payload: Map<String, Any?>): NativeMessage {
        val query = payload["query"]?.toString()?.trim().orEmpty()
        if (query.isEmpty()) return socialState(emptyList(), "请输入用户名后搜索")
        val (base, session) = freshSession()
        return socialState(cloud.searchUsers(base, session.accessToken, query))
    }

    private fun addFriend(payload: Map<String, Any?>): NativeMessage {
        val (base, session) = freshSession()
        cloud.socialPost(base, session.accessToken, "/friends", mapOf(
            "target_user_id" to requiredLong(payload, "target_user_id"),
            "message" to payload["message"],
        ))
        return socialState(message = "好友请求已发送")
    }

    private fun acceptFriend(payload: Map<String, Any?>): NativeMessage {
        val (base, session) = freshSession()
        cloud.socialPost(base, session.accessToken, "/friends/${requiredLong(payload, "friendship_id")}/accept")
        return socialState(message = "已接受好友请求")
    }

    private fun rejectFriend(payload: Map<String, Any?>): NativeMessage {
        val (base, session) = freshSession()
        cloud.socialPost(base, session.accessToken, "/friends/${requiredLong(payload, "friendship_id")}/reject")
        return socialState(message = "已拒绝好友请求")
    }

    private fun shareClipboard(payload: Map<String, Any?>): NativeMessage {
        val (base, session) = freshSession()
        cloud.socialPost(base, session.accessToken, "/shares", mapOf(
            "item_id" to requiredLong(payload, "item_id"),
            "target_user_id" to requiredLong(payload, "target_user_id"),
            "message" to payload["message"],
        ))
        return socialState(message = "剪切板记录已分享")
    }

    private fun acceptShare(payload: Map<String, Any?>): List<NativeMessage> {
        val (base, session) = freshSession()
        cloud.socialPost(base, session.accessToken, "/shares/${requiredLong(payload, "share_id")}/accept")
        return buildList {
            add(socialState(message = "已接收分享，记录已复制到你的云端剪切板"))
            addAll(cloudRefreshMessages())
        }
    }

    private fun rejectShare(payload: Map<String, Any?>): NativeMessage {
        val (base, session) = freshSession()
        cloud.socialPost(base, session.accessToken, "/shares/${requiredLong(payload, "share_id")}/reject")
        return socialState(message = "已拒绝分享")
    }

    private fun socialState(
        searchResults: List<Any?>? = null,
        message: String? = null,
    ): NativeMessage {
        val (base, session) = freshSession()
        val token = session.accessToken
        return NativeMessage("social", "social_updated", buildMap {
            put("friends", cloud.socialGet(base, token, "/friends", "friends"))
            put("incoming_friend_requests", cloud.socialGet(base, token, "/friends/incoming", "friendships"))
            put("outgoing_friend_requests", cloud.socialGet(base, token, "/friends/outgoing", "friendships"))
            put("incoming_shares", cloud.socialGet(base, token, "/shares/incoming", "shares"))
            put("outgoing_shares", cloud.socialGet(base, token, "/shares/outgoing", "shares"))
            searchResults?.let { put("search_results", it) }
            message?.let { put("message", it) }
        })
    }

    private fun cloudItemMessage(base: String, token: String, item: CloudItem): NativeMessage =
        when (item.contentType) {
            "text" -> cloudMessage(mapOf(
                "id" to item.id,
                "content_hash" to item.stableHash,
                "content_type" to "text",
                "value" to (item.previewText ?: item.summary ?: ""),
                "summary" to item.summary,
                "size" to item.byteSize,
                "created_at" to item.createdAt,
            ))
            "image" -> {
                val bytes = cloud.download(base, token, "/clipboard/items/${item.id}/thumbnail")
                NativeMessage("clipboard", "cloud_updated", mapOf(
                    "id" to item.id,
                    "content_hash" to item.stableHash,
                    "content_type" to "image",
                    "filename" to item.filename,
                    "value" to (item.summary ?: "[image thumbnail bytes=${bytes.size}]"),
                    "size" to item.byteSize,
                    "thumbnail_size" to bytes.size,
                    "created_at" to item.createdAt,
                ), bytes)
            }
            "file", "binary" -> cloudMessage(mapOf(
                "id" to item.id,
                "content_hash" to item.stableHash,
                "content_type" to item.contentType,
                "filename" to item.filename,
                "value" to (item.summary ?: item.filename ?: "[${item.byteSize} bytes]"),
                "size" to item.byteSize,
                "created_at" to item.createdAt,
            ))
            else -> error("未知云端剪切板类型: ${item.contentType}")
        }

    private fun localMessage(local: LocalClipboard) = NativeMessage(
        "clipboard", "local_updated", local.payload, local.binaryData,
    )

    private fun cloudMessage(payload: Map<String, Any?>) = NativeMessage(
        "clipboard", "cloud_updated", payload,
    )

    private fun failureMessage(request: NativeMessage, error: Throwable): NativeMessage {
        val text = cleanError(error)
        return when (request.domain) {
            "auth" -> {
                state.session = null
                state.lastCloudHash = null
                cloud.closeEventStream()
                authStatus("认证失败: $text")
            }
            "clipboard" -> when (request.action) {
                "query_history" -> NativeMessage("clipboard", "history_updated", mapOf(
                    "records" to emptyList<Any>(), "error" to "历史记录加载失败: $text",
                ))
                "fetch_history_image" -> NativeMessage("clipboard", "history_image_loaded", mapOf(
                    "id" to ((request.payload["id"] as? Number)?.toLong() ?: 0L),
                    "content_type" to "image", "value" to "图片加载失败: $text", "size" to 0,
                ))
                "upload_local_to_cloud" -> cloudMessage(mapOf(
                    "content_type" to "text", "value" to "上传失败: $text",
                ))
                else -> errorMessage(text)
            }
            "social" -> NativeMessage("social", "social_updated", mapOf(
                "message" to "好友/分享操作失败: $text",
            ))
            else -> errorMessage(text)
        }
    }

    private fun errorMessage(error: Throwable) = errorMessage(cleanError(error))
    private fun errorMessage(message: String) = NativeMessage.connection("error", message)

    private fun markRemoteWrite(hash: String) {
        state.lastAppliedRemoteHash = hash
        state.lastAppliedRemoteAt = System.currentTimeMillis()
    }

    private fun isRecentRemoteWrite(hash: String): Boolean =
        hash.isNotEmpty() && hash == state.lastAppliedRemoteHash &&
            System.currentTimeMillis() - state.lastAppliedRemoteAt < 10_000

    private fun requiredString(payload: Map<String, Any?>, key: String): String =
        payload[key]?.toString()?.trim()?.takeIf(String::isNotEmpty)
            ?: error("missing field: $key")

    private fun requiredLong(payload: Map<String, Any?>, key: String): Long =
        (payload[key] as? Number)?.toLong()?.takeIf { it > 0 }
            ?: error("missing field: $key")

    private fun cleanError(error: Throwable): String = error.message ?: error.javaClass.simpleName
}
