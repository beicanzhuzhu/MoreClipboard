use std::path::{Path, PathBuf};

use anyhow::{Context, Result, anyhow};
use serde_json::{Value, json};
use tracing::{debug, info, warn};

use crate::clipboard_service::{ClipboardReadResult, ClipboardService};
use crate::clipboard_store::{ClipboardStore, StoredClipboardObject};
use crate::cloud_client::{CloudClient, CloudEvent, CloudItem, CloudSession, UploadMetadata};
use crate::message::Message;
use crate::message_constants::{
    auth_actions, clipboard_actions, domains, settings_actions, social_actions,
};

const DEFAULT_CLOUD_BASE_URL: &str = "http://127.0.0.1:3100/api/v1";
const BASE_URL_KEY: &str = "cloud_base_url";
const SESSION_KEY: &str = "cloud_session";
const SESSION_EXPIRES_AT_KEY: &str = "cloud_session_expires_at";
const DEVICE_ID_KEY: &str = "device_id";
const LAST_CLOUD_ITEM_HASH_KEY: &str = "last_cloud_item_hash";
const SYNC_CLOUD_TO_LOCAL_KEY: &str = "sync_cloud_to_local_enabled";
const SYNC_LOCAL_TO_CLOUD_KEY: &str = "sync_local_to_cloud_enabled";
const NOTIFY_CLOUD_UPDATES_KEY: &str = "notify_cloud_updates_enabled";
const TOKEN_REFRESH_SKEW_SECONDS: i64 = 60;

pub struct Dispatcher {
    clipboard_service: ClipboardService,
    clipboard_store: ClipboardStore,
    cloud_client: CloudClient,
}

impl Dispatcher {
    pub fn new() -> Self {
        Self {
            clipboard_service: ClipboardService::new(),
            clipboard_store: ClipboardStore::new().expect("failed to initialize clipboard store"),
            cloud_client: CloudClient::new(),
        }
    }

    pub async fn initial_messages(&self) -> Vec<Message> {
        let mut messages = Vec::new();
        match self.clipboard_service.read_local() {
            Ok(local) => {
                debug!(
                    "initial local clipboard content_type={}",
                    local
                        .payload
                        .get("content_type")
                        .and_then(|value| value.as_str())
                        .unwrap_or("unknown")
                );
                messages.push(Message::local_updated_payload_with_binary(
                    local.payload,
                    local.binary_data,
                ));
            }
            Err(error) => messages.push(Message::error(error.to_string())),
        }
        messages.push(self.auth_status_message(None));
        messages.push(self.settings_message());
        messages
    }

    pub async fn handle(&self, message: Message) -> Vec<Message> {
        match self.try_handle(message).await {
            Ok(messages) => messages,
            Err(error) => vec![Message::error(error.to_string())],
        }
    }

    pub async fn connect_cloud_events(&self) -> Result<reqwest::Response> {
        let (base_url, session) = self.require_fresh_session().await?;
        self.cloud_client
            .connect_events(&base_url, &session.access_token)
            .await
    }

    pub async fn handle_cloud_event(&self, event: CloudEvent) -> Vec<Message> {
        debug!(
            "handling cloud event type={} payload={}",
            event.event_type, event.payload
        );
        if self.load_session().ok().flatten().is_none() {
            return Vec::new();
        }

        match event.event_type.as_str() {
            "clipboard_updated" | "clipboard_deleted" => {
                let messages = self.cloud_refresh_messages().await;
                self.with_cloud_auto_apply(messages).await
            }
            "share_received"
            | "share_responded"
            | "friend_request_received"
            | "friendship_responded" => self.social_refresh_messages().await,
            _ => Vec::new(),
        }
    }

    async fn try_handle(&self, message: Message) -> Result<Vec<Message>> {
        debug!(
            "dispatching domain={} action={} binary_bytes={}",
            message.domain,
            message.action,
            message.binary_data.as_ref().map_or(0, Vec::len)
        );
        match (message.domain.as_str(), message.action.as_str()) {
            (domains::CLIPBOARD, clipboard_actions::SYNC_LOCAL) => {
                let local = self.clipboard_service.read_local()?;
                Ok(vec![Message::local_updated_payload_with_binary(
                    local.payload,
                    local.binary_data,
                )])
            }
            (domains::CLIPBOARD, clipboard_actions::SYNC_CLOUD) => {
                Ok(self.cloud_refresh_messages().await)
            }
            (domains::CLIPBOARD, clipboard_actions::UPLOAD_LOCAL_TO_CLOUD) => {
                Ok(match self.upload_local_to_cloud().await {
                    Ok(Some(message)) => vec![message],
                    Ok(None) => Vec::new(),
                    Err(error) => vec![Message::cloud_updated(format!("上传失败: {error}"))],
                })
            }
            (domains::CLIPBOARD, clipboard_actions::APPLY_CLOUD_TO_LOCAL) => {
                let result = match required_string(&message.payload, "content_hash") {
                    Ok(content_hash) => self.apply_cloud_to_local(content_hash).await,
                    Err(error) => Err(error),
                };
                Ok(match result {
                    Ok(message) => vec![message],
                    Err(error) => vec![Message::error(format!("云端写入本地失败: {error}"))],
                })
            }
            (domains::CLIPBOARD, clipboard_actions::SET_LOCAL) => {
                let value = message
                    .payload
                    .get("value")
                    .and_then(|value| value.as_str())
                    .unwrap_or_default();
                self.clipboard_service.write_local(value)?;
                Ok(vec![Message::local_updated(value)])
            }
            (domains::CLIPBOARD, clipboard_actions::QUERY_HISTORY) => {
                let limit = message
                    .payload
                    .get("limit")
                    .and_then(|value| value.as_u64())
                    .unwrap_or(20) as usize;
                Ok(vec![match self.query_history(limit).await {
                    Ok(message) => message,
                    Err(error) => Message::history_updated(json!({
                        "records": [],
                        "error": format!("历史记录加载失败: {error}"),
                    })),
                }])
            }
            (domains::CLIPBOARD, clipboard_actions::FETCH_HISTORY_IMAGE) => {
                let id = message
                    .payload
                    .get("id")
                    .and_then(|value| value.as_i64())
                    .unwrap_or_default();
                Ok(vec![match self.fetch_history_image(id).await {
                    Ok(message) => message,
                    Err(error) => history_image_unavailable(id, format!("图片加载失败: {error}")),
                }])
            }
            (domains::AUTH, auth_actions::STATUS) => Ok(vec![self.auth_status_message(None)]),
            (domains::AUTH, auth_actions::LOGIN) => Ok(vec![match self.login(&message).await {
                Ok(message) => message,
                Err(error) => {
                    if let Err(clear_error) = self.clear_auth_session() {
                        warn!("failed to clear auth session after login failure: {clear_error}");
                    }
                    self.auth_status_message(Some(format!("登录失败: {error}")))
                }
            }]),
            (domains::AUTH, auth_actions::REGISTER) => {
                Ok(vec![match self.register(&message).await {
                    Ok(message) => message,
                    Err(error) => {
                        if let Err(clear_error) = self.clear_auth_session() {
                            warn!(
                                "failed to clear auth session after register failure: {clear_error}"
                            );
                        }
                        self.auth_status_message(Some(format!("注册失败: {error}")))
                    }
                }])
            }
            (domains::AUTH, auth_actions::LOGOUT) => Ok(vec![match self.logout().await {
                Ok(message) => message,
                Err(error) => self.auth_status_message(Some(format!("退出失败: {error}"))),
            }]),
            (domains::SOCIAL, _) => Ok(match self.handle_social(&message).await {
                Ok(messages) => messages,
                Err(error) => vec![Message::social_updated(json!({
                    "message": format!("好友/分享操作失败: {error}"),
                }))],
            }),
            (domains::SETTINGS, settings_actions::SET_SERVER) => {
                let base_url = required_string(&message.payload, "base_url")?
                    .trim()
                    .to_string();
                self.clipboard_store.set_state(BASE_URL_KEY, &base_url)?;
                Ok(vec![
                    self.settings_message(),
                    self.auth_status_message(None),
                ])
            }
            (domains::SETTINGS, settings_actions::STATUS) => Ok(vec![self.settings_message()]),
            (domains::SETTINGS, settings_actions::SET_SYNC_SETTINGS) => {
                Ok(vec![self.update_sync_settings(&message.payload)?])
            }
            _ => {
                warn!(
                    "unsupported message domain={} action={}",
                    message.domain, message.action
                );
                Ok(vec![Message::error(format!(
                    "unsupported message: {}/{}",
                    message.domain, message.action
                ))])
            }
        }
    }

    async fn login(&self, message: &Message) -> Result<Message> {
        let username = required_string(&message.payload, "username")?;
        let password = required_string(&message.payload, "password")?;
        let base_url = self.resolve_base_url(&message.payload)?;
        let device_id = self.device_id()?;
        let session = self
            .cloud_client
            .login(&base_url, username, password, &device_id)
            .await?;
        self.save_session(&session)?;
        self.clear_last_cloud_item_hash()?;
        Ok(self.auth_status_message(Some(format!("已登录: {}", session.user.username))))
    }

    async fn register(&self, message: &Message) -> Result<Message> {
        let username = required_string(&message.payload, "username")?;
        let password = required_string(&message.payload, "password")?;
        let base_url = self.resolve_base_url(&message.payload)?;
        self.cloud_client
            .register(&base_url, username, password)
            .await?;
        let mut response = self.login(message).await?;
        response.payload["message"] = json!(format!("已注册并登录: {username}"));
        Ok(response)
    }

    async fn logout(&self) -> Result<Message> {
        if let Some(session) = self.load_session()? {
            let base_url = self.cloud_base_url();
            if let Err(error) = self
                .cloud_client
                .logout(
                    &base_url,
                    &session.access_token,
                    Some(session.refresh_token.as_str()),
                )
                .await
            {
                warn!("cloud logout request failed: {error}");
            }
        }
        self.clear_auth_session()?;
        Ok(self.auth_status_message(Some("已退出".to_string())))
    }

    async fn cloud_refresh_messages(&self) -> Vec<Message> {
        let mut messages = Vec::new();
        let current_message = async {
            let (base_url, session) = self.require_fresh_session().await?;
            let Some(item) = self
                .cloud_client
                .current(&base_url, &session.access_token)
                .await?
            else {
                self.clear_last_cloud_item_hash()?;
                return Ok(Some(Message::cloud_updated_payload(json!({
                    "content_type": "empty",
                    "value": "",
                }))));
            };

            if self.is_same_cloud_item_hash(&item)? {
                debug!(
                    "cloud clipboard unchanged item_id={} hash={}",
                    item.id,
                    cloud_item_hash(&item).unwrap_or("unknown")
                );
                return Ok(None);
            }

            self.cloud_item_message(&base_url, &session.access_token, item)
                .await
                .map(Some)
        }
        .await;

        match current_message {
            Ok(Some(message)) => messages.push(message),
            Ok(None) => {}
            Err(error) => {
                messages.push(Message::cloud_updated(format!("云端同步失败: {error}")));
            }
        }

        match self.query_history(100).await {
            Ok(message) => messages.push(message),
            Err(error) => messages.push(Message::history_updated(json!({
                "records": [],
                "error": format!("历史记录加载失败: {error}"),
            }))),
        }

        messages
    }

    async fn with_cloud_auto_apply(&self, messages: Vec<Message>) -> Vec<Message> {
        if !self.sync_cloud_to_local_enabled() {
            return messages;
        }
        let Some(hash) = messages.iter().find_map(|message| {
            if message.domain == domains::CLIPBOARD
                && message.action == clipboard_actions::CLOUD_UPDATED
            {
                message
                    .payload
                    .get("content_hash")
                    .and_then(|value| value.as_str())
                    .map(ToOwned::to_owned)
            } else {
                None
            }
        }) else {
            return messages;
        };

        let mut result = messages;
        match self.apply_cloud_to_local(&hash).await {
            Ok(message) => result.push(message),
            Err(error) => result.push(Message::error(format!("云端写入本地失败: {error}"))),
        }
        result
    }

    pub async fn handle_local_clipboard_changed(&self) -> Vec<Message> {
        let local = match self.clipboard_service.read_local() {
            Ok(local) => local,
            Err(error) => return vec![Message::error(error.to_string())],
        };

        if let Ok(Some(record)) = self.clipboard_store.persist_if_changed(&local) {
            info!(
                "persisted clipboard record id={} hash={}",
                record.id, record.content_hash
            );
        }
        let local_message = Message::local_updated_payload_with_binary(
            local.payload.clone(),
            local.binary_data.clone(),
        );
        if !self.sync_local_to_cloud_enabled() || local_content_type(&local.payload) == "empty" {
            return vec![local_message];
        }
        if self
            .is_last_cloud_payload_hash(&local.payload)
            .unwrap_or(false)
        {
            return vec![local_message];
        }

        let mut messages = vec![local_message];
        match self.upload_local_to_cloud().await {
            Ok(Some(message)) => messages.push(message),
            Ok(None) => {}
            Err(error) => messages.push(Message::cloud_updated(format!("上传失败: {error}"))),
        }
        messages
    }

    async fn apply_cloud_to_local(&self, content_hash: &str) -> Result<Message> {
        if let Some(local) = self.clipboard_store.load_object_by_hash(content_hash)? {
            match self.write_stored_object_to_local(local) {
                Ok(message) => return Ok(message),
                Err(error) => {
                    debug!(
                        "local clipboard object cache unusable for hash={content_hash}: {error}"
                    );
                }
            }
        }

        let (base_url, session) = self.require_fresh_session().await?;
        let item = if let Some(item) = self
            .cloud_client
            .current(&base_url, &session.access_token)
            .await?
            .filter(|item| cloud_item_hash(item) == Some(content_hash))
        {
            item
        } else {
            self.cloud_client
                .history_all(&base_url, &session.access_token)
                .await?
                .into_iter()
                .find(|item| cloud_item_hash(item) == Some(content_hash))
                .ok_or_else(|| anyhow!("云端未找到 hash={content_hash} 的剪切板对象"))?
        };
        self.write_cloud_item_to_local(&base_url, &session.access_token, item)
            .await
    }

    fn settings_message(&self) -> Message {
        Message::settings_updated(json!({
            "base_url": self.cloud_base_url(),
            "sync_cloud_to_local_enabled": self.sync_cloud_to_local_enabled(),
            "sync_local_to_cloud_enabled": self.sync_local_to_cloud_enabled(),
            "notify_cloud_updates_enabled": self.notify_cloud_updates_enabled(),
        }))
    }

    fn update_sync_settings(&self, payload: &Value) -> Result<Message> {
        self.set_bool_state_if_present(payload, SYNC_CLOUD_TO_LOCAL_KEY)?;
        self.set_bool_state_if_present(payload, SYNC_LOCAL_TO_CLOUD_KEY)?;
        self.set_bool_state_if_present(payload, NOTIFY_CLOUD_UPDATES_KEY)?;
        Ok(self.settings_message())
    }

    fn set_bool_state_if_present(&self, payload: &Value, key: &str) -> Result<()> {
        if let Some(value) = payload.get(key).and_then(|value| value.as_bool()) {
            self.clipboard_store
                .set_state(key, if value { "true" } else { "false" })?;
        }
        Ok(())
    }

    pub fn notify_cloud_updates_enabled(&self) -> bool {
        self.bool_state(NOTIFY_CLOUD_UPDATES_KEY, true)
    }

    fn sync_cloud_to_local_enabled(&self) -> bool {
        self.bool_state(SYNC_CLOUD_TO_LOCAL_KEY, false)
    }

    fn sync_local_to_cloud_enabled(&self) -> bool {
        self.bool_state(SYNC_LOCAL_TO_CLOUD_KEY, true)
    }

    fn bool_state(&self, key: &str, default: bool) -> bool {
        self.clipboard_store
            .get_state(key)
            .ok()
            .flatten()
            .and_then(|value| value.parse::<bool>().ok())
            .unwrap_or(default)
    }

    fn is_last_cloud_payload_hash(&self, payload: &Value) -> Result<bool> {
        let Some(hash) = payload.get("content_hash").and_then(|value| value.as_str()) else {
            return Ok(false);
        };
        Ok(self
            .clipboard_store
            .get_state(LAST_CLOUD_ITEM_HASH_KEY)?
            .as_deref()
            == Some(hash))
    }

    async fn write_cloud_item_to_local(
        &self,
        base_url: &str,
        access_token: &str,
        item: CloudItem,
    ) -> Result<Message> {
        let downloaded = self
            .cloud_client
            .download_item_content(base_url, access_token, item.id)
            .await?;
        let size = downloaded.bytes.len();

        match item.content_type.as_str() {
            "text" => {
                let value = String::from_utf8(downloaded.bytes)
                    .map_err(|_| anyhow!("云端文本不是有效 UTF-8"))?;
                if value.is_empty() {
                    return Err(anyhow!("云端文本为空，拒绝覆盖本地剪切板"));
                }
                let result = ClipboardReadResult {
                    payload: json!({
                        "id": item.id,
                        "content_hash": cloud_item_hash(&item),
                        "content_type": "text",
                        "value": value,
                        "size": size,
                        "created_at": item.created_at,
                    }),
                    binary_data: None,
                };
                self.clipboard_service.write_local(
                    result
                        .payload
                        .get("value")
                        .and_then(|value| value.as_str())
                        .unwrap_or_default(),
                )?;
                let _ = self.clipboard_store.persist_if_changed(&result)?;
                Ok(Message::local_updated_payload(result.payload))
            }
            "image" | "file" | "binary" => {
                let content_type = item.content_type.as_str();
                let result = ClipboardReadResult {
                    payload: json!({
                        "id": item.id,
                        "content_hash": cloud_item_hash(&item),
                        "content_type": content_type,
                        "filename": item.filename,
                        "value": item.summary.unwrap_or_else(|| format!("[{} bytes={}]", content_type, size)),
                        "size": size,
                        "created_at": item.created_at,
                    }),
                    binary_data: Some(downloaded.bytes),
                };
                let bytes = result
                    .binary_data
                    .as_deref()
                    .ok_or_else(|| anyhow!("云端对象没有二进制内容"))?;
                self.clipboard_service
                    .write_bytes_local(default_mime_type(content_type), bytes)?;
                let _ = self.clipboard_store.persist_if_changed(&result)?;
                Ok(Message::local_updated_payload_with_binary(
                    result.payload,
                    result.binary_data,
                ))
            }
            other => Err(anyhow!("未知云端剪切板类型: {other}")),
        }
    }

    fn write_stored_object_to_local(&self, local: StoredClipboardObject) -> Result<Message> {
        match local.content_type.as_str() {
            "text" => {
                let content_hash = local.content_hash;
                let value = match (local.content, local.binary_data) {
                    (Some(value), _) => value,
                    (None, Some(bytes)) => {
                        String::from_utf8(bytes).map_err(|_| anyhow!("本地文本不是有效 UTF-8"))?
                    }
                    (None, None) => String::new(),
                };
                if value.is_empty() {
                    return Err(anyhow!("本地缓存文本为空"));
                }
                let size = value.len();
                self.clipboard_service.write_local(&value)?;
                Ok(Message::local_updated_payload(json!({
                    "content_hash": content_hash,
                    "content_type": "text",
                    "value": value,
                    "size": size,
                })))
            }
            "image" | "file" | "binary" => {
                let content_hash = local.content_hash;
                let content_type = local.content_type;
                let bytes = local
                    .binary_data
                    .ok_or_else(|| anyhow!("本地对象缺少完整二进制内容"))?;
                let size = bytes.len();
                self.clipboard_service
                    .write_bytes_local(default_mime_type(&content_type), &bytes)?;
                Ok(Message::local_updated_payload_with_binary(
                    json!({
                        "content_hash": content_hash,
                        "content_type": content_type.clone(),
                        "value": format!("[{} bytes={}]", content_type, size),
                        "size": size,
                    }),
                    Some(bytes),
                ))
            }
            other => Err(anyhow!("未知云端剪切板类型: {other}")),
        }
    }

    async fn social_refresh_messages(&self) -> Vec<Message> {
        let message = match self.require_fresh_session().await {
            Ok((base_url, session)) => {
                self.social_state_message(&base_url, &session.access_token, None, None)
                    .await
            }
            Err(error) => Err(error),
        };
        match message {
            Ok(message) => vec![message],
            Err(error) => vec![Message::social_updated(json!({
                "message": format!("好友/分享同步失败: {error}"),
            }))],
        }
    }

    async fn handle_social(&self, message: &Message) -> Result<Vec<Message>> {
        let (base_url, session) = self.require_fresh_session().await?;
        let access_token = session.access_token.as_str();

        match message.action.as_str() {
            social_actions::REFRESH => Ok(vec![
                self.social_state_message(&base_url, access_token, None, None)
                    .await?,
            ]),
            social_actions::SEARCH_USERS => {
                let query = optional_non_empty_string(&message.payload, "query").unwrap_or("");
                if query.is_empty() {
                    return Ok(vec![
                        self.social_state_message(
                            &base_url,
                            access_token,
                            Some(Vec::new()),
                            Some("请输入用户名后搜索".to_string()),
                        )
                        .await?,
                    ]);
                }
                let users = self
                    .cloud_client
                    .search_users(&base_url, access_token, query)
                    .await?;
                Ok(vec![
                    self.social_state_message(&base_url, access_token, Some(users), None)
                        .await?,
                ])
            }
            social_actions::ADD_FRIEND => {
                let target_user_id = required_i64(&message.payload, "target_user_id")?;
                let note = optional_non_empty_string(&message.payload, "message");
                self.cloud_client
                    .request_friend(&base_url, access_token, target_user_id, note)
                    .await?;
                Ok(vec![
                    self.social_state_message(
                        &base_url,
                        access_token,
                        None,
                        Some("好友请求已发送".to_string()),
                    )
                    .await?,
                ])
            }
            social_actions::ACCEPT_FRIEND => {
                let friendship_id = required_i64(&message.payload, "friendship_id")?;
                self.cloud_client
                    .accept_friend(&base_url, access_token, friendship_id)
                    .await?;
                Ok(vec![
                    self.social_state_message(
                        &base_url,
                        access_token,
                        None,
                        Some("已接受好友请求".to_string()),
                    )
                    .await?,
                ])
            }
            social_actions::REJECT_FRIEND => {
                let friendship_id = required_i64(&message.payload, "friendship_id")?;
                self.cloud_client
                    .reject_friend(&base_url, access_token, friendship_id)
                    .await?;
                Ok(vec![
                    self.social_state_message(
                        &base_url,
                        access_token,
                        None,
                        Some("已拒绝好友请求".to_string()),
                    )
                    .await?,
                ])
            }
            social_actions::SHARE_CLIPBOARD => {
                let item_id = required_i64(&message.payload, "item_id")?;
                let target_user_id = required_i64(&message.payload, "target_user_id")?;
                let note = optional_non_empty_string(&message.payload, "message");
                self.cloud_client
                    .create_share(&base_url, access_token, item_id, target_user_id, note)
                    .await?;
                Ok(vec![
                    self.social_state_message(
                        &base_url,
                        access_token,
                        None,
                        Some("剪切板记录已分享".to_string()),
                    )
                    .await?,
                ])
            }
            social_actions::ACCEPT_SHARE => {
                let share_id = required_i64(&message.payload, "share_id")?;
                self.cloud_client
                    .accept_share(&base_url, access_token, share_id)
                    .await?;

                let mut messages = vec![
                    self.social_state_message(
                        &base_url,
                        access_token,
                        None,
                        Some("已接收分享，记录已复制到你的云端剪切板".to_string()),
                    )
                    .await?,
                ];
                messages.extend(self.cloud_refresh_messages().await);
                Ok(messages)
            }
            social_actions::REJECT_SHARE => {
                let share_id = required_i64(&message.payload, "share_id")?;
                self.cloud_client
                    .reject_share(&base_url, access_token, share_id)
                    .await?;
                Ok(vec![
                    self.social_state_message(
                        &base_url,
                        access_token,
                        None,
                        Some("已拒绝分享".to_string()),
                    )
                    .await?,
                ])
            }
            other => Err(anyhow!("unsupported social action: {other}")),
        }
    }

    async fn social_state_message(
        &self,
        base_url: &str,
        access_token: &str,
        search_results: Option<Vec<Value>>,
        message: Option<String>,
    ) -> Result<Message> {
        let friends = self.cloud_client.friends(base_url, access_token).await?;
        let incoming_friend_requests = self
            .cloud_client
            .incoming_friend_requests(base_url, access_token)
            .await?;
        let outgoing_friend_requests = self
            .cloud_client
            .outgoing_friend_requests(base_url, access_token)
            .await?;
        let incoming_shares = self
            .cloud_client
            .incoming_shares(base_url, access_token)
            .await?;
        let outgoing_shares = self
            .cloud_client
            .outgoing_shares(base_url, access_token)
            .await?;

        let mut payload = json!({
            "friends": friends,
            "incoming_friend_requests": incoming_friend_requests,
            "outgoing_friend_requests": outgoing_friend_requests,
            "incoming_shares": incoming_shares,
            "outgoing_shares": outgoing_shares,
        });
        if let Some(search_results) = search_results {
            payload["search_results"] = json!(search_results);
        }
        if let Some(message) = message {
            payload["message"] = json!(message);
        }
        Ok(Message::social_updated(payload))
    }

    async fn query_history(&self, limit: usize) -> Result<Message> {
        if self.load_session()?.is_some() {
            let (base_url, session) = self.require_fresh_session().await?;
            let records = self
                .cloud_client
                .history_all(&base_url, &session.access_token)
                .await?
                .into_iter()
                .map(cloud_history_record)
                .collect::<Vec<_>>();
            return Ok(Message::history_updated(json!({ "records": records })));
        }

        let records = self.clipboard_store.query_recent(limit)?;
        Ok(Message::history_updated(json!({
            "records": records.into_iter().map(|record| record.to_payload()).collect::<Vec<_>>(),
        })))
    }

    async fn fetch_history_image(&self, id: i64) -> Result<Message> {
        if self.load_session()?.is_some() {
            let (base_url, session) = self.require_fresh_session().await?;
            return Ok(
                match self
                    .cloud_client
                    .download_item_thumbnail(&base_url, &session.access_token, id)
                    .await
                {
                    Ok(downloaded) => {
                        let size = downloaded.bytes.len();
                        Message::history_image_loaded(
                            json!({
                                "id": id,
                                "content_type": "image",
                                "value": format!("[image thumbnail id={id} bytes={size}]"),
                                "size": size,
                            }),
                            Some(downloaded.bytes),
                        )
                    }
                    Err(error) => Message::history_image_loaded(
                        history_image_unavailable_payload(id, format!("图片加载失败: {error}")),
                        None,
                    ),
                },
            );
        }

        let Some(image) = self.clipboard_store.load_history_image(id)? else {
            return Ok(Message::history_image_loaded(
                history_image_unavailable_payload(
                    id,
                    format!("图片加载失败: history image not found: {id}"),
                ),
                None,
            ));
        };
        Ok(Message::history_image_loaded(
            json!({
                "id": image.id,
                "content_type": "image",
                "value": format!("[image history id={} bytes={}]", image.id, image.binary_data.len()),
                "size": image.binary_data.len(),
            }),
            Some(image.binary_data),
        ))
    }

    async fn upload_local_to_cloud(&self) -> Result<Option<Message>> {
        let local: ClipboardReadResult = self.clipboard_service.read_local()?;
        let content_type = local_content_type(&local.payload);
        if content_type == "empty" {
            return Err(anyhow!("本地剪切板为空"));
        }

        let _ = self.clipboard_store.persist_if_changed(&local)?;
        let (base_url, session) = self.require_fresh_session().await?;
        let Some(item) = self
            .upload_clipboard(&base_url, &session.access_token, &local)
            .await?
        else {
            return Ok(None);
        };
        Ok(Some(
            self.cloud_item_message(&base_url, &session.access_token, item)
                .await?,
        ))
    }

    async fn upload_clipboard(
        &self,
        base_url: &str,
        access_token: &str,
        local: &ClipboardReadResult,
    ) -> Result<Option<CloudItem>> {
        let payload = &local.payload;
        let content_type = local_content_type(payload);

        match content_type {
            "text" => {
                let value = required_string(payload, "value")?;
                self.cloud_client
                    .set_current_text(
                        base_url,
                        access_token,
                        "text",
                        Some(summary_for_text(value).as_str()),
                        value,
                    )
                    .await
                    .map(Some)
            }
            "file" => self.upload_file_uris(base_url, access_token, payload).await,
            "image" => {
                let bytes = local
                    .binary_data
                    .clone()
                    .filter(|bytes| !bytes.is_empty())
                    .ok_or_else(|| anyhow!("本地图片剪切板没有可上传的二进制内容"))?;
                self.cloud_client
                    .upload_current_bytes(
                        base_url,
                        access_token,
                        UploadMetadata {
                            content_type: "image",
                            filename: None,
                            summary: Some(payload_value(payload).unwrap_or("image clipboard")),
                        },
                        bytes,
                    )
                    .await
                    .map(Some)
            }
            "binary" => {
                let bytes = local
                    .binary_data
                    .clone()
                    .filter(|bytes| !bytes.is_empty())
                    .ok_or_else(|| anyhow!("本地二进制剪切板为空"))?;
                self.cloud_client
                    .upload_current_bytes(
                        base_url,
                        access_token,
                        UploadMetadata {
                            content_type: "binary",
                            filename: None,
                            summary: Some(payload_value(payload).unwrap_or("binary clipboard")),
                        },
                        bytes,
                    )
                    .await
                    .map(Some)
            }
            other => Err(anyhow!("暂不支持上传的剪切板类型: {other}")),
        }
    }

    async fn upload_file_uris(
        &self,
        base_url: &str,
        access_token: &str,
        payload: &Value,
    ) -> Result<Option<CloudItem>> {
        let uris = payload
            .get("uris")
            .and_then(|value| value.as_array())
            .map(|values| {
                values
                    .iter()
                    .filter_map(|value| value.as_str())
                    .filter(|value| !value.trim().is_empty())
                    .collect::<Vec<_>>()
            })
            .unwrap_or_default();

        if uris.len() == 1 {
            let path = file_uri_to_path(uris[0]);
            if path.is_file() {
                let bytes = tokio::fs::read(&path)
                    .await
                    .with_context(|| format!("读取本地文件失败: {}", path.display()))?;
                let filename = path.file_name().and_then(|value| value.to_str());
                let summary = filename
                    .map(|name| format!("file {name}"))
                    .unwrap_or_else(|| format!("file {} bytes", bytes.len()));
                return self
                    .cloud_client
                    .upload_current_bytes(
                        base_url,
                        access_token,
                        UploadMetadata {
                            content_type: "file",
                            filename,
                            summary: Some(summary.as_str()),
                        },
                        bytes,
                    )
                    .await
                    .map(Some);
            }
        }

        if uris.is_empty() {
            debug!("file URI clipboard has no uploadable local file path");
        } else {
            debug!(
                "skipping cloud upload for multiple file URI clipboard entries count={}",
                uris.len()
            );
        }
        Ok(None)
    }

    async fn cloud_item_message(
        &self,
        base_url: &str,
        access_token: &str,
        item: CloudItem,
    ) -> Result<Message> {
        let hash = cloud_item_hash(&item).map(ToOwned::to_owned);
        let (payload, binary_data) = self
            .cloud_item_payload(base_url, access_token, item)
            .await?;
        self.save_last_cloud_item_hash(hash.as_deref())?;
        Ok(Message::cloud_updated_payload_with_binary(
            payload,
            binary_data,
        ))
    }

    async fn cloud_item_payload(
        &self,
        base_url: &str,
        access_token: &str,
        item: CloudItem,
    ) -> Result<(Value, Option<Vec<u8>>)> {
        match item.content_type.as_str() {
            "text" => Ok((
                json!({
                    "id": item.id,
                    "content_hash": item.content_hash.or(item.object_hash.clone()),
                    "content_type": "text",
                    "value": item.preview_text.or_else(|| item.summary.clone()).unwrap_or_default(),
                    "summary": item.summary,
                    "size": item.byte_size,
                    "created_at": item.created_at,
                }),
                None,
            )),
            "image" => {
                let downloaded = self
                    .cloud_client
                    .download_item_thumbnail(base_url, access_token, item.id)
                    .await?;
                let size = downloaded.bytes.len();
                Ok((
                    json!({
                        "id": item.id,
                        "content_hash": item.content_hash.or(item.object_hash),
                        "content_type": "image",
                        "filename": item.filename,
                        "value": item.summary.unwrap_or_else(|| format!("[image thumbnail bytes={size}]")),
                        "size": item.byte_size,
                        "thumbnail_size": size,
                        "created_at": item.created_at,
                    }),
                    Some(downloaded.bytes),
                ))
            }
            "file" | "binary" => {
                let content_type = item.content_type.as_str();
                Ok((
                    json!({
                        "id": item.id,
                        "content_hash": item.content_hash.or(item.object_hash),
                        "content_type": content_type,
                        "filename": item.filename,
                        "value": item.summary.unwrap_or_else(|| format!("[{} bytes={}]", content_type, item.byte_size)),
                        "size": item.byte_size,
                        "created_at": item.created_at,
                    }),
                    None,
                ))
            }
            other => Err(anyhow!("未知云端剪切板类型: {other}")),
        }
    }

    fn auth_status_message(&self, message: Option<String>) -> Message {
        let session = self.load_session().ok().flatten();
        let mut payload = json!({
            "authenticated": session.is_some(),
            "base_url": self.cloud_base_url(),
        });
        if let Some(session) = session {
            payload["user"] = json!(session.user);
        }
        if let Some(message) = message {
            payload["message"] = json!(message);
        }
        Message::auth_updated(payload)
    }

    fn require_session(&self) -> Result<(String, CloudSession)> {
        let session = self
            .load_session()?
            .ok_or_else(|| anyhow!("请先在用户页登录云端账号"))?;
        Ok((self.cloud_base_url(), session))
    }

    async fn require_fresh_session(&self) -> Result<(String, CloudSession)> {
        let (base_url, session) = self.require_session()?;
        if !self.session_needs_refresh()? {
            return Ok((base_url, session));
        }

        let refreshed = self
            .cloud_client
            .refresh(&base_url, &session.refresh_token)
            .await?;
        self.save_session(&refreshed)?;
        Ok((base_url, refreshed))
    }

    fn session_needs_refresh(&self) -> Result<bool> {
        let Some(expires_at) = self.clipboard_store.get_state(SESSION_EXPIRES_AT_KEY)? else {
            return Ok(true);
        };
        let expires_at = expires_at.parse::<i64>().unwrap_or_default();
        Ok(expires_at <= now_ts_seconds() + TOKEN_REFRESH_SKEW_SECONDS)
    }

    fn load_session(&self) -> Result<Option<CloudSession>> {
        self.clipboard_store
            .get_state(SESSION_KEY)?
            .map(|value| serde_json::from_str(&value).context("本地登录状态损坏"))
            .transpose()
    }

    fn save_session(&self, session: &CloudSession) -> Result<()> {
        let raw = serde_json::to_string(session)?;
        self.clipboard_store.set_state(SESSION_KEY, &raw)?;
        let expires_at = now_ts_seconds() + session.expires_in as i64;
        self.clipboard_store
            .set_state(SESSION_EXPIRES_AT_KEY, &expires_at.to_string())?;
        Ok(())
    }

    fn clear_auth_session(&self) -> Result<()> {
        self.clipboard_store.delete_state(SESSION_KEY)?;
        self.clipboard_store.delete_state(SESSION_EXPIRES_AT_KEY)?;
        self.clear_last_cloud_item_hash()
    }

    fn is_same_cloud_item_hash(&self, item: &CloudItem) -> Result<bool> {
        let Some(hash) = cloud_item_hash(item) else {
            return Ok(false);
        };
        Ok(self
            .clipboard_store
            .get_state(LAST_CLOUD_ITEM_HASH_KEY)?
            .as_deref()
            == Some(hash))
    }

    fn save_last_cloud_item_hash(&self, hash: Option<&str>) -> Result<()> {
        if let Some(hash) = hash.filter(|value| !value.is_empty()) {
            self.clipboard_store
                .set_state(LAST_CLOUD_ITEM_HASH_KEY, hash)?;
        }
        Ok(())
    }

    fn clear_last_cloud_item_hash(&self) -> Result<()> {
        self.clipboard_store.delete_state(LAST_CLOUD_ITEM_HASH_KEY)
    }

    fn cloud_base_url(&self) -> String {
        self.clipboard_store
            .get_state(BASE_URL_KEY)
            .ok()
            .flatten()
            .or_else(|| std::env::var("MORE_CLIPBOARD_API_BASE").ok())
            .map(|value| value.trim().to_string())
            .filter(|value| !value.is_empty())
            .unwrap_or_else(|| DEFAULT_CLOUD_BASE_URL.to_string())
    }

    fn resolve_base_url(&self, payload: &Value) -> Result<String> {
        if let Some(base_url) = optional_non_empty_string(payload, "base_url") {
            let base_url = base_url.trim().to_string();
            self.clipboard_store.set_state(BASE_URL_KEY, &base_url)?;
            return Ok(base_url);
        }
        Ok(self.cloud_base_url())
    }

    fn device_id(&self) -> Result<String> {
        if let Some(device_id) = self.clipboard_store.get_state(DEVICE_ID_KEY)? {
            return Ok(device_id);
        }
        let device_id = format!("flutter-rust-daemon-{}", now_ts());
        self.clipboard_store.set_state(DEVICE_ID_KEY, &device_id)?;
        Ok(device_id)
    }
}

fn cloud_history_record(item: CloudItem) -> Value {
    let storage_kind = if item.content_type == "text" {
        "inline"
    } else {
        "object"
    };
    let content = item
        .preview_text
        .or(item.summary)
        .or(item.filename)
        .or_else(|| item.object_hash.clone());
    let content_hash = item
        .content_hash
        .or_else(|| item.object_hash.clone())
        .unwrap_or_else(|| format!("item:{}", item.id));

    json!({
        "id": item.id,
        "content_hash": content_hash,
        "content_type": item.content_type,
        "storage_kind": storage_kind,
        "content": content,
        "object_path": null,
        "thumbnail_path": null,
        "created_at": cloud_created_at_ms(&item.created_at),
    })
}

fn cloud_created_at_ms(value: &str) -> i64 {
    if value.trim().is_empty() {
        return now_ts();
    }
    if let Ok(datetime) = chrono::DateTime::parse_from_rfc3339(value) {
        return datetime.timestamp_millis();
    }
    if let Ok(naive) = chrono::NaiveDateTime::parse_from_str(value, "%Y-%m-%dT%H:%M:%S%.f") {
        return naive.and_utc().timestamp_millis();
    }
    now_ts()
}

fn history_image_unavailable(id: i64, message: String) -> Message {
    Message::history_image_loaded(history_image_unavailable_payload(id, message), None)
}

fn history_image_unavailable_payload(id: i64, message: String) -> Value {
    json!({
        "id": id,
        "content_type": "image",
        "value": message,
        "size": 0,
    })
}

fn cloud_item_hash(item: &CloudItem) -> Option<&str> {
    item.content_hash
        .as_deref()
        .or(item.object_hash.as_deref())
        .filter(|value| !value.is_empty())
}

fn default_mime_type(content_type: &str) -> &'static str {
    match content_type {
        "text" => "text/plain; charset=utf-8",
        "image" => "image/png",
        _ => "application/octet-stream",
    }
}

fn local_content_type(payload: &Value) -> &str {
    payload
        .get("content_type")
        .and_then(|value| value.as_str())
        .unwrap_or("empty")
}

fn required_string<'a>(payload: &'a Value, key: &str) -> Result<&'a str> {
    optional_non_empty_string(payload, key).ok_or_else(|| anyhow!("missing field: {key}"))
}

fn required_i64(payload: &Value, key: &str) -> Result<i64> {
    payload
        .get(key)
        .and_then(|value| value.as_i64())
        .filter(|value| *value > 0)
        .ok_or_else(|| anyhow!("missing field: {key}"))
}

fn optional_non_empty_string<'a>(payload: &'a Value, key: &str) -> Option<&'a str> {
    payload
        .get(key)
        .and_then(|value| value.as_str())
        .map(str::trim)
        .filter(|value| !value.is_empty())
}

fn payload_value(payload: &Value) -> Option<&str> {
    optional_non_empty_string(payload, "value")
}

fn summary_for_text(value: &str) -> String {
    const LIMIT: usize = 120;
    let mut summary = value.chars().take(LIMIT).collect::<String>();
    if value.chars().count() > LIMIT {
        summary.push_str("...");
    }
    summary
}

fn file_uri_to_path(uri: &str) -> PathBuf {
    let raw = uri.trim();
    let path = if let Some(rest) = raw.strip_prefix("file://") {
        if rest.starts_with('/') {
            rest
        } else {
            rest.find('/').map(|index| &rest[index..]).unwrap_or(rest)
        }
    } else {
        raw
    };
    Path::new(&percent_decode(path)).to_path_buf()
}

fn percent_decode(value: &str) -> String {
    let bytes = value.as_bytes();
    let mut output = Vec::with_capacity(bytes.len());
    let mut index = 0;
    while index < bytes.len() {
        if bytes[index] == b'%' && index + 2 < bytes.len() {
            if let (Some(high), Some(low)) =
                (hex_value(bytes[index + 1]), hex_value(bytes[index + 2]))
            {
                output.push(high * 16 + low);
                index += 3;
                continue;
            }
        }
        output.push(bytes[index]);
        index += 1;
    }
    String::from_utf8_lossy(&output).into_owned()
}

fn hex_value(byte: u8) -> Option<u8> {
    match byte {
        b'0'..=b'9' => Some(byte - b'0'),
        b'a'..=b'f' => Some(byte - b'a' + 10),
        b'A'..=b'F' => Some(byte - b'A' + 10),
        _ => None,
    }
}

fn now_ts() -> i64 {
    use std::time::{SystemTime, UNIX_EPOCH};

    SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .map(|duration| duration.as_millis() as i64)
        .unwrap_or_default()
}

fn now_ts_seconds() -> i64 {
    use std::time::{SystemTime, UNIX_EPOCH};

    SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .map(|duration| duration.as_secs() as i64)
        .unwrap_or_default()
}

#[cfg(test)]
mod tests {
    use super::file_uri_to_path;
    use std::path::PathBuf;

    #[test]
    fn decodes_file_uri_path() {
        assert_eq!(
            file_uri_to_path("file:///tmp/a%20file.txt"),
            PathBuf::from("/tmp/a file.txt")
        );
    }

    #[test]
    fn strips_file_uri_host() {
        assert_eq!(
            file_uri_to_path("file://localhost/tmp/a.txt"),
            PathBuf::from("/tmp/a.txt")
        );
    }
}
