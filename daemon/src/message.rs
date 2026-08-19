use serde::{Deserialize, Serialize};
use serde_json::{Value, json};

use crate::message_constants::{
    auth_actions, clipboard_actions, connection_actions, domains, settings_actions, social_actions,
};

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct Message {
    pub domain: String,
    pub action: String,
    #[serde(default)]
    pub payload: Value,
    #[serde(skip)]
    pub binary_data: Option<Vec<u8>>,
}

impl Message {
    pub fn local_updated_payload(payload: Value) -> Self {
        Self::response(
            domains::CLIPBOARD,
            clipboard_actions::LOCAL_UPDATED,
            payload,
        )
    }

    pub fn local_updated_payload_with_binary(payload: Value, binary_data: Option<Vec<u8>>) -> Self {
        let mut message = Self::local_updated_payload(payload);
        message.binary_data = binary_data;
        message
    }

    pub fn local_updated(value: impl Into<String>) -> Self {
        Self::local_updated_payload(json!({ "value": value.into() }))
    }

    pub fn cloud_updated_payload(payload: Value) -> Self {
        Self::response(
            domains::CLIPBOARD,
            clipboard_actions::CLOUD_UPDATED,
            payload,
        )
    }

    pub fn cloud_updated_payload_with_binary(payload: Value, binary_data: Option<Vec<u8>>) -> Self {
        let mut message = Self::cloud_updated_payload(payload);
        message.binary_data = binary_data;
        message
    }

    pub fn cloud_updated(value: impl Into<String>) -> Self {
        Self::cloud_updated_payload(json!({
            "content_type": "text",
            "value": value.into(),
        }))
    }

    pub fn history_updated(payload: Value) -> Self {
        Self::response(
            domains::CLIPBOARD,
            clipboard_actions::HISTORY_UPDATED,
            payload,
        )
    }

    pub fn history_image_loaded(payload: Value, binary_data: Option<Vec<u8>>) -> Self {
        let mut message = Self::response(
            domains::CLIPBOARD,
            clipboard_actions::HISTORY_IMAGE_LOADED,
            payload,
        );
        message.binary_data = binary_data;
        message
    }

    pub fn auth_updated(payload: Value) -> Self {
        Self::response(domains::AUTH, auth_actions::AUTH_UPDATED, payload)
    }

    pub fn settings_updated(payload: Value) -> Self {
        Self::response(
            domains::SETTINGS,
            settings_actions::SETTINGS_UPDATED,
            payload,
        )
    }

    pub fn social_updated(payload: Value) -> Self {
        Self::response(domains::SOCIAL, social_actions::SOCIAL_UPDATED, payload)
    }

    pub fn error(message: impl Into<String>) -> Self {
        Self {
            domain: domains::CONNECTION.to_string(),
            action: connection_actions::ERROR.to_string(),
            payload: json!({ "message": message.into() }),
            binary_data: None,
        }
    }

    fn response(domain: &str, action: &str, payload: Value) -> Self {
        Self {
            domain: domain.to_string(),
            action: action.to_string(),
            payload,
            binary_data: None,
        }
    }
}
