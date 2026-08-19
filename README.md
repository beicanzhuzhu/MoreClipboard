# MoreClipboard

MoreClipboard is a cross-device clipboard synchronization system built for a database course project. It includes a Rust HTTP backend, a Linux Rust daemon, and a Flutter client for desktop and mobile UI.

## Features

- User registration, login, JWT authentication, token refresh, and logout.
- Cloud clipboard upload and history for text, images, files, and binary objects.
- SHA-256 object deduplication: clipboard records reference objects by hash.
- PostgreSQL schema with constraints, indexes, relationships, and demo data loading.
- Linux daemon for local clipboard monitoring, SQLite cache, cloud sync, and SSE events.
- Flutter client with home, history, user, friends, and sharing pages.
- Friend requests and clipboard sharing between users.
- Demo dataset with 4 users, 300 clipboard records, 230 deduplicated objects, and 43 shares.

## Repository Layout

```text
MoreClipboard/
├── backend/              # Rust Axum HTTP API server
├── daemon/               # Linux Rust daemon, local clipboard bridge
├── frontend/             # Flutter application
├── data/                 # Demo SQL data, fixtures, object-store export, load script
├── docs/                 # Architecture, database notes, runbook, ER diagram
└── scripts/              # Helper scripts for local development
```

## Quick Start

### 1. Load demo data

Create a PostgreSQL database, then import the demo dataset:

```bash
cd MoreClipboard
DATABASE_URL='postgres://postgres:postgres@localhost:5432/moreclipboard' \
LOCAL_OBJECT_STORE_DIR="$PWD/data/object-store" \
./data/load_demo_data.sh --yes
```

Demo accounts:

```text
alice / 123456
bob   / 123456
carol / 123456
dave  / 123456
```

### 2. Start backend

```bash
cd backend
cp .env.example .env
```

Edit `.env`, then run:

```bash
DATABASE_URL='postgres://postgres:postgres@localhost:5432/moreclipboard' \
JWT_SECRET='dev-moreclipboard-secret' \
LOCAL_OBJECT_STORE_DIR='../data/object-store' \
cargo run
```

The backend listens on `http://127.0.0.1:3100` by default.

### 3. Start Linux daemon

```bash
cd daemon
MORE_CLIPBOARD_API_BASE='http://127.0.0.1:3100/api/v1' cargo run
```

The daemon listens on `127.0.0.1:9001` and is used by the Linux Flutter client.

### 4. Start Flutter client

Linux desktop:

```bash
cd frontend
flutter run -d linux
```

Android development against local backend:

```bash
adb reverse tcp:3100 tcp:3100
cd frontend
flutter run
```

Use backend URL `http://127.0.0.1:3100/api/v1` in the login page.

## Validation

```bash
cd backend && cargo fmt --check && cargo check
cd ../daemon && cargo fmt --check && cargo check
cd ../frontend && flutter analyze
```

## Documentation

- [Architecture](docs/ARCHITECTURE.md)
- [Database Notes](docs/DATABASE.md)
- [Runbook](docs/RUNBOOK.md)
- [ER Diagram](docs/moreclipboard_er.png)

