import 'dart:io';
import 'package:device_info_plus/device_info_plus.dart';
import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../models/account_models.dart';

class LocalDeviceIdentity {
  const LocalDeviceIdentity({
    required this.deviceId,
    required this.deviceName,
    required this.modelLabel,
    required this.osLabel,
    required this.category,
    required this.platform,
    this.lanIp,
  });

  final String deviceId;
  final String deviceName;
  final String modelLabel;
  final String osLabel;
  final DeviceCategory category;
  final String platform;
  final String? lanIp;
}

/// 跨平台自动读取真实设备名称、硬件机型（含 iPad Air / iPhone 完整机型表）、唯一设备 ID 与真实局域网 IP
class DeviceIdentityService {
  static const _deviceIdKey = 'desklink_local_device_id';
  static const _customNameKey = 'desklink_local_custom_name';

  Future<LocalDeviceIdentity> detect() async {
    final prefs = await SharedPreferences.getInstance();
    final customName = prefs.getString(_customNameKey)?.trim();
    final plugin = DeviceInfoPlugin();

    String detectedName = '我的设备';
    String modelLabel = '';
    String osLabel = '';
    DeviceCategory category = DeviceCategory.computer;
    String platform = 'windows';

    try {
      if (!kIsWeb && Platform.isWindows) {
        final info = await plugin.windowsInfo
            .timeout(const Duration(milliseconds: 600));
        final compName = info.computerName.trim();
        detectedName = compName.isNotEmpty
            ? compName
            : (Platform.environment['COMPUTERNAME'] ?? Platform.localHostname);
        final memGb = (info.systemMemoryInMegabytes / 1024).round();
        final isWin11 = info.buildNumber >= 22000;
        osLabel = '${isWin11 ? "Windows 11" : "Windows 10"} (Build ${info.buildNumber})';
        modelLabel = '${info.numberOfCores} 核 · ${memGb}GB 内存';
        category = DeviceCategory.computer;
        platform = 'windows';
      } else if (!kIsWeb && Platform.isIOS) {
        final info = await plugin.iosInfo;
        final machine = info.utsname.machine;
        final prettyModel = mapAppleMachineIdentifier(machine) ?? info.model;
        final userName = info.name.trim();
        detectedName = (userName.isNotEmpty &&
                userName.toLowerCase() != 'iphone' &&
                userName.toLowerCase() != 'ipad')
            ? '$userName ($prettyModel)'
            : prettyModel;
        modelLabel = prettyModel;
        osLabel = '${info.systemName} ${info.systemVersion}';
        category = DeviceCategory.mobile;
        platform = prettyModel.toLowerCase().contains('ipad') ? 'ipados' : 'ios';
      } else if (!kIsWeb && Platform.isMacOS) {
        final info = await plugin.macOsInfo;
        detectedName = info.computerName.trim().isNotEmpty
            ? info.computerName.trim()
            : Platform.localHostname;
        modelLabel = info.model;
        osLabel = 'macOS ${info.osRelease}';
        category = DeviceCategory.computer;
        platform = 'macos';
      }
    } catch (_) {
      detectedName =
          kIsWeb ? 'Web 浏览器' : (Platform.environment['COMPUTERNAME'] ?? Platform.localHostname);
      osLabel = kIsWeb ? 'Web' : Platform.operatingSystem;
    }

    final finalName =
        (customName != null && customName.isNotEmpty) ? customName : detectedName;

    var deviceId = prefs.getString(_deviceIdKey);
    if (deviceId == null || deviceId.isEmpty) {
      deviceId = sanitizeDeviceId(detectedName);
      await prefs.setString(_deviceIdKey, deviceId);
    }

    final lanIp = await detectPreferredLanIp()
        .timeout(const Duration(milliseconds: 400), onTimeout: () => null);

    return LocalDeviceIdentity(
      deviceId: deviceId,
      deviceName: finalName,
      modelLabel: modelLabel,
      osLabel: osLabel,
      category: category,
      platform: platform,
      lanIp: lanIp,
    );
  }

  Future<void> saveCustomDeviceName(String name) async {
    final prefs = await SharedPreferences.getInstance();
    final trimmed = name.trim();
    if (trimmed.isEmpty) {
      await prefs.remove(_customNameKey);
    } else {
      await prefs.setString(_customNameKey, trimmed);
    }
  }

  static String sanitizeDeviceId(String raw) {
    final s = raw.toLowerCase().replaceAll(RegExp(r'[^a-z0-9]'), '-');
    final collapsed = s.replaceAll(RegExp(r'-+'), '-').replaceAll(RegExp(r'^-|-$'), '');
    return collapsed.isEmpty
        ? 'device-${DateTime.now().millisecondsSinceEpoch}'
        : collapsed;
  }

  /// 读取本机真实物理局域网或 Tailscale IP（过滤代理 198.18.x.x TUN 与 WSL/Hyper-V 网卡）
  static Future<String?> detectPreferredLanIp() async {
    if (kIsWeb) return null;
    try {
      final ifaces = await NetworkInterface.list(
        type: InternetAddressType.IPv4,
        includeLoopback: false,
      );
      String? fallback;
      for (final iface in ifaces) {
        final lower = iface.name.toLowerCase();
        if (lower.contains('tun') ||
            lower.contains('wsl') ||
            lower.contains('vethernet') ||
            lower.contains('hyper-v') ||
            lower.contains('clash') ||
            lower.contains('vmware')) {
          continue;
        }
        for (final addr in iface.addresses) {
          final ip = addr.address;
          if (ip.startsWith('198.18.') ||
              ip.startsWith('198.19.') ||
              ip.startsWith('169.254.')) {
            continue;
          }
          if (ip.startsWith('192.168.') || ip.startsWith('10.')) {
            return ip;
          }
          fallback ??= ip;
        }
      }
      return fallback;
    } catch (_) {
      return null;
    }
  }

  /// Apple utsname.machine -> 人类可读精准机型名（覆盖常见 iPad Air / iPad Pro / iPhone 机型）
  static String? mapAppleMachineIdentifier(String id) {
    const map = <String, String>{
      // iPad Air
      'iPad13,1': 'iPad Air (第 4 代)',
      'iPad13,2': 'iPad Air (第 4 代)',
      'iPad13,16': 'iPad Air (M1)',
      'iPad13,17': 'iPad Air (M1)',
      'iPad14,8': 'iPad Air (11 英寸, M2)',
      'iPad14,9': 'iPad Air (11 英寸, M2)',
      'iPad14,10': 'iPad Air (13 英寸, M2)',
      'iPad14,11': 'iPad Air (13 英寸, M2)',
      'iPad15,3': 'iPad Air (11 英寸, M3)',
      'iPad15,4': 'iPad Air (11 英寸, M3)',
      'iPad15,5': 'iPad Air (13 英寸, M3)',
      'iPad15,6': 'iPad Air (13 英寸, M3)',
      // iPad Pro
      'iPad14,3': 'iPad Pro (11 英寸, M2)',
      'iPad14,4': 'iPad Pro (11 英寸, M2)',
      'iPad14,5': 'iPad Pro (12.9 英寸, M2)',
      'iPad14,6': 'iPad Pro (12.9 英寸, M2)',
      'iPad16,3': 'iPad Pro (11 英寸, M4)',
      'iPad16,4': 'iPad Pro (11 英寸, M4)',
      'iPad16,5': 'iPad Pro (13 英寸, M4)',
      'iPad16,6': 'iPad Pro (13 英寸, M4)',
      // iPhone
      'iPhone14,2': 'iPhone 13 Pro',
      'iPhone14,3': 'iPhone 13 Pro Max',
      'iPhone14,4': 'iPhone 13 mini',
      'iPhone14,5': 'iPhone 13',
      'iPhone14,7': 'iPhone 14',
      'iPhone14,8': 'iPhone 14 Plus',
      'iPhone15,2': 'iPhone 14 Pro',
      'iPhone15,3': 'iPhone 14 Pro Max',
      'iPhone15,4': 'iPhone 15',
      'iPhone15,5': 'iPhone 15 Plus',
      'iPhone16,1': 'iPhone 15 Pro',
      'iPhone16,2': 'iPhone 15 Pro Max',
      'iPhone17,1': 'iPhone 16 Pro',
      'iPhone17,2': 'iPhone 16 Pro Max',
      'iPhone17,3': 'iPhone 16',
      'iPhone17,4': 'iPhone 16 Plus',
    };
    return map[id];
  }
}
