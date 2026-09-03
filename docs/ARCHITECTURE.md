# MoreClipboard Architecture

## Overview

MoreClipboard is organized as a monorepo with three runnable components:

- `backend/`: Rust Axum server. It owns authentication, PostgreSQL persistence, object metadata, object files, friend relationships, shares, and SSE events.
- `daemon/`: Linux Rust daemon. It monitors the local clipboard, stores a small local SQLite cache, talks to the backend, and bridges messages to Flutter through a TCP socket.
- `frontend/`: Flutter client. On Linux it talks to the Rust daemon through `127.0.0.1:9001`; on Android the same UI talks to an in-process Kotlin daemon through Flutter platform channels.

## Runtime Data Flow

### Login

1. Flutter sends username, password, and backend base URL.
2. Linux mode sends this as a socket message to the Rust daemon; Android mode sends the same message to the Kotlin daemon.
3. Backend verifies the password hash and returns access/refresh JWTs.
4. The client stores session state and uses the access token in later requests.

### Upload Local Clipboard To Cloud

1. daemon reads the local clipboard as text, image, file, or binary content.
2. daemon calculates a SHA-256 hash and uploads content to the backend.
3. backend writes metadata into `objects` and creates a new `clipboard_items` row.
4. duplicate content reuses the same `objects.hash`.
5. backend publishes an SSE `clipboard_updated` event.

### Sync Cloud Clipboard To Local

1. Flutter asks to apply a cloud clipboard hash to local clipboard.
2. daemon first checks local SQLite/object cache.
3. if not cached, daemon downloads full object content from backend.
4. daemon writes the object into the system clipboard.
5. Flutter receives `local_updated`.

### History Preview

1. Flutter requests history.
2. Backend returns metadata and preview data only.
3. Text preview is length-limited.
4. Image preview uses thumbnail endpoint.
5. Full content is downloaded only when explicitly requested.

### Friend And Share

1. Users search by username.
2. One user sends a friend request.
3. The other user accepts or rejects it.
4. A user can share a clipboard item only to a friend.
5. Accepting a share copies the source clipboard object into the receiver's `clipboard_items`.

## Backend Structure

```text
backend/
├── src/api/              # Axum routes and request/response mapping
├── src/application/      # Business logic
├── src/infrastructure/   # PostgreSQL, JWT, password hash, object store
├── src/domain/           # Shared domain types
└── migrations/           # PostgreSQL schema
```

Important tables:

- `users`: account identity and password hash.
- `objects`: deduplicated object metadata, keyed by SHA-256 hash.
- `clipboard_items`: per-user clipboard history, referencing `objects`.
- `friendships`: friend requests and accepted relationships.
- `shares`: clipboard sharing records.

## Daemon Structure

```text
daemon/
└── src/
    ├── main.rs                 # TCP server and task orchestration
    ├── dispatcher.rs           # message dispatcher and sync logic
    ├── clipboard_monitor.rs    # local clipboard watcher
    ├── clipboard_service.rs    # local clipboard read/write
    ├── clipboard_store.rs      # SQLite local cache
    ├── cloud_client.rs         # backend HTTP client
    ├── message.rs              # socket message structure
    └── message_constants.rs    # message domains/actions
```

The daemon is intentionally small: it keeps Linux-specific clipboard logic out of Flutter and lets the UI use one high-level message protocol.

## Frontend Structure

```text
frontend/
└── lib/
    ├── core/          # backend/socket/coordinator/message infrastructure
    ├── models/        # clipboard and history models
    ├── pages/         # UI pages
    ├── providers/     # ChangeNotifier state
    └── widgets/       # reusable widgets
```

Platform behavior:

- Linux desktop: Flutter -> `SocketMessageBackend` -> TCP socket -> Rust daemon -> backend.
- Android: Flutter -> `AndroidNativeBackend` -> Method/Event channels -> Kotlin daemon -> backend.

Both adapters implement the same Flutter `MessageBackend` abstraction. Providers and pages only consume the shared `domain/action/payload/binaryData` contract and contain no platform branches.

## Android Kotlin Daemon

The Android daemon is hosted by a sticky foreground service and is independent from the Flutter activity lifecycle. It owns:

- Android clipboard observation and reading/writing.
- Local clipboard history and a durable pending-upload queue.
- Authentication/session refresh and cloud HTTP requests.
- The SSE connection, heartbeat timeout, reconnection, and reconnect reconciliation.
- Loop suppression for clipboard values written from the cloud.
- HyperOS island notifications with a normal Android notification fallback.

Closing the Flutter UI only detaches its event listener. It does not stop clipboard monitoring or SSE. If background synchronization was previously enabled, the service is restored after boot or an application update.

Android 10 and later normally restrict background clipboard reads. The rooted deployment therefore uses a narrowly scoped LSPosed module to allow reads for `com.bcyz.moreclipboard`; networking, persistence, notifications, and synchronization remain in the application process rather than `system_server`.

## Deployment Notes

Backend environment variables:

- `DATABASE_URL`: PostgreSQL connection string.
- `JWT_SECRET`: JWT signing secret.
- `LOCAL_OBJECT_STORE_DIR`: local object file directory.
- `BIND_ADDR`: optional bind address, default `0.0.0.0:3100`.
- `MAX_UPLOAD_BYTES`: optional upload limit, default 100 MiB.

The object-store directory must match the imported `objects.hash` rows. For demo data, use `data/object-store`.

