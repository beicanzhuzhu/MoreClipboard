pub mod domains {
    pub const CLIPBOARD: &str = "clipboard";
    pub const CONNECTION: &str = "connection";
    pub const AUTH: &str = "auth";
    pub const SETTINGS: &str = "settings";
    pub const SOCIAL: &str = "social";
}

pub mod clipboard_actions {
    pub const SYNC_LOCAL: &str = "sync_local";
    pub const SYNC_CLOUD: &str = "sync_cloud";
    pub const UPLOAD_LOCAL_TO_CLOUD: &str = "upload_local_to_cloud";
    pub const APPLY_CLOUD_TO_LOCAL: &str = "apply_cloud_to_local";
    pub const SET_LOCAL: &str = "set_local";
    pub const QUERY_HISTORY: &str = "query_history";
    pub const FETCH_HISTORY_IMAGE: &str = "fetch_history_image";
    pub const LOCAL_UPDATED: &str = "local_updated";
    pub const CLOUD_UPDATED: &str = "cloud_updated";
    pub const HISTORY_UPDATED: &str = "history_updated";
    pub const HISTORY_IMAGE_LOADED: &str = "history_image_loaded";
}

pub mod auth_actions {
    pub const STATUS: &str = "status";
    pub const LOGIN: &str = "login";
    pub const REGISTER: &str = "register";
    pub const LOGOUT: &str = "logout";
    pub const AUTH_UPDATED: &str = "auth_updated";
}

pub mod settings_actions {
    pub const STATUS: &str = "status";
    pub const SET_SERVER: &str = "set_server";
    pub const SET_SYNC_SETTINGS: &str = "set_sync_settings";
    pub const SETTINGS_UPDATED: &str = "settings_updated";
}

pub mod social_actions {
    pub const REFRESH: &str = "refresh";
    pub const SEARCH_USERS: &str = "search_users";
    pub const ADD_FRIEND: &str = "add_friend";
    pub const ACCEPT_FRIEND: &str = "accept_friend";
    pub const REJECT_FRIEND: &str = "reject_friend";
    pub const SHARE_CLIPBOARD: &str = "share_clipboard";
    pub const ACCEPT_SHARE: &str = "accept_share";
    pub const REJECT_SHARE: &str = "reject_share";
    pub const SOCIAL_UPDATED: &str = "social_updated";
}

pub mod connection_actions {
    #![allow(dead_code)]
    pub const CONNECTING: &str = "connecting";
    pub const CONNECTED: &str = "connected";
    pub const DISCONNECTED: &str = "disconnected";
    pub const RECONNECTING: &str = "reconnecting";
    pub const ERROR: &str = "error";
}
