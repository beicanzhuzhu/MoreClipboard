# MoreClipboard Runbook

This runbook verifies the complete system: PostgreSQL, Rust backend, Linux daemon, Flutter Linux client, and Flutter Android client.

## 1. Backend

### Environment

```bash
cd backend
cp .env.example .env
```

Required variables:

```text
DATABASE_URL=postgres://postgres:postgres@localhost:5432/moreclipboard
JWT_SECRET=change-this-secret
LOCAL_OBJECT_STORE_DIR=../data/object-store
```

### Start

```bash
cd backend
DATABASE_URL='postgres://postgres:postgres@localhost:5432/moreclipboard' \
JWT_SECRET='change-this-secret' \
LOCAL_OBJECT_STORE_DIR='../data/object-store' \
cargo run
```

Default address: `http://127.0.0.1:3100`.

Health check:

```bash
curl http://127.0.0.1:3100/health
```

## 2. Demo Data

From the repository root:

```bash
DATABASE_URL='postgres://postgres:postgres@localhost:5432/moreclipboard' \
LOCAL_OBJECT_STORE_DIR="$PWD/data/object-store" \
./data/load_demo_data.sh --yes
```

This truncates and reloads:

```text
users
objects
clipboard_items
friendships
shares
```

Demo accounts:

```text
alice / 123456
bob   / 123456
carol / 123456
dave  / 123456
```

## 3. Linux Client

Linux uses the Rust daemon as a local clipboard bridge.

Start daemon:

```bash
cd daemon
MORE_CLIPBOARD_API_BASE='http://127.0.0.1:3100/api/v1' cargo run
```

Start Flutter:

```bash
cd frontend
flutter run -d linux
```

Smoke test:

1. Log in with `alice / 123456`.
2. Open Home and verify local/cloud clipboard panels.
3. Open History and verify cloud history is loaded.
4. Click "同步到本地" on a text record and verify system clipboard content changes.
5. Open Friends and verify friend/share data is visible.

## 4. Android Client

Android does not use the daemon; it directly calls the HTTP backend.

If the backend is running on the development machine:

```bash
adb reverse tcp:3100 tcp:3100
cd frontend
flutter run
```

Use backend URL:

```text
http://127.0.0.1:3100/api/v1
```

Smoke test:

1. Log in with a demo account.
2. Upload local clipboard to cloud.
3. Open History and verify records.
4. Share the current cloud clipboard to a friend.

## 5. Checks

```bash
cd backend && cargo fmt --check && cargo check
cd ../daemon && cargo fmt --check && cargo check
cd ../frontend && flutter analyze
```
