import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_webrtc/flutter_webrtc.dart';
import 'package:web_socket_channel/web_socket_channel.dart';

import '../models/host_profile.dart';

enum SessionPhase {
  idle,
  connectingSignaling,
  authenticating,
  negotiatingWebRtc,
  connected,
  disconnected,
  error,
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

  SessionPhase _phase = SessionPhase.idle;
  SessionPhase get phase => _phase;

  String _statusMessage = '准备连接...';
  String get statusMessage => _statusMessage;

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

  HostTelemetry _telemetry = const HostTelemetry();
  HostTelemetry get telemetry => _telemetry;

  bool _rendererReady = false;
  bool get rendererReady => _rendererReady;

  bool _disposed = false;
  int _lastMouseMoveSentMs = 0;

  Future<void> connect() async {
    _qualityPreset = profile.qualityPreset;
    await remoteRenderer.initialize();
    _rendererReady = true;
    _setPhase(SessionPhase.connectingSignaling, '正在连接信令服务...');

    try {
      final uri = Uri.parse(profile.serverUrl.trim());
      _ws = WebSocketChannel.connect(uri);
      await _ws!.ready;

      _wsSub = _ws!.stream.listen(
        _onSignalingRaw,
        onError: (e) => _fail('信令连接中断: $e'),
        onDone: () {
          if (_phase != SessionPhase.connected &&
              _phase != SessionPhase.disconnected &&
              _phase != SessionPhase.error) {
            _fail('信令连接已关闭');
          }
        },
      );

      _setPhase(SessionPhase.authenticating, '正在进行安全鉴权...');
      _sendSignaling({
        'type': 'request_challenge',
        'targetDeviceId': profile.targetDeviceId,
        'clientName': _clientDisplayName(),
        'clientPlatform': _clientPlatformName(),
      });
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
        _setPhase(SessionPhase.disconnected, '远端台式机已断开会话');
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

    // authVerifier = sha256(authSalt + ":" + accessCode) (bytes)
    final verifierBytes =
        sha256.convert(utf8.encode('$authSalt:${profile.accessCode}')).bytes;
    final proof =
        Hmac(sha256, verifierBytes).convert(utf8.encode(nonce)).toString();

    _sendSignaling({
      'type': 'connect_session',
      'sessionId': _sessionId,
      'targetDeviceId': msg['targetDeviceId'] ?? profile.targetDeviceId,
      'proof': proof,
      'preferences': {
        'preferredCodec': 'h264',
        'targetFps': _qualityPreset.fps,
        'targetBitrateKbps': _qualityPreset.bitrateKbps,
        'qualityPreset': _qualityPreset.id,
        'displayId': _activeDisplayId,
      },
    });
  }

  Future<void> _handleSessionReady(Map<String, dynamic> msg) async {
    _setPhase(SessionPhase.negotiatingWebRtc, '正在建立端到端加密视频通道...');

    final iceRaw = (msg['iceServers'] as List<dynamic>?) ??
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
        if (candidate.candidate == null || candidate.candidate!.isEmpty) return;
        _sendSignaling({
          'type': 'ice_candidate',
          'sessionId': _sessionId,
          'candidate': {
            'candidate': candidate.candidate,
            'sdpMid': candidate.sdpMid,
            'sdpMLineIndex': candidate.sdpMLineIndex,
          },
        });
      };

      _pc!.onTrack = (event) {
        if (event.streams.isNotEmpty) {
          remoteRenderer.srcObject = event.streams.first;
          _safeNotify();
        }
      };

      _pc!.onConnectionState = (state) {
        switch (state) {
          case RTCPeerConnectionState.RTCPeerConnectionStateConnected:
            _setPhase(SessionPhase.connected, '已连接');
            break;
          case RTCPeerConnectionState.RTCPeerConnectionStateFailed:
            _fail('WebRTC 连接建立失败（请检查局域网防火墙或 TURN 中继配置）');
            break;
          case RTCPeerConnectionState.RTCPeerConnectionStateDisconnected:
          case RTCPeerConnectionState.RTCPeerConnectionStateClosed:
            if (_phase == SessionPhase.connected) {
              _setPhase(SessionPhase.disconnected, '连接已断开');
            }
            break;
          default:
            break;
        }
      };

      // 声明仅接收视频轨（阶段一）
      await _pc!.addTransceiver(
        kind: RTCRtpMediaType.RTCRtpMediaTypeVideo,
        init: RTCRtpTransceiverInit(direction: TransceiverDirection.RecvOnly),
      );

      // Channel #1: 高频鼠标移动无序零重传通道
      _inputFastDc = await _pc!.createDataChannel(
        'input-fast',
        RTCDataChannelInit()
          ..ordered = false
          ..maxRetransmits = 0,
      );

      // Channel #2: 键盘、按键、控制指令与状态遥测可靠通道
      _controlDc = await _pc!.createDataChannel(
        'control',
        RTCDataChannelInit()..ordered = true,
      );
      _controlDc!.onMessage = (message) {
        if (message.isBinary) return;
        _onControlMessage(message.text);
      };

      final offer = await _pc!.createOffer({
        'offerToReceiveVideo': true,
        'offerToReceiveAudio': false,
      });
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
    await _pc!.setRemoteDescription(RTCSessionDescription(sdp, 'answer'));
  }

  Future<void> _handleRemoteIceCandidate(Map<String, dynamic> msg) async {
    final cand = msg['candidate'] as Map<String, dynamic>?;
    if (cand == null || _pc == null) return;
    await _pc!.addCandidate(
      RTCIceCandidate(
        cand['candidate'] as String? ?? '',
        cand['sdpMid'] as String?,
        (cand['sdpMLineIndex'] as num?)?.toInt(),
      ),
    );
  }

  void _onControlMessage(String text) {
    try {
      final map = jsonDecode(text) as Map<String, dynamic>;
      if (map['t'] == 'host_stats') {
        _telemetry = HostTelemetry.fromJson(map);
        _activeDisplayId = _telemetry.displayId;
        _safeNotify();
      }
    } catch (_) {
      // ignore malformed telemetry
    }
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

  void sendShortcut(List<String> keys) {
    _sendOnControl({'t': 'shortcut', 'keys': keys});
  }

  void sendTextInput(String text) {
    if (text.isEmpty) return;
    _sendOnControl({'t': 'text_input', 'text': text});
  }

  void switchDisplay(int displayId) {
    _activeDisplayId = displayId;
    _sendOnControl({
      't': 'stream_config',
      'displayId': displayId,
      'targetFps': _qualityPreset.fps,
      'targetBitrateKbps': _qualityPreset.bitrateKbps,
      'qualityPreset': _qualityPreset.id,
    });
    _safeNotify();
  }

  void switchQuality(QualityPreset preset) {
    _qualityPreset = preset;
    _sendOnControl({
      't': 'stream_config',
      'displayId': _activeDisplayId,
      'targetFps': preset.fps,
      'targetBitrateKbps': preset.bitrateKbps,
      'qualityPreset': preset.id,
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

  void _sendSignaling(Map<String, dynamic> payload) {
    try {
      _ws?.sink.add(jsonEncode(payload));
    } catch (_) {
      // ignore
    }
  }

  void _setPhase(SessionPhase next, String msg) {
    _phase = next;
    _statusMessage = msg;
    _safeNotify();
  }

  void _fail(String msg) {
    _phase = SessionPhase.error;
    _statusMessage = msg;
    _safeNotify();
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
    _phase = SessionPhase.disconnected;
    await _wsSub?.cancel();
    await _ws?.sink.close();
    await _inputFastDc?.close();
    await _controlDc?.close();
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
