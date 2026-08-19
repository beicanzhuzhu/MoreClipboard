use crate::{
    domain::UserId,
    infrastructure::object_store::{storage_path_for_hash, StoredObject},
};
use chrono::NaiveDateTime;
use serde::Serialize;
use sqlx::{Pool, Postgres};

#[derive(Clone, Debug)]
pub struct CreateItemInput {
    pub content_type: String,
    pub filename: Option<String>,
    pub object: StoredObject,
}

#[derive(Clone, Debug, Serialize, sqlx::FromRow)]
pub struct ClipboardItem {
    pub id: i64,
    pub owner_id: UserId,
    pub object_hash: String,
    pub content_type: String,
    pub filename: Option<String>,
    pub byte_size: i64,
    pub preview_text: Option<String>,
    pub summary: Option<String>,
    pub content_hash: String,
    pub created_at: NaiveDateTime,
}

#[derive(Clone, Debug)]
pub struct LocalObject {
    pub content_type: String,
    pub filename: Option<String>,
    pub byte_size: i64,
    pub storage_path: String,
}

#[derive(Debug)]
pub enum ClipboardServiceError {
    Validation(String),
    NotFound,
    Database(sqlx::Error),
}

pub async fn create_current(
    db: &Pool<Postgres>,
    user_id: UserId,
    input: CreateItemInput,
) -> Result<ClipboardItem, ClipboardServiceError> {
    validate_input(&input)?;
    let mut tx = db.begin().await?;

    upsert_object_in_tx(&mut tx, &input).await?;

    let item = sqlx::query_as::<_, ClipboardItem>(
        r#"
        WITH inserted AS (
            INSERT INTO clipboard_items (owner_id, object_hash)
            VALUES ($1, $2)
            RETURNING id, owner_id, object_hash, created_at
        )
        SELECT inserted.id, inserted.owner_id, inserted.object_hash,
               o.content_type, o.filename, o.byte_size,
               NULL::TEXT AS preview_text, NULL::TEXT AS summary,
               inserted.object_hash AS content_hash, inserted.created_at
        FROM inserted
        JOIN objects o ON o.hash = inserted.object_hash
        "#,
    )
    .bind(user_id)
    .bind(&input.object.hash)
    .fetch_one(&mut *tx)
    .await?;

    tx.commit().await?;
    Ok(item)
}

pub async fn get_current(
    db: &Pool<Postgres>,
    user_id: UserId,
) -> Result<Option<ClipboardItem>, ClipboardServiceError> {
    let item = sqlx::query_as::<_, ClipboardItem>(
        r#"
        SELECT ci.id, ci.owner_id, ci.object_hash,
               o.content_type, o.filename, o.byte_size,
               NULL::TEXT AS preview_text, NULL::TEXT AS summary,
               ci.object_hash AS content_hash, ci.created_at
        FROM clipboard_items ci
        JOIN objects o ON o.hash = ci.object_hash
        WHERE ci.owner_id = $1
        ORDER BY ci.created_at DESC, ci.id DESC
        LIMIT 1
        "#,
    )
    .bind(user_id)
    .fetch_optional(db)
    .await?;

    Ok(item)
}

pub async fn history(
    db: &Pool<Postgres>,
    user_id: UserId,
    limit: Option<i64>,
    cursor: Option<i64>,
) -> Result<Vec<ClipboardItem>, ClipboardServiceError> {
    let items = if let Some(limit) = limit {
        sqlx::query_as::<_, ClipboardItem>(
            r#"
            SELECT ci.id, ci.owner_id, ci.object_hash,
                   o.content_type, o.filename, o.byte_size,
                   NULL::TEXT AS preview_text, NULL::TEXT AS summary,
                   ci.object_hash AS content_hash, ci.created_at
            FROM clipboard_items ci
            JOIN objects o ON o.hash = ci.object_hash
            WHERE ci.owner_id = $1
              AND ($2::BIGINT IS NULL OR ci.id < $2)
            ORDER BY ci.id DESC
            LIMIT $3
            "#,
        )
        .bind(user_id)
        .bind(cursor)
        .bind(limit.clamp(1, 100))
        .fetch_all(db)
        .await?
    } else {
        sqlx::query_as::<_, ClipboardItem>(
            r#"
            SELECT ci.id, ci.owner_id, ci.object_hash,
                   o.content_type, o.filename, o.byte_size,
                   NULL::TEXT AS preview_text, NULL::TEXT AS summary,
                   ci.object_hash AS content_hash, ci.created_at
            FROM clipboard_items ci
            JOIN objects o ON o.hash = ci.object_hash
            WHERE ci.owner_id = $1
              AND ($2::BIGINT IS NULL OR ci.id < $2)
            ORDER BY ci.id DESC
            "#,
        )
        .bind(user_id)
        .bind(cursor)
        .fetch_all(db)
        .await?
    };

    Ok(items)
}

pub async fn get_item(
    db: &Pool<Postgres>,
    user_id: UserId,
    item_id: i64,
) -> Result<ClipboardItem, ClipboardServiceError> {
    let item = sqlx::query_as::<_, ClipboardItem>(
        r#"
        SELECT ci.id, ci.owner_id, ci.object_hash,
               o.content_type, o.filename, o.byte_size,
               NULL::TEXT AS preview_text, NULL::TEXT AS summary,
               ci.object_hash AS content_hash, ci.created_at
        FROM clipboard_items ci
        JOIN objects o ON o.hash = ci.object_hash
        WHERE ci.id = $1
          AND (
              ci.owner_id = $2 OR EXISTS (
                  SELECT 1 FROM shares s
                  WHERE s.item_id = ci.id
                    AND s.target_user_id = $2
                    AND s.status = 'accepted'
              )
          )
        "#,
    )
    .bind(item_id)
    .bind(user_id)
    .fetch_optional(db)
    .await?
    .ok_or(ClipboardServiceError::NotFound)?;

    Ok(item)
}

pub async fn delete_item(
    db: &Pool<Postgres>,
    user_id: UserId,
    item_id: i64,
) -> Result<(), ClipboardServiceError> {
    let result = sqlx::query(
        r#"
        DELETE FROM clipboard_items
        WHERE id = $1 AND owner_id = $2
        "#,
    )
    .bind(item_id)
    .bind(user_id)
    .execute(db)
    .await?;

    if result.rows_affected() == 0 {
        return Err(ClipboardServiceError::NotFound);
    }

    Ok(())
}

pub async fn get_content_object(
    db: &Pool<Postgres>,
    user_id: UserId,
    item_id: i64,
) -> Result<(ClipboardItem, LocalObject), ClipboardServiceError> {
    let item = get_item(db, user_id, item_id).await?;
    let object = LocalObject {
        content_type: item.content_type.clone(),
        filename: item.filename.clone(),
        byte_size: item.byte_size,
        storage_path: storage_path_for_hash(&item.object_hash),
    };

    Ok((item, object))
}

async fn upsert_object_in_tx(
    tx: &mut sqlx::Transaction<'_, Postgres>,
    input: &CreateItemInput,
) -> Result<(), sqlx::Error> {
    sqlx::query(
        r#"
        INSERT INTO objects (hash, content_type, filename, byte_size)
        VALUES ($1, $2, $3, $4)
        ON CONFLICT (hash) DO UPDATE SET
            content_type = EXCLUDED.content_type,
            filename = COALESCE(EXCLUDED.filename, objects.filename),
            byte_size = EXCLUDED.byte_size
        "#,
    )
    .bind(&input.object.hash)
    .bind(&input.content_type)
    .bind(input.filename.as_deref())
    .bind(input.object.byte_size)
    .execute(&mut **tx)
    .await?;

    Ok(())
}

fn validate_input(input: &CreateItemInput) -> Result<(), ClipboardServiceError> {
    if !matches!(
        input.content_type.as_str(),
        "text" | "image" | "file" | "binary"
    ) {
        return Err(ClipboardServiceError::Validation(
            "content_type must be text, image, file, or binary".to_string(),
        ));
    }
    if input.content_type == "text" && input.object.byte_size == 0 {
        return Err(ClipboardServiceError::Validation(
            "text_content cannot be empty".to_string(),
        ));
    }
    Ok(())
}

impl From<sqlx::Error> for ClipboardServiceError {
    fn from(error: sqlx::Error) -> Self {
        Self::Database(error)
    }
}
