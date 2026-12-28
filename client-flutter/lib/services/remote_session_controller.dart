import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_webrtc/flutter_webrtc.dart';
import 'package:path_provider/path_provider.dart';
import 'package:web_socket_channel/web_socket_channel.dart';

import '../models/host_profile.dart';
import 'decode_guard.dart';

enum SessionPhase {
  idle,
  connectingSignaling,
  authenticating,
  negotiatingWebRtc,
  connected,
  disconnected,
  error,
}

class _IncomingDownload {
  _IncomingDownload({
    required this.transferId,
    required this.fileName,
    required this.totalBytes,
    required this.sink,
    required this.savedPath,
  });

  final String transferId;
  final String fileName;
  final int totalBytes;
  final IOSink sink;
  final String savedPath;
  int receivedBytes = 0;
}

class RemoteSessionController extends ChangeNotifier {
  RemoteSessionController({required this.profile});

  final HostProfile profile;
  final RTCVideoRenderer remoteRenderer = RTCVideoRenderer();

  WebSocketChannel? _ws;
  StreamSubscription? _wsSub;
  RTCPeerConnection? _pc;
  RTCDataChannel? _inputFastDc;
  RTCDataChannel? _controlDc;
  RTCDataChannel? _fileDc;
  MediaStreamTrack? _remoteAudioTrack;

  Timer? _clipboardTimer;
  Timer? _wsHeartbeatTimer;
  Timer? _disconnectGraceTimer;
  Timer? _statsTimer;
  String _lastClipboardHash = '';

  SessionPhase _phase = SessionPhase.idle;
  SessionPhase get phase => _phase;

  String _statusMessage = '准备连接...';
  String get statusMessage => _statusMessage;

  String? _disconnectDetail;
  String? get disconnectDetail => _disconnectDetail;

  bool _networkRecovering = false;
  bool get networkRecovering => _networkRecovering;

  int? _rttMs;
  int? get rttMs => _rttMs;

  int? _jitterBufferMs;
  int? get jitterBufferMs => _jitterBufferMs;

  DecodeStats? _decodeStats;
  DecodeStats? get decodeStats => _decodeStats;
  final DecodeMeter _decodeMeter = DecodeMeter();
  final DecodeGuard _decodeGuard = DecodeGuard();

  /// 因本机解码跟不上而自动限制的帧率；未限制时为空
  int? get decodeLimitFps => _decodeGuard.limitFps;
  final Stopwatch _statsClock = Stopwatch()..start();

  String _lastIceState = '';
  bool _manualDisconnecting = false;

  String? _toastMessage;
  String? get toastMessage => _toastMessage;
  Timer? _toastTimer;

  String? _sessionId;
  String _remoteDeviceName = '';
  String get remoteDeviceName =>
      _remoteDeviceName.isEmpty ? profile.name : _remoteDeviceName;

  List<RemoteDisplayInfo> _displays = const [];
  List<RemoteDisplayInfo> get displays => _displays;

  int _activeDisplayId = 0;
  int get activeDisplayId => _activeDisplayId;

  QualityPreset _qualityPreset = QualityPreset.ultra2k120;
  QualityPreset get qualityPreset => _qualityPreset;

  bool _audioEnabled = true;
  bool get audioEnabled => _audioEnabled;

  bool _clipboardAutoSync = true;
  bool get clipboardAutoSync => _clipboardAutoSync;

  // 阶段三状态：显示比例、自定义隐私屏保（默认关闭）、可选开机自启
  DisplayAspectMode _aspectMode = DisplayAspectMode.auto;
  DisplayAspectMode get aspectMode => _aspectMode;

  bool _privacyEnabled = false;
  bool get privacyEnabled => _privacyEnabled;

  PrivacyPresetOption _privacyPreset = PrivacyPresetOption.aurora;
  PrivacyPresetOption get privacyPreset => _privacyPreset;

  bool _blockLocalInput = true;
  bool get blockLocalInput => _blockLocalInput;

  bool _hasCustomWallpaper = false;
  bool get hasCustomWallpaper => _hasCustomWallpaper;

  AutostartOption _autostartMode = AutostartOption.disabled;
  AutostartOption get autostartMode => _autostartMode;

  MouseCursor _remoteCursor = SystemMouseCursors.basic;
  MouseCursor get remoteCursor => _remoteCursor;

  bool get _preferRemoteDrawnCursor =>
      kIsWeb || !(Platform.isWindows || Platform.isMacOS || Platform.isLinux);

  HostTelemetry _telemetry = const HostTelemetry();
  HostTelemetry get telemetry => _telemetry;

  // 文件传输浏览状态
  String _currentRemotePath = '';
  String get currentRemotePath => _currentRemotePath;
  String _parentRemotePath = '';
  String get parentRemotePath => _parentRemotePath;
  List<RemoteFsEntry> _remoteEntries = const [];
  List<RemoteFsEntry> get remoteEntries => _remoteEntries;
  bool _fsLoading = false;
  bool get fsLoading => _fsLoading;
  String? _fsError;
  String? get fsError => _fsError;

  TransferTaskState? _activeTransfer;
  TransferTaskState? get activeTransfer => _activeTransfer;
  final Map<String, _IncomingDownload> _downloads = {};

  bool _rendererReady = false;
  bool get rendererReady => _rendererReady;

  bool _remoteDescriptionSet = false;
  final List<RTCIceCandidate> _pendingRemoteCandidates = [];

  bool _disposed = false;
  int _lastMouseMoveSentMs = 0;

  void _diag(String line) {
    if (kIsWeb || Platform.environment.containsKey('FLUTTER_TEST')) return;
    try {
      final appData = Platform.environment['APPDATA'];
      if (appData == null || appData.isEmpty) return;
      final dir = Directory('$appData${Platform.pathSeparator}DeskLink');
      if (!dir.existsSync()) dir.createSync(recursive: true);
      final file =
          File('${dir.path}${Platform.pathSeparator}webrtc_diag.log');
      final ts = DateTime.now().toIso8601String();
      file.writeAsStringSync('[$ts] $line\n', mode: FileMode.append);
    } catch (_) {
      // 诊断日志静默容错，不影响主流程
    }
  }

  static bool _isBlackholeCandidate(String cand) {
    return cand.contains(' 198.18.') ||
        cand.contains(' 198.19.') ||
        cand.contains(' 169.254.');
  }

  Future<void> _cleanupConnectionOnly() async {
    _remoteDescriptionSet = false;
    _pendingRemoteCandidates.clear();
    _clipboardTimer?.cancel();
    _wsHeartbeatTimer?.cancel();
    _disconnectGraceTimer?.cancel();
    _statsTimer?.cancel();
    _networkRecovering = false;
    await _wsSub?.cancel();
    _wsSub = null;
    await _ws?.sink.close();
    _ws = null;
    await _inputFastDc?.close();
    _inputFastDc = null;
    await _controlDc?.close();
    _controlDc = null;
    await _fileDc?.close();
    _fileDc = null;
    await _pc?.close();
    _pc = null;
  }

  Future<void> connect() async {
    _manualDisconnecting = false;
    _disconnectDetail = null;
    _rttMs = null;
    _jitterBufferMs = null;
    _decodeStats = null;
    _decodeMeter.reset();
    _lastIceState = '';
    await _cleanupConnectionOnly();
    _qualityPreset = profile.qualityPreset;
    if (!_rendererReady) {
      // 解码后立即显示，不在抖动缓冲里等待；必须在首个 PeerConnection 创建前设置
      await WebRTC.initialize(options: {'zeroPlayoutDelay': true});
      await remoteRenderer.initialize();
      _rendererReady = true;
    }
    _setPhase(SessionPhase.connectingSignaling, '正在连接信令服务...');
    _diag('=== connect() target=${profile.targetDeviceId} url=${profile.serverUrl} mode=${profile.mode.name} ===');

    try {
      final uri = Uri.parse(profile.serverUrl.trim());
      _ws = WebSocketChannel.connect(uri);
      await _ws!.ready;
      _startWsHeartbeat();

      _wsSub = _ws!.stream.listen(
        _onSignalingRaw,
        onError: (e) {
          if (_phase != SessionPhase.connected) {
            _fail('信令连接中断: $e', detail: '网络抖动或无法访问被控端信令端口（19820）');
          } else {
            _diag('signaling ws error while connected (media stays alive): $e');
          }
        },
        onDone: () {
          _wsHeartbeatTimer?.cancel();
          if (_phase != SessionPhase.connected &&
              _phase != SessionPhase.disconnected &&
              _phase != SessionPhase.error) {
            _fail(
              '信令连接已关闭',
              detail: '握手未完成前信令 TCP 连接被断开（请检查台式机 DeskLink 是否运行及防火墙设置）',
            );
          } else {
            _diag('signaling ws closed while media active (kept alive by WebRTC ICE)');
          }
        },
      );

      _setPhase(SessionPhase.authenticating, '正在进行安全鉴权...');
      if (profile.mode == ConnectionMode.relay &&
          profile.accountToken != null &&
          profile.accountToken!.isNotEmpty) {
        // 同账号云端免密一键建连
        _sendSignaling({
          'type': 'connect_account_device',
          'token': profile.accountToken,
          'targetDeviceId': profile.targetDeviceId,
          'clientName': _clientDisplayName(),
          'clientPlatform': _clientPlatformName(),
          'preferences': {
            'preferredCodec': 'h264',
            'targetFps': _decodeGuard.apply(_qualityPreset).fps,
            'targetBitrateKbps':
                _decodeGuard.apply(_qualityPreset).bitrateKbps,
            'qualityPreset': _qualityPreset.id,
            'displayId': _activeDisplayId,
            'drawMouse': _preferRemoteDrawnCursor,
          },
        });
      } else {
        _sendSignaling({
          'type': 'request_challenge',
          'targetDeviceId': profile.targetDeviceId,
          'clientName': _clientDisplayName(),
          'clientPlatform': _clientPlatformName(),
        });
      }
    } catch (e) {
      _fail('无法连接到 ${profile.serverUrl}：$e');
    }
  }

  void _onSignalingRaw(dynamic raw) {
    if (_disposed) return;
    Map<String, dynamic> msg;
    try {
      msg = jsonDecode(raw.toString()) as Map<String, dynamic>;
    } catch (_) {
      return;
    }

    final type = msg['type'] as String? ?? '';
    switch (type) {
      case 'challenge':
        _handleChallenge(msg);
        break;
      case 'session_ready':
        _handleSessionReady(msg);
        break;
      case 'webrtc_answer':
        _handleWebRtcAnswer(msg);
        break;
      case 'ice_candidate':
        _handleRemoteIceCandidate(msg);
        break;
      case 'peer_disconnected':
        _disconnectWithReason(
          '远端台式机已结束本次会话',
          detail: '原因：被控端主动关闭或重启了 DeskLink 服务（例如软件升级、退出托盘或手动关闭被控）',
        );
        break;
      case 'error':
        _fail(msg['message'] as String? ?? '远端返回错误 (${msg['code']})');
        break;
    }
  }

  void _handleChallenge(Map<String, dynamic> msg) {
    _sessionId = msg['sessionId'] as String?;
    _remoteDeviceName = msg['deviceName'] as String? ?? profile.name;
    final authSalt = msg['authSalt'] as String? ?? '';
    final nonce = msg['nonce'] as String? ?? '';

    final caps = msg['capabilities'] as Map<String, dynamic>?;
    final rawDisplays = caps?['displays'] as List<dynamic>? ?? const [];
    _displays = rawDisplays
        .map((d) => RemoteDisplayInfo.fromJson(d as Map<String, dynamic>))
        .toList();

    List<int> keyBytes;
    if (profile.accessCode.trim().isEmpty &&
        profile.accountSecretHash != null &&
        profile.accountSecretHash!.length == 64) {
      // 同账号局域网免密直连：使用双方共享的账号派生密钥做 HMAC-SHA256 挑战响应
      keyBytes = _hexToBytes(profile.accountSecretHash!);
    } else {
      keyBytes =
          sha256.convert(utf8.encode('$authSalt:${profile.accessCode}')).bytes;
    }
    final proof = Hmac(sha256, keyBytes).convert(utf8.encode(nonce)).toString();

    _sendSignaling({
      'type': 'connect_session',
      'sessionId': _sessionId,
      'targetDeviceId': msg['targetDeviceId'] ?? profile.targetDeviceId,
      'proof': proof,
      'preferences': {
        'preferredCodec': 'h264',
        'targetFps': _decodeGuard.apply(_qualityPreset).fps,
        'targetBitrateKbps': _decodeGuard.apply(_qualityPreset).bitrateKbps,
        'qualityPreset': _qualityPreset.id,
        'displayId': _activeDisplayId,
        'drawMouse': _preferRemoteDrawnCursor,
      },
    });
  }

  Future<void> _handleSessionReady(Map<String, dynamic> msg) async {
    _sessionId = (msg['sessionId'] as String?) ?? _sessionId;
    if (msg['deviceName'] is String && (msg['deviceName'] as String).isNotEmpty) {
      _remoteDeviceName = msg['deviceName'] as String;
    }
    if (msg['capabilities'] is Map<String, dynamic>) {
      final rawDisplays =
          (msg['capabilities'] as Map<String, dynamic>)['displays'] as List<dynamic>? ??
              const [];
      if (rawDisplays.isNotEmpty) {
        _displays = rawDisplays
            .map((d) => RemoteDisplayInfo.fromJson(d as Map<String, dynamic>))
            .toList();
      }
    }
    _setPhase(SessionPhase.negotiatingWebRtc, '正在建立端到端加密音视频通道...');

    final List<dynamic> iceRaw = (msg['iceServers'] as List<dynamic>?) ??
        const [
          {
            'urls': ['stun:stun.l.google.com:19302']
          }
        ];

    final configuration = <String, dynamic>{
      'iceServers': iceRaw,
      'sdpSemantics': 'unified-plan',
    };

    try {
      _pc = await createPeerConnection(configuration);

      _pc!.onIceCandidate = (candidate) {
        final candStr = candidate.candidate;
        if (candStr == null || candStr.isEmpty) return;
        // 过滤代理 TUN 黑洞网段与 Windows APIPA (169.254.x.x) 死网卡候选，防止干扰首轮 ICE 配对
        if (_isBlackholeCandidate(candStr)) {
          _diag('skip local cand: $candStr');
          return;
        }
        _diag('send local cand: $candStr');
        _sendSignaling({
          'type': 'ice_candidate',
          'sessionId': _sessionId,
          'candidate': {
            'candidate': candStr,
            'sdpMid': candidate.sdpMid,
            'sdpMLineIndex': candidate.sdpMLineIndex,
          },
        });
      };

      _pc!.onIceConnectionState = (state) {
        _lastIceState = state.name;
        _diag('iceConnectionState=$state');
      };

      _pc!.onTrack = (event) {
        _diag('onTrack kind=${event.track.kind} streams=${event.streams.length}');
        if (event.track.kind == 'audio') {
          _remoteAudioTrack = event.track;
          _remoteAudioTrack!.enabled = _audioEnabled;
          return;
        }
        // 仅视频轨绑定渲染器，与独立音频流解耦避免 A/V 唇音同步拖慢画面延迟
        if (event.track.kind == 'video' && event.streams.isNotEmpty) {
          remoteRenderer.srcObject = event.streams.first;
          _safeNotify();
        }
      };

      _pc!.onConnectionState = (state) {
        _diag('connectionState=$state');
        switch (state) {
          case RTCPeerConnectionState.RTCPeerConnectionStateConnected:
            final wasRecovering = _networkRecovering;
            _disconnectGraceTimer?.cancel();
            _networkRecovering = false;
            _disconnectDetail = null;
            _setPhase(SessionPhase.connected, '已连接');
            if (wasRecovering) {
              _showToast('网络波动已自动恢复');
            }
            _startClipboardWatcher();
            _startStatsPolling();
            break;
          case RTCPeerConnectionState.RTCPeerConnectionStateFailed:
            _disconnectGraceTimer?.cancel();
            _networkRecovering = false;
            _fail(
              'WebRTC 媒体通道连接失败',
              detail: _buildDiagnosticDetail(
                '原因：UDP 媒体通道中断或协商失败（常见于 Wi-Fi 切换、路由变更或防火墙拦截）',
              ),
            );
            break;
          case RTCPeerConnectionState.RTCPeerConnectionStateDisconnected:
            if (_phase == SessionPhase.connected && !_manualDisconnecting) {
              // 瞬时网络抖动或 Tailscale 切换路径（DERP ↔ 直连）时会短暂进入 Disconnected，
              // 先给予 8 秒自愈宽限期，不立即踢出画面
              if (!_networkRecovering) {
                _networkRecovering = true;
                _showToast('网络短暂波动，正在自动恢复...');
                _safeNotify();
              }
              _disconnectGraceTimer?.cancel();
              _disconnectGraceTimer = Timer(const Duration(seconds: 8), () {
                if (_disposed || !_networkRecovering) return;
                _networkRecovering = false;
                _disconnectWithReason(
                  '网络连接中断（自动恢复超时）',
                  detail: _buildDiagnosticDetail(
                    '原因：网络抖动持续超过 8 秒未恢复（常见于校园网 Wi-Fi 切换、信号波动或 Tailscale 节点重连）',
                  ),
                );
              });
            }
            break;
          case RTCPeerConnectionState.RTCPeerConnectionStateClosed:
            _disconnectGraceTimer?.cancel();
            _networkRecovering = false;
            if (_phase == SessionPhase.connected && !_manualDisconnecting) {
              _disconnectWithReason(
                '远端已关闭媒体连接',
                detail: _buildDiagnosticDetail(
                  '原因：WebRTC 连接被关闭（可能是台式机被控端重启、退出或网络重置）',
                ),
              );
            }
            break;
          default:
            break;
        }
      };

      // 声明同时接收视频轨与音频轨
      await _pc!.addTransceiver(
        kind: RTCRtpMediaType.RTCRtpMediaTypeVideo,
        init: RTCRtpTransceiverInit(direction: TransceiverDirection.RecvOnly),
      );
      await _pc!.addTransceiver(
        kind: RTCRtpMediaType.RTCRtpMediaTypeAudio,
        init: RTCRtpTransceiverInit(direction: TransceiverDirection.RecvOnly),
      );

      // Channel #1: 高频鼠标移动无序零重传通道
      _inputFastDc = await _pc!.createDataChannel(
        'input-fast',
        RTCDataChannelInit()
          ..ordered = false
          ..maxRetransmits = 0,
      );

      // Channel #2: 键盘、按键、控制指令、剪贴板与遥测可靠通道
      _controlDc = await _pc!.createDataChannel(
        'control',
        RTCDataChannelInit()..ordered = true,
      );
      _controlDc!.onMessage = (message) {
        if (message.isBinary) return;
        _onControlMessage(message.text);
      };

      // Channel #3: 独立文件浏览与分片传输通道
      _fileDc = await _pc!.createDataChannel(
        'file-transfer',
        RTCDataChannelInit()..ordered = true,
      );
      _fileDc!.onMessage = (message) {
        if (message.isBinary) return;
        _onFileMessage(message.text);
      };

      final offer = await _pc!.createOffer();
      await _pc!.setLocalDescription(offer);

      _sendSignaling({
        'type': 'webrtc_offer',
        'sessionId': _sessionId,
        'sdp': offer.sdp,
      });
    } catch (e) {
      _fail('初始化 WebRTC 失败: $e');
    }
  }

  Future<void> _handleWebRtcAnswer(Map<String, dynamic> msg) async {
    final sdp = msg['sdp'] as String?;
    if (sdp == null || _pc == null) return;
    final embeddedCands = sdp
        .split('\n')
        .where((l) => l.startsWith('a=candidate:'))
        .toList();
    _diag('recv answer: embeddedCandidates=${embeddedCands.length} ${embeddedCands.join(" | ")}');
    await _pc!.setRemoteDescription(RTCSessionDescription(sdp, 'answer'));
    _remoteDescriptionSet = true;

    // 按序刷入在 setRemoteDescription 完成前早到的所有 ICE 候选
    final queued = List<RTCIceCandidate>.from(_pendingRemoteCandidates);
    _pendingRemoteCandidates.clear();
    for (final c in queued) {
      try {
        await _pc?.addCandidate(c);
      } catch (e) {
        _diag('flush queued cand err: $e');
      }
    }
  }

  Future<void> _handleRemoteIceCandidate(Map<String, dynamic> msg) async {
    final cand = msg['candidate'] as Map<String, dynamic>?;
    if (cand == null || _pc == null) return;
    final candidateStr = cand['candidate'] as String? ?? '';
    if (candidateStr.isEmpty || _isBlackholeCandidate(candidateStr)) return;
    _diag('recv remote cand (rdSet=$_remoteDescriptionSet): $candidateStr');

    final rtcCand = RTCIceCandidate(
      candidateStr,
      cand['sdpMid'] as String?,
      (cand['sdpMLineIndex'] as num?)?.toInt(),
    );

    if (!_remoteDescriptionSet) {
      _pendingRemoteCandidates.add(rtcCand);
      return;
    }
    try {
      await _pc!.addCandidate(rtcCand);
    } catch (e) {
      _diag('addCandidate err: $e');
    }
  }

  Future<void> _onControlMessage(String text) async {
    try {
      final map = jsonDecode(text) as Map<String, dynamic>;
      final t = map['t'] as String?;
      if (t == 'host_stats') {
        _telemetry = HostTelemetry.fromJson(map);
        _activeDisplayId = _telemetry.displayId;
        _safeNotify();
      } else if (t == 'clipboard_sync') {
        final clipText = map['text'] as String?;
        if (clipText != null && clipText.isNotEmpty) {
          _lastClipboardHash = _sha256Hex(clipText);
          await Clipboard.setData(ClipboardData(text: clipText));
          _showToast('已同步台式机剪贴板');
        }
      } else if (t == 'cursor_shape') {
        final nextCursor = _mapRemoteCursor(map['shape'] as String?);
        if (nextCursor != _remoteCursor) {
          _remoteCursor = nextCursor;
          _safeNotify();
        }
      } else if (t == 'phase3_state') {
        _privacyEnabled = map['privacyEnabled'] as bool? ?? false;
        _privacyPreset =
            PrivacyPresetOption.fromId(map['privacyPreset'] as String?);
        _blockLocalInput = map['blockLocalInput'] as bool? ?? false;
        _hasCustomWallpaper = map['hasCustomWallpaper'] as bool? ?? false;
        _aspectMode = DisplayAspectMode.fromId(map['aspectMode'] as String?);
        _autostartMode =
            AutostartOption.fromId(map['autostartMode'] as String?);
        _safeNotify();
      }
    } catch (_) {
      // ignore
    }
  }

  // ============== 阶段三：比例选择、自定义隐私屏保与可选开机自启 ==============

  void applyDisplayAspect(
    DisplayAspectMode mode, {
    int clientWidth = 0,
    int clientHeight = 0,
  }) {
    _aspectMode = mode;
    _sendOnControl({
      't': 'display_aspect_config',
      'mode': mode.id,
      'clientWidth': clientWidth,
      'clientHeight': clientHeight,
      'targetFps': _qualityPreset.fps,
    });
    _showToast('显示比例已切换为：${mode.label}');
    _safeNotify();
  }

  void applyPrivacyConfig({
    required bool enabled,
    PrivacyPresetOption? preset,
    bool? blockLocalInput,
  }) {
    _privacyEnabled = enabled;
    if (preset != null) _privacyPreset = preset;
    if (blockLocalInput != null) _blockLocalInput = blockLocalInput;
    _sendOnControl({
      't': 'privacy_config',
      'enabled': _privacyEnabled,
      'preset': _privacyPreset.id,
      'blockLocalInput': _blockLocalInput,
    });
    _showToast(_privacyEnabled
        ? '已开启隐私屏保（${_privacyPreset.label}）'
        : '已关闭隐私屏保，被控端恢复正常');
    _safeNotify();
  }

  Future<void> uploadCustomPrivacyWallpaper(
    String localPath,
    String fileName,
  ) async {
    final file = File(localPath);
    if (!await file.exists()) return;
    final len = await file.length();
    if (len > 10 * 1024 * 1024) {
      _showToast('屏保图片请控制在 10 MB 以内');
      return;
    }
    final bytes = await file.readAsBytes();
    _sendOnControl({
      't': 'privacy_wallpaper_upload',
      'name': fileName,
      'data': base64Encode(bytes),
    });
    _hasCustomWallpaper = true;
    _privacyPreset = PrivacyPresetOption.custom;
    _showToast('自定义隐私屏保已上传：$fileName');
    _safeNotify();
  }

  void applyAutostartMode(AutostartOption mode) {
    _autostartMode = mode;
    _sendOnControl({
      't': 'autostart_config',
      'mode': mode.id,
    });
    _showToast('台式机开机自启：${mode.label}');
    _safeNotify();
  }

  void requestPhase3State() {
    _sendOnControl({'t': 'request_phase3_state'});
  }

  // ============== 剪贴板自动同步 ==============

  void _startClipboardWatcher() {
    _clipboardTimer?.cancel();
    _clipboardTimer = Timer.periodic(const Duration(milliseconds: 900), (_) async {
      if (_disposed || !_clipboardAutoSync || _phase != SessionPhase.connected) {
        return;
      }
      final data = await Clipboard.getData(Clipboard.kTextPlain);
      final text = data?.text;
      if (text == null || text.isEmpty || text.length > 200000) return;
      final hash = _sha256Hex(text);
      if (hash == _lastClipboardHash) return;
      _lastClipboardHash = hash;
      _sendOnControl({'t': 'clipboard_sync', 'text': text});
    });
  }

  void setClipboardAutoSync(bool enabled) {
    _clipboardAutoSync = enabled;
    _safeNotify();
  }

  Future<void> pushLocalClipboardNow() async {
    final data = await Clipboard.getData(Clipboard.kTextPlain);
    final text = data?.text;
    if (text == null || text.isEmpty) {
      _showToast('当前本机剪贴板为空');
      return;
    }
    _lastClipboardHash = _sha256Hex(text);
    _sendOnControl({'t': 'clipboard_sync', 'text': text});
    _showToast('已发送本机剪贴板到台式机');
  }

  // ============== 远程音频开关 ==============

  void setAudioEnabled(bool enabled) {
    _audioEnabled = enabled;
    _remoteAudioTrack?.enabled = enabled;
    _sendOnControl({'t': 'audio_config', 'enabled': enabled});
    _showToast(enabled ? '已开启台式机声音' : '已静音台式机声音');
    _safeNotify();
  }

  // ============== 独立通道文件浏览与传输 ==============

  void listRemoteDirectory(String path) {
    _fsLoading = true;
    _fsError = null;
    _safeNotify();
    _sendOnFile({
      't': 'fs_list_req',
      'reqId': DateTime.now().millisecondsSinceEpoch.toString(),
      'path': path,
    });
  }

  void downloadRemoteFile(RemoteFsEntry entry) {
    if (entry.isDir) return;
    final transferId = 'dl-${DateTime.now().millisecondsSinceEpoch}';
    _activeTransfer = TransferTaskState(
      id: transferId,
      fileName: entry.name,
      isUpload: false,
      totalBytes: entry.size,
      transferredBytes: 0,
    );
    _safeNotify();
    _sendOnFile({
      't': 'fs_download_req',
      'transferId': transferId,
      'path': entry.path,
    });
  }

  Future<void> uploadLocalFile(String localPath, String fileName) async {
    final file = File(localPath);
    if (!await file.exists()) return;
    final totalSize = await file.length();
    final transferId = 'ul-${DateTime.now().millisecondsSinceEpoch}';

    _activeTransfer = TransferTaskState(
      id: transferId,
      fileName: fileName,
      isUpload: true,
      totalBytes: totalSize,
      transferredBytes: 0,
    );
    _safeNotify();

    _sendOnFile({
      't': 'fs_upload_start',
      'transferId': transferId,
      'destDir': _currentRemotePath,
      'name': fileName,
      'size': totalSize,
    });

    const chunkSize = 32 * 1024;
    final raf = await file.open();
    var offset = 0;
    try {
      while (offset < totalSize) {
        final bytes = await raf.read(chunkSize);
        if (bytes.isEmpty) break;
        _sendOnFile({
          't': 'fs_chunk',
          'transferId': transferId,
          'offset': offset,
          'data': base64Encode(bytes),
        });
        offset += bytes.length;
        _activeTransfer = TransferTaskState(
          id: transferId,
          fileName: fileName,
          isUpload: true,
          totalBytes: totalSize,
          transferredBytes: offset,
        );
        _safeNotify();
        // 轻微节奏让出，保证 2K 120Hz 视频流不受上传拥塞影响
        await Future<void>.delayed(const Duration(milliseconds: 6));
      }
      _sendOnFile({'t': 'fs_upload_end', 'transferId': transferId});
    } finally {
      await raf.close();
    }
  }

  Future<void> _onFileMessage(String raw) async {
    Map<String, dynamic> msg;
    try {
      msg = jsonDecode(raw) as Map<String, dynamic>;
    } catch (_) {
      return;
    }

    final t = msg['t'] as String? ?? '';
    switch (t) {
      case 'fs_list_res':
        _fsLoading = false;
        _fsError = msg['error'] as String?;
        _currentRemotePath = msg['path'] as String? ?? '';
        _parentRemotePath = msg['parentPath'] as String? ?? '';
        final rawEntries = msg['entries'] as List<dynamic>? ?? const [];
        _remoteEntries = rawEntries
            .map((e) => RemoteFsEntry.fromJson(e as Map<String, dynamic>))
            .toList();
        _safeNotify();
        break;

      case 'fs_download_meta':
        final tid = msg['transferId'] as String? ?? '';
        final name = msg['name'] as String? ?? 'download.bin';
        final size = (msg['size'] as num?)?.toInt() ?? 0;
        final dir = await _resolveDownloadDir();
        var target = File('${dir.path}${Platform.pathSeparator}$name');
        if (await target.exists()) {
          final ts = DateTime.now().millisecondsSinceEpoch;
          target = File('${dir.path}${Platform.pathSeparator}${ts}_$name');
        }
        final sink = target.openWrite();
        _downloads[tid] = _IncomingDownload(
          transferId: tid,
          fileName: name,
          totalBytes: size,
          sink: sink,
          savedPath: target.path,
        );
        _activeTransfer = TransferTaskState(
          id: tid,
          fileName: name,
          isUpload: false,
          totalBytes: size,
          transferredBytes: 0,
        );
        _safeNotify();
        break;

      case 'fs_chunk':
        final tid = msg['transferId'] as String? ?? '';
        final data = msg['data'] as String? ?? '';
        final dl = _downloads[tid];
        if (dl == null) return;
        final bytes = base64Decode(data);
        dl.sink.add(bytes);
        dl.receivedBytes += bytes.length;
        _activeTransfer = TransferTaskState(
          id: tid,
          fileName: dl.fileName,
          isUpload: false,
          totalBytes: dl.totalBytes,
          transferredBytes: dl.receivedBytes,
        );
        _safeNotify();
        break;

      case 'fs_transfer_done':
        final tid = msg['transferId'] as String? ?? '';
        final ok = msg['ok'] as bool? ?? false;
        final err = msg['error'] as String?;
        final savedPath = msg['savedPath'] as String?;
        final dl = _downloads.remove(tid);
        if (dl != null) {
          await dl.sink.flush();
          await dl.sink.close();
          _activeTransfer = TransferTaskState(
            id: tid,
            fileName: dl.fileName,
            isUpload: false,
            totalBytes: dl.totalBytes,
            transferredBytes: dl.receivedBytes,
            completed: ok,
            error: err,
            savedPath: dl.savedPath,
          );
          if (ok) {
            _showToast('下载完成：${dl.fileName}');
          }
        } else if (_activeTransfer?.id == tid) {
          _activeTransfer = TransferTaskState(
            id: tid,
            fileName: _activeTransfer!.fileName,
            isUpload: true,
            totalBytes: _activeTransfer!.totalBytes,
            transferredBytes: _activeTransfer!.totalBytes,
            completed: ok,
            error: err,
            savedPath: savedPath,
          );
          if (ok) {
            _showToast('上传完成：${_activeTransfer!.fileName}');
            listRemoteDirectory(_currentRemotePath);
          }
        }
        _safeNotify();
        break;
    }
  }

  Future<Directory> _resolveDownloadDir() async {
    try {
      final dl = await getDownloadsDirectory();
      if (dl != null) return dl;
    } catch (_) {
      // iOS 无 getDownloadsDirectory，回退 Documents 目录
    }
    return getApplicationDocumentsDirectory();
  }

  // ============== 远控输入与控制指令 API ==============

  void sendMouseAbs(double normX, double normY) {
    final now = DateTime.now().millisecondsSinceEpoch;
    // 250Hz 鼠标回报率节流，完美匹配 120Hz+ 高刷新率屏幕跟手度
    if (now - _lastMouseMoveSentMs < 4) return;
    _lastMouseMoveSentMs = now;
    _sendOnFast({
      't': 'mouse_abs',
      'x': normX.clamp(0.0, 1.0),
      'y': normY.clamp(0.0, 1.0),
    });
  }

  void sendMouseRel(int dx, int dy) {
    if (dx == 0 && dy == 0) return;
    _sendOnFast({'t': 'mouse_rel', 'dx': dx, 'dy': dy});
  }

  void sendMouseButton(String button, bool down) {
    _sendOnControl({'t': 'mouse_btn', 'button': button, 'down': down});
  }

  void sendMouseClick(String button) {
    sendMouseButton(button, true);
    sendMouseButton(button, false);
  }

  void sendMouseWheel(int dx, int dy) {
    _sendOnControl({'t': 'mouse_wheel', 'dx': dx, 'dy': dy});
  }

  void sendKey(String domCode, bool down) {
    _sendOnControl({'t': 'key', 'code': domCode, 'down': down});
  }

  void releaseAllKeys() {
    _sendOnControl({'t': 'release_all_keys'});
  }

  void sendShortcut(List<String> keys) {
    _sendOnControl({'t': 'shortcut', 'keys': keys});
  }

  void sendTextInput(String text) {
    if (text.isEmpty) return;
    _sendOnControl({'t': 'text_input', 'text': text});
  }

  MouseCursor _mapRemoteCursor(String? shape) {
    switch (shape) {
      case 'text':
        return SystemMouseCursors.text;
      case 'click':
        return SystemMouseCursors.click;
      case 'resize_ew':
        return SystemMouseCursors.resizeLeftRight;
      case 'resize_ns':
        return SystemMouseCursors.resizeUpDown;
      case 'resize_nwse':
        return SystemMouseCursors.resizeUpLeftDownRight;
      case 'resize_nesw':
        return SystemMouseCursors.resizeUpRightDownLeft;
      case 'move':
        return SystemMouseCursors.move;
      case 'wait':
        return SystemMouseCursors.wait;
      case 'forbidden':
        return SystemMouseCursors.forbidden;
      case 'precise':
        return SystemMouseCursors.precise;
      default:
        return SystemMouseCursors.basic;
    }
  }

  void switchDisplay(int displayId) {
    _activeDisplayId = displayId;
    _sendStreamConfig();
  }

  void switchQuality(QualityPreset preset) {
    _qualityPreset = preset;
    _decodeGuard.reset();
    _sendStreamConfig();
  }

  void _sendStreamConfig() {
    final target = _decodeGuard.apply(_qualityPreset);
    _sendOnControl({
      't': 'stream_config',
      'displayId': _activeDisplayId,
      'targetFps': target.fps,
      'targetBitrateKbps': target.bitrateKbps,
      'qualityPreset': _qualityPreset.id,
      'drawMouse': _preferRemoteDrawnCursor,
    });
    _safeNotify();
  }

  void requestKeyframe() {
    _sendOnControl({'t': 'request_keyframe'});
  }

  void _sendOnFast(Map<String, dynamic> payload) {
    final dc = _inputFastDc;
    if (dc != null && dc.state == RTCDataChannelState.RTCDataChannelOpen) {
      dc.send(RTCDataChannelMessage(jsonEncode(payload)));
    } else {
      _sendOnControl(payload);
    }
  }

  void _sendOnControl(Map<String, dynamic> payload) {
    final dc = _controlDc;
    if (dc != null && dc.state == RTCDataChannelState.RTCDataChannelOpen) {
      dc.send(RTCDataChannelMessage(jsonEncode(payload)));
    }
  }

  void _sendOnFile(Map<String, dynamic> payload) {
    final dc = _fileDc;
    if (dc != null && dc.state == RTCDataChannelState.RTCDataChannelOpen) {
      dc.send(RTCDataChannelMessage(jsonEncode(payload)));
    }
  }

  void _sendSignaling(Map<String, dynamic> payload) {
    try {
      _ws?.sink.add(jsonEncode(payload));
    } catch (_) {
      // ignore
    }
  }

  void _showToast(String msg) {
    _toastMessage = msg;
    _toastTimer?.cancel();
    _toastTimer = Timer(const Duration(seconds: 2), () {
      _toastMessage = null;
      _safeNotify();
    });
    _safeNotify();
  }

  String _sha256Hex(String text) => sha256.convert(utf8.encode(text)).toString();

  List<int> _hexToBytes(String hexStr) {
    final result = <int>[];
    for (var i = 0; i + 1 < hexStr.length; i += 2) {
      result.add(int.parse(hexStr.substring(i, i + 2), radix: 16));
    }
    return result;
  }

  void _startWsHeartbeat() {
    _wsHeartbeatTimer?.cancel();
    _wsHeartbeatTimer = Timer.periodic(const Duration(seconds: 15), (_) {
      if (_disposed || _ws == null) return;
      _sendSignaling({
        'type': 'ping',
        'ts': DateTime.now().millisecondsSinceEpoch,
      });
    });
  }

  void _startStatsPolling() {
    _statsTimer?.cancel();
    _statsTimer = Timer.periodic(const Duration(seconds: 2), (_) async {
      final pc = _pc;
      if (_disposed || pc == null || _phase != SessionPhase.connected) return;
      try {
        final reports = await pc.getStats();
        int? nextRtt;
        int? nextJitter;
        DecodeStats? nextDecode;
        for (final r in reports) {
          if (r.type == 'candidate-pair') {
            final vals = r.values;
            final nominated = vals['nominated'] == true ||
                vals['state'] == 'succeeded' ||
                vals['selected'] == true;
            final rttSec = vals['currentRoundTripTime'];
            if (nominated && rttSec is num && rttSec > 0) {
              nextRtt = (rttSec * 1000).round();
            }
          } else if (r.type == 'inbound-rtp') {
            final vals = r.values;
            if (vals['kind'] == 'video' || vals['mediaType'] == 'video') {
              final delay = vals['jitterBufferDelay'];
              final emitted = vals['jitterBufferEmittedCount'];
              if (delay is num && emitted is num && emitted > 0) {
                nextJitter = ((delay / emitted) * 1000).round();
              }
              final decoded = vals['framesDecoded'];
              final decodeTime = vals['totalDecodeTime'];
              if (decoded is num && decodeTime is num) {
                nextDecode = _decodeMeter.sample(
                    decoded, decodeTime, _statsClock.elapsed);
              }
            }
          }
        }
        if (nextRtt != _rttMs ||
            nextJitter != _jitterBufferMs ||
            nextDecode != _decodeStats) {
          _decodeStats = nextDecode;
          if (_decodeGuard.onSample(
              nextDecode, _telemetry.fps, _qualityPreset)) {
            _sendStreamConfig();
            _showToast('本机解码跟不上，已自动降到 $decodeLimitFps 帧');
          }
          _rttMs = nextRtt;
          _jitterBufferMs = nextJitter;
          _safeNotify();
        }
      } catch (_) {
        // ignore stats polling errors
      }
    });
  }

  String _buildDiagnosticDetail(String summary) {
    final extras = <String>[];
    if (_lastIceState.isNotEmpty) {
      extras.add('ICE: ${_lastIceState.replaceFirst('RTCIceConnectionState', '')}');
    }
    if (_rttMs != null) {
      extras.add('断开前延迟: ${_rttMs}ms');
    }
    if (extras.isEmpty) return summary;
    return '$summary\n（${extras.join(' · ')}）';
  }

  void _disconnectWithReason(String msg, {String? detail}) {
    _statsTimer?.cancel();
    _disconnectDetail = detail;
    _setPhase(SessionPhase.disconnected, msg);
  }

  void _setPhase(SessionPhase next, String msg) {
    _phase = next;
    _statusMessage = msg;
    _safeNotify();
  }

  void _fail(String msg, {String? detail}) {
    _statsTimer?.cancel();
    _disconnectDetail = detail;
    _setPhase(SessionPhase.error, msg);
  }

  void _safeNotify() {
    if (!_disposed) notifyListeners();
  }

  String _clientPlatformName() {
    if (kIsWeb) return 'web';
    if (Platform.isIOS) return 'ios';
    if (Platform.isWindows) return 'windows';
    if (Platform.isMacOS) return 'macos';
    return Platform.operatingSystem;
  }

  String _clientDisplayName() {
    if (kIsWeb) return 'Web Client';
    if (Platform.isIOS) return 'iPhone / iPad';
    if (Platform.isWindows) return 'Windows 笔记本';
    return Platform.localHostname;
  }

  Future<void> disconnect() async {
    _manualDisconnecting = true;
    _networkRecovering = false;
    _phase = SessionPhase.disconnected;
    _clipboardTimer?.cancel();
    _wsHeartbeatTimer?.cancel();
    _disconnectGraceTimer?.cancel();
    _statsTimer?.cancel();
    _toastTimer?.cancel();
    for (final dl in _downloads.values) {
      await dl.sink.close();
    }
    _downloads.clear();
    await _wsSub?.cancel();
    await _ws?.sink.close();
    await _inputFastDc?.close();
    await _controlDc?.close();
    await _fileDc?.close();
    await _pc?.close();
    if (_rendererReady) {
      remoteRenderer.srcObject = null;
      await remoteRenderer.dispose();
      _rendererReady = false;
    }
  }

  @override
  void dispose() {
    _disposed = true;
    disconnect();
    super.dispose();
  }
}
