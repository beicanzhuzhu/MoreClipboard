class MessageDomains {
  static const clipboard = 'clipboard';
  static const connection = 'connection';
  static const auth = 'auth';
  static const settings = 'settings';
  static const social = 'social';
}

class ClipboardActions {
  static const syncLocal = 'sync_local';
  static const syncCloud = 'sync_cloud';
  static const uploadLocalToCloud = 'upload_local_to_cloud';
  static const applyCloudToLocal = 'apply_cloud_to_local';
  static const setLocal = 'set_local';
  static const queryHistory = 'query_history';
  static const fetchHistoryImage = 'fetch_history_image';
  static const localUpdated = 'local_updated';
  static const cloudUpdated = 'cloud_updated';
  static const historyUpdated = 'history_updated';
  static const historyImageLoaded = 'history_image_loaded';
}

class AuthActions {
  static const status = 'status';
  static const login = 'login';
  static const register = 'register';
  static const logout = 'logout';
  static const authUpdated = 'auth_updated';
}

class SettingsActions {
  static const status = 'status';
  static const setServer = 'set_server';
  static const setSyncSettings = 'set_sync_settings';
  static const settingsUpdated = 'settings_updated';
}

class SocialActions {
  static const refresh = 'refresh';
  static const searchUsers = 'search_users';
  static const addFriend = 'add_friend';
  static const acceptFriend = 'accept_friend';
  static const rejectFriend = 'reject_friend';
  static const shareClipboard = 'share_clipboard';
  static const acceptShare = 'accept_share';
  static const rejectShare = 'reject_share';
  static const socialUpdated = 'social_updated';
}

class ConnectionActions {
  static const connecting = 'connecting';
  static const connected = 'connected';
  static const disconnected = 'disconnected';
  static const reconnecting = 'reconnecting';
  static const error = 'error';
}
