use anyhow::{Context, Result, anyhow};
use reqwest::{Response, multipart};
use serde::{Deserialize, Serialize, de::DeserializeOwned};
use serde_json::{Value, json};

#[derive(Clone)]
pub struct CloudClient {
    client: reqwest::Client,
}

#[derive(Clone, Debug, Serialize, Deserialize)]
pub struct CloudUser {
    pub id: i64,
    pub username: String,
    #[serde(default)]
    pub is_admin: bool,
    #[serde(default)]
    pub created_at: Option<String>,
}

#[derive(Clone, Debug, Serialize, Deserialize)]
pub struct CloudSession {
    #[serde(default)]
    pub token_type: String,
    pub access_token: String,
    pub refresh_token: String,
    #[serde(default)]
    pub expires_in: usize,
    pub user: CloudUser,
}

#[derive(Clone, Debug, Serialize, Deserialize)]
pub struct CloudItem {
    pub id: i64,
    pub owner_id: i64,
    pub content_type: String,
    #[serde(default)]
    pub filename: Option<String>,
    #[serde(default)]
    pub byte_size: i64,
    #[serde(default)]
    pub summary: Option<String>,
    #[serde(default)]
    pub preview_text: Option<String>,
    #[serde(default)]
    pub object_hash: Option<String>,
    #[serde(default)]
    pub thumbnail_hash: Option<String>,
    #[serde(default)]
    pub content_hash: Option<String>,
    #[serde(default)]
    pub source_device_id: Option<String>,
    #[serde(default)]
    pub created_at: String,
    #[serde(default)]
    pub deleted_at: Option<String>,
}

pub struct DownloadedContent {
    pub bytes: Vec<u8>,
}

#[derive(Clone, Debug, Deserialize)]
pub struct CloudEvent {
    #[serde(rename = "type")]
    pub event_type: String,
    #[serde(default)]
    pub payload: serde_json::Value,
}

#[derive(Deserialize)]
struct ItemResponse {
    item: CloudItem,
}

#[derive(Deserialize)]
struct CurrentResponse {
    item: Option<CloudItem>,
}

#[derive(Deserialize)]
struct HistoryResponse {
    items: Vec<CloudItem>,
}

impl CloudClient {
    pub fn new() -> Self {
        Self {
            client: reqwest::Client::new(),
        }
    }

    pub async fn register(
        &self,
        base_url: &str,
        username: &str,
        password: &str,
    ) -> Result<CloudUser> {
        self.post_json(
            base_url,
            "/auth/register",
            json!({
                "username": username,
                "password": password,
            }),
        )
        .await
    }

    pub async fn login(
        &self,
        base_url: &str,
        username: &str,
        password: &str,
        device_id: &str,
    ) -> Result<CloudSession> {
        self.post_json(
            base_url,
            "/auth/login",
            json!({
                "username": username,
                "password": password,
                "device_id": device_id,
                "device_name": "Flutter desktop daemon",
                "platform": std::env::consts::OS,
            }),
        )
        .await
    }

    #[allow(dead_code)]
    pub async fn refresh(&self, base_url: &str, refresh_token: &str) -> Result<CloudSession> {
        self.post_json(
            base_url,
            "/auth/refresh",
            json!({ "refresh_token": refresh_token }),
        )
        .await
    }

    pub async fn logout(
        &self,
        base_url: &str,
        access_token: &str,
        refresh_token: Option<&str>,
    ) -> Result<()> {
        let response = self
            .client
            .post(endpoint(base_url, "/auth/logout"))
            .bearer_auth(access_token)
            .json(&json!({ "refresh_token": refresh_token }))
            .send()
            .await
            .context("failed to call cloud logout")?;
        ensure_success(response).await?;
        Ok(())
    }

    pub async fn current(&self, base_url: &str, access_token: &str) -> Result<Option<CloudItem>> {
        let response = self
            .client
            .get(endpoint(base_url, "/clipboard/current"))
            .bearer_auth(access_token)
            .send()
            .await
            .context("failed to fetch cloud clipboard")?;
        let body: CurrentResponse = json_response(response).await?;
        Ok(body.item)
    }

    pub async fn history_all(&self, base_url: &str, access_token: &str) -> Result<Vec<CloudItem>> {
        let response = self
            .client
            .get(endpoint(base_url, "/clipboard/history"))
            .bearer_auth(access_token)
            .query(&[("all", "true")])
            .send()
            .await
            .context("failed to fetch cloud clipboard history")?;
        let body: HistoryResponse = json_response(response).await?;
        Ok(body.items)
    }

    pub async fn search_users(
        &self,
        base_url: &str,
        access_token: &str,
        query: &str,
    ) -> Result<Vec<Value>> {
        let response = self
            .client
            .get(endpoint(base_url, "/users/search"))
            .bearer_auth(access_token)
            .query(&[("q", query)])
            .send()
            .await
            .context("failed to search users")?;
        let body: Value = json_response(response).await?;
        Ok(value_list(&body, "users"))
    }

    pub async fn friends(&self, base_url: &str, access_token: &str) -> Result<Vec<Value>> {
        let body = self
            .authenticated_get_json(base_url, access_token, "/friends")
            .await?;
        Ok(value_list(&body, "friends"))
    }

    pub async fn incoming_friend_requests(
        &self,
        base_url: &str,
        access_token: &str,
    ) -> Result<Vec<Value>> {
        let body = self
            .authenticated_get_json(base_url, access_token, "/friends/incoming")
            .await?;
        Ok(value_list(&body, "friendships"))
    }

    pub async fn outgoing_friend_requests(
        &self,
        base_url: &str,
        access_token: &str,
    ) -> Result<Vec<Value>> {
        let body = self
            .authenticated_get_json(base_url, access_token, "/friends/outgoing")
            .await?;
        Ok(value_list(&body, "friendships"))
    }

    pub async fn request_friend(
        &self,
        base_url: &str,
        access_token: &str,
        target_user_id: i64,
        message: Option<&str>,
    ) -> Result<Value> {
        self.authenticated_post_json(
            base_url,
            access_token,
            "/friends",
            json!({
                "target_user_id": target_user_id,
                "message": message,
            }),
        )
        .await
    }

    pub async fn accept_friend(
        &self,
        base_url: &str,
        access_token: &str,
        friendship_id: i64,
    ) -> Result<Value> {
        self.authenticated_post_json(
            base_url,
            access_token,
            &format!("/friends/{friendship_id}/accept"),
            json!({}),
        )
        .await
    }

    pub async fn reject_friend(
        &self,
        base_url: &str,
        access_token: &str,
        friendship_id: i64,
    ) -> Result<Value> {
        self.authenticated_post_json(
            base_url,
            access_token,
            &format!("/friends/{friendship_id}/reject"),
            json!({}),
        )
        .await
    }

    pub async fn incoming_shares(&self, base_url: &str, access_token: &str) -> Result<Vec<Value>> {
        let body = self
            .authenticated_get_json(base_url, access_token, "/shares/incoming")
            .await?;
        Ok(value_list(&body, "shares"))
    }

    pub async fn outgoing_shares(&self, base_url: &str, access_token: &str) -> Result<Vec<Value>> {
        let body = self
            .authenticated_get_json(base_url, access_token, "/shares/outgoing")
            .await?;
        Ok(value_list(&body, "shares"))
    }

    pub async fn create_share(
        &self,
        base_url: &str,
        access_token: &str,
        item_id: i64,
        target_user_id: i64,
        message: Option<&str>,
    ) -> Result<Value> {
        self.authenticated_post_json(
            base_url,
            access_token,
            "/shares",
            json!({
                "item_id": item_id,
                "target_user_id": target_user_id,
                "message": message,
            }),
        )
        .await
    }

    pub async fn accept_share(
        &self,
        base_url: &str,
        access_token: &str,
        share_id: i64,
    ) -> Result<Value> {
        self.authenticated_post_json(
            base_url,
            access_token,
            &format!("/shares/{share_id}/accept"),
            json!({}),
        )
        .await
    }

    pub async fn reject_share(
        &self,
        base_url: &str,
        access_token: &str,
        share_id: i64,
    ) -> Result<Value> {
        self.authenticated_post_json(
            base_url,
            access_token,
            &format!("/shares/{share_id}/reject"),
            json!({}),
        )
        .await
    }

    pub async fn set_current_text(
        &self,
        base_url: &str,
        access_token: &str,
        content_type: &str,
        summary: Option<&str>,
        text_content: &str,
    ) -> Result<CloudItem> {
        let response = self
            .client
            .post(endpoint(base_url, "/clipboard/current"))
            .bearer_auth(access_token)
            .json(&json!({
                "content_type": content_type,
                "summary": summary,
                "text_content": text_content,
            }))
            .send()
            .await
            .context("failed to upload text clipboard")?;
        let body: ItemResponse = json_response(response).await?;
        Ok(body.item)
    }

    pub async fn upload_current_bytes(
        &self,
        base_url: &str,
        access_token: &str,
        metadata: UploadMetadata<'_>,
        bytes: Vec<u8>,
    ) -> Result<CloudItem> {
        let metadata_json = json!({
            "content_type": metadata.content_type,
            "filename": metadata.filename,
            "summary": metadata.summary,
        })
        .to_string();

        let mut file_part = multipart::Part::bytes(bytes);
        if let Some(filename) = metadata.filename {
            file_part = file_part.file_name(filename.to_string());
        }
        let form = multipart::Form::new()
            .text("metadata", metadata_json)
            .part("file", file_part);

        let response = self
            .client
            .post(endpoint(base_url, "/clipboard/current/upload"))
            .bearer_auth(access_token)
            .multipart(form)
            .send()
            .await
            .context("failed to upload binary clipboard")?;
        let body: ItemResponse = json_response(response).await?;
        Ok(body.item)
    }

    pub async fn download_item_content(
        &self,
        base_url: &str,
        access_token: &str,
        item_id: i64,
    ) -> Result<DownloadedContent> {
        let response = self
            .client
            .get(endpoint(
                base_url,
                &format!("/clipboard/items/{item_id}/content"),
            ))
            .bearer_auth(access_token)
            .send()
            .await
            .context("failed to download clipboard content")?;
        let response = ensure_success(response).await?;
        let bytes = response
            .bytes()
            .await
            .context("failed to read clipboard content body")?
            .to_vec();
        Ok(DownloadedContent { bytes })
    }

    pub async fn download_item_thumbnail(
        &self,
        base_url: &str,
        access_token: &str,
        item_id: i64,
    ) -> Result<DownloadedContent> {
        let response = self
            .client
            .get(endpoint(
                base_url,
                &format!("/clipboard/items/{item_id}/thumbnail"),
            ))
            .bearer_auth(access_token)
            .send()
            .await
            .context("failed to download clipboard thumbnail")?;
        let response = ensure_success(response).await?;
        let bytes = response
            .bytes()
            .await
            .context("failed to read clipboard thumbnail body")?
            .to_vec();
        Ok(DownloadedContent { bytes })
    }

    pub async fn connect_events(&self, base_url: &str, access_token: &str) -> Result<Response> {
        let response = self
            .client
            .get(endpoint(base_url, "/events"))
            .bearer_auth(access_token)
            .header("accept", "text/event-stream")
            .send()
            .await
            .context("failed to connect cloud events")?;
        ensure_success(response).await
    }

    async fn post_json<T: DeserializeOwned>(
        &self,
        base_url: &str,
        path: &str,
        payload: serde_json::Value,
    ) -> Result<T> {
        let response = self
            .client
            .post(endpoint(base_url, path))
            .json(&payload)
            .send()
            .await
            .with_context(|| format!("failed to call cloud endpoint {path}"))?;
        json_response(response).await
    }

    async fn authenticated_get_json(
        &self,
        base_url: &str,
        access_token: &str,
        path: &str,
    ) -> Result<Value> {
        let response = self
            .client
            .get(endpoint(base_url, path))
            .bearer_auth(access_token)
            .send()
            .await
            .with_context(|| format!("failed to call cloud endpoint {path}"))?;
        json_response(response).await
    }

    async fn authenticated_post_json(
        &self,
        base_url: &str,
        access_token: &str,
        path: &str,
        payload: Value,
    ) -> Result<Value> {
        let response = self
            .client
            .post(endpoint(base_url, path))
            .bearer_auth(access_token)
            .json(&payload)
            .send()
            .await
            .with_context(|| format!("failed to call cloud endpoint {path}"))?;
        json_response(response).await
    }
}

pub struct UploadMetadata<'a> {
    pub content_type: &'a str,
    pub filename: Option<&'a str>,
    pub summary: Option<&'a str>,
}

async fn json_response<T: DeserializeOwned>(response: Response) -> Result<T> {
    let response = ensure_success(response).await?;
    response
        .json::<T>()
        .await
        .context("failed to parse cloud response JSON")
}

async fn ensure_success(response: Response) -> Result<Response> {
    if response.status().is_success() {
        return Ok(response);
    }

    let status = response.status();
    let text = response.text().await.unwrap_or_default();
    let message = serde_json::from_str::<serde_json::Value>(&text)
        .ok()
        .and_then(|value| {
            value
                .get("message")
                .and_then(|message| message.as_str())
                .map(ToOwned::to_owned)
        })
        .filter(|message| !message.is_empty())
        .unwrap_or(text);
    Err(anyhow!("cloud API request failed ({status}): {message}"))
}

fn endpoint(base_url: &str, path: &str) -> String {
    format!(
        "{}/{}",
        base_url.trim_end_matches('/'),
        path.trim_start_matches('/')
    )
}

fn value_list(body: &Value, key: &str) -> Vec<Value> {
    body.get(key)
        .and_then(Value::as_array)
        .map(|items| items.to_vec())
        .unwrap_or_default()
}
