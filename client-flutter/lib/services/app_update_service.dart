import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

/// 当前客户端语义化版本号（与 GitHub Release Tag 对应）
const String kAppVersion = '1.2.4';
const String kGitHubRepo = 'chameleonn4/DeskLink';

/// GitHub Release 更新元数据
class ReleaseUpdateInfo {
  const ReleaseUpdateInfo({
    required this.version,
    required this.tagName,
    required this.title,
    required this.releaseNotes,
    required this.htmlUrl,
    this.setupAssetName = '',
    this.setupDownloadUrl = '',
    this.setupSizeBytes = 0,
    this.publishedAt = '',
  });

  final String version;
  final String tagName;
  final String title;
  final String releaseNotes;
  final String htmlUrl;
  final String setupAssetName;
  final String setupDownloadUrl;
  final int setupSizeBytes;
  final String publishedAt;

  bool get hasWindowsSetup => setupDownloadUrl.isNotEmpty;

  String get formattedSize {
    if (setupSizeBytes <= 0) return '';
    final mb = setupSizeBytes / (1024 * 1024);
    return '${mb.toStringAsFixed(1)} MB';
  }

  static ReleaseUpdateInfo? fromGitHubJson(Map<String, dynamic> map) {
    final tag = (map['tag_name'] as String? ?? '').trim();
    if (tag.isEmpty) return null;
    final cleanVer = normalizeVersion(tag);
    if (cleanVer.isEmpty) return null;

    String assetName = '';
    String downloadUrl = '';
    int sizeBytes = 0;

    final assets = map['assets'] as List<dynamic>? ?? const [];
    for (final raw in assets) {
      if (raw is! Map<String, dynamic>) continue;
      final name = (raw['name'] as String? ?? '').trim();
      final lower = name.toLowerCase();
      if (lower.endsWith('setup.exe') && lower.contains('windows')) {
        assetName = name;
        downloadUrl = (raw['browser_download_url'] as String? ?? '').trim();
        sizeBytes = (raw['size'] as num?)?.toInt() ?? 0;
        break;
      }
    }

    return ReleaseUpdateInfo(
      version: cleanVer,
      tagName: tag,
      title: (map['name'] as String? ?? '').trim().isNotEmpty
          ? (map['name'] as String).trim()
          : 'DeskLink $tag',
      releaseNotes: (map['body'] as String? ?? '').trim(),
      htmlUrl: (map['html_url'] as String? ?? '').trim(),
      setupAssetName: assetName,
      setupDownloadUrl: downloadUrl,
      setupSizeBytes: sizeBytes,
      publishedAt: (map['published_at'] as String? ?? '').trim(),
    );
  }
}

enum UpdatePhase {
  idle,
  checking,
  upToDate,
  available,
  downloading,
  installing,
  error,
}

/// 规范化版本号（去除前缀 v/V 与构建号/预发布后缀）
String normalizeVersion(String raw) {
  var s = raw.trim();
  if (s.startsWith('v') || s.startsWith('V')) {
    s = s.substring(1);
  }
  final plusIdx = s.indexOf('+');
  if (plusIdx >= 0) s = s.substring(0, plusIdx);
  final dashIdx = s.indexOf('-');
  if (dashIdx >= 0) s = s.substring(0, dashIdx);
  return s.trim();
}

/// 比较语义化版本：若 a > b 返回正数，相等返回 0，a < b 返回负数
int compareSemver(String a, String b) {
  final pa = normalizeVersion(a)
      .split('.')
      .map((s) => int.tryParse(s) ?? 0)
      .toList();
  final pb = normalizeVersion(b)
      .split('.')
      .map((s) => int.tryParse(s) ?? 0)
      .toList();
  final len = pa.length > pb.length ? pa.length : pb.length;
  for (var i = 0; i < len; i++) {
    final va = i < pa.length ? pa[i] : 0;
    final vb = i < pb.length ? pb[i] : 0;
    if (va != vb) return va.compareTo(vb);
  }
  return 0;
}

/// DeskLink 应用内自动更新服务：
/// 1) 自动/手动查询 GitHub Releases 最新版本；
/// 2) 检测到新版本后通过右上角浮层推送提醒；
/// 3) Windows 支持应用内实时进度下载 Setup.exe 并静默覆盖升级（无需先卸载、不丢配置、装完自动重启）。
class AppUpdateService extends ChangeNotifier {
  static const MethodChannel _windowChannel =
      MethodChannel('com.desklink/window_tray');

  UpdatePhase _phase = UpdatePhase.idle;
  UpdatePhase get phase => _phase;

  ReleaseUpdateInfo? _latestRelease;
  ReleaseUpdateInfo? get latestRelease => _latestRelease;

  double _downloadProgress = 0;
  double get downloadProgress => _downloadProgress;

  int _downloadedBytes = 0;
  int get downloadedBytes => _downloadedBytes;

  int _totalBytes = 0;
  int get totalBytes => _totalBytes;

  String? _errorMessage;
  String? get errorMessage => _errorMessage;

  DateTime? _lastCheckedAt;
  DateTime? get lastCheckedAt => _lastCheckedAt;

  bool _dismissedBanner = false;
  bool get dismissedBanner => _dismissedBanner;

  bool get hasUpdate =>
      _latestRelease != null &&
      compareSemver(_latestRelease!.version, kAppVersion) > 0;

  bool get isBusy =>
      _phase == UpdatePhase.checking ||
      _phase == UpdatePhase.downloading ||
      _phase == UpdatePhase.installing;

  Timer? _periodicTimer;
  Timer? _initialDelayTimer;
  HttpClient? _activeDownloadClient;
  bool _downloadCancelled = false;
  bool _disposed = false;

  void startAutoCheck() {
    if (kIsWeb || Platform.environment.containsKey('FLUTTER_TEST')) return;
    _initialDelayTimer?.cancel();
    _initialDelayTimer = Timer(const Duration(seconds: 2), () {
      checkForUpdates(silent: true);
    });
    _periodicTimer?.cancel();
    _periodicTimer = Timer.periodic(const Duration(hours: 4), (_) {
      checkForUpdates(silent: true);
    });
  }

  void dismissBannerForSession() {
    _dismissedBanner = true;
    _safeNotify();
  }

  Future<HttpClient> _createHttpClient({
    Duration timeout = const Duration(seconds: 12),
  }) async {
    final client = HttpClient()..connectionTimeout = timeout;
    final proxy = await _detectWindowsSystemProxy();
    if (proxy != null && proxy.isNotEmpty) {
      client.findProxy = (uri) => 'PROXY $proxy; DIRECT';
    }
    return client;
  }

  /// 读取 Windows 系统代理（例如 127.0.0.1:7897），确保未开 TUN 时也能直连 GitHub API 与安装包下载
  Future<String?> _detectWindowsSystemProxy() async {
    if (kIsWeb || !Platform.isWindows) return null;
    try {
      final res = await Process.run(
        'reg',
        const [
          'query',
          r'HKCU\Software\Microsoft\Windows\CurrentVersion\Internet Settings',
          '/v',
          'ProxyEnable',
        ],
      ).timeout(const Duration(seconds: 2));
      if (res.exitCode != 0 || !res.stdout.toString().contains('0x1')) {
        return null;
      }
      final srvRes = await Process.run(
        'reg',
        const [
          'query',
          r'HKCU\Software\Microsoft\Windows\CurrentVersion\Internet Settings',
          '/v',
          'ProxyServer',
        ],
      ).timeout(const Duration(seconds: 2));
      if (srvRes.exitCode != 0) return null;
      for (final line in srvRes.stdout.toString().split('\n')) {
        if (!line.contains('ProxyServer')) continue;
        final parts = line.trim().split(RegExp(r'\s+'));
        if (parts.length >= 3) {
          var raw = parts.last.trim();
          if (raw.startsWith('http://') || raw.startsWith('https://')) {
            raw = raw.replaceFirst(RegExp(r'^https?://'), '');
          }
          if (raw.contains('=')) {
            // 处理 "http=127.0.0.1:7897;https=127.0.0.1:7897" 格式
            for (final seg in raw.split(';')) {
              if (seg.toLowerCase().startsWith('https=')) {
                return seg.substring(6).trim();
              }
              if (seg.toLowerCase().startsWith('http=')) {
                return seg.substring(5).trim();
              }
            }
          }
          if (raw.contains(':')) return raw;
        }
      }
    } catch (_) {
      // ignore
    }
    return null;
  }

  Future<void> checkForUpdates({bool silent = false}) async {
    if (_disposed ||
        kIsWeb ||
        Platform.environment.containsKey('FLUTTER_TEST') ||
        _phase == UpdatePhase.downloading ||
        _phase == UpdatePhase.installing) {
      return;
    }

    if (!silent) {
      _phase = UpdatePhase.checking;
      _errorMessage = null;
      _safeNotify();
    }

    HttpClient? client;
    try {
      client = await _createHttpClient(timeout: const Duration(seconds: 10));
      final uri = Uri.parse(
        'https://api.github.com/repos/$kGitHubRepo/releases/latest',
      );
      final req = await client.getUrl(uri);
      req.headers.set('Accept', 'application/vnd.github+json');
      req.headers.set('User-Agent', 'DeskLink/$kAppVersion');
      final res = await req.close().timeout(const Duration(seconds: 12));
      final body = await res.transform(utf8.decoder).join();
      if (res.statusCode != 200) {
        if (!silent) {
          _phase = UpdatePhase.error;
          _errorMessage = '检查更新失败（GitHub API 返回 HTTP ${res.statusCode}）';
          _safeNotify();
        }
        return;
      }

      final decoded = jsonDecode(body) as Map<String, dynamic>;
      final info = ReleaseUpdateInfo.fromGitHubJson(decoded);
      _lastCheckedAt = DateTime.now();
      if (info == null) {
        if (!silent) {
          _phase = UpdatePhase.upToDate;
          _safeNotify();
        }
        return;
      }

      _latestRelease = info;
      if (compareSemver(info.version, kAppVersion) > 0) {
        _dismissedBanner = false;
        _phase = UpdatePhase.available;
      } else {
        _phase = UpdatePhase.upToDate;
      }
      _errorMessage = null;
      _safeNotify();
    } catch (e) {
      if (!silent) {
        _phase = UpdatePhase.error;
        _errorMessage = '无法连接 GitHub 检查更新：$e';
        _safeNotify();
      }
    } finally {
      client?.close(force: true);
    }
  }

  void cancelDownload() {
    if (_phase != UpdatePhase.downloading) return;
    _downloadCancelled = true;
    _activeDownloadClient?.close(force: true);
    _activeDownloadClient = null;
    _phase = hasUpdate ? UpdatePhase.available : UpdatePhase.idle;
    _downloadProgress = 0;
    _downloadedBytes = 0;
    _errorMessage = '已取消下载';
    _safeNotify();
  }

  /// Windows 一键下载安装包并静默覆盖升级（无需手动卸载、保留全部配置并自动重启新版）
  Future<void> downloadAndInstallWindowsUpdate() async {
    final release = _latestRelease;
    if (_disposed ||
        !Platform.isWindows ||
        release == null ||
        !release.hasWindowsSetup) {
      return;
    }

    _downloadCancelled = false;
    _phase = UpdatePhase.downloading;
    _downloadProgress = 0;
    _downloadedBytes = 0;
    _totalBytes = release.setupSizeBytes;
    _errorMessage = null;
    _safeNotify();

    final tempRoot = Platform.environment['TEMP'] ?? Directory.systemTemp.path;
    final updateDir =
        Directory('$tempRoot${Platform.pathSeparator}DeskLink-Update');
    if (!updateDir.existsSync()) {
      updateDir.createSync(recursive: true);
    }
    final fileName = release.setupAssetName.isNotEmpty
        ? release.setupAssetName
        : 'DeskLink-v${release.version}-Windows-x64-Setup.exe';
    final targetFile =
        File('${updateDir.path}${Platform.pathSeparator}$fileName');
    final partFile = File('${targetFile.path}.part');

    HttpClient? client;
    IOSink? sink;
    try {
      client = await _createHttpClient(timeout: const Duration(seconds: 20));
      _activeDownloadClient = client;

      final req = await client.getUrl(Uri.parse(release.setupDownloadUrl));
      req.headers.set('User-Agent', 'DeskLink/$kAppVersion');
      final res = await req.close().timeout(const Duration(seconds: 25));
      if (res.statusCode != 200) {
        throw HttpException('下载服务器返回 HTTP ${res.statusCode}');
      }

      if (res.contentLength > 0) {
        _totalBytes = res.contentLength;
      }

      if (partFile.existsSync()) {
        partFile.deleteSync();
      }
      final outSink = partFile.openWrite();
      sink = outSink;

      var lastNotifyMs = 0;
      await for (final chunk in res) {
        if (_downloadCancelled || _disposed) {
          await outSink.close();
          sink = null;
          if (partFile.existsSync()) partFile.deleteSync();
          return;
        }
        outSink.add(chunk);
        _downloadedBytes += chunk.length;
        if (_totalBytes > 0) {
          _downloadProgress = (_downloadedBytes / _totalBytes).clamp(0.0, 1.0);
        }
        final now = DateTime.now().millisecondsSinceEpoch;
        if (now - lastNotifyMs >= 120) {
          lastNotifyMs = now;
          _safeNotify();
        }
      }

      await outSink.flush();
      await outSink.close();
      sink = null;

      final actualSize = await partFile.length();
      if (actualSize < 1024 * 1024 ||
          (_totalBytes > 0 && actualSize != _totalBytes)) {
        throw const FileSystemException('安装包下载不完整，请重试');
      }

      if (targetFile.existsSync()) {
        targetFile.deleteSync();
      }
      await partFile.rename(targetFile.path);

      _downloadProgress = 1.0;
      _phase = UpdatePhase.installing;
      _safeNotify();

      // 使用 Inno Setup 静默覆盖安装：自动结束旧进程、复用原安装目录与账号配置、装完自动拉起新版 DeskLink
      await Process.start(
        targetFile.path,
        const ['/SILENT', '/NORESTART', '/SP-'],
        mode: ProcessStartMode.detached,
      );

      // 稍微等待安装程序接管，再主动优雅退出当前进程避免托盘残留
      await Future<void>.delayed(const Duration(milliseconds: 500));
      try {
        await _windowChannel.invokeMethod<void>('exitApp');
      } catch (_) {
        exit(0);
      }
    } catch (e) {
      if (_downloadCancelled) return;
      _phase = UpdatePhase.error;
      _errorMessage = '下载或启动更新失败：$e';
      _safeNotify();
    } finally {
      try {
        await sink?.close();
      } catch (_) {}
      client?.close(force: true);
      if (_activeDownloadClient == client) {
        _activeDownloadClient = null;
      }
    }
  }

  /// 在系统默认浏览器中打开 GitHub Release 页面（适用于非 Windows 平台或手动查看）
  Future<void> openReleasePageInBrowser() async {
    final url = _latestRelease?.htmlUrl.isNotEmpty == true
        ? _latestRelease!.htmlUrl
        : 'https://github.com/$kGitHubRepo/releases/latest';
    try {
      if (Platform.isWindows) {
        await Process.start('cmd', ['/c', 'start', '', url]);
      } else if (Platform.isMacOS) {
        await Process.start('open', [url]);
      }
    } catch (_) {
      // ignore
    }
  }

  void _safeNotify() {
    if (!_disposed) notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    _initialDelayTimer?.cancel();
    _periodicTimer?.cancel();
    _activeDownloadClient?.close(force: true);
    super.dispose();
  }
}
