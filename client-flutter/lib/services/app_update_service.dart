import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

/// 当前客户端语义化版本号（与 GitHub Release Tag 对应）
const String kAppVersion = '1.2.12';
const String kGitHubRepo = 'chameleonn4/DeskLink';

/// 单个增量模块元数据（对应 Release 中的 delta-*.zip）
class DeltaModuleInfo {
  const DeltaModuleInfo({
    required this.id,
    required this.label,
    required this.assetName,
    required this.size,
    required this.sha256,
    this.downloadUrl = '',
  });

  final String id;
  final String label;
  final String assetName;
  final int size;
  final String sha256;
  final String downloadUrl;

  DeltaModuleInfo withDownloadUrl(String url) => DeltaModuleInfo(
        id: id,
        label: label,
        assetName: assetName,
        size: size,
        sha256: sha256,
        downloadUrl: url,
      );
}

/// 单个安装文件的 SHA-256 校验项
class DeltaFileEntry {
  const DeltaFileEntry({
    required this.path,
    required this.size,
    required this.sha256,
    required this.module,
  });

  final String path;
  final int size;
  final String sha256;
  final String module;
}

/// 远端增量更新清单（delta-manifest.json）
class DeltaManifest {
  const DeltaManifest({
    required this.version,
    required this.modules,
    required this.files,
  });

  final String version;
  final Map<String, DeltaModuleInfo> modules;
  final List<DeltaFileEntry> files;

  static DeltaManifest? parseJson(
    Map<String, dynamic> map, {
    Map<String, String> assetUrls = const {},
  }) {
    final version = normalizeVersion(map['version'] as String? ?? '');
    if (version.isEmpty) return null;

    final rawModules = map['modules'] as Map<String, dynamic>?;
    final rawFiles = map['files'] as List<dynamic>?;
    if (rawModules == null || rawFiles == null || rawFiles.isEmpty) {
      return null;
    }

    final modules = <String, DeltaModuleInfo>{};
    for (final entry in rawModules.entries) {
      final m = entry.value;
      if (m is! Map<String, dynamic>) continue;
      final assetName = (m['assetName'] as String? ?? '').trim();
      if (assetName.isEmpty) continue;
      modules[entry.key] = DeltaModuleInfo(
        id: entry.key,
        label: (m['label'] as String? ?? entry.key).trim(),
        assetName: assetName,
        size: (m['size'] as num?)?.toInt() ?? 0,
        sha256: (m['sha256'] as String? ?? '').trim().toLowerCase(),
        downloadUrl: assetUrls[assetName] ?? '',
      );
    }

    final files = <DeltaFileEntry>[];
    for (final raw in rawFiles) {
      if (raw is! Map<String, dynamic>) continue;
      final p = (raw['path'] as String? ?? '').trim().replaceAll('\\', '/');
      final mod = (raw['module'] as String? ?? '').trim();
      final hash = (raw['sha256'] as String? ?? '').trim().toLowerCase();
      if (p.isEmpty || mod.isEmpty || hash.isEmpty) continue;
      files.add(DeltaFileEntry(
        path: p,
        size: (raw['size'] as num?)?.toInt() ?? 0,
        sha256: hash,
        module: mod,
      ));
    }

    if (modules.isEmpty || files.isEmpty) return null;
    return DeltaManifest(version: version, modules: modules, files: files);
  }
}

/// 本地目录与远端清单比对后的精准增量更新计划
class DeltaUpdatePlan {
  const DeltaUpdatePlan({
    required this.version,
    required this.changedFiles,
    required this.unchangedFileCount,
    required this.modulesToDownload,
    required this.downloadBytes,
    required this.fullSetupBytes,
  });

  final String version;
  final List<DeltaFileEntry> changedFiles;
  final int unchangedFileCount;
  final List<DeltaModuleInfo> modulesToDownload;
  final int downloadBytes;
  final int fullSetupBytes;

  bool get isIncremental =>
      changedFiles.isNotEmpty &&
      modulesToDownload.isNotEmpty &&
      modulesToDownload.every((m) => m.downloadUrl.isNotEmpty) &&
      (fullSetupBytes <= 0 || downloadBytes < (fullSetupBytes * 0.85));

  int get savedBytes =>
      fullSetupBytes > downloadBytes ? (fullSetupBytes - downloadBytes) : 0;

  int get savedPercent => fullSetupBytes > 0 && savedBytes > 0
      ? ((savedBytes / fullSetupBytes) * 100).round().clamp(1, 99)
      : 0;

  String get formattedDownloadSize => formatBytesMb(downloadBytes);
  String get formattedSavedSize => formatBytesMb(savedBytes);
}

String formatBytesMb(int bytes) {
  if (bytes <= 0) return '0 MB';
  if (bytes < 1024 * 1024) {
    return '${(bytes / 1024).toStringAsFixed(0)} KB';
  }
  return '${(bytes / (1024 * 1024)).toStringAsFixed(1)} MB';
}

/// 逐文件比对本地目录与远端清单（先比对文件大小，大小相同再流式计算 SHA-256），得出最小增量下载集合
Future<DeltaUpdatePlan> computeDeltaPlanForDirectory({
  required DeltaManifest manifest,
  required Directory installDir,
  int fullSetupBytes = 0,
}) async {
  final changed = <DeltaFileEntry>[];
  var unchangedCount = 0;

  for (final entry in manifest.files) {
    final localPath =
        '${installDir.path}${Platform.pathSeparator}${entry.path.replaceAll('/', Platform.pathSeparator)}';
    final localFile = File(localPath);
    if (!await localFile.exists()) {
      changed.add(entry);
      continue;
    }
    final localLen = await localFile.length();
    if (localLen != entry.size) {
      changed.add(entry);
      continue;
    }
    final digest = await sha256.bind(localFile.openRead()).first;
    if (digest.toString().toLowerCase() != entry.sha256) {
      changed.add(entry);
    } else {
      unchangedCount++;
    }
  }

  final neededIds = <String>{for (final f in changed) f.module};
  final neededModules = <DeltaModuleInfo>[];
  var totalDownload = 0;
  for (final id in neededIds) {
    final mod = manifest.modules[id];
    if (mod != null) {
      neededModules.add(mod);
      totalDownload += mod.size;
    }
  }

  return DeltaUpdatePlan(
    version: manifest.version,
    changedFiles: changed,
    unchangedFileCount: unchangedCount,
    modulesToDownload: neededModules,
    downloadBytes: totalDownload,
    fullSetupBytes: fullSetupBytes,
  );
}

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
    this.deltaManifestUrl = '',
    this.assetDownloadUrls = const {},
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
  final String deltaManifestUrl;
  final Map<String, String> assetDownloadUrls;
  final String publishedAt;

  bool get hasWindowsSetup => setupDownloadUrl.isNotEmpty;
  bool get hasDeltaManifest => deltaManifestUrl.isNotEmpty;

  String get formattedSize {
    if (setupSizeBytes <= 0) return '';
    return formatBytesMb(setupSizeBytes);
  }

  static ReleaseUpdateInfo? fromGitHubJson(Map<String, dynamic> map) {
    final tag = (map['tag_name'] as String? ?? '').trim();
    if (tag.isEmpty) return null;
    final cleanVer = normalizeVersion(tag);
    if (cleanVer.isEmpty) return null;

    String assetName = '';
    String downloadUrl = '';
    int sizeBytes = 0;
    String manifestUrl = '';
    final assetUrls = <String, String>{};

    final assets = map['assets'] as List<dynamic>? ?? const [];
    for (final raw in assets) {
      if (raw is! Map<String, dynamic>) continue;
      final name = (raw['name'] as String? ?? '').trim();
      final url = (raw['browser_download_url'] as String? ?? '').trim();
      if (name.isEmpty || url.isEmpty) continue;
      assetUrls[name] = url;

      final lower = name.toLowerCase();
      // v2 清单仅由已修复 UTF-8 BOM + Base64 提权的客户端读取；旧版 v1.2.5~v1.2.8 自动安全走完整安装包升级
      if (lower == 'delta-manifest-v2.json') {
        manifestUrl = url;
      } else if (lower.endsWith('setup.exe') && lower.contains('windows')) {
        assetName = name;
        downloadUrl = url;
        sizeBytes = (raw['size'] as num?)?.toInt() ?? 0;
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
      deltaManifestUrl: manifestUrl,
      assetDownloadUrls: assetUrls,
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

/// DeskLink 应用内自动更新服务（支持文件级 SHA-256 智能增量更新 + 完整安装包自动兜底）：
/// 1) 自动/手动查询 GitHub Releases 最新版本；
/// 2) 若发布包携带 delta-manifest.json，自动比对本地安装目录文件 SHA-256，仅下载有变化的模块（通常仅 2~6 MB）；
/// 3) 免卸载覆盖更新已变更文件并自动重启新版，完整保留账号与全部设置。
class AppUpdateService extends ChangeNotifier {
  static const MethodChannel _windowChannel =
      MethodChannel('com.desklink/window_tray');

  UpdatePhase _phase = UpdatePhase.idle;
  UpdatePhase get phase => _phase;

  ReleaseUpdateInfo? _latestRelease;
  ReleaseUpdateInfo? get latestRelease => _latestRelease;

  DeltaUpdatePlan? _deltaPlan;
  DeltaUpdatePlan? get deltaPlan => _deltaPlan;

  bool _analyzingDelta = false;
  bool get analyzingDelta => _analyzingDelta;

  String? _deltaFallbackNote;
  String? get deltaFallbackNote => _deltaFallbackNote;

  Future<void>? _deltaAnalysisFuture;

  double _downloadProgress = 0;
  double get downloadProgress => _downloadProgress;

  int _downloadedBytes = 0;
  int get downloadedBytes => _downloadedBytes;

  int _totalBytes = 0;
  int get totalBytes => _totalBytes;

  String _statusDetail = '';
  String get statusDetail => _statusDetail;

  String? _errorMessage;
  String? get errorMessage => _errorMessage;

  DateTime? _lastCheckedAt;
  DateTime? get lastCheckedAt => _lastCheckedAt;

  bool _dismissedBanner = false;
  bool get dismissedBanner => _dismissedBanner;

  bool get hasUpdate =>
      _latestRelease != null &&
      compareSemver(_latestRelease!.version, kAppVersion) > 0;

  bool get canUseDeltaUpdate =>
      Platform.isWindows &&
      hasUpdate &&
      _deltaPlan != null &&
      _deltaPlan!.isIncremental;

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
    // 每 30 分钟静默检查一次新版本，及时点亮右上角红点提醒
    _periodicTimer = Timer.periodic(const Duration(minutes: 30), (_) {
      checkForUpdates(silent: true);
    });
  }

  /// 窗口切回前台时若距上次检查超过 5 分钟，自动静默检查更新以点亮红点
  void checkIfStale() {
    if (_disposed ||
        kIsWeb ||
        Platform.environment.containsKey('FLUTTER_TEST') ||
        isBusy) {
      return;
    }
    final last = _lastCheckedAt;
    if (last == null || DateTime.now().difference(last).inMinutes >= 5) {
      checkForUpdates(silent: true);
    }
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
      _deltaPlan = null;
      _deltaAnalysisFuture = null;
      if (compareSemver(info.version, kAppVersion) > 0) {
        _dismissedBanner = false;
        _phase = UpdatePhase.available;
        _errorMessage = null;
        _safeNotify();
        // 异步拉取 delta-manifest.json 并比对本地文件差异，算出最小增量包大小
        if (Platform.isWindows && info.hasDeltaManifest) {
          _deltaAnalysisFuture = _prepareDeltaPlan(info);
        }
      } else {
        _phase = UpdatePhase.upToDate;
        _errorMessage = null;
        _safeNotify();
      }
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

  Future<void> _prepareDeltaPlan(ReleaseUpdateInfo release) async {
    if (_disposed || !release.hasDeltaManifest) return;
    _analyzingDelta = true;
    _deltaFallbackNote = null;
    _safeNotify();

    HttpClient? client;
    try {
      client = await _createHttpClient(timeout: const Duration(seconds: 15));
      final req = await client.getUrl(Uri.parse(release.deltaManifestUrl));
      req.headers.set('User-Agent', 'DeskLink/$kAppVersion');
      final res = await req.close().timeout(const Duration(seconds: 20));
      if (res.statusCode != 200) {
        _deltaFallbackNote = '增量清单返回 HTTP ${res.statusCode}，已切换完整包';
        return;
      }
      final raw = await res.transform(utf8.decoder).join();
      final decoded = jsonDecode(raw) as Map<String, dynamic>;
      final manifest = DeltaManifest.parseJson(
        decoded,
        assetUrls: release.assetDownloadUrls,
      );
      if (manifest == null) {
        _deltaFallbackNote = '增量清单解析失败，已切换完整包';
        return;
      }

      final installDirPath = File(Platform.resolvedExecutable).parent.path;
      final fullSetupBytes = release.setupSizeBytes;
      // 放到独立后台 Isolate 执行全目录 SHA-256 比对，完全不阻塞 UI 主线程
      final plan = await Isolate.run(
        () => computeDeltaPlanForDirectory(
          manifest: manifest,
          installDir: Directory(installDirPath),
          fullSetupBytes: fullSetupBytes,
        ),
      );
      if (!_disposed && _latestRelease?.version == release.version) {
        _deltaPlan = plan;
        if (!plan.isIncremental) {
          _deltaFallbackNote =
              '检测到 ${plan.changedFiles.length} 个文件变化（需下载 ${plan.formattedDownloadSize}），改用完整安装包更省时';
        }
      }
    } catch (e) {
      _deltaFallbackNote = '拉取增量清单异常（已回退完整包）：$e';
    } finally {
      client?.close(force: true);
      _analyzingDelta = false;
      _safeNotify();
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
    _statusDetail = '';
    _errorMessage = '已取消下载';
    _safeNotify();
  }

  /// 智能入口：先确保本地 SHA-256 差异比对完成，绝不因竞态误下 47MB 完整包；
  /// 优先走文件级增量更新（仅下变更模块，通常 2~7 MB），仅在确实无增量清单或差异过大时才回退完整 Setup.exe
  Future<void> startRecommendedWindowsUpdate() async {
    final pending = _deltaAnalysisFuture;
    if (pending != null) {
      await pending;
    } else if (Platform.isWindows &&
        _deltaPlan == null &&
        _latestRelease != null &&
        _latestRelease!.hasDeltaManifest) {
      _deltaAnalysisFuture = _prepareDeltaPlan(_latestRelease!);
      await _deltaAnalysisFuture;
    }

    if (canUseDeltaUpdate) {
      await downloadAndInstallDeltaUpdate();
    } else {
      await downloadAndInstallWindowsUpdate();
    }
  }

  /// 增量更新：仅下载变更的 delta-*.zip 模块，校验 SHA-256 后仅覆盖差异文件并自动重启
  Future<void> downloadAndInstallDeltaUpdate() async {
    final plan = _deltaPlan;
    final release = _latestRelease;
    if (_disposed ||
        !Platform.isWindows ||
        plan == null ||
        release == null ||
        !plan.isIncremental) {
      return downloadAndInstallWindowsUpdate();
    }

    _downloadCancelled = false;
    _phase = UpdatePhase.downloading;
    _downloadProgress = 0;
    _downloadedBytes = 0;
    _totalBytes = plan.downloadBytes;
    _statusDetail = '正在下载变更模块...';
    _errorMessage = null;
    _safeNotify();

    final tempRoot = Platform.environment['TEMP'] ?? Directory.systemTemp.path;
    final updateDir = Directory(
      '$tempRoot${Platform.pathSeparator}DeskLink-Delta-${release.version}',
    );
    if (updateDir.existsSync()) {
      try {
        updateDir.deleteSync(recursive: true);
      } catch (_) {}
    }
    updateDir.createSync(recursive: true);

    HttpClient? client;
    try {
      client = await _createHttpClient(timeout: const Duration(seconds: 20));
      _activeDownloadClient = client;

      final downloadedZipPaths = <String>[];
      var completedBytes = 0;

      for (var idx = 0; idx < plan.modulesToDownload.length; idx++) {
        final mod = plan.modulesToDownload[idx];
        _statusDetail =
            '正在下载 ${mod.label} (${idx + 1}/${plan.modulesToDownload.length})...';
        _safeNotify();

        final zipFile =
            File('${updateDir.path}${Platform.pathSeparator}${mod.assetName}');
        final partFile = File('${zipFile.path}.part');

        final req = await client.getUrl(Uri.parse(mod.downloadUrl));
        req.headers.set('User-Agent', 'DeskLink/$kAppVersion');
        final res = await req.close().timeout(const Duration(seconds: 25));
        if (res.statusCode != 200) {
          throw HttpException('下载 ${mod.assetName} 返回 HTTP ${res.statusCode}');
        }

        final outSink = partFile.openWrite();
        var fileBytes = 0;
        var lastNotifyMs = 0;
        try {
          await for (final chunk in res) {
            if (_downloadCancelled || _disposed) {
              await outSink.close();
              if (partFile.existsSync()) partFile.deleteSync();
              return;
            }
            outSink.add(chunk);
            fileBytes += chunk.length;
            _downloadedBytes = completedBytes + fileBytes;
            if (_totalBytes > 0) {
              _downloadProgress =
                  (_downloadedBytes / _totalBytes).clamp(0.0, 1.0);
            }
            final now = DateTime.now().millisecondsSinceEpoch;
            if (now - lastNotifyMs >= 100) {
              lastNotifyMs = now;
              _safeNotify();
            }
          }
          await outSink.flush();
          await outSink.close();
        } catch (_) {
          try {
            await outSink.close();
          } catch (_) {}
          rethrow;
        }

        // 校验增量模块包 SHA-256 完整性
        if (mod.sha256.isNotEmpty) {
          final actualHash =
              (await sha256.bind(partFile.openRead()).first).toString();
          if (actualHash.toLowerCase() != mod.sha256.toLowerCase()) {
            throw FileSystemException('增量包 ${mod.assetName} SHA-256 校验失败');
          }
        }

        await partFile.rename(zipFile.path);
        downloadedZipPaths.add(zipFile.path);
        completedBytes += fileBytes;
      }

      _downloadProgress = 1.0;
      _phase = UpdatePhase.installing;
      _statusDetail = '校验通过，正在应用增量文件并重启...';
      _safeNotify();

      final installDir = File(Platform.resolvedExecutable).parent;
      final needsAdmin = !_isDirectoryWritable(installDir);

      final changedFilesJsonPath =
          '${updateDir.path}${Platform.pathSeparator}changed_files.json';
      await File(changedFilesJsonPath).writeAsBytes(
        utf8.encode(
          jsonEncode({
            'version': release.version,
            'zips': downloadedZipPaths,
            'files': plan.changedFiles.map((f) => f.path).toList(),
          }),
        ),
      );

      final logPath =
          '$tempRoot${Platform.pathSeparator}DeskLink-Delta-last.log';
      final scriptPath =
          '${updateDir.path}${Platform.pathSeparator}apply-delta.ps1';
      // 必须写入 UTF-8 BOM (EF BB BF)，否则中文 Windows PowerShell 5.1 会按 GBK 解码导致中文路径/脚本语法崩溃！
      final scriptText = buildApplyDeltaPs1(
        clientPid: pid,
        installDir: installDir.path,
        updateDir: updateDir.path,
        planJsonPath: changedFilesJsonPath,
        logPath: logPath,
      );
      await File(scriptPath).writeAsBytes([
        0xEF,
        0xBB,
        0xBF,
        ...utf8.encode(scriptText),
      ]);

      if (needsAdmin) {
        // 使用 UTF-16LE Base64 -EncodedCommand 彻底规避引号与中文/空格路径转义问题，并等待 UAC 确认结果
        final escapedPsPath = scriptPath.replaceAll("'", "''");
        final launchCmd =
            "Start-Process -FilePath 'powershell.exe' -Verb RunAs -WindowStyle Hidden -ArgumentList '-NoProfile','-ExecutionPolicy','Bypass','-File','\"$escapedPsPath\"'";
        final launchRes = await Process.run(
          'powershell.exe',
          [
            '-NoProfile',
            '-ExecutionPolicy',
            'Bypass',
            '-WindowStyle',
            'Hidden',
            '-EncodedCommand',
            encodePowerShellCommand(launchCmd),
          ],
        );
        if (launchRes.exitCode != 0) {
          throw ProcessException(
            'powershell.exe',
            const ['RunAs'],
            '未授予管理员权限（已取消 UAC），无法覆盖安装目录文件',
            launchRes.exitCode,
          );
        }
      } else {
        // 用户目录 / 便携目录直接免 UAC 秒级覆盖
        await Process.start(
          'powershell.exe',
          [
            '-NoProfile',
            '-ExecutionPolicy',
            'Bypass',
            '-WindowStyle',
            'Hidden',
            '-File',
            scriptPath,
          ],
          mode: ProcessStartMode.detached,
        );
      }

      await Future<void>.delayed(const Duration(milliseconds: 500));
      try {
        await _windowChannel.invokeMethod<void>('exitApp');
      } catch (_) {
        exit(0);
      }
    } catch (e) {
      if (_downloadCancelled) return;
      _phase = UpdatePhase.error;
      _statusDetail = '';
      _errorMessage = '增量更新失败（可点下方尝试完整安装包）：$e';
      _safeNotify();
    } finally {
      client?.close(force: true);
      if (_activeDownloadClient == client) {
        _activeDownloadClient = null;
      }
    }
  }

  bool _isDirectoryWritable(Directory dir) {
    try {
      final probe = File(
        '${dir.path}${Platform.pathSeparator}.desklink_write_probe_$pid',
      );
      probe.writeAsStringSync('ok');
      probe.deleteSync();
      return true;
    } catch (_) {
      return false;
    }
  }

  /// 将 PowerShell 命令编码为 UTF-16LE Base64，供 -EncodedCommand 安全传递（免疫空格/引号/中文路径）
  static String encodePowerShellCommand(String command) {
    final units = command.codeUnits;
    final bytes = Uint8List(units.length * 2);
    for (var i = 0; i < units.length; i++) {
      bytes[i * 2] = units[i] & 0xFF;
      bytes[i * 2 + 1] = (units[i] >> 8) & 0xFF;
    }
    return base64Encode(bytes);
  }

  /// 生成纯 ASCII 逻辑 + UTF-8 BOM 兼容 PowerShell 5.1 的增量文件应用脚本
  static String buildApplyDeltaPs1({
    required int clientPid,
    required String installDir,
    required String updateDir,
    required String planJsonPath,
    required String logPath,
    bool relaunchClient = true,
  }) {
    final escapedInstall = installDir.replaceAll("'", "''");
    final escapedUpdate = updateDir.replaceAll("'", "''");
    final escapedPlan = planJsonPath.replaceAll("'", "''");
    final escapedLog = logPath.replaceAll("'", "''");
    final relaunchFlag = relaunchClient ? r'$true' : r'$false';
    return '''
\$ErrorActionPreference = 'Stop'
\$installDir = '$escapedInstall'
\$updateDir = '$escapedUpdate'
\$planPath = '$escapedPlan'
\$logPath = '$escapedLog'
\$relaunch = $relaunchFlag

function Write-Log([string]\$msg) {
    try {
        \$line = "[\$(Get-Date -Format 'HH:mm:ss')] \$msg"
        Add-Content -Path \$logPath -Value \$line -Encoding UTF8
    } catch {}
}

try {
    Set-Content -Path \$logPath -Value "=== DeskLink Delta Update ===" -Encoding UTF8
    Write-Log "installDir=\$installDir"
    \$plan = Get-Content -Path \$planPath -Encoding UTF8 -Raw | ConvertFrom-Json

    if ($clientPid -gt 0) {
        for (\$i = 0; \$i -lt 40; \$i++) {
            if (-not (Get-Process -Id $clientPid -ErrorAction SilentlyContinue)) { break }
            Start-Sleep -Milliseconds 250
        }
    }
    if (\$relaunch) {
        Stop-Process -Name 'desklink_client','desklink-host','ffmpeg' -Force -ErrorAction SilentlyContinue
        for (\$w = 0; \$w -lt 20; \$w++) {
            if (-not (Get-Process -Name 'desklink_client' -ErrorAction SilentlyContinue)) { break }
            Start-Sleep -Milliseconds 200
        }
        Start-Sleep -Milliseconds 300
    }

    \$stageDir = Join-Path \$updateDir 'stage'
    if (Test-Path \$stageDir) { Remove-Item -Path \$stageDir -Recurse -Force }
    New-Item -ItemType Directory -Path \$stageDir -Force | Out-Null

    foreach (\$zip in @(\$plan.zips)) {
        Write-Log "extracting \$zip"
        Expand-Archive -Path \$zip -DestinationPath \$stageDir -Force
    }

    foreach (\$rel in @(\$plan.files)) {
        \$relWin = \$rel.Replace('/', '\\')
        \$src = Join-Path \$stageDir \$relWin
        \$dst = Join-Path \$installDir \$relWin
        if (Test-Path \$src) {
            \$parent = Split-Path -Parent \$dst
            if (!(Test-Path \$parent)) { New-Item -ItemType Directory -Path \$parent -Force | Out-Null }
            \$copied = \$false
            for (\$try = 0; \$try -lt 12; \$try++) {
                try {
                    Copy-Item -Path \$src -Destination \$dst -Force
                    \$copied = \$true
                    break
                } catch {
                    Start-Sleep -Milliseconds 250
                }
            }
            if (-not \$copied) {
                throw "Failed to copy \$relWin"
            }
            Write-Log "updated \$relWin"
        }
    }

    \$ver = [string]\$plan.version
    if (\$relaunch -and \$ver) {
        foreach (\$regRoot in @(
            'HKLM:\\SOFTWARE\\Microsoft\\Windows\\CurrentVersion\\Uninstall\\{8E2D7D5B-9A41-4F2A-B73E-6B1C45F1D902}_is1',
            'HKCU:\\SOFTWARE\\Microsoft\\Windows\\CurrentVersion\\Uninstall\\{8E2D7D5B-9A41-4F2A-B73E-6B1C45F1D902}_is1'
        )) {
            if (Test-Path \$regRoot) {
                try {
                    Set-ItemProperty -Path \$regRoot -Name 'DisplayVersion' -Value \$ver -ErrorAction SilentlyContinue
                    Set-ItemProperty -Path \$regRoot -Name 'DisplayName' -Value "DeskLink (\$ver)" -ErrorAction SilentlyContinue
                } catch {}
            }
        }
    }

    if (\$relaunch) {
        \$clientExe = Join-Path \$installDir 'desklink_client.exe'
        if (Test-Path \$clientExe) {
            Start-Sleep -Milliseconds 400
            \$launched = \$false

            # 方式 1：通过 explorer.exe 降权拉起，确保从提权/隐藏脚本中可靠回到当前桌面用户会话并显示前台窗口
            try {
                Write-Log "relaunching via explorer.exe: \$clientExe"
                Start-Process -FilePath 'explorer.exe' -ArgumentList ('"' + \$clientExe + '"')
                for (\$k = 0; \$k -lt 12; \$k++) {
                    Start-Sleep -Milliseconds 250
                    if (Get-Process -Name 'desklink_client' -ErrorAction SilentlyContinue) {
                        \$launched = \$true
                        break
                    }
                }
            } catch {
                Write-Log "explorer launch failed: \$(\$_.Exception.Message)"
            }

            # 方式 2：若未检测到存活进程，回退直接 Start-Process -WindowStyle Normal
            if (-not \$launched) {
                try {
                    Write-Log "fallback relaunch via Start-Process: \$clientExe"
                    Start-Process -FilePath \$clientExe -WorkingDirectory \$installDir -WindowStyle Normal
                    for (\$k = 0; \$k -lt 12; \$k++) {
                        Start-Sleep -Milliseconds 250
                        if (Get-Process -Name 'desklink_client' -ErrorAction SilentlyContinue) {
                            \$launched = \$true
                            break
                        }
                    }
                } catch {
                    Write-Log "Start-Process launch failed: \$(\$_.Exception.Message)"
                }
            }

            # 方式 3：终极兜底 cmd start
            if (-not \$launched) {
                try {
                    Write-Log "fallback relaunch via cmd start: \$clientExe"
                    Start-Process -FilePath 'cmd.exe' -WindowStyle Hidden -ArgumentList '/c','start','""','/D',('"' + \$installDir + '"'),('"' + \$clientExe + '"')
                } catch {
                    Write-Log "cmd start launch failed: \$(\$_.Exception.Message)"
                }
            }

            \$alive = @(Get-Process -Name 'desklink_client' -ErrorAction SilentlyContinue)
            Write-Log "relaunch result: launched=\$launched count=\$(\$alive.Count)"
        }
    }

    Write-Log "DONE"
    Start-Sleep -Seconds 1
    Remove-Item -Path \$updateDir -Recurse -Force -ErrorAction SilentlyContinue
} catch {
    Write-Log "ERROR: \$(\$_.Exception.Message)"
    exit 1
}
''';
  }

  /// 完整安装包兜底：下载 Setup.exe 并静默覆盖升级（无需手动卸载、保留全部配置并自动重启新版）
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
    _statusDetail = '正在下载完整安装包...';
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
      _statusDetail = '下载完成，正在启动自动覆盖安装...';
      _safeNotify();

      await Process.start(
        targetFile.path,
        const ['/SILENT', '/NORESTART', '/SP-'],
        mode: ProcessStartMode.detached,
      );

      await Future<void>.delayed(const Duration(milliseconds: 500));
      try {
        await _windowChannel.invokeMethod<void>('exitApp');
      } catch (_) {
        exit(0);
      }
    } catch (e) {
      if (_downloadCancelled) return;
      _phase = UpdatePhase.error;
      _statusDetail = '';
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
