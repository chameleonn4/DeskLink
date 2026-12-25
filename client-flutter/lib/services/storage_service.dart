import 'package:shared_preferences/shared_preferences.dart';
import '../models/host_profile.dart';

class StorageService {
  static const _hostsKey = 'desklink_hosts_v1';
  static const _touchModeKey = 'desklink_touch_mode';
  static const _mapCmdKey = 'desklink_map_cmd_to_ctrl';
  static const _reduceTransKey = 'desklink_reduce_transparency';
  static const _sensitivityKey = 'desklink_trackpad_sensitivity';
  static const _aspectModeKey = 'desklink_aspect_mode';
  static const _privacyEnabledKey = 'desklink_privacy_default_enabled';
  static const _privacyPresetKey = 'desklink_privacy_preset';
  static const _blockLocalInputKey = 'desklink_privacy_block_local';
  static const _closeActionKey = 'desklink_close_action';
  static const _themeModeKey = 'desklink_theme_mode';

  Future<List<HostProfile>> loadHosts() async {
    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getString(_hostsKey);
    if (raw == null || raw.isEmpty) {
      return [
        HostProfile(
          id: 'default-desktop',
          name: '我的 Windows 台式机 (RTX 5070 Ti)',
          mode: ConnectionMode.direct,
          serverUrl: 'ws://127.0.0.1:19820/ws',
          targetDeviceId: 'desktop-main',
          accessCode: '',
          note: '局域网或 Tailscale 直连地址，首次使用请填写台式机 Host 控制台显示的访问密码',
        ),
      ];
    }
    try {
      return HostProfile.decodeList(raw);
    } catch (_) {
      return [];
    }
  }

  Future<void> saveHosts(List<HostProfile> hosts) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_hostsKey, HostProfile.encodeList(hosts));
  }

  Future<AppPreferences> loadPreferences() async {
    final prefs = await SharedPreferences.getInstance();
    final touchRaw = prefs.getString(_touchModeKey);
    return AppPreferences(
      defaultTouchMode: touchRaw == TouchInputMode.directTouch.name
          ? TouchInputMode.directTouch
          : TouchInputMode.trackpad,
      mapCommandToControl: prefs.getBool(_mapCmdKey) ?? true,
      reduceTransparency: prefs.getBool(_reduceTransKey) ?? false,
      trackpadSensitivity: prefs.getDouble(_sensitivityKey) ?? 1.4,
      defaultAspectMode:
          DisplayAspectMode.fromId(prefs.getString(_aspectModeKey)),
      defaultPrivacyEnabled: prefs.getBool(_privacyEnabledKey) ?? false,
      defaultPrivacyPreset:
          PrivacyPresetOption.fromId(prefs.getString(_privacyPresetKey)),
      defaultBlockLocalInput: prefs.getBool(_blockLocalInputKey) ?? true,
      closeAction: CloseActionMode.fromId(prefs.getString(_closeActionKey)),
      themeMode: AppThemeMode.fromId(prefs.getString(_themeModeKey)),
    );
  }

  Future<void> savePreferences(AppPreferences p) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_touchModeKey, p.defaultTouchMode.name);
    await prefs.setBool(_mapCmdKey, p.mapCommandToControl);
    await prefs.setBool(_reduceTransKey, p.reduceTransparency);
    await prefs.setDouble(_sensitivityKey, p.trackpadSensitivity);
    await prefs.setString(_aspectModeKey, p.defaultAspectMode.id);
    await prefs.setBool(_privacyEnabledKey, p.defaultPrivacyEnabled);
    await prefs.setString(_privacyPresetKey, p.defaultPrivacyPreset.id);
    await prefs.setBool(_blockLocalInputKey, p.defaultBlockLocalInput);
    await prefs.setString(_closeActionKey, p.closeAction.id);
    await prefs.setString(_themeModeKey, p.themeMode.id);
  }
}
