use std::env;
use std::fs;
use std::io::Cursor;
use std::path::PathBuf;
use std::sync::{LazyLock, Mutex};

use anyhow::Result;
use image::{ImageFormat, ImageReader};
use rusqlite::{Connection, params};
use sha2::{Digest, Sha256};

use crate::clipboard_service::ClipboardReadResult;

const SMALL_TEXT_INLINE_LIMIT: usize = 1024;

static LAST_PERSISTED_HASH: LazyLock<Mutex<Option<String>>> = LazyLock::new(|| Mutex::new(None));

pub struct ClipboardStore {
    db_path: PathBuf,
    objects_dir: PathBuf,
}

pub struct PersistedRecord {
    pub id: i64,
    pub content_hash: String,
}

pub struct HistoryRecord {
    pub id: i64,
    pub content_hash: String,
    pub content_type: String,
    pub storage_kind: String,
    pub content: Option<String>,
    pub object_path: Option<String>,
    pub thumbnail_path: Option<String>,
    pub created_at: i64,
}

pub struct HistoryImageObject {
    pub id: i64,
    pub binary_data: Vec<u8>,
}

pub struct StoredClipboardObject {
    pub content_hash: String,
    pub content_type: String,
    pub content: Option<String>,
    pub binary_data: Option<Vec<u8>>,
}

struct PreparedRecord {
    content_hash: String,
    content_type: String,
    storage_kind: &'static str,
    content: Option<String>,
    object_rel_path: Option<String>,
    thumbnail_rel_path: Option<String>,
    object_bytes: Option<Vec<u8>>,
    thumbnail_bytes: Option<Vec<u8>>,
    created_at: i64,
}

impl ClipboardStore {
    pub fn new() -> Result<Self> {
        let data_dir = daemon_data_dir()?;
        let objects_dir = data_dir.join("objects");
        let db_path = data_dir.join("clipboard_history.db");

        fs::create_dir_all(&objects_dir)?;

        let store = Self {
            db_path,
            objects_dir,
        };
        store.init()?;
        Ok(store)
    }

    pub fn persist_if_changed(
        &self,
        clipboard: &ClipboardReadResult,
    ) -> Result<Option<PersistedRecord>> {
        let prepared = PreparedRecord::from_clipboard(clipboard)?;
        let mut last_hash = LAST_PERSISTED_HASH.lock().unwrap();

        if last_hash.as_deref() == Some(prepared.content_hash.as_str()) {
            return Ok(None);
        }

        if let Some(bytes) = prepared.object_bytes.as_ref() {
            let rel_path = prepared
                .object_rel_path
                .as_deref()
                .ok_or_else(|| anyhow::anyhow!("missing object path for persisted blob"))?;
            self.write_object_if_missing(rel_path, bytes)?;
        }
        if let Some(bytes) = prepared.thumbnail_bytes.as_ref() {
            let rel_path = prepared
                .thumbnail_rel_path
                .as_deref()
                .ok_or_else(|| anyhow::anyhow!("missing thumbnail path for persisted blob"))?;
            self.write_object_if_missing(rel_path, bytes)?;
        }

        let record_id = self.insert_record(&prepared)?;
        *last_hash = Some(prepared.content_hash.clone());

        Ok(Some(PersistedRecord {
            id: record_id,
            content_hash: prepared.content_hash,
        }))
    }

    pub fn query_recent(&self, limit: usize) -> Result<Vec<HistoryRecord>> {
        let conn = Connection::open(&self.db_path)?;
        let mut stmt = conn.prepare(
            "
            SELECT
                id,
                content_hash,
                content_type,
                storage_kind,
                content,
                object_path,
                thumbnail_path,
                created_at
            FROM clipboard_records
            ORDER BY id DESC
            LIMIT ?1
            ",
        )?;
        let root_dir = self
            .db_path
            .parent()
            .ok_or_else(|| anyhow::anyhow!("failed to resolve clipboard db parent directory"))?
            .to_path_buf();

        let rows = stmt.query_map(params![limit as i64], |row| {
            let object_rel_path: Option<String> = row.get(5)?;
            let thumbnail_rel_path: Option<String> = row.get(6)?;
            let object_path =
                object_rel_path.map(|rel| root_dir.join(rel).to_string_lossy().into_owned());
            let thumbnail_path =
                thumbnail_rel_path.map(|rel| root_dir.join(rel).to_string_lossy().into_owned());

            Ok(HistoryRecord {
                id: row.get(0)?,
                content_hash: row.get(1)?,
                content_type: row.get(2)?,
                storage_kind: row.get(3)?,
                content: row.get(4)?,
                object_path,
                thumbnail_path,
                created_at: row.get(7)?,
            })
        })?;

        let mut records = Vec::new();
        for row in rows {
            let mut record = row?;
            self.ensure_thumbnail_for_record(&conn, &mut record)?;
            records.push(record);
        }
        Ok(records)
    }

    pub fn get_state(&self, key: &str) -> Result<Option<String>> {
        let conn = Connection::open(&self.db_path)?;
        let mut stmt = conn.prepare("SELECT value FROM app_state WHERE key = ?1 LIMIT 1")?;
        let mut rows = stmt.query(params![key])?;
        let Some(row) = rows.next()? else {
            return Ok(None);
        };
        Ok(Some(row.get(0)?))
    }

    pub fn set_state(&self, key: &str, value: &str) -> Result<()> {
        let conn = Connection::open(&self.db_path)?;
        conn.execute(
            "
            INSERT INTO app_state (key, value)
            VALUES (?1, ?2)
            ON CONFLICT(key) DO UPDATE SET value = excluded.value
            ",
            params![key, value],
        )?;
        Ok(())
    }

    pub fn delete_state(&self, key: &str) -> Result<()> {
        let conn = Connection::open(&self.db_path)?;
        conn.execute("DELETE FROM app_state WHERE key = ?1", params![key])?;
        Ok(())
    }

    pub fn load_history_image(&self, id: i64) -> Result<Option<HistoryImageObject>> {
        let conn = Connection::open(&self.db_path)?;
        let mut stmt = conn.prepare(
            "
            SELECT id, object_path
            FROM clipboard_records
            WHERE id = ?1 AND content_type = 'image'
            LIMIT 1
            ",
        )?;
        let root_dir = self
            .db_path
            .parent()
            .ok_or_else(|| anyhow::anyhow!("failed to resolve clipboard db parent directory"))?
            .to_path_buf();

        let mut rows = stmt.query(params![id])?;
        let Some(row) = rows.next()? else {
            return Ok(None);
        };

        let rel_path: Option<String> = row.get(1)?;
        let Some(rel_path) = rel_path else {
            return Ok(None);
        };

        let full_path = root_dir.join(rel_path);
        let binary_data = fs::read(full_path)?;

        Ok(Some(HistoryImageObject {
            id: row.get(0)?,
            binary_data,
        }))
    }

    pub fn load_object_by_hash(&self, content_hash: &str) -> Result<Option<StoredClipboardObject>> {
        let conn = Connection::open(&self.db_path)?;
        let mut stmt = conn.prepare(
            "
            SELECT content_hash, content_type, content, object_path
            FROM clipboard_records
            WHERE content_hash = ?1
            ORDER BY id DESC
            LIMIT 1
            ",
        )?;
        let root_dir = self
            .db_path
            .parent()
            .ok_or_else(|| anyhow::anyhow!("failed to resolve clipboard db parent directory"))?
            .to_path_buf();

        let mut rows = stmt.query(params![content_hash])?;
        let Some(row) = rows.next()? else {
            return Ok(None);
        };

        let object_rel_path: Option<String> = row.get(3)?;
        let binary_data = match object_rel_path {
            Some(path) => Some(fs::read(root_dir.join(path))?),
            None => None,
        };

        Ok(Some(StoredClipboardObject {
            content_hash: row.get(0)?,
            content_type: row.get(1)?,
            content: row.get(2)?,
            binary_data,
        }))
    }

    fn init(&self) -> Result<()> {
        let conn = Connection::open(&self.db_path)?;
        conn.execute_batch(
            "
            CREATE TABLE IF NOT EXISTS clipboard_records (
                id INTEGER PRIMARY KEY AUTOINCREMENT,
                content_hash TEXT NOT NULL,
                content_type TEXT NOT NULL,
                storage_kind TEXT NOT NULL,
                content TEXT,
                object_path TEXT,
                thumbnail_path TEXT,
                created_at INTEGER NOT NULL
            );
            CREATE INDEX IF NOT EXISTS idx_clipboard_records_hash
            ON clipboard_records(content_hash);
            CREATE TABLE IF NOT EXISTS app_state (
                key TEXT PRIMARY KEY,
                value TEXT NOT NULL
            );
            ",
        )?;
        ensure_column(&conn, "clipboard_records", "thumbnail_path", "TEXT")?;
        Ok(())
    }

    fn insert_record(&self, prepared: &PreparedRecord) -> Result<i64> {
        let conn = Connection::open(&self.db_path)?;
        conn.execute(
            "
            INSERT INTO clipboard_records (
                content_hash,
                content_type,
                storage_kind,
                content,
                object_path,
                thumbnail_path,
                created_at
            ) VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7)
            ",
            params![
                prepared.content_hash,
                prepared.content_type,
                prepared.storage_kind,
                prepared.content,
                prepared.object_rel_path,
                prepared.thumbnail_rel_path,
                prepared.created_at,
            ],
        )?;
        Ok(conn.last_insert_rowid())
    }

    fn write_object_if_missing(&self, rel_path: &str, bytes: &[u8]) -> Result<()> {
        let full_path = self.objects_dir.parent().unwrap().join(rel_path);
        if full_path.exists() {
            return Ok(());
        }

        let parent = full_path
            .parent()
            .ok_or_else(|| anyhow::anyhow!("invalid object path: {}", full_path.display()))?;
        fs::create_dir_all(parent)?;
        fs::write(full_path, bytes)?;
        Ok(())
    }

    fn ensure_thumbnail_for_record(
        &self,
        conn: &Connection,
        record: &mut HistoryRecord,
    ) -> Result<()> {
        if record.content_type != "image" || record.thumbnail_path.is_some() {
            return Ok(());
        }

        let Some(object_path) = record.object_path.as_ref() else {
            return Ok(());
        };

        let bytes = fs::read(object_path)?;
        let thumbnail_bytes = create_thumbnail_bytes(&bytes)?;
        let rel_path = thumbnail_object_rel_path(&record.content_hash);
        self.write_object_if_missing(&rel_path, &thumbnail_bytes)?;

        let full_path = self
            .db_path
            .parent()
            .ok_or_else(|| anyhow::anyhow!("failed to resolve clipboard db parent directory"))?
            .join(&rel_path);
        let full_path_string = full_path.to_string_lossy().into_owned();

        conn.execute(
            "UPDATE clipboard_records SET thumbnail_path = ?1 WHERE id = ?2",
            params![rel_path, record.id],
        )?;
        record.thumbnail_path = Some(full_path_string);
        Ok(())
    }
}

impl HistoryRecord {
    pub fn to_payload(&self) -> serde_json::Value {
        serde_json::json!({
            "id": self.id,
            "content_hash": self.content_hash,
            "content_type": self.content_type,
            "storage_kind": self.storage_kind,
            "content": self.content,
            "object_path": self.object_path,
            "thumbnail_path": self.thumbnail_path,
            "created_at": self.created_at,
        })
    }
}

impl PreparedRecord {
    fn from_clipboard(clipboard: &ClipboardReadResult) -> Result<Self> {
        let content_type = clipboard
            .payload
            .get("content_type")
            .and_then(|value| value.as_str())
            .unwrap_or("unknown")
            .to_string();
        let created_at = now_ts();

        match content_type.as_str() {
            "empty" => {
                let bytes = Vec::new();
                let hash = hash_content(&bytes);
                Ok(Self {
                    content_hash: hash,
                    content_type,
                    storage_kind: "inline",
                    content: Some(String::new()),
                    object_rel_path: None,
                    thumbnail_rel_path: None,
                    object_bytes: None,
                    thumbnail_bytes: None,
                    created_at,
                })
            }
            "file" => {
                let paths = clipboard
                    .payload
                    .get("uris")
                    .and_then(|value| value.as_array())
                    .map(|uris| {
                        uris.iter()
                            .filter_map(|uri| uri.as_str())
                            .map(uri_to_path_like)
                            .collect::<Vec<_>>()
                    })
                    .unwrap_or_default();
                let joined = paths.join("\n");
                let hash = hash_content(joined.as_bytes());

                Ok(Self {
                    content_hash: hash,
                    content_type,
                    storage_kind: "inline",
                    content: Some(joined),
                    object_rel_path: None,
                    thumbnail_rel_path: None,
                    object_bytes: None,
                    thumbnail_bytes: None,
                    created_at,
                })
            }
            "text" => {
                let text = clipboard
                    .payload
                    .get("value")
                    .and_then(|value| value.as_str())
                    .unwrap_or_default()
                    .to_string();
                let bytes = text.as_bytes();
                let hash = hash_content(bytes);

                if bytes.len() <= SMALL_TEXT_INLINE_LIMIT {
                    Ok(Self {
                        content_hash: hash,
                        content_type,
                        storage_kind: "inline",
                        content: Some(text),
                        object_rel_path: None,
                        thumbnail_rel_path: None,
                        object_bytes: None,
                        thumbnail_bytes: None,
                        created_at,
                    })
                } else {
                    let rel_path = object_rel_path(&hash);
                    Ok(Self {
                        content_hash: hash,
                        content_type,
                        storage_kind: "object",
                        content: None,
                        object_rel_path: Some(rel_path),
                        thumbnail_rel_path: None,
                        object_bytes: Some(bytes.to_vec()),
                        thumbnail_bytes: None,
                        created_at,
                    })
                }
            }
            "image" => {
                let bytes = clipboard.binary_data.clone().unwrap_or_default();
                let hash = hash_content(&bytes);
                let rel_path = object_rel_path(&hash);
                let thumbnail_bytes = create_thumbnail_bytes(&bytes)?;
                let thumbnail_rel_path = thumbnail_object_rel_path(&hash);

                Ok(Self {
                    content_hash: hash,
                    content_type,
                    storage_kind: "object",
                    content: None,
                    object_rel_path: Some(rel_path),
                    thumbnail_rel_path: Some(thumbnail_rel_path),
                    object_bytes: Some(bytes),
                    thumbnail_bytes: Some(thumbnail_bytes),
                    created_at,
                })
            }
            _ => {
                let bytes = clipboard.binary_data.clone().unwrap_or_default();
                let hash = hash_content(&bytes);
                let rel_path = object_rel_path(&hash);

                Ok(Self {
                    content_hash: hash,
                    content_type,
                    storage_kind: "object",
                    content: None,
                    object_rel_path: Some(rel_path),
                    thumbnail_rel_path: None,
                    object_bytes: Some(bytes),
                    thumbnail_bytes: None,
                    created_at,
                })
            }
        }
    }
}

fn daemon_data_dir() -> Result<PathBuf> {
    if let Some(path) = env::var_os("MORE_CLIPBOARD_DAEMON_DATA_DIR") {
        return Ok(PathBuf::from(path));
    }
    if let Some(path) = env::var_os("XDG_DATA_HOME") {
        return Ok(PathBuf::from(path).join("more_clipboard"));
    }
    if let Some(home) = env::var_os("HOME") {
        return Ok(PathBuf::from(home)
            .join(".local")
            .join("share")
            .join("more_clipboard"));
    }
    Ok(env::current_dir()?.join("data"))
}

fn uri_to_path_like(uri: &str) -> String {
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
    percent_decode(path)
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

fn hash_content(bytes: &[u8]) -> String {
    let mut hasher = Sha256::new();
    hasher.update(bytes);
    let digest = hasher.finalize();
    hex_encode(&digest)
}

fn object_rel_path(hash: &str) -> String {
    let (dir, file) = hash.split_at(2);
    format!("objects/{dir}/{file}")
}

fn thumbnail_object_rel_path(hash: &str) -> String {
    let (dir, file) = hash.split_at(2);
    format!("objects/{dir}/{file}.thumb.png")
}

fn hex_encode(bytes: &[u8]) -> String {
    let mut out = String::with_capacity(bytes.len() * 2);
    for byte in bytes {
        use std::fmt::Write as _;
        let _ = write!(&mut out, "{byte:02x}");
    }
    out
}

fn now_ts() -> i64 {
    use std::time::{SystemTime, UNIX_EPOCH};

    SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .map(|duration| duration.as_millis() as i64)
        .unwrap_or_default()
}

fn ensure_column(conn: &Connection, table: &str, column: &str, definition: &str) -> Result<()> {
    let mut stmt = conn.prepare(&format!("PRAGMA table_info({table})"))?;
    let mut rows = stmt.query([])?;
    while let Some(row) = rows.next()? {
        let existing: String = row.get(1)?;
        if existing == column {
            return Ok(());
        }
    }

    conn.execute(
        &format!("ALTER TABLE {table} ADD COLUMN {column} {definition}"),
        [],
    )?;
    Ok(())
}

fn create_thumbnail_bytes(bytes: &[u8]) -> Result<Vec<u8>> {
    let image = ImageReader::new(Cursor::new(bytes))
        .with_guessed_format()?
        .decode()?;
    let thumbnail = image.thumbnail(320, 320);
    let mut out = Cursor::new(Vec::new());
    thumbnail.write_to(&mut out, ImageFormat::Png)?;
    Ok(out.into_inner())
}
