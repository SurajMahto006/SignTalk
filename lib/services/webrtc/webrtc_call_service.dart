import 'dart:async';
import 'dart:convert';
import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:flutter_webrtc/flutter_webrtc.dart';
import 'package:web_socket_channel/web_socket_channel.dart';

import '../cloud/cloud_database.dart';
import '../diagnostics/sign_talk_logger.dart';
import '../gesture/gesture_detection.dart';
import '../speech/call_audio.dart'
    if (dart.library.js_interop) '../speech/call_audio_web.dart';
import '../speech/speech_recognition_service.dart';
import 'call_media_state.dart';
import 'ice_candidate_buffer.dart';
import 'webrtc_call_config.dart';
import 'webrtc_media_nudge_stub.dart'
    if (dart.library.js_interop) 'webrtc_media_nudge_web.dart';

enum CallConnectionState { idle, connecting, connected, failed, ended }

/// WebRTC peer session with WebSocket signaling (see tools/signaling-server).
class WebRtcCallService extends ChangeNotifier {
  WebRtcCallService({Future<String?> Function()? tokenProvider})
      : _tokenProvider =
            tokenProvider ?? (() => CloudDatabase.instance.currentIdToken());

  final Future<String?> Function() _tokenProvider;

  static String get defaultSignalingUrl =>
      WebRtcCallConfig.signalingUrlForPage();

  static final _idRandom = Random();

  RTCPeerConnection? _peerConnection;
  MediaStream? _localStream;
  MediaStream? _remoteStream;
  WebSocketChannel? _channel;
  StreamSubscription? _signalSub;
  String? _roomId;
  String? _participantId;
  bool _isHost = false;
  final Map<String, int> _lastReceivedIslSeqBySender = {};
  final Map<String, String> _lastReceivedIslKeyBySender = {};
  final Map<String, DateTime> _lastReceivedIslAtBySender = {};

  String? get roomId => _roomId;
  String? get participantId => _participantId;
  bool _makingOffer = false;
  int _signalingGeneration = 0;
  bool _signalingJoined = false;
  bool _mediaRequestInFlight = false;
  bool _videoEnabled = true;
  String? _lastSignalingUrl;
  int _reconnectAttempts = 0;
  int _iceRestartAttempts = 0;
  Timer? _reconnectTimer;
  Timer? _iceRestartTimer;
  Timer? _statsTimer;
  Timer? _nudgeTimer;
  Timer? _peerDropGraceTimer;
  List<Map<String, dynamic>> _activeIceServers = WebRtcCallConfig.iceServers();
  final Set<String> _boundRemoteTrackIds = <String>{};
  static const _maxSignalingReconnects = 2;
  static const _maxIceRestarts = 2;

  final IceCandidateBuffer _iceBuffer = IceCandidateBuffer();
  Future<void> _signalingChain = Future<void>.value();
  Timer? _negotiationTimeout;

  final RTCVideoRenderer localRenderer = RTCVideoRenderer();
  final RTCVideoRenderer remoteRenderer = RTCVideoRenderer();
  bool _renderersReady = false;

  CallConnectionState connectionState = CallConnectionState.idle;
  CallMediaAccessState mediaAccessState = CallMediaAccessState.idle;
  CallSignalingState signalingState = CallSignalingState.idle;
  CallMediaPathState mediaPathState = CallMediaPathState.idle;

  String? statusMessage;
  String? errorMessage;
  String? mediaAccessDetail;
  bool micEnabled = true;
  bool cameraEnabled = true;
  bool cameraFacingFront = true;
  bool remoteCameraEnabled = true;
  bool remoteMicMuted = false;
  int peersInRoom = 0;
  bool hasRemoteAudio = false;
  bool hasRemoteVideo = false;
  bool hasLocalAudio = false;
  bool hasLocalVideo = false;
  RTCRtpSender? _videoSender;
  final List<MediaStream> _extraLocalStreams = <MediaStream>[];
  String lastIceConnectionState = 'new';
  String lastPeerConnectionState = 'new';
  int remoteTracksReceived = 0;
  String? qualityBadge;
  int? lastRttMs;
  int? lastAudioJitterMs;
  int lastAudioPacketsLost = 0;
  String? effectiveAudioSettings;
  String? terminalReason;
  String? terminalInitiator;
  bool remoteVideoStalled = false;
  int _prevVideoBytes = 0;
  int _prevVideoFrames = 0;

  final StreamController<GestureCaptionMessage> _gestureCaptionController =
      StreamController<GestureCaptionMessage>.broadcast();
  final StreamController<IslCaptionMessage> _islCaptionController =
      StreamController<IslCaptionMessage>.broadcast();
  final StreamController<SpeechCaptionMessage> _speechCaptionController =
      StreamController<SpeechCaptionMessage>.broadcast();

  /// Remote peer gesture captions relayed over signaling WebSocket.
  Stream<GestureCaptionMessage> get gestureCaptions =>
      _gestureCaptionController.stream;

  /// Remote peer ISL word / sentence updates relayed over signaling WebSocket.
  Stream<IslCaptionMessage> get islCaptions => _islCaptionController.stream;

  /// Remote peer speech-to-text, relayed so the signer can read it.
  Stream<SpeechCaptionMessage> get speechCaptions =>
      _speechCaptionController.stream;

  bool get canCaption =>
      connectionState == CallConnectionState.connected &&
      mediaPathState == CallMediaPathState.connected &&
      signalingState == CallSignalingState.joined &&
      peersInRoom == 1 &&
      _signalingJoined;

  CallAudio? _tap;
  SpeechRecognitionService? _browserSpeech;
  final List<StreamSubscription<dynamic>> _browserSubscriptions = [];
  Timer? _captionTimeout;
  bool _ready = false;
  bool _resumeGemini = false;
  String? _resumeBrowserLocale;
  int _captionId = 0;
  bool get sharing => _tap != null || _browserSpeech != null;
  bool get captionReady => _ready;
  String? captionError;

  Future<void> startSharing() async {
    if (!WebRtcCallConfig.allowUnpaidGeminiDemoCaptions) {
      captionError =
          'Unpaid Gemini captions are disabled for private calls. Use Browser speech or typed captions.';
      notifyListeners();
      return;
    }
    final stream = _localStream;
    if (!canCaption ||
        sharing ||
        !micEnabled ||
        !hasLocalAudio ||
        stream == null) {
      return;
    }
    final tap = _tap = CallAudio();
    final id = ++_captionId;
    captionError = null;
    notifyListeners();
    _captionTimeout = Timer(const Duration(seconds: 16), () {
      if (_tap == tap) _captionFailed('Caption server timed out. Try again.');
    });
    try {
      await tap.start(stream, (bytes) {
        if (_tap != tap || !_ready || !canCaption || !micEnabled) return;
        _channel?.sink.add(bytes);
      });
      if (_tap == tap && canCaption && micEnabled) {
        _send({'type': 'caption_start', 'id': id});
      }
    } catch (_) {
      if (_tap == tap) {
        _captionFailed(
          'Cannot capture audio. Use HTTPS or localhost in a supported browser.',
        );
      }
    }
  }

  Future<void> startBrowserSharing(String locale) async {
    if (!canCaption || sharing || !micEnabled || !hasLocalAudio) return;
    final speech = _browserSpeech = SpeechRecognitionService()..useGemini = false;
    final id = ++_captionId;
    speech.setLocale(locale);
    void publish(String text, bool finalResult) {
      if (_browserSpeech != speech || !canCaption || text.trim().isEmpty) return;
      _speechCaptionController.add(SpeechCaptionMessage(fromParticipantId: _participantId, text: text, local: true, isFinal: finalResult));
      _send({'type': 'speech_caption', 'text': text, 'final': finalResult, 'id': id});
    }
    _browserSubscriptions.addAll([
      speech.partialTranscriptStream.listen((text) => publish(text, false)),
      speech.finalTranscriptStream.listen((text) => publish(text, true)),
      speech.errorStream.listen((error) { if (_browserSpeech == speech) _captionFailed(error); }),
      speech.listeningStream.listen((listening) {
        if (!listening && _browserSpeech == speech) {
          Future<void>.delayed(const Duration(milliseconds: 500), () {
            if (_browserSpeech == speech && canCaption && micEnabled) unawaited(speech.startListening());
          });
        }
      }),
    ]);
    _ready = true;
    captionError = null;
    notifyListeners();
    await speech.startListening();
  }

  void _captionFailed(String error) {
    stopSharing(notify: false);
    captionError = error;
    notifyListeners();
  }

  void stopSharing({bool notify = true}) {
    _resumeGemini = false;
    _resumeBrowserLocale = null;
    _captionTimeout?.cancel();
    captionError = null;
    _ready = false;
    final tap = _tap;
    _tap = null;
    final browser = _browserSpeech;
    _browserSpeech = null;
    for (final sub in _browserSubscriptions) { unawaited(sub.cancel()); }
    _browserSubscriptions.clear();
    if (browser != null) browser.dispose();
    tap?.stop();
    if (tap != null &&
        _signalingJoined &&
        signalingState == CallSignalingState.joined) {
      _send({'type': 'caption_stop'});
    }
    if (notify) notifyListeners();
  }

  void _handleCaptionStatus(Map<String, dynamic> msg) {
    if (!sharing || msg['id'] != _captionId) return;
    if (msg['state'] == 'ready') {
      _captionTimeout?.cancel();
      _ready = true;
      notifyListeners();
      return;
    }
    _captionFailed(switch (msg['state']) {
      'unconfigured' =>
        'The call server needs a Gemini API key. Audio has not been shared.',
      'unconfirmed' =>
        'The server owner must confirm the Gemini Free Tier before sharing.',
      'invalid_key' => 'Check the Gemini API key on the call server.',
      'origin' => 'Open SignTalk from the same server to share captions.',
      'quota' =>
        'Free Gemini quota reached. Captions stopped. Your call can continue.',
      'busy' => 'Caption server busy. Try again later.',
      _ => 'Gemini captions unavailable. Check the connection or API quota and retry.',
    });
  }

  @override
  void notifyListeners() {
    if (sharing && (!canCaption || !micEnabled)) {
      final resume = micEnabled && signalingState == CallSignalingState.joined;
      final gemini = resume && _tap != null;
      final locale = resume ? _browserSpeech?.localeId : null;
      stopSharing(notify: false);
      _resumeGemini = gemini;
      _resumeBrowserLocale = locale;
    } else if (!micEnabled) {
      _resumeGemini = false;
      _resumeBrowserLocale = null;
    } else if (canCaption && !sharing) {
      final gemini = _resumeGemini;
      final locale = _resumeBrowserLocale;
      _resumeGemini = false;
      _resumeBrowserLocale = null;
      if (gemini) unawaited(startSharing());
      if (locale != null) unawaited(startBrowserSharing(locale));
    }
    super.notifyListeners();
  }

  bool get isActive =>
      connectionState == CallConnectionState.connecting ||
      connectionState == CallConnectionState.connected;

  bool get localMediaReady => _localStream != null;

  bool get hasTurnServer => WebRtcCallConfig.hasTurnServer(_activeIceServers);

  bool get isIceConnected =>
      lastIceConnectionState == 'RTCIceConnectionStateConnected' ||
      lastIceConnectionState == 'RTCIceConnectionStateCompleted' ||
      lastPeerConnectionState == 'RTCPeerConnectionStateConnected';

  Map<String, dynamic> get rtcConfiguration => {
    'iceServers': _activeIceServers,
    'iceCandidatePoolSize': 4,
  };

  /// Re-nudges remote DOM playback after `RTCVideoView` mounts on web.
  void notifyVideoSurfaceMounted() {
    if (_remoteStream == null || connectionState == CallConnectionState.ended) {
      return;
    }
    _nudgeTimer?.cancel();
    _nudgeTimer = Timer(const Duration(milliseconds: 120), () {
      unawaited(_nudgeRemotePlayback('surface mounted'));
    });
  }

  Future<void> ensureRenderers() async {
    if (_renderersReady) return;
    await localRenderer.initialize();
    await remoteRenderer.initialize();
    _renderersReady = true;
  }

  /// User-triggered permission probe (lobby) — does not start signaling.
  Future<void> requestLocalMediaPreview() async {
    if (_mediaRequestInFlight) return;
    _mediaRequestInFlight = true;
    mediaAccessState = CallMediaAccessState.requesting;
    mediaAccessDetail = null;
    errorMessage = null;
    notifyListeners();
    try {
      await _ensureLocalMedia(disposeExisting: true);
      mediaAccessState = CallMediaAccessState.granted;
      mediaAccessDetail = _localMediaSummary();
      localRenderer.srcObject = _localStream;
      localRenderer.muted = true;
      unawaited(enforceLocalAudioMuted(
        videoElementId: webrtcLocalVideoElementId(localRenderer),
        audioElementId: 'audio_RTCVideoRenderer-${localRenderer.textureId}',
      ));
      notifyListeners();
    } catch (e) {
      _setMediaAccessError(e);
    } finally {
      _mediaRequestInFlight = false;
      notifyListeners();
    }
  }

  Future<void> connectToRoom({
    required String signalingUrl,
    required String roomId,
    required bool asHost,
    bool videoEnabled = true,
  }) async {
    if (_mediaRequestInFlight) return;
    await hangUp(notify: false);
    terminalReason = null;
    terminalInitiator = null;
    effectiveAudioSettings = null;
    lastAudioJitterMs = null;
    lastAudioPacketsLost = 0;
    final session = _signalingGeneration;
    try {
      _roomId = _normalizeRoomId(roomId);
    } on ArgumentError catch (e) {
      _failSignaling(e.message?.toString() ?? e.toString());
      return;
    }
    _participantId = _newParticipantId();
    _isHost = asHost;
    _videoEnabled = videoEnabled;
    cameraEnabled = videoEnabled;
    _signalingJoined = false;
    _reconnectAttempts = 0;
    _iceRestartAttempts = 0;
    errorMessage = null;
    mediaAccessDetail = null;
    statusMessage = 'Connecting to signaling…';
    connectionState = CallConnectionState.connecting;
    signalingState = CallSignalingState.connecting;
    mediaPathState = CallMediaPathState.negotiating;
    notifyListeners();

    final trimmedUrl = signalingUrl.trim();
    if (trimmedUrl.isEmpty) {
      _failSignaling(
        'Signaling WebSocket URL is empty. Configure SIGNALING_URL or deploy with same-origin signaling.',
      );
      return;
    }
    _lastSignalingUrl = trimmedUrl;

    final token = await _tokenProvider();
    if (session != _signalingGeneration) return;
    if (token == null || token.trim().isEmpty) {
      _failSignaling(
        'Sign in with a verified email, Google, or phone account to make calls.',
      );
      return;
    }

    try {
      await ensureRenderers();
      final uri = Uri.parse(trimmedUrl);
      _logSignaling(
        'connect uri=$uri room=$_roomId host=$asHost id=$_participantId',
      );
      _channel = WebSocketChannel.connect(uri);
      try {
        await _channel!.ready;
      } catch (e) {
        if (session != _signalingGeneration) return;
        _failSignaling(
          'Signaling unreachable at $uri. '
          'Check server, Wi‑Fi, and firewall. Error: $e',
        );
        return;
      }
      if (session != _signalingGeneration) return;
      _logSignaling('websocket open');

      _attachSignalStream(session);

      try {
        mediaPathState = CallMediaPathState.preparingLocalMedia;
        notifyListeners();
        await _ensureLocalMedia();
        localRenderer.srcObject = _localStream;
        localRenderer.muted = true;
        unawaited(enforceLocalAudioMuted(
          videoElementId: webrtcLocalVideoElementId(localRenderer),
          audioElementId: 'audio_RTCVideoRenderer-${localRenderer.textureId}',
        ));
        notifyListeners();
      } catch (e) {
        if (session != _signalingGeneration) return;
        _failMedia('Could not access camera/microphone: $e');
        return;
      }
      if (session != _signalingGeneration) return;
      _send({'type': 'auth', 'token': token.trim()});
      _send({
        'type': 'join',
        'room': _roomId,
        'participantId': _participantId,
        'role': 'auto',
      });
      statusMessage = 'Joining room…';
      notifyListeners();

      _startNegotiationTimeout(session);
    } catch (e) {
      if (session != _signalingGeneration) return;
      _failSignaling('Could not connect signaling: $e');
    }
  }

  void _attachSignalStream(int session) {
    unawaited(_signalSub?.cancel());
    _signalSub = _channel!.stream.listen(
      _onSignalMessage,
      onError: (Object e) {
        if (session != _signalingGeneration) return;
        if (_signalingJoined && _reconnectAttempts < _maxSignalingReconnects) {
          _scheduleSignalingReconnect(session);
        } else {
          _failSignaling('Signaling error: $e');
        }
      },
      onDone: () {
        if (session != _signalingGeneration) return;
        if (connectionState == CallConnectionState.ended) return;
        signalingState = CallSignalingState.disconnected;
        final detail = _formatCloseDetail(
          _channel?.closeCode,
          _channel?.closeReason,
        );
        if (!_signalingJoined) {
          _failSignaling(
            'Signaling closed before joining$detail.',
          );
        } else if (_reconnectAttempts < _maxSignalingReconnects &&
            _channel?.closeCode != 4001) {
          _scheduleSignalingReconnect(session);
        } else {
          _failSignaling(
            'Signaling disconnected$detail — please leave and rejoin.',
          );
        }
      },
    );
  }

  void _scheduleSignalingReconnect(int session) {
    if (_reconnectTimer?.isActive ?? false) return;
    _reconnectAttempts += 1;
    final delay = Duration(seconds: _reconnectAttempts);
    statusMessage =
        'Signaling interrupted — reconnecting ($_reconnectAttempts/$_maxSignalingReconnects)…';
    signalingState = CallSignalingState.connecting;
    if (connectionState != CallConnectionState.failed) {
      mediaPathState = CallMediaPathState.reconnecting;
    }
    notifyListeners();
    _reconnectTimer = Timer(delay, () => unawaited(_reconnectSignaling(session)));
  }

  Future<void> _reconnectSignaling(int session) async {
    if (session != _signalingGeneration ||
        connectionState == CallConnectionState.ended ||
        _lastSignalingUrl == null ||
        _roomId == null ||
        _participantId == null) {
      return;
    }
    final token = await _tokenProvider();
    if (session != _signalingGeneration || token == null || token.trim().isEmpty) {
      _failSignaling('Signaling authentication expired. Please rejoin the call.');
      return;
    }
    try {
      await _signalSub?.cancel();
      await _channel?.sink.close();
      _channel = WebSocketChannel.connect(Uri.parse(_lastSignalingUrl!));
      await _channel!.ready;
      if (session != _signalingGeneration) return;
      _attachSignalStream(session);
      _send({'type': 'auth', 'token': token.trim()});
      _send({
        'type': 'join',
        'room': _roomId,
        'participantId': _participantId,
        'role': 'auto',
      });
    } catch (e) {
      if (session != _signalingGeneration) return;
      if (_reconnectAttempts < _maxSignalingReconnects) {
        _scheduleSignalingReconnect(session);
      } else {
        _failSignaling('Could not reconnect signaling: $e');
      }
    }
  }

  String _normalizeRoomId(String raw) {
    final trimmed = raw.trim();
    if (trimmed.length < 2 || trimmed.length > 64) {
      throw ArgumentError('Room ID must be 2–64 characters.');
    }
    if (!RegExp(r'^[a-zA-Z0-9_-]+$').hasMatch(trimmed)) {
      throw ArgumentError('Room ID may only use letters, numbers, _ and -.');
    }
    return trimmed;
  }

  String _newParticipantId() =>
      'p-${DateTime.now().millisecondsSinceEpoch}-${_idRandom.nextInt(1 << 20)}';

  void _startNegotiationTimeout(int session) {
    _negotiationTimeout?.cancel();
    _negotiationTimeout = Timer(const Duration(seconds: 45), () {
      if (session != _signalingGeneration) return;
      if (connectionState == CallConnectionState.connected) return;
      unawaited(_logInboundStats(prefix: 'timeout'));
      final hint = hasTurnServer
          ? 'Check firewall and that both devices can reach the TURN relay.'
          : 'Cross-network calls require a TURN server configured on the signaling server.';
      _failMedia(
        'Call setup timed out (ICE=$lastIceConnectionState, tracks=$remoteTracksReceived). $hint',
      );
    });
  }

  void _clearNegotiationTimeout() {
    _negotiationTimeout?.cancel();
    _negotiationTimeout = null;
  }

  static String _formatCloseDetail(int? code, String? reason) {
    if (code == null && (reason == null || reason.isEmpty)) return '';
    final parts = <String>[];
    if (code != null) parts.add('code=$code');
    if (reason != null && reason.isNotEmpty) parts.add('reason=$reason');
    return ' (${parts.join(', ')})';
  }

  void _logSignaling(String message) {
    SignTalkLogger.info('Signaling', message);
  }

  void _logMedia(String message) {
    SignTalkLogger.info('WebRTC', message);
  }

  void _enforceLocalMute() {
    if (!_renderersReady) return;
    localRenderer.muted = true;
    unawaited(enforceLocalAudioMuted(
      videoElementId: webrtcLocalVideoElementId(localRenderer),
      audioElementId: 'audio_RTCVideoRenderer-${localRenderer.textureId}',
    ));
  }

  Future<void> _preparePeerConnection() async {
    await _ensureLocalMedia();
    if (_peerConnection != null) return;
    _peerConnection = await createPeerConnection(rtcConfiguration);
    _wirePeerConnection(_peerConnection!);
    var trackCount = 0;
    _videoSender = null;
    for (final track in _localStream!.getTracks()) {
      final sender = await _peerConnection!.addTrack(track, _localStream!);
      if (track.kind == 'video') _videoSender = sender;
      trackCount++;
    }
    _logMedia('addTrack count=$trackCount');
    localRenderer.srcObject = _localStream;
    localRenderer.muted = true;
    unawaited(enforceLocalAudioMuted(
      videoElementId: webrtcLocalVideoElementId(localRenderer),
      audioElementId: 'audio_RTCVideoRenderer-${localRenderer.textureId}',
    ));
    notifyListeners();
  }

  Future<void> _ensureLocalMedia({bool disposeExisting = false}) async {
    if (_localStream != null && !disposeExisting) {
      _refreshLocalTrackFlags();
      return;
    }
    if (_localStream != null && disposeExisting) {
      final existing = _localStream;
      _localStream = null;
      localRenderer.srcObject = null;
      _stopTracksNow(existing);
      await existing?.dispose();
    }
    if (!WebRtcCallConfig.pageIsSecureContext) {
      throw StateError(WebRtcCallConfig.secureContextHint);
    }
    final requestedMicEnabled = micEnabled;
    final requestedCameraEnabled = cameraEnabled;
    try {
      final videoConstraints = _videoEnabled
          ? <String, dynamic>{
              'facingMode': 'user',
              'width': {'ideal': 640},
              'height': {'ideal': 480},
            }
          : false;
      MediaStream stream;
      try {
        stream = await navigator.mediaDevices.getUserMedia({
          'audio': {
            'echoCancellation': true,
            'noiseSuppression': true,
            'autoGainControl': true,
            'channelCount': 1,
          },
          'video': videoConstraints,
        });
      } catch (e) {
        final text = e.toString().toLowerCase();
        if (text.contains('overconstrained') || text.contains('notsupported')) {
          SignTalkLogger.warn(
            'Audio',
            'Exact audio constraints unsupported; retrying with ideal AEC/NS/AGC',
            error: e,
          );
          stream = await navigator.mediaDevices.getUserMedia({
            'audio': {
              'echoCancellation': {'ideal': true},
              'noiseSuppression': {'ideal': true},
              'autoGainControl': {'ideal': true},
            },
            'video': videoConstraints,
          });
        } else {
          rethrow;
        }
      }
      _localStream = stream;
      _refreshLocalTrackFlags();
      micEnabled = requestedMicEnabled;
      cameraEnabled = requestedCameraEnabled;
      for (final track in stream.getAudioTracks()) {
        track.enabled = micEnabled;
      }
      for (final track in stream.getVideoTracks()) {
        track.enabled = cameraEnabled;
      }
      mediaAccessState = CallMediaAccessState.granted;
      effectiveAudioSettings = await inspectAudioTrackSettings(stream);
      _logMedia(
        'getUserMedia ok audio=${stream.getAudioTracks().length} '
        'video=${stream.getVideoTracks().length} '
        'audioSettings=[$effectiveAudioSettings]',
      );
      if (!hasLocalAudio && !hasLocalVideo) {
        throw StateError('No audio or video tracks returned from the device.');
      }
    } catch (e) {
      _logMedia('getUserMedia failed: $e');
      rethrow;
    }
  }

  void _refreshLocalTrackFlags() {
    final stream = _localStream;
    hasLocalAudio = stream?.getAudioTracks().isNotEmpty ?? false;
    hasLocalVideo = stream?.getVideoTracks().isNotEmpty ?? false;
  }

  void _refreshRemoteTrackFlags() {
    final stream = _remoteStream;
    hasRemoteAudio = stream?.getAudioTracks().isNotEmpty ?? false;
    hasRemoteVideo = stream?.getVideoTracks().isNotEmpty ?? false;
  }

  String _localMediaSummary() {
    return 'Camera: ${hasLocalVideo ? (cameraEnabled ? 'on' : 'muted') : 'none'}, '
        'Mic: ${hasLocalAudio ? (micEnabled ? 'on' : 'muted') : 'none'}';
  }

  void _setMediaAccessError(Object e) {
    final text = e.toString().toLowerCase();
    if (text.contains('notallowed') ||
        text.contains('permission') ||
        text.contains('denied')) {
      mediaAccessState = CallMediaAccessState.denied;
      mediaAccessDetail = 'Permission denied. In Chrome: tap the lock icon → Site settings → allow Camera and Microphone, then retry.';
    } else if (text.contains('notfound') || text.contains('devicesnotfound')) {
      mediaAccessState = CallMediaAccessState.unavailable;
      mediaAccessDetail = 'No camera or microphone found on this device.';
    } else {
      mediaAccessState = CallMediaAccessState.error;
      mediaAccessDetail = 'Media error: $e';
    }
    errorMessage = mediaAccessDetail;
  }

  void _wirePeerConnection(RTCPeerConnection pc) {
    pc.onIceCandidate = (candidate) {
      final raw = candidate.candidate;
      if (raw == null || raw.isEmpty) return;
      final typMatch = RegExp(r'\btyp\s+(host|srflx|prflx|relay)\b').firstMatch(raw);
      _logMedia('local ICE candidate typ=${typMatch?.group(1) ?? "unknown"} mid=${candidate.sdpMid ?? "-"}');
      _send({
        'type': 'candidate',
        'candidate': candidate.toMap(),
        'from': _participantId,
      });
    };
    pc.onTrack = (event) {
      unawaited(_onRemoteTrack(event));
    };
    pc.onIceConnectionState = (state) {
      lastIceConnectionState = state.name;
      _logMedia('iceConnectionState=$state turn=$hasTurnServer');
      switch (state) {
        case RTCIceConnectionState.RTCIceConnectionStateConnected:
        case RTCIceConnectionState.RTCIceConnectionStateCompleted:
          _iceRestartAttempts = 0;
          _iceRestartTimer?.cancel();
          _maybeMarkConnected('ICE $state');
          _scheduleInboundStatsCheck();
        case RTCIceConnectionState.RTCIceConnectionStateDisconnected:
          if (connectionState == CallConnectionState.connected) {
            connectionState = CallConnectionState.connecting;
          }
          mediaPathState = CallMediaPathState.reconnecting;
          statusMessage = 'Connection interrupted — attempting recovery…';
          notifyListeners();
          _scheduleIceRestart();
        case RTCIceConnectionState.RTCIceConnectionStateFailed:
          unawaited(_logInboundStats(prefix: 'ice_failed'));
          _failMedia(
            hasTurnServer
                ? 'ICE connection failed — check firewall or TURN relay availability.'
                : 'ICE connection failed — try same Wi‑Fi or configure a TURN server.',
          );
        default:
          statusMessage = 'Connecting ($state)…';
          notifyListeners();
      }
    };
    pc.onConnectionState = (state) {
      lastPeerConnectionState = state.name;
      _logMedia('connectionState=$state');
      if (state == RTCPeerConnectionState.RTCPeerConnectionStateFailed) {
        unawaited(_logInboundStats(prefix: 'peer_failed'));
        _failMedia(
          hasTurnServer
              ? 'Peer connection failed'
              : 'Peer connection failed — cross-network calls need a TURN server.',
        );
      } else if (state ==
          RTCPeerConnectionState.RTCPeerConnectionStateConnected) {
        _maybeMarkConnected('Peer $state');
        _scheduleInboundStatsCheck();
      } else if (connectionState != CallConnectionState.failed &&
          connectionState != CallConnectionState.ended) {
        statusMessage = 'Connecting ($state)…';
        notifyListeners();
      }
    };
  }

  void _maybeMarkConnected(String reason) {
    if (!isIceConnected) {
      statusMessage = (hasRemoteVideo || hasRemoteAudio)
          ? 'Connecting media path ($lastIceConnectionState)…'
          : '$reason — waiting for remote media…';
      notifyListeners();
      return;
    }
    if (!hasRemoteVideo && !hasRemoteAudio) {
      statusMessage = '$reason — waiting for remote media…';
      notifyListeners();
      return;
    }
    _clearNegotiationTimeout();
    connectionState = CallConnectionState.connected;
    mediaPathState = CallMediaPathState.connected;
    statusMessage = 'Connected';
    _logMedia(
      'connected reason="$reason" audio=$hasRemoteAudio video=$hasRemoteVideo '
      'ice=$lastIceConnectionState peer=$lastPeerConnectionState turn=$hasTurnServer',
    );
    notifyListeners();
  }

  Future<void> _onRemoteTrack(RTCTrackEvent event) async {
    final track = event.track;
    _logMedia(
      'onTrack streams=${event.streams.length} kind=${track.kind} '
      'muted=${track.muted}',
    );
    track.enabled = true;

    MediaStream? stream = _remoteStream;
    if (stream == null) {
      if (event.streams.isNotEmpty) {
        stream = event.streams.first;
      } else {
        stream = await createLocalMediaStream('remote-${_roomId ?? 'call'}');
        await stream.addTrack(track);
      }
    } else {
      final hasTrackAlready = stream.getTracks().any((t) => t.id == track.id);
      if (!hasTrackAlready) {
        await stream.addTrack(track);
      }
    }

    final trackId = track.id;
    final alreadyBound =
        trackId != null && _boundRemoteTrackIds.contains(trackId);
    if (!alreadyBound && trackId != null) {
      _boundRemoteTrackIds.add(trackId);
    }
    final streamChanged = !identical(remoteRenderer.srcObject, stream);
    _remoteStream = stream;
    remoteTracksReceived++;
    _refreshRemoteTrackFlags();
    if (streamChanged || !alreadyBound) {
      remoteRenderer.srcObject = stream;
    }
    for (final t in stream.getAudioTracks()) {
      t.enabled = true;
    }
    track.onUnMute = () {
      _logMedia('remote track unmuted kind=${track.kind}');
      _refreshRemoteTrackFlags();
      unawaited(_nudgeRemotePlayback('track unmute'));
      notifyListeners();
    };
    _logMedia(
      'remote tracks total=$remoteTracksReceived '
      'audio=$hasRemoteAudio video=$hasRemoteVideo ice=$lastIceConnectionState',
    );
    notifyVideoSurfaceMounted();
    _maybeMarkConnected('Remote ${track.kind} track');
  }

  Future<void> _nudgeRemotePlayback(String reason) async {
    if (!_renderersReady || _remoteStream == null) return;
    await enforceLocalAudioMuted(
      videoElementId: webrtcLocalVideoElementId(localRenderer),
      audioElementId: 'audio_RTCVideoRenderer-${localRenderer.textureId}',
    );
    final status = await nudgeRemoteMediaPlayback(
      videoElementId: webrtcLocalVideoElementId(remoteRenderer),
      audioElementId: 'audio_RTCVideoRenderer-${remoteRenderer.textureId}',
      stream: _remoteStream,
    );
    if (status.elementFound) {
      _logMedia(
        'remote DOM ($reason) w=${status.videoWidth} h=${status.videoHeight} '
        'ready=${status.readyState} paused=${status.paused} audioEls=${status.audioElementsCount}',
      );
    }
  }

  void _scheduleInboundStatsCheck() {
    _statsTimer?.cancel();
    final session = _signalingGeneration;
    _statsTimer = Timer.periodic(const Duration(seconds: 3), (_) {
      if (session != _signalingGeneration ||
          connectionState == CallConnectionState.ended) {
        _statsTimer?.cancel();
        return;
      }
      unawaited(_logInboundStats(prefix: 'stats'));
      if (_prevVideoFrames == 0) {
        unawaited(_nudgeRemotePlayback('stats check'));
      }
    });
  }

  Future<void> _logInboundStats({required String prefix}) async {
    final pc = _peerConnection;
    if (pc == null) return;
    try {
      final reports = await pc.getStats();
      String? localCandId;
      String? pairState;
      int? rttMs;
      final candTypes = <String, String>{};
      int? videoBytes;
      int? videoFrames;
      int? audioJitterMs;
      int? audioLost;

      for (final report in reports) {
        if (report.type == 'local-candidate') {
          candTypes[report.id] = report.values['candidateType']?.toString() ?? '';
        } else if (report.type == 'inbound-rtp') {
          final kind = report.values['kind'] ?? report.values['mediaType'] ?? '?';
          final bytes = (report.values['bytesReceived'] as num?)?.toInt() ?? 0;
          final frames = (report.values['framesDecoded'] as num?)?.toInt();
          final lost = (report.values['packetsLost'] as num?)?.toInt() ?? 0;
          final jitterSec = report.values['jitter'];
          if (kind == 'video') {
            videoBytes = bytes;
            videoFrames = frames ?? 0;
          } else if (kind == 'audio') {
            audioLost = lost;
            if (jitterSec is num) {
              audioJitterMs = (jitterSec * 1000).round();
            }
          }
          if (prefix != 'stats' || (bytes > 0 && _prevVideoFrames == 0)) {
            _logMedia(
              '[$prefix] inbound $kind bytes=$bytes'
              '${frames != null ? ' framesDecoded=$frames' : ''}'
              '${audioJitterMs != null && kind == 'audio' ? ' jitter=${audioJitterMs}ms' : ''} lost=$lost',
            );
          }
        } else if (report.type == 'candidate-pair' &&
            report.values['nominated'] == true) {
          pairState = report.values['state']?.toString();
          localCandId = report.values['localCandidateId']?.toString();
          final rttSec = report.values['currentRoundTripTime'];
          if (rttSec is num) rttMs = (rttSec * 1000).round();
          if (prefix != 'stats') {
            _logMedia(
              '[$prefix] nominated pair state=$pairState '
              'bytesSent=${report.values['bytesSent'] ?? 0} '
              'bytesRecv=${report.values['bytesReceived'] ?? 0}',
            );
          }
        }
      }

      var changed = false;
      final localType = localCandId != null ? candTypes[localCandId] : null;
      final pathLabel = localType == 'relay'
          ? 'Relay'
          : (localType != null && localType.isNotEmpty ? 'Direct' : null);
      if (rttMs != lastRttMs) {
        lastRttMs = rttMs;
        changed = true;
      }
      if (audioJitterMs != null && audioJitterMs != lastAudioJitterMs) {
        lastAudioJitterMs = audioJitterMs;
        changed = true;
      }
      if (audioLost != null && audioLost != lastAudioPacketsLost) {
        lastAudioPacketsLost = audioLost;
        changed = true;
      }
      if (videoBytes != null && videoFrames != null) {
        final stalled = videoBytes > _prevVideoBytes &&
            _prevVideoBytes > 0 &&
            videoFrames == _prevVideoFrames &&
            remoteCameraEnabled;
        _prevVideoBytes = videoBytes;
        _prevVideoFrames = videoFrames;
        if (stalled != remoteVideoStalled) {
          remoteVideoStalled = stalled;
          changed = true;
        }
      }
      final nextBadge = remoteVideoStalled
          ? 'Low video'
          : (pathLabel != null
                ? (rttMs != null ? '$pathLabel • ${rttMs}ms' : pathLabel)
                : null);
      if (nextBadge != qualityBadge) {
        qualityBadge = nextBadge;
        changed = true;
      }
      if (changed) notifyListeners();
    } catch (e) {
      _logMedia('[$prefix] getStats error: $e');
    }
  }

  Future<void> _clearRemoteMedia() async {
    _remoteStream = null;
    hasRemoteAudio = false;
    hasRemoteVideo = false;
    remoteRenderer.srcObject = null;
    if (connectionState == CallConnectionState.connected) {
      connectionState = CallConnectionState.connecting;
    }
  }

  /// Host resets peer connection so a new guest can complete offer/answer.
  Future<void> _prepareForPeerRejoin() async {
    _clearNegotiationTimeout();
    mediaPathState = CallMediaPathState.reconnecting;
    notifyListeners();
    await _clearRemoteMedia();
    _iceBuffer.reset();
    await _peerConnection?.close();
    _peerConnection = null;
    if (_isHost && _localStream != null) {
      await _preparePeerConnection();
    }
    mediaPathState = CallMediaPathState.reconnecting;
    statusMessage = 'Waiting for participant to rejoin…';
    notifyListeners();
  }

  Future<void> _createAndSendOffer() async {
    if (_peerConnection == null || !_isHost) return;
    _makingOffer = true;
    try {
      final offer = await _peerConnection!.createOffer();
      await _peerConnection!.setLocalDescription(offer);
      _logMedia('setLocalDescription offer');
      _send({'type': 'offer', 'sdp': offer.toMap(), 'from': _participantId});
      statusMessage = 'Offer sent — waiting for answer…';
      notifyListeners();
    } finally {
      _makingOffer = false;
    }
  }

  void _scheduleIceRestart() {
    if (_iceRestartTimer?.isActive ?? false) return;
    if (!_isHost || !_signalingJoined || _iceRestartAttempts >= _maxIceRestarts) {
      return;
    }
    final session = _signalingGeneration;
    _iceRestartTimer = Timer(const Duration(milliseconds: 1500), () {
      if (session != _signalingGeneration) return;
      if (_peerConnection == null ||
          connectionState == CallConnectionState.ended ||
          mediaPathState == CallMediaPathState.connected) {
        return;
      }
      unawaited(_attemptIceRestart(session));
    });
  }

  Future<void> _attemptIceRestart(int session) async {
    if (session != _signalingGeneration ||
        _peerConnection == null ||
        _makingOffer ||
        !_signalingJoined ||
        _iceRestartAttempts >= _maxIceRestarts) {
      return;
    }
    _iceRestartAttempts += 1;
    _makingOffer = true;
    try {
      final offer = await _peerConnection!.createOffer({'iceRestart': true});
      await _peerConnection!.setLocalDescription(offer);
      _logMedia('ICE restart offer #$_iceRestartAttempts');
      _send({'type': 'offer', 'sdp': offer.toMap(), 'from': _participantId});
      statusMessage =
          'Recovering connection (attempt $_iceRestartAttempts/$_maxIceRestarts)…';
      notifyListeners();
    } catch (e) {
      _logMedia('ICE restart failed: $e');
    } finally {
      _makingOffer = false;
    }
  }

  Future<void> _handleOffer(Map<String, dynamic> sdpMap, {String? from}) async {
    if (_isHost) {
      _logSignaling('ignore offer (local role is host)');
      return;
    }
    try {
      if (_peerConnection == null) {
        mediaPathState = CallMediaPathState.preparingLocalMedia;
        notifyListeners();
        try {
          await _preparePeerConnection();
        } catch (e) {
          _failMedia('Could not access camera/microphone: $e');
          return;
        }
      }
      final offer = RTCSessionDescription(sdpMap['sdp'], sdpMap['type']);
      await _peerConnection!.setRemoteDescription(offer);
      _iceBuffer.markRemoteDescriptionSet();
      _logMedia('setRemoteDescription offer from=${from ?? '?'}');
      await _flushIceCandidates();
      final answer = await _peerConnection!.createAnswer();
      await _peerConnection!.setLocalDescription(answer);
      _logMedia('setLocalDescription answer');
      _send({'type': 'answer', 'sdp': answer.toMap(), 'from': _participantId});
      statusMessage = 'Answer sent';
      notifyListeners();
    } catch (e) {
      _failMedia('Failed to handle offer: $e');
    }
  }

  Future<void> _handleAnswer(Map<String, dynamic> sdpMap) async {
    if (!_isHost) {
      _logSignaling('ignore answer (local role is guest)');
      return;
    }
    try {
      final answer = RTCSessionDescription(sdpMap['sdp'], sdpMap['type']);
      await _peerConnection!.setRemoteDescription(answer);
      _iceBuffer.markRemoteDescriptionSet();
      _logMedia('setRemoteDescription answer');
      await _flushIceCandidates();
      statusMessage = 'Remote answer applied';
      notifyListeners();
    } catch (e) {
      _failMedia('Failed to handle answer: $e');
    }
  }

  Future<void> _handleCandidate(Map<String, dynamic> candMap) async {
    if (_peerConnection == null || !_iceBuffer.canApply) {
      _iceBuffer.enqueue(candMap);
      _logMedia('ice queued total=${_iceBuffer.queuedCount}');
      return;
    }
    await _applyIceCandidate(candMap);
  }

  Future<void> _applyIceCandidate(Map<String, dynamic> candMap) async {
    final pc = _peerConnection;
    if (pc == null) return;
    try {
      final candidate = RTCIceCandidate(
        candMap['candidate'],
        candMap['sdpMid'],
        (candMap['sdpMLineIndex'] as num?)?.toInt(),
      );
      await pc.addCandidate(candidate);
      _iceBuffer.appliedCount++;
    } catch (e) {
      _iceBuffer.enqueue(candMap);
      _logMedia('ice apply failed, re-queued: $e');
    }
  }

  Future<void> _flushIceCandidates() async {
    final result = await _iceBuffer.flush(_applyIceCandidateImmediate);
    _logMedia(
      'ice flush applied=${result.applied} requeued=${result.requeued}',
    );
  }

  Future<void> _applyIceCandidateImmediate(Map<String, dynamic> candMap) async {
    if (_peerConnection == null || !_iceBuffer.canApply) {
      throw StateError('not ready');
    }
    final candidate = RTCIceCandidate(
      candMap['candidate'],
      candMap['sdpMid'],
      (candMap['sdpMLineIndex'] as num?)?.toInt(),
    );
    await _peerConnection!.addCandidate(candidate);
    _iceBuffer.appliedCount++;
  }

  void _onSignalMessage(dynamic raw) {
    _signalingChain = _signalingChain.then((_) => _processSignalMessage(raw));
  }

  Future<void> _processSignalMessage(dynamic raw) async {
    try {
      final msg = jsonDecode(raw as String) as Map<String, dynamic>;
      final type = msg['type']?.toString() ?? 'unknown';
      _logSignaling('recv type=$type');
      switch (type) {
        case 'joined':
          _signalingJoined = true;
          _reconnectAttempts = 0;
          signalingState = CallSignalingState.joined;
          peersInRoom = (msg['peers'] as num?)?.toInt() ?? 0;
          _activeIceServers = WebRtcCallConfig.mergeIceServers(
            msg['iceServers'] as List<dynamic>?,
          );
          final assignedRole = msg['role']?.toString();
          if (assignedRole == 'host' || assignedRole == 'guest') {
            _isHost = assignedRole == 'host';
          } else {
            _isHost = peersInRoom == 0;
          }
          _logSignaling(
            'joined room=$_roomId peers=$peersInRoom role=${_isHost ? 'host' : 'guest'} '
            'iceServers=${_activeIceServers.length} turn=$hasTurnServer',
          );
          if (_peerConnection == null) {
            mediaPathState = CallMediaPathState.preparingLocalMedia;
            notifyListeners();
            try {
              await _preparePeerConnection();
            } catch (e) {
              _failMedia('Could not prepare media connection: $e');
              return;
            }
          }
          mediaPathState = CallMediaPathState.negotiating;
          statusMessage = _isHost
              ? (peersInRoom == 0
                    ? 'Waiting for the other person in this room…'
                    : 'Connecting to the other person…')
              : 'Connecting to the other person…';
          notifyListeners();
          if (_isHost &&
              peersInRoom > 0 &&
              !_makingOffer &&
              _peerConnection != null) {
            await _createAndSendOffer();
          }
        case 'peer_joined':
          _peerDropGraceTimer?.cancel();
          _peerDropGraceTimer = null;
          _signalingJoined = true;
          peersInRoom += 1;
          _lastReceivedIslSeqBySender.clear();
          _lastReceivedIslKeyBySender.clear();
          _lastReceivedIslAtBySender.clear();
          statusMessage = 'Peer joined';
          notifyListeners();
          if (_isHost && !_makingOffer && _peerConnection != null) {
            await _createAndSendOffer();
          }
        case 'peer_left':
          _isHost = msg['role'] == 'host' || msg['role'] == null;
          _lastReceivedIslSeqBySender.clear();
          _lastReceivedIslKeyBySender.clear();
          _lastReceivedIslAtBySender.clear();
          peersInRoom =
              (msg['peers'] as num?)?.toInt() ?? max(0, peersInRoom - 1);
          await _prepareForPeerRejoin();
          _peerDropGraceTimer?.cancel();
          final dropSession = _signalingGeneration;
          _peerDropGraceTimer = Timer(const Duration(seconds: 12), () {
            if (dropSession != _signalingGeneration ||
                connectionState == CallConnectionState.ended ||
                peersInRoom > 0) {
              return;
            }
            terminalReason = 'NETWORK_LOST';
            unawaited(
              hangUp(
                notifyPeer: false,
                statusOverride: 'Connection lost',
              ),
            );
          });
        case 'call_ended':
          final endedRoom = (msg['roomId'] ?? msg['callId'])?.toString();
          if (endedRoom != null && _roomId != null && endedRoom != _roomId) {
            break;
          }
          _peerDropGraceTimer?.cancel();
          _peerDropGraceTimer = null;
          terminalReason = msg['reason']?.toString() ?? 'HANGUP';
          terminalInitiator = msg['initiator']?.toString();
          await hangUp(
            notifyPeer: false,
            statusOverride: switch (terminalReason) {
              'DECLINED' => 'Call declined',
              'CANCELLED' => 'Call cancelled',
              'NO_ANSWER' => 'No answer',
              'UNREACHABLE' => 'Unavailable',
              'CONNECT_FAILED' || 'NETWORK_LOST' => 'Connection lost',
              _ => 'Call ended',
            },
          );
        case 'error':
          _failSignaling(msg['message']?.toString() ?? 'Signaling error');
        case 'offer':
          await _handleOffer(
            Map<String, dynamic>.from(msg['sdp'] as Map),
            from: msg['from']?.toString(),
          );
        case 'answer':
          await _handleAnswer(Map<String, dynamic>.from(msg['sdp'] as Map));
        case 'candidate':
          await _handleCandidate(
            Map<String, dynamic>.from(msg['candidate'] as Map),
          );
        case 'gesture_caption':
          _handleGestureCaption(msg);
        case 'isl_caption':
          _handleIslCaption(msg);
        case 'caption_status':
          _handleCaptionStatus(msg);
        case 'speech_caption':
          _handleSpeechCaption(msg);
        case 'media_state':
          if (msg['from']?.toString() != _participantId) {
            if (msg['cameraOn'] is bool) {
              remoteCameraEnabled = msg['cameraOn'] == true;
            }
            if (msg['micOn'] is bool) {
              remoteMicMuted = msg['micOn'] != true;
            }
            notifyListeners();
          }
      }
    } catch (e) {
      _failSignaling('Bad signaling message: $e');
    }
  }

  /// Returns false if signaling is not joined (caption was not sent).
  bool sendGestureCaption({
    required String gesture,
    required String label,
    required double score,
  }) {
    if (!_signalingJoined || _participantId == null) return false;
    _send({
      'type': 'gesture_caption',
      'from': _participantId,
      'gesture': gesture,
      'label': label,
      'score': score,
    });
    return true;
  }

  void _handleGestureCaption(Map<String, dynamic> msg) {
    final from = msg['from']?.toString();
    if (from != null && from == _participantId) return;
    final label = msg['label']?.toString() ?? msg['gesture']?.toString() ?? '';
    if (label.isEmpty) return;
    final gesture = msg['gesture']?.toString() ?? label;
    final score = (msg['score'] as num?)?.toDouble() ?? 0;
    _gestureCaptionController.add(
      GestureCaptionMessage(
        fromParticipantId: from,
        gesture: gesture,
        label: label,
        score: score,
      ),
    );
    notifyListeners();
  }

  bool sendIslCaption({
    required String word,
    required String sentence,
    required double confidence,
    String? text,
    String? rawLabel,
    int? timestamp,
    bool isFinal = true,
    String source = 'signsense',
    int? seq,
    int? handsDetected,
  }) {
    if (!_signalingJoined || _participantId == null) return false;
    final cleanText = (text ?? sentence).trim().isNotEmpty
        ? (text ?? sentence).trim()
        : word.trim();
    if (cleanText.isEmpty) return false;
    final payload = <String, dynamic>{
      'type': 'isl_caption',
      'roomId': _roomId,
      'participantId': _participantId,
      'from': _participantId,
      'text': cleanText,
      'word': word.trim().isNotEmpty ? word.trim() : cleanText,
      'sentence': sentence.trim().isNotEmpty ? sentence.trim() : cleanText,
      'confidence': confidence.clamp(0.0, 1.0),
      'timestamp': timestamp ?? DateTime.now().millisecondsSinceEpoch,
      'isFinal': isFinal,
      'source': source,
    };
    if (rawLabel != null && rawLabel.trim().isNotEmpty) {
      payload['rawLabel'] = rawLabel.trim();
    }
    if (seq != null) payload['seq'] = seq;
    if (handsDetected != null) payload['handsDetected'] = handsDetected;
    _send(payload);
    return true;
  }

  void _handleIslCaption(Map<String, dynamic> msg) {
    final from = msg['participantId']?.toString() ?? msg['from']?.toString();
    if (from != null && from == _participantId) return;
    final msgRoom = msg['roomId']?.toString();
    if (msgRoom != null && _roomId != null && msgRoom != _roomId) return;
    final rawWord = msg['word']?.toString() ?? '';
    final rawSentence = msg['sentence']?.toString() ?? '';
    final rawText = msg['text']?.toString() ?? '';
    final text = rawText.trim().isNotEmpty
        ? rawText.trim()
        : (rawSentence.trim().isNotEmpty ? rawSentence.trim() : rawWord.trim());
    if (text.isEmpty) return;

    final isFinal = msg['isFinal'] != false;
    final seq = (msg['seq'] as num?)?.toInt();
    final senderKey = from ?? '__unknown__';
    final now = DateTime.now();
    if (isFinal) {
      final lastSeq = _lastReceivedIslSeqBySender[senderKey] ?? -1;
      if (seq != null && seq <= lastSeq) {
        SignTalkLogger.debug('ISL', 'Dropped duplicate/stale seq=$seq from=$senderKey (last=$lastSeq)');
        return;
      }
      final dedupKey = '${text.toLowerCase()}|${msg['timestamp'] ?? ''}';
      final lastKey = _lastReceivedIslKeyBySender[senderKey];
      final lastAt = _lastReceivedIslAtBySender[senderKey];
      if (dedupKey == lastKey &&
          lastAt != null &&
          now.difference(lastAt) < const Duration(milliseconds: 1500)) {
        SignTalkLogger.debug('ISL', 'Dropped duplicate caption "$text" from=$senderKey');
        return;
      }
      if (seq != null) _lastReceivedIslSeqBySender[senderKey] = seq;
      _lastReceivedIslKeyBySender[senderKey] = dedupKey;
      _lastReceivedIslAtBySender[senderKey] = now;
    }
    SignTalkLogger.debug(
      'ISL',
      'Received isl_caption room=${msgRoom ?? _roomId} from=$senderKey final=$isFinal text="$text"',
    );

    final confidence = ((msg['confidence'] as num?)?.toDouble() ?? 0).clamp(0.0, 1.0);
    _islCaptionController.add(
      IslCaptionMessage(
        fromParticipantId: from,
        roomId: msgRoom ?? _roomId,
        text: text,
        word: rawWord.trim().isNotEmpty ? rawWord.trim() : text,
        sentence: rawSentence.trim().isNotEmpty ? rawSentence.trim() : text,
        rawLabel: msg['rawLabel']?.toString(),
        confidence: confidence,
        timestamp: (msg['timestamp'] as num?)?.toInt() ?? now.millisecondsSinceEpoch,
        isFinal: isFinal,
        source: msg['source']?.toString() ?? 'signsense',
        seq: seq,
        handsDetected: (msg['handsDetected'] as num?)?.toInt(),
      ),
    );
    notifyListeners();
  }

  bool sendSpeechCaption(String text) {
    final trimmed = text.trim();
    if (trimmed.isEmpty || !_signalingJoined || _participantId == null) {
      return false;
    }
    final clipped =
        trimmed.length > 240 ? trimmed.substring(trimmed.length - 240) : trimmed;
    _send({
      'type': 'speech_caption',
      'from': _participantId,
      'text': clipped,
    });
    return true;
  }

  void _handleSpeechCaption(Map<String, dynamic> msg) {
    if (!canCaption) return;
    final local = msg['local'] == true;
    if (local && (!_ready || msg['id'] != _captionId)) return;
    final text = msg['text'];
    if (text is! String || text.trim().isEmpty) return;
    _speechCaptionController.add(
      SpeechCaptionMessage(
        fromParticipantId: msg['from']?.toString(),
        text: text.trim(),
        local: local,
        isFinal: msg['final'] == true,
      ),
    );
  }

  void _send(Map<String, dynamic> message) {
    _logSignaling('send type=${message['type']}');
    _channel?.sink.add(jsonEncode(message));
  }

  Future<void> setMicEnabled(bool enabled) async {
    micEnabled = enabled;
    if (_localStream == null) {
      statusMessage = 'Microphone not active — join the call or tap “Check camera & mic” first.';
      notifyListeners();
      return;
    }
    if (!hasLocalAudio) {
      statusMessage = 'No microphone track on this device.';
      notifyListeners();
      return;
    }
    for (final track in _localStream!.getAudioTracks()) {
      track.enabled = enabled;
    }
    if (_signalingJoined && _participantId != null) {
      _send({
        'type': 'media_state',
        'from': _participantId,
        'cameraOn': cameraEnabled,
        'micOn': enabled,
      });
    }
    notifyListeners();
  }

  Future<void> setCameraEnabled(bool enabled) async {
    if (_localStream == null) {
      cameraEnabled = enabled;
      statusMessage = 'Camera not active — join the call or tap “Check camera & mic” first.';
      notifyListeners();
      return;
    }
    if (!enabled) {
      cameraEnabled = false;
      hasLocalVideo = false;
      if (_videoSender != null) {
        try {
          await _videoSender!.replaceTrack(null);
        } catch (e) {
          _logMedia('video replaceTrack(null) note: $e');
        }
      }
      final tracks = List<MediaStreamTrack>.from(_localStream!.getVideoTracks());
      for (final track in tracks) {
        try {
          await _localStream!.removeTrack(track);
        } catch (_) {}
        try {
          track.enabled = false;
          await track.stop();
        } catch (_) {}
      }
      if (_renderersReady) {
        localRenderer.srcObject = null;
      }
      if (_signalingJoined && _participantId != null) {
        _send({
          'type': 'media_state',
          'from': _participantId,
          'cameraOn': false,
          'micOn': micEnabled,
        });
      }
      notifyListeners();
      return;
    }

    // Re-acquire fresh camera track on explicit Camera On action.
    if (hasLocalVideo && _localStream!.getVideoTracks().isNotEmpty) {
      cameraEnabled = true;
      for (final t in _localStream!.getVideoTracks()) {
        t.enabled = true;
      }
      if (_renderersReady) {
        localRenderer.srcObject = _localStream;
        _enforceLocalMute();
      }
      if (_signalingJoined && _participantId != null) {
        _send({
          'type': 'media_state',
          'from': _participantId,
          'cameraOn': true,
          'micOn': micEnabled,
        });
      }
      notifyListeners();
      return;
    }

    try {
      final camStream = await navigator.mediaDevices.getUserMedia({
        'audio': false,
        'video': {
          'facingMode': cameraFacingFront ? 'user' : 'environment',
          'width': {'ideal': 640},
          'height': {'ideal': 480},
        },
      });
      _extraLocalStreams.add(camStream);
      final videoTracks = camStream.getVideoTracks();
      if (videoTracks.isEmpty) {
        throw StateError('No camera track returned.');
      }
      final newTrack = videoTracks.first;
      newTrack.enabled = true;
      await _localStream!.addTrack(newTrack);
      await _replacePeerVideoTrack(newTrack);
      hasLocalVideo = true;
      cameraEnabled = true;
      if (_renderersReady) {
        localRenderer.srcObject = _localStream;
        _enforceLocalMute();
      }
      if (_signalingJoined && _participantId != null) {
        _send({
          'type': 'media_state',
          'from': _participantId,
          'cameraOn': true,
          'micOn': micEnabled,
        });
      }
      SignTalkLogger.info('Camera', 'Camera re-enabled (facingFront=$cameraFacingFront)');
      notifyListeners();
    } catch (e) {
      cameraEnabled = false;
      hasLocalVideo = false;
      SignTalkLogger.error('Camera', 'Failed to re-enable camera', error: e);
      _setMediaAccessError(e);
      notifyListeners();
    }
  }

  Future<void> _replacePeerVideoTrack(MediaStreamTrack? track) async {
    final pc = _peerConnection;
    if (pc == null) return;
    if (_videoSender == null) {
      try {
        final senders = await pc.getSenders();
        for (final s in senders) {
          if (s.track?.kind == 'video' || s.track == null) {
            _videoSender = s;
            if (s.track?.kind == 'video') break;
          }
        }
      } catch (e) {
        SignTalkLogger.warn('WebRTC', 'Could not inspect senders for video track replace', error: e);
      }
    }
    if (_videoSender != null) {
      await _videoSender!.replaceTrack(track);
      SignTalkLogger.info('WebRTC', 'Replaced video sender track via replaceTrack()');
    } else if (track != null && _localStream != null) {
      _videoSender = await pc.addTrack(track, _localStream!);
      SignTalkLogger.info('WebRTC', 'Added new video sender track');
    }
  }

  Future<MediaStream?> _acquireWebCameraForSwitch({
    required String targetFacing,
    required String? previousDeviceId,
    required List<String> allDeviceIds,
  }) async {
    final attempts = <Map<String, dynamic>>[
      {
        'audio': false,
        'video': {
          'facingMode': {'exact': targetFacing},
          'width': {'ideal': 640},
          'height': {'ideal': 480},
        },
      },
      {
        'audio': false,
        'video': {
          'facingMode': {'ideal': targetFacing},
          'width': {'ideal': 640},
          'height': {'ideal': 480},
        },
      },
    ];
    for (final id in allDeviceIds) {
      if (id != previousDeviceId) {
        attempts.add({
          'audio': false,
          'video': {
            'deviceId': {'exact': id},
            'width': {'ideal': 640},
            'height': {'ideal': 480},
          },
        });
      }
    }
    Object? lastErr;
    for (final constraints in attempts) {
      try {
        final s = await navigator.mediaDevices.getUserMedia(constraints);
        if (s.getVideoTracks().isNotEmpty) return s;
      } catch (e) {
        lastErr = e;
        SignTalkLogger.debug('Camera', 'Camera switch attempt failed: $e');
      }
    }
    if (lastErr != null) throw lastErr;
    return null;
  }

  /// Switches between front and back cameras cleanly when camera is active.
  Future<void> switchCamera() async {
    if (_localStream == null || !cameraEnabled || !hasLocalVideo) return;
    final nextFront = !cameraFacingFront;
    final targetFacing = nextFront ? 'user' : 'environment';
    final previousFacing = cameraFacingFront ? 'user' : 'environment';
    try {
      if (!kIsWeb && _localStream!.getVideoTracks().isNotEmpty) {
        await Helper.switchCamera(_localStream!.getVideoTracks().first);
        cameraFacingFront = nextFront;
        SignTalkLogger.info('Camera', 'Switched native camera (facingFront=$cameraFacingFront)');
        notifyListeners();
        return;
      }

      final devices = await listVideoInputDeviceIds();
      if (devices.length == 1) {
        statusMessage = 'Only one camera detected on this device.';
        SignTalkLogger.info('Camera', 'Flip skipped: only 1 videoinput device available');
        notifyListeners();
        return;
      }
      final prevDeviceId = await getCurrentVideoTrackDeviceId(_localStream);

      // Stop old track first to release Android camera sensor lock.
      final oldTracks = List<MediaStreamTrack>.from(_localStream!.getVideoTracks());
      for (final track in oldTracks) {
        try {
          await _localStream!.removeTrack(track);
        } catch (e) {
          SignTalkLogger.warn('Camera', 'Could not remove old video track', error: e);
        }
        try {
          track.enabled = false;
          await track.stop();
        } catch (e) {
          SignTalkLogger.warn('Camera', 'Could not stop old video track', error: e);
        }
      }

      MediaStream? camStream;
      try {
        camStream = await _acquireWebCameraForSwitch(
          targetFacing: targetFacing,
          previousDeviceId: prevDeviceId,
          allDeviceIds: devices,
        );
      } catch (switchErr) {
        SignTalkLogger.error(
          'WebRTC',
          'Failed to switch camera to $targetFacing; restoring $previousFacing',
          error: switchErr,
        );
        // Attempt graceful recovery back to the previous camera.
        camStream = await navigator.mediaDevices.getUserMedia({
          'audio': false,
          'video': prevDeviceId != null
              ? {'deviceId': {'exact': prevDeviceId}}
              : {'facingMode': previousFacing},
        });
        statusMessage = 'Could not switch camera; kept previous camera.';
        _extraLocalStreams.add(camStream);
        final restored = camStream.getVideoTracks().firstOrNull;
        if (restored != null) {
          restored.enabled = true;
          await _localStream!.addTrack(restored);
          await _replacePeerVideoTrack(restored);
        }
        if (_renderersReady) {
          localRenderer.srcObject = _localStream;
          _enforceLocalMute();
        }
        notifyListeners();
        return;
      }

      if (camStream == null) {
        throw StateError('Selected camera unavailable');
      }
      _extraLocalStreams.add(camStream);
      final newTrack = camStream.getVideoTracks().firstOrNull;
      if (newTrack == null) throw StateError('Selected camera unavailable');
      newTrack.enabled = true;
      await _localStream!.addTrack(newTrack);
      await _replacePeerVideoTrack(newTrack);
      cameraFacingFront = nextFront;
      if (_renderersReady) {
        localRenderer.srcObject = _localStream;
        _enforceLocalMute();
      }
      SignTalkLogger.info('Camera', 'Switched web camera to $targetFacing');
      notifyListeners();
    } catch (e) {
      if (_localStream != null && _localStream!.getVideoTracks().isEmpty) {
        hasLocalVideo = false;
        cameraEnabled = false;
        if (_renderersReady) {
          localRenderer.srcObject = null;
        }
      }
      SignTalkLogger.error('WebRTC', 'Failed to replace camera track', error: e);
      statusMessage = 'Could not switch camera on this device.';
      notifyListeners();
    }
  }

  void _failSignaling(String message) {
    errorMessage = message;
    connectionState = CallConnectionState.failed;
    signalingState = CallSignalingState.failed;
    statusMessage = message;
    _statsTimer?.cancel();
    _statsTimer = null;
    _nudgeTimer?.cancel();
    _nudgeTimer = null;
    _clearNegotiationTimeout();
    _logSignaling('failed: $message');
    notifyListeners();
  }

  void _failMedia(String message) {
    errorMessage = message;
    connectionState = CallConnectionState.failed;
    mediaPathState = CallMediaPathState.failed;
    statusMessage = message;
    _statsTimer?.cancel();
    _statsTimer = null;
    _nudgeTimer?.cancel();
    _nudgeTimer = null;
    _clearNegotiationTimeout();
    _logMedia('failed: $message');
    notifyListeners();
  }

  void _stopTracksNow(MediaStream? stream) {
    if (stream == null) return;
    for (final track in stream.getTracks()) {
      try {
        track.enabled = false;
        track.stop();
      } catch (error) {
        _logMedia('Could not stop a media track: $error');
      }
    }
  }

  Future<void> hangUp({
    bool notify = true,
    bool notifyPeer = false,
    String reason = 'HANGUP',
    String? statusOverride,
  }) async {
    stopSharing(notify: false);
    if (notifyPeer && _signalingJoined && _roomId != null) {
      terminalReason ??= reason;
      terminalInitiator ??= _participantId;
      try {
        _send({'type': 'call_end', 'roomId': _roomId, 'reason': reason});
      } catch (_) {}
    }
    _signalingGeneration++;
    _signalingJoined = false;
    _lastReceivedIslSeqBySender.clear();
    _lastReceivedIslKeyBySender.clear();
    _lastReceivedIslAtBySender.clear();
    _reconnectAttempts = 0;
    _iceRestartAttempts = 0;
    _reconnectTimer?.cancel();
    _reconnectTimer = null;
    _iceRestartTimer?.cancel();
    _iceRestartTimer = null;
    _statsTimer?.cancel();
    _statsTimer = null;
    _nudgeTimer?.cancel();
    _nudgeTimer = null;
    _peerDropGraceTimer?.cancel();
    _peerDropGraceTimer = null;
    _boundRemoteTrackIds.clear();
    _activeIceServers = WebRtcCallConfig.iceServers();
    unawaited(cleanupCallAudioDom());
    _videoEnabled = true;
    _signalingChain = Future<void>.value();
    _clearNegotiationTimeout();
    _iceBuffer.reset();
    final local = _localStream;
    final remote = _remoteStream;
    final extras = List<MediaStream>.from(_extraLocalStreams);
    _extraLocalStreams.clear();
    _videoSender = null;
    _localStream = null;
    _remoteStream = null;
    _stopTracksNow(local);
    _stopTracksNow(remote);
    for (final s in extras) {
      _stopTracksNow(s);
    }
    if (_renderersReady) {
      localRenderer.srcObject = null;
      remoteRenderer.srcObject = null;
    }
    await _signalSub?.cancel();
    _signalSub = null;
    await _channel?.sink.close();
    _channel = null;
    await _peerConnection?.close();
    _peerConnection = null;
    await local?.dispose();
    await remote?.dispose();
    for (final s in extras) {
      await s.dispose();
    }
    hasLocalAudio = false;
    hasLocalVideo = false;
    micEnabled = true;
    cameraEnabled = true;
    cameraFacingFront = true;
    remoteCameraEnabled = true;
    remoteMicMuted = false;
    qualityBadge = null;
    lastRttMs = null;
    remoteVideoStalled = false;
    _prevVideoBytes = 0;
    _prevVideoFrames = 0;
    hasRemoteAudio = false;
    hasRemoteVideo = false;
    remoteTracksReceived = 0;
    lastIceConnectionState = 'new';
    lastPeerConnectionState = 'new';
    if (_renderersReady) {
      localRenderer.srcObject = null;
      remoteRenderer.srcObject = null;
    }
    connectionState = CallConnectionState.ended;
    signalingState = CallSignalingState.idle;
    mediaPathState = CallMediaPathState.idle;
    if (mediaAccessState != CallMediaAccessState.denied) {
      mediaAccessState = CallMediaAccessState.idle;
    }
    statusMessage = statusOverride ?? 'Call ended';
    peersInRoom = 0;
    if (notify) notifyListeners();
  }

  @override
  void dispose() {
    unawaited(hangUp(notify: false));
    if (_renderersReady) {
      _renderersReady = false;
      unawaited(localRenderer.dispose());
      unawaited(remoteRenderer.dispose());
    }
    unawaited(_gestureCaptionController.close());
    unawaited(_islCaptionController.close());
    unawaited(_speechCaptionController.close());
    super.dispose();
  }
}

/// HTML video element id used by flutter_webrtc on web (`video_RTCVideoRenderer-*`).
String webrtcLocalVideoElementId(RTCVideoRenderer renderer) =>
    'video_RTCVideoRenderer-${renderer.textureId}';
