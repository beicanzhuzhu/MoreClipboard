use crate::{
    api::response::ApiError,
    app_state::{AppEvent, AppState},
    application::clipboard_service::{self, ClipboardItem, ClipboardServiceError, CreateItemInput},
    domain::AuthenticatedUser,
    infrastructure::object_store::storage_path_for_hash,
};
use axum::{
    body::Body,
    extract::{Extension, Multipart, Path, Query, State},
    http::{
        header::{CONTENT_DISPOSITION, CONTENT_LENGTH, CONTENT_TYPE},
        HeaderMap, HeaderValue, StatusCode,
    },
    response::{IntoResponse, Response},
    routing::{delete, get, post},
    Json, Router,
};
use chrono::Utc;
use serde::{Deserialize, Serialize};
use std::io::Cursor;
use std::sync::Arc;
use tokio_util::io::ReaderStream;

const TEXT_PREVIEW_CHARS: usize = 200;
const THUMBNAIL_MAX_SIDE: u32 = 320;

pub fn router() -> Router<Arc<AppState>> {
    Router::new()
        .route("/clipboard/current", get(get_current).post(set_current))
        .route("/clipboard/current/upload", post(upload_current))
        .route("/clipboard/history", get(history))
        .route("/clipboard/history/:item_id", delete(delete_history_item))
        .route("/clipboard/items/:item_id", get(get_item))
        .route("/clipboard/items/:item_id/content", get(get_item_content))
        .route(
            "/clipboard/items/:item_id/thumbnail",
            get(get_item_thumbnail),
        )
}

#[derive(Deserialize)]
struct SetCurrentRequest {
    content_type: Option<String>,
    filename: Option<String>,
    text_content: String,
}

#[derive(Deserialize)]
struct UploadMetadata {
    content_type: Option<String>,
    filename: Option<String>,
}

#[derive(Deserialize)]
struct HistoryQuery {
    all: Option<bool>,
    limit: Option<i64>,
    cursor: Option<i64>,
}

#[derive(Serialize)]
struct ItemResponse {
    item: ClipboardItem,
}

#[derive(Serialize)]
struct CurrentResponse {
    item: Option<ClipboardItem>,
}

#[derive(Serialize)]
struct HistoryResponse {
    items: Vec<ClipboardItem>,
    next_cursor: Option<i64>,
}

#[derive(Serialize)]
struct DeleteResponse {
    message: &'static str,
}

async fn get_current(
    State(state): State<Arc<AppState>>,
    Extension(user): Extension<AuthenticatedUser>,
) -> Result<Json<CurrentResponse>, ApiError> {
    let item = clipboard_service::get_current(&state.db, user.user_id)
        .await
        .map_err(ApiError::from)?;
    let item = match item {
        Some(item) => Some(enrich_item(&state, item).await?),
        None => None,
    };

    Ok(Json(CurrentResponse { item }))
}

async fn set_current(
    State(state): State<Arc<AppState>>,
    Extension(user): Extension<AuthenticatedUser>,
    Json(payload): Json<SetCurrentRequest>,
) -> Result<Json<ItemResponse>, ApiError> {
    let content_type = payload.content_type.unwrap_or_else(|| "text".to_string());
    if content_type != "text" {
        return Err(ApiError::bad_request(
            "JSON clipboard content_type must be text",
        ));
    }
    let object = state
        .object_store
        .store_bytes(payload.text_content.as_bytes())
        .await
        .map_err(|_| ApiError::internal("failed to store text object"))?;
    let item = clipboard_service::create_current(
        &state.db,
        user.user_id,
        CreateItemInput {
            content_type,
            filename: payload.filename,
            object,
        },
    )
    .await
    .map_err(ApiError::from)?;
    let item = enrich_item(&state, item).await?;

    notify_clipboard_updated(&state, user.user_id, item.id, &user.device_id);
    Ok(Json(ItemResponse { item }))
}

async fn upload_current(
    State(state): State<Arc<AppState>>,
    Extension(user): Extension<AuthenticatedUser>,
    mut multipart: Multipart,
) -> Result<Json<ItemResponse>, ApiError> {
    let mut metadata = UploadMetadata {
        content_type: None,
        filename: None,
    };
    let mut object = None;

    while let Some(mut field) = multipart
        .next_field()
        .await
        .map_err(|_| ApiError::bad_request("invalid multipart body"))?
    {
        let name = field.name().unwrap_or_default().to_string();
        if name == "metadata" {
            let bytes = field
                .bytes()
                .await
                .map_err(|_| ApiError::bad_request("invalid metadata field"))?;
            metadata = serde_json::from_slice(&bytes)
                .map_err(|_| ApiError::bad_request("metadata must be valid JSON"))?;
            continue;
        }

        if name == "file" {
            let field_filename = field.file_name().map(str::to_string);
            let mut pending = state
                .object_store
                .begin_write()
                .await
                .map_err(|_| ApiError::internal("failed to start object upload"))?;

            while let Some(chunk) = field
                .chunk()
                .await
                .map_err(|_| ApiError::bad_request("failed to read upload chunk"))?
            {
                pending
                    .write_chunk(&chunk)
                    .await
                    .map_err(|_| ApiError::internal("failed to write uploaded object"))?;
            }

            let stored = state
                .object_store
                .finish_write(pending)
                .await
                .map_err(|_| ApiError::internal("failed to finish object upload"))?;

            if metadata.filename.is_none() {
                metadata.filename = field_filename;
            }
            object = Some(stored);
        }
    }

    let object = object.ok_or_else(|| ApiError::bad_request("missing multipart file field"))?;
    let content_type = metadata.content_type.unwrap_or_else(|| "file".to_string());
    if !matches!(content_type.as_str(), "image" | "file" | "binary") {
        return Err(ApiError::bad_request(
            "upload content_type must be image, file, or binary",
        ));
    }

    let item = clipboard_service::create_current(
        &state.db,
        user.user_id,
        CreateItemInput {
            content_type,
            filename: metadata.filename,
            object,
        },
    )
    .await
    .map_err(ApiError::from)?;
    let item = enrich_item(&state, item).await?;

    notify_clipboard_updated(&state, user.user_id, item.id, &user.device_id);
    Ok(Json(ItemResponse { item }))
}

async fn history(
    State(state): State<Arc<AppState>>,
    Extension(user): Extension<AuthenticatedUser>,
    Query(query): Query<HistoryQuery>,
) -> Result<Json<HistoryResponse>, ApiError> {
    let all = query.all.unwrap_or(false);
    let limit = if all {
        None
    } else {
        Some(query.limit.unwrap_or(20).clamp(1, 100))
    };
    let items = clipboard_service::history(&state.db, user.user_id, limit, query.cursor)
        .await
        .map_err(ApiError::from)?;
    let items = enrich_items(&state, items).await?;
    let next_cursor = limit.and_then(|limit| {
        (items.len() == limit as usize)
            .then(|| items.last().map(|item| item.id))
            .flatten()
    });

    Ok(Json(HistoryResponse { items, next_cursor }))
}

async fn delete_history_item(
    State(state): State<Arc<AppState>>,
    Extension(user): Extension<AuthenticatedUser>,
    Path(item_id): Path<i64>,
) -> Result<Json<DeleteResponse>, ApiError> {
    clipboard_service::delete_item(&state.db, user.user_id, item_id)
        .await
        .map_err(ApiError::from)?;

    state.notify(
        user.user_id,
        AppEvent::ClipboardDeleted {
            item_id,
            source_device_id: user.device_id,
            updated_at: Utc::now().to_rfc3339(),
        },
    );

    Ok(Json(DeleteResponse { message: "deleted" }))
}

async fn get_item(
    State(state): State<Arc<AppState>>,
    Extension(user): Extension<AuthenticatedUser>,
    Path(item_id): Path<i64>,
) -> Result<Json<ItemResponse>, ApiError> {
    let item = clipboard_service::get_item(&state.db, user.user_id, item_id)
        .await
        .map_err(ApiError::from)?;
    let item = enrich_item(&state, item).await?;

    Ok(Json(ItemResponse { item }))
}

async fn get_item_content(
    State(state): State<Arc<AppState>>,
    Extension(user): Extension<AuthenticatedUser>,
    Path(item_id): Path<i64>,
) -> Result<Response, ApiError> {
    full_content_response(state, user.user_id, item_id).await
}

async fn get_item_thumbnail(
    State(state): State<Arc<AppState>>,
    Extension(user): Extension<AuthenticatedUser>,
    Path(item_id): Path<i64>,
) -> Result<Response, ApiError> {
    thumbnail_response(state, user.user_id, item_id).await
}

async fn full_content_response(
    state: Arc<AppState>,
    user_id: i64,
    item_id: i64,
) -> Result<Response, ApiError> {
    let (_item, object) = clipboard_service::get_content_object(&state.db, user_id, item_id)
        .await
        .map_err(ApiError::from)?;
    stream_object_response(&state, &object).await
}

async fn thumbnail_response(
    state: Arc<AppState>,
    user_id: i64,
    item_id: i64,
) -> Result<Response, ApiError> {
    let (_item, object) = clipboard_service::get_content_object(&state.db, user_id, item_id)
        .await
        .map_err(ApiError::from)?;

    if object.content_type != "image" {
        return stream_object_response(&state, &object).await;
    }

    let path = state.object_store.absolute_path(&object.storage_path);
    let bytes = tokio::fs::read(path)
        .await
        .map_err(|_| ApiError::not_found("object file not found"))?;
    let image = image::load_from_memory(&bytes)
        .map_err(|_| ApiError::bad_request("object is not a readable image"))?;
    let thumbnail = image.thumbnail(THUMBNAIL_MAX_SIDE, THUMBNAIL_MAX_SIDE);
    let mut png = Vec::new();
    thumbnail
        .write_to(&mut Cursor::new(&mut png), image::ImageFormat::Png)
        .map_err(|_| ApiError::internal("failed to encode image thumbnail"))?;

    let mut headers = HeaderMap::new();
    headers.insert(CONTENT_TYPE, header_value("image/png")?);
    headers.insert(CONTENT_LENGTH, header_value(&png.len().to_string())?);

    Ok((StatusCode::OK, headers, Body::from(png)).into_response())
}

async fn stream_object_response(
    state: &AppState,
    object: &clipboard_service::LocalObject,
) -> Result<Response, ApiError> {
    let path = state.object_store.absolute_path(&object.storage_path);
    let file = tokio::fs::File::open(path)
        .await
        .map_err(|_| ApiError::not_found("object file not found"))?;
    let stream = ReaderStream::new(file);
    let body = Body::from_stream(stream);
    let mut headers = HeaderMap::new();

    headers.insert(
        CONTENT_TYPE,
        header_value(mime_type_for_content_type(&object.content_type))?,
    );
    headers.insert(CONTENT_LENGTH, header_value(&object.byte_size.to_string())?);
    if let Some(filename) = object.filename.as_deref() {
        headers.insert(
            CONTENT_DISPOSITION,
            header_value(&format!(
                "attachment; filename=\"{}\"",
                sanitize_header(filename)
            ))?,
        );
    }

    Ok((StatusCode::OK, headers, body).into_response())
}

async fn enrich_items(
    state: &AppState,
    items: Vec<ClipboardItem>,
) -> Result<Vec<ClipboardItem>, ApiError> {
    let mut enriched = Vec::with_capacity(items.len());
    for item in items {
        enriched.push(enrich_item(state, item).await?);
    }
    Ok(enriched)
}

async fn enrich_item(state: &AppState, mut item: ClipboardItem) -> Result<ClipboardItem, ApiError> {
    item.summary = Some(match item.content_type.as_str() {
        "text" => {
            let preview = read_text_preview(state, &item.object_hash).await?;
            item.preview_text = Some(preview.clone());
            preview
        }
        "image" => format!("image {} bytes", item.byte_size),
        "file" => item
            .filename
            .clone()
            .unwrap_or_else(|| format!("file {} bytes", item.byte_size)),
        "binary" => format!("binary {} bytes", item.byte_size),
        _ => item.content_type.clone(),
    });
    Ok(item)
}

async fn read_text_preview(state: &AppState, object_hash: &str) -> Result<String, ApiError> {
    let path = state
        .object_store
        .absolute_path(&storage_path_for_hash(object_hash));
    let bytes = tokio::fs::read(path)
        .await
        .map_err(|_| ApiError::not_found("object file not found"))?;
    let text = String::from_utf8_lossy(&bytes);
    let mut preview = text.chars().take(TEXT_PREVIEW_CHARS).collect::<String>();
    if text.chars().count() > TEXT_PREVIEW_CHARS {
        preview.push_str("...");
    }
    Ok(preview)
}

fn notify_clipboard_updated(state: &AppState, user_id: i64, item_id: i64, source_device_id: &str) {
    state.notify(
        user_id,
        AppEvent::ClipboardUpdated {
            item_id,
            source_device_id: source_device_id.to_string(),
            updated_at: Utc::now().to_rfc3339(),
        },
    );
}

fn header_value(value: &str) -> Result<HeaderValue, ApiError> {
    HeaderValue::from_str(value).map_err(|_| ApiError::internal("invalid response header"))
}

fn sanitize_header(value: &str) -> String {
    value.replace(['"', '\r', '\n'], "_")
}

fn mime_type_for_content_type(content_type: &str) -> &'static str {
    match content_type {
        "text" => "text/plain; charset=utf-8",
        "image" => "image/png",
        _ => "application/octet-stream",
    }
}

impl From<ClipboardServiceError> for ApiError {
    fn from(error: ClipboardServiceError) -> Self {
        match error {
            ClipboardServiceError::Validation(message) => ApiError::bad_request(message),
            ClipboardServiceError::NotFound => ApiError::not_found("clipboard item not found"),
            ClipboardServiceError::Database(error) => {
                tracing::error!(?error, "clipboard database operation failed");
                ApiError::internal("clipboard operation failed")
            }
        }
    }
}
