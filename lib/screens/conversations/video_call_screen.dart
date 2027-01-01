import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_webrtc/flutter_webrtc.dart';

import '../../app/sign_talk_scope.dart';
import '../../services/auth/auth_service.dart';
import '../../services/speech/text_to_speech_service.dart';
import '../../services/webrtc/call_presence.dart';
import '../../services/webrtc/webrtc_call_config.dart';
import '../../services/gesture/gesture_detection.dart';
import '../../services/isl/include_gloss_phrases.dart';
import '../../services/isl/isl_browser_recognizer.dart';
import '../../services/webrtc/webrtc_call_service.dart';
import '../../theme/sign_talk_colors.dart';

/// Live WebRTC video call with SignTalk assistance (STT/TTS). Requires signaling server.
class VideoCallScreen extends StatefulWidget {
  const VideoCallScreen({
    super.key,
    required this.contactName,
    required this.peerUserId,
    required this.roomId,
    required this.outgoing,
    required this.presence,
    required this.onClose,
  });

  final String contactName;
  final String peerUserId;
  final String roomId;
  final bool outgoing;
  final CallPresence presence;
  final VoidCallback onClose;

  @override
  State<VideoCallScreen> createState() => _VideoCallScreenState();
}

class _VideoCallScreenState extends State<VideoCallScreen> {
  final _call = WebRtcCallService();
  final _quickCaption = TextEditingController();
  final _signs = createIslBrowserRecognizer();
  Timer? _gesturePollTimer;
  Timer? _remoteGesturePollTimer;
  StreamSubscription<GestureCaptionMessage>? _remoteGestureSub;
  StreamSubscription<IslCaptionMessage>? _remoteIslSub;
  bool _islEnabled = false;
  bool _remoteIslEnabled = false;
  bool _captionsVisible = true;
  bool _showCaptionHistory = false;
  String _islEngine = 'signsense';
  String _islStageLabel = 'Ready';
  double? _localGestureConfidence;
  String? _localPartialCaption;
  String? _remotePartialCaption;
  final List<UnifiedCaptionEntry> _captionHistory = [];
  int _captionEntryCounter = 0;
  bool _gesturePipelineActive = false;
  bool _remotePipelineActive = false;
  String _gestureStatus = 'ISL disabled';
  String? _localGestureCaption;
  String? _remoteGestureCaption;
  final List<String> _partnerWords = [];
  String? _lastSentWord;
  DateTime? _lastSentAt;
  DateTime? _lastSignaledRemoteAt;
  String? _lastSpokenRemoteLabel;
  DateTime? _lastSpokenRemoteAt;
  bool _callWasLogged = false;
  bool _closing = false;
  String? _callNote;
  String? _partnerTyped;
  StreamSubscription<({String roomId, bool accepted})>? _answerSub;
  StreamSubscription<SpeechCaptionMessage>? _typedSub;

  @override
  void initState() {
    super.initState();
    _call.addListener(_syncGesturePipelineWithCall);
    _remoteGestureSub = _call.gestureCaptions.listen((msg) {
      _lastSignaledRemoteAt = DateTime.now();
      unawaited(_onRemoteGestureCaption(msg));
    });
    _remoteIslSub = _call.islCaptions.listen((islMsg) {
      _lastSignaledRemoteAt = DateTime.now();
      final text = islMsg.displayText;
      if (text.isEmpty) return;
      if (!islMsg.isFinal) {
        if (mounted && !_closing) {
          setState(() => _remotePartialCaption = text);
        }
        return;
      }
      if (mounted && !_closing) {
        setState(() => _remotePartialCaption = null);
      }
      _recordCaption(
        speakerLabel: widget.contactName,
        participantId: islMsg.fromParticipantId,
        isLocal: false,
        origin: CaptionOrigin.isl,
        text: text,
        rawLabel: islMsg.rawLabel,
        confidence: islMsg.confidence,
        timestampMs: islMsg.timestamp,
        isFinal: true,
        seq: islMsg.seq,
        engineSource: islMsg.source,
      );
      unawaited(_onRemoteGestureCaption(GestureCaptionMessage(
        fromParticipantId: islMsg.fromParticipantId,
        gesture: islMsg.word,
        label: text,
        score: islMsg.confidence,
      )));
    });
    _typedSub = _call.speechCaptions.listen((message) {
      if (!mounted || _closing) return;
      if (message.text.trim().isNotEmpty && message.isFinal) {
        _recordCaption(
          speakerLabel: message.local ? 'You' : widget.contactName,
          participantId: message.fromParticipantId,
          isLocal: message.local,
          origin: CaptionOrigin.speech,
          text: message.text.trim(),
          isFinal: message.isFinal,
        );
      }
      setState(() => _partnerTyped = message.text);
      if (!message.local) {
        unawaited(_applyPartnerCaption(message.text));
      }
    });
    WidgetsBinding.instance.addPostFrameCallback((_) async {
      if (!mounted || _closing) return;
      await SignTalkScope.of(context).cameraPreview.stop();
      if (!mounted || _closing) return;
      await _call.ensureRenderers();
      if (mounted && !_closing) setState(() {});
      _syncGesturePipelineWithCall();
      unawaited(_beginCall());
    });
  }

  Future<void> _beginCall() async {
    if (widget.outgoing) {
      final me = SignTalkScope.of(context).authService.currentUser;
      final fromName = (me?.name.trim().isNotEmpty ?? false)
          ? me!.name.trim()
          : (me?.userId ?? 'Someone');
      if (mounted) setState(() => _callNote = 'Ringing…');
      final delivered = await widget.presence.invite(
        toUserId: widget.peerUserId,
        fromName: fromName,
        roomId: widget.roomId,
      );
      if (!mounted || _closing) return;
      if (!delivered) {
        setState(
          () => _callNote =
              '${widget.contactName} is not in the app right now.',
        );
        return;
      }
      _answerSub = widget.presence.responses.listen((answer) {
        if (answer.roomId != widget.roomId || answer.accepted || _closing) {
          return;
        }
        unawaited(_call.hangUp());
        if (mounted) setState(() => _callNote = 'Call declined');
      });
    }
    await _connect();
  }

  Future<void> _connect() async {
    if (_closing) return;
    try {
      await _releaseCameraPreviewForCall();
      await _call.connectToRoom(
        signalingUrl: WebRtcCallConfig.signalingUrlForPage(),
        roomId: widget.roomId,
        asHost: widget.outgoing,
      );
    } on ArgumentError catch (e) {
      if (mounted && !_closing) {
        setState(() => _callNote = e.message ?? 'Could not start the call');
      }
    }
  }

  void _recordCaption({
    required String speakerLabel,
    required bool isLocal,
    required CaptionOrigin origin,
    required String text,
    String? participantId,
    String? rawLabel,
    double? confidence,
    int? timestampMs,
    bool isFinal = true,
    int? seq,
    String? engineSource,
  }) {
    final clean = text.trim();
    if (clean.isEmpty || !mounted || _closing) return;
    final entry = UnifiedCaptionEntry(
      id: 'cap-${++_captionEntryCounter}',
      speakerLabel: speakerLabel,
      participantId: participantId,
      isLocal: isLocal,
      origin: origin,
      text: clean,
      rawLabel: rawLabel,
      confidence: confidence,
      timestampMs: timestampMs ?? DateTime.now().millisecondsSinceEpoch,
      isFinal: isFinal,
      seq: seq,
      engineSource: engineSource,
    );
    setState(() {
      _captionHistory.add(entry);
      if (_captionHistory.length > 60) {
        _captionHistory.removeRange(0, _captionHistory.length - 60);
      }
    });
  }

  void _clearAllCaptions() {
    setState(() {
      _captionHistory.clear();
      _partnerWords.clear();
      _localGestureCaption = null;
      _localPartialCaption = null;
      _localGestureConfidence = null;
      _remoteGestureCaption = null;
      _remotePartialCaption = null;
      _partnerTyped = null;
    });
  }

  Future<void> _toggleIslEnabled() async {
    if (_closing) return;
    if (_islEnabled) {
      _islEnabled = false;
      _stopLocalGesturePipeline();
      if (mounted) {
        setState(() {
          _islStageLabel = 'Ready';
          _gestureStatus = 'ISL disabled';
          _localPartialCaption = null;
        });
      }
      return;
    }
    setState(() {
      _islEnabled = true;
      _islStageLabel = 'Initializing model';
      _gestureStatus = 'Initializing model…';
    });
    _syncGesturePipelineWithCall();
  }

  void _toggleRemoteIslEnabled() {
    if (_closing) return;
    setState(() => _remoteIslEnabled = !_remoteIslEnabled);
    if (_remoteIslEnabled) {
      _syncGesturePipelineWithCall();
    } else {
      _stopRemoteGesturePipeline();
    }
  }

  Future<void> _switchIslEngine(String engineName) async {
    if (_closing || engineName == _islEngine) return;
    final wasEnabled = _islEnabled;
    _stopGesturePipeline();
    _signs.setEngine(engineName);
    setState(() {
      _islEngine = engineName;
      _islStageLabel = wasEnabled ? 'Initializing model' : 'Ready';
      _gestureStatus = engineName == 'signsense'
          ? 'Switched to SignSence (45 signs)'
          : 'Switched to Legacy BiLSTM (262 words)';
    });
    if (wasEnabled) {
      _syncGesturePipelineWithCall();
    }
  }

  void _syncGesturePipelineWithCall() {
    if (_closing) return;
    final localShould = _islEnabled && _call.isActive && _call.hasLocalVideo;
    if (localShould && !_gesturePipelineActive) {
      unawaited(_startGesturePipeline());
    } else if (!localShould && _gesturePipelineActive) {
      _stopLocalGesturePipeline();
    }

    final remoteShould = _remoteIslEnabled && _call.isActive && _call.hasRemoteVideo;
    if (remoteShould && !_remotePipelineActive) {
      unawaited(_startRemoteGesturePipeline());
    } else if (!remoteShould && _remotePipelineActive) {
      _stopRemoteGesturePipeline();
    }
  }

  Future<void> _startGesturePipeline() async {
    if (_closing || !_islEnabled) return;
    if (_gesturePipelineActive) return;
    if (!_signs.isSupported) {
      if (!mounted || _closing) return;
      setState(() {
        _islStageLabel = 'Error';
        _gestureStatus = 'ISL recognition requires Chrome/web';
      });
      return;
    }
    if (!mounted || _closing) return;
    setState(() {
      _islStageLabel = 'Initializing model';
      _gestureStatus = _islEngine == 'signsense'
          ? 'Initializing SignSence Hybrid model…'
          : 'Loading legacy 262-word BiLSTM…';
    });
    final ready = await _signs.init();
    if (!mounted || _closing || !_islEnabled) return;
    if (!ready) {
      final st = _signs.getStatus();
      setState(() {
        _islStageLabel = 'Error';
        _gestureStatus = st.error?.isNotEmpty == true
            ? 'Error: ${st.error}'
            : 'Sign model failed to load';
      });
      return;
    }
    setState(() {
      _islStageLabel = 'Loading MediaPipe';
      _gestureStatus = 'Connecting to your call camera…';
    });
    var started = false;
    var lastVideoId = '';
    for (var attempt = 0; attempt < 24; attempt++) {
      if (!mounted || _closing || !_islEnabled || !_call.isActive) return;
      lastVideoId = webrtcLocalVideoElementId(_call.localRenderer);
      started = _signs.start(lastVideoId);
      if (started) break;
      if (attempt == 0 || attempt % 4 == 0) {
        setState(
          () => _gestureStatus =
              'Waiting for your camera… (${attempt + 1}/24)',
        );
      }
      await Future<void>.delayed(const Duration(milliseconds: 250));
    }
    if (!started) {
      setState(() {
        _islStageLabel = 'Error';
        _gestureStatus = 'Could not read the camera ($lastVideoId). Retrying…';
      });
      Future<void>.delayed(const Duration(seconds: 2), () {
        if (mounted &&
            !_closing &&
            _islEnabled &&
            _call.isActive &&
            _call.hasLocalVideo &&
            !_gesturePipelineActive) {
          unawaited(_startGesturePipeline());
        }
      });
      return;
    }
    _gesturePipelineActive = true;
    _gesturePollTimer?.cancel();
    _gesturePollTimer = Timer.periodic(
      const Duration(milliseconds: 120),
      (_) => _pollLocalGesture(),
    );
    setState(() {
      _islStageLabel = 'Recognizing signs';
      _gestureStatus = _islEngine == 'signsense'
          ? 'Recognizing signs (SignSence Hybrid · 45 signs)'
          : 'Recognizing signs (Legacy BiLSTM · 262 words)';
    });
  }

  void _stopLocalGesturePipeline() {
    _gesturePollTimer?.cancel();
    _gesturePollTimer = null;
    _signs.stop();
    _gesturePipelineActive = false;
    if (mounted && !_closing) {
      setState(() {
        _islStageLabel = _islEnabled ? 'Ready' : 'Ready';
        _gestureStatus = _islEnabled ? 'Waiting for local video…' : 'ISL disabled';
        _localPartialCaption = null;
      });
    }
  }

  Future<void> _startRemoteGesturePipeline() async {
    if (_closing || _remotePipelineActive) return;
    if (!_signs.isSupported) return;
    final ready = await _signs.init();
    if (!mounted || _closing || !ready) return;

    var started = false;
    for (var attempt = 0; attempt < 24; attempt++) {
      if (!mounted || _closing || !_call.isActive || !_call.hasRemoteVideo) return;
      final remoteVideoId = webrtcLocalVideoElementId(_call.remoteRenderer);
      started = _signs.startRemote(remoteVideoId);
      if (started) break;
      await Future<void>.delayed(const Duration(milliseconds: 250));
    }
    if (!started || !mounted || _closing) return;

    _remotePipelineActive = true;
    _remoteGesturePollTimer?.cancel();
    _remoteGesturePollTimer = Timer.periodic(
      const Duration(milliseconds: 250),
      (_) => _pollRemoteGesture(),
    );
  }

  void _stopRemoteGesturePipeline() {
    _remoteGesturePollTimer?.cancel();
    _remoteGesturePollTimer = null;
    _signs.stopRemote();
    _remotePipelineActive = false;
  }

  void _pollRemoteGesture() {
    if (_closing || !_remotePipelineActive || !_remoteIslEnabled) return;
    final hit = _signs.consumeRemote();
    final word = hit?.displayText;
    if (hit == null || !hit.isRecognized || word == null) return;
    // If peer is already relaying live captions over signaling, skip local remote-video duplicate.
    final lastSignaled = _lastSignaledRemoteAt;
    if (lastSignaled != null &&
        DateTime.now().difference(lastSignaled) < const Duration(seconds: 3)) {
      return;
    }
    _recordCaption(
      speakerLabel: widget.contactName,
      participantId: widget.peerUserId,
      isLocal: false,
      origin: CaptionOrigin.isl,
      text: word,
      rawLabel: hit.rawLabel,
      confidence: hit.score,
      timestampMs: hit.timestamp,
      isFinal: true,
      seq: hit.seq,
      engineSource: hit.source,
    );
    unawaited(_onRemoteGestureCaption(GestureCaptionMessage(
      fromParticipantId: widget.peerUserId,
      gesture: word,
      label: word,
      score: hit.score,
    )));
  }

  void _stopGesturePipeline() {
    _stopLocalGesturePipeline();
    _stopRemoteGesturePipeline();
  }

  void _pollLocalGesture() {
    if (_closing || !_islEnabled) return;
    final hit = _signs.consume();
    if (hit == null) return;
    if (hit.status == 'error') {
      if (mounted && !_closing) {
        setState(() {
          _islStageLabel = 'Error';
          _gestureStatus = 'Recognizer: ${hit.message ?? "error"}';
        });
      }
      return;
    }
    if (hit.status == 'tracking') {
      if (mounted && !_closing && _islStageLabel != 'Recognizing signs') {
        setState(() => _islStageLabel = 'Recognizing signs');
      }
      return;
    }
    final text = hit.displayText;
    if (hit.isUncertain && text != null) {
      if (mounted && !_closing) {
        setState(() {
          _islStageLabel = 'Processing';
          _localPartialCaption = '$text (${(hit.score * 100).round()}%)';
          _gestureStatus = 'Processing “$text”… hold steady';
        });
      }
      return;
    }
    if (hit.isPartial && text != null) {
      _call.sendIslCaption(
        word: text,
        sentence: text,
        text: text,
        rawLabel: hit.rawLabel,
        confidence: hit.score,
        timestamp: hit.timestamp,
        isFinal: false,
        source: hit.source,
        handsDetected: hit.handsDetected,
      );
      if (mounted && !_closing) {
        setState(() {
          _islStageLabel = 'Processing';
          _localPartialCaption = text;
          _localGestureConfidence = hit.score;
          _gestureStatus = 'Processing “$text” (${(hit.score * 100).round()}%)';
        });
      }
      return;
    }
    if (!hit.isRecognized || text == null) return;

    final now = DateTime.now();
    if (_lastSentWord == text &&
        _lastSentAt != null &&
        now.difference(_lastSentAt!) < const Duration(milliseconds: 1200)) {
      return;
    }

    final sent = _call.sendIslCaption(
      word: text,
      sentence: text,
      text: text,
      rawLabel: hit.rawLabel,
      confidence: hit.score,
      timestamp: hit.timestamp ?? now.millisecondsSinceEpoch,
      isFinal: true,
      source: hit.source,
      seq: hit.seq,
      handsDetected: hit.handsDetected,
    );
    if (!sent) {
      if (mounted && !_closing) {
        setState(() {
          _islStageLabel = 'Ready';
          _gestureStatus = 'Call not joined yet — caption queued locally';
        });
      }
      return;
    }

    _lastSentWord = text;
    _lastSentAt = now;
    _recordCaption(
      speakerLabel: 'You',
      participantId: _call.participantId,
      isLocal: true,
      origin: CaptionOrigin.isl,
      text: text,
      rawLabel: hit.rawLabel,
      confidence: hit.score,
      timestampMs: hit.timestamp ?? now.millisecondsSinceEpoch,
      isFinal: true,
      seq: hit.seq,
      engineSource: hit.source,
    );
    if (mounted && !_closing) {
      setState(() {
        _islStageLabel = 'Recognizing signs';
        _localGestureCaption = text;
        _localPartialCaption = null;
        _localGestureConfidence = hit.score;
        _gestureStatus = 'Sent “$text” (${(hit.score * 100).round()}%)';
      });
    }
  }

  Future<void> _onRemoteGestureCaption(GestureCaptionMessage msg) async {
    final label = msg.label.trim();
    if (label.isEmpty || !mounted || _closing) return;
    if (_partnerWords.isEmpty ||
        _partnerWords.last.toLowerCase() != label.toLowerCase()) {
      _partnerWords.add(label);
      if (_partnerWords.length > 8) {
        _partnerWords.removeRange(0, _partnerWords.length - 8);
      }
    }
    if (!mounted || _closing) return;
    setState(
      () => _remoteGestureCaption = IncludeGlossPhrases.toTemplateSentence(
        _partnerWords,
      ),
    );
    await _applyPartnerCaption(IncludeGlossPhrases.glossToReadable(label));
  }

  /// Partner word on the main video, then speak that word.
  Future<void> _applyPartnerCaption(String label) async {
    if (!mounted || _closing) return;
    final now = DateTime.now();
    if (_lastSpokenRemoteLabel == label &&
        _lastSpokenRemoteAt != null &&
        now.difference(_lastSpokenRemoteAt!) < const Duration(seconds: 4)) {
      return;
    }
    _lastSpokenRemoteLabel = label;
    _lastSpokenRemoteAt = now;
    final prefs = SignTalkScope.preferencesOf(context);
    if (!prefs.spokenOutputEnabled) return;

    final tts = SignTalkScope.of(context).textToSpeech;
    await tts.setLanguage(prefs.speechLocale);
    // Do not call tts.stop() before caption speech — breaks Android speechSynthesis.

    final outcome = await tts.speak(label, enabled: true);
    if (outcome == SpeakOutcome.failed && kDebugMode) {
      debugPrint(
        '[SignTalk] Caption TTS failed for "$label" (caption still shown on screen).',
      );
    }
  }

  @override
  void dispose() {
    _stopGesturePipeline();
    _signs.dispose();
    _call.removeListener(_syncGesturePipelineWithCall);
    unawaited(_remoteGestureSub?.cancel());
    unawaited(_remoteIslSub?.cancel());
    unawaited(_answerSub?.cancel());
    unawaited(_typedSub?.cancel());
    _call.dispose();
    _quickCaption.dispose();
    super.dispose();
  }

  Future<void> _releaseCameraPreviewForCall() async {
    final preview = SignTalkScope.of(context).cameraPreview;
    if (preview.isActive) await preview.stop();
  }

  Future<void> _toggleMic() async {
    if (_closing) return;
    try {
      await _call.setMicEnabled(!_call.micEnabled);
    } catch (error) {
      if (mounted && !_closing) {
        _showSnack('Could not change microphone state: $error');
      }
    }
  }

  Future<void> _toggleCamera() async {
    if (_closing) return;
    try {
      await _call.setCameraEnabled(!_call.cameraEnabled);
    } catch (error) {
      if (mounted && !_closing) {
        _showSnack('Could not change camera state: $error');
      }
    }
  }

  Future<void> _sendQuickCaption() async {
    final text = _quickCaption.text.trim();
    if (text.isEmpty) return;
    final sent = _call.sendSpeechCaption(text);
    if (!sent) {
      if (mounted && !_closing) {
        setState(() => _gestureStatus = 'Wait until the call connects, then send.');
      }
      return;
    }
    _quickCaption.clear();
    if (mounted && !_closing) {
      setState(() => _gestureStatus = 'Sent “$text”');
    }
  }

  Future<void> _closeCall() async {
    if (_closing) return;
    _closing = true;
    _call.stopSharing(notify: false);
    final scope = SignTalkScope.of(context);
    widget.onClose();

    if (_call.isActive && !_callWasLogged) {
      _callWasLogged = true;
      await scope.activityLogs.addCall(
        ownerId:
            scope.authService.currentUser?.userId ?? AuthService.demoUserId,
        contactName: widget.contactName,
        roomId: widget.roomId,
      );
    }
    _call.removeListener(_syncGesturePipelineWithCall);
    await _remoteGestureSub?.cancel();
    _remoteGestureSub = null;
    await _remoteIslSub?.cancel();
    _remoteIslSub = null;
    _stopGesturePipeline();
    if (mounted) await _call.hangUp();
  }

  Future<void> _toggleCaptions() async {
    if (_call.sharing) {
      _call.stopSharing();
      return;
    }
    if (!_call.micEnabled || !_call.hasLocalAudio) {
      _showSnack('Unmute your microphone to share captions.');
      return;
    }
    final allowed = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        scrollable: true,
        title: const Text('Share live captions?'),
        content: const Text(
          'Choose Gemini or browser speech recognition. Both may send audio to an online service. '
          'Both people will see your words. Google may use free-tier data to improve its products. '
          'Captions resume when someone rejoins this room. Muting or ending your call stops sharing.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, 'gemini'),
            child: const Text('Gemini'),
          ),
          TextButton(onPressed: () => Navigator.pop(ctx, 'browser'), child: const Text('Browser')),
        ],
      ),
    );
    if (!mounted || _closing) return;
    if (allowed == 'gemini') {
      await _call.startSharing();
    } else if (allowed == 'browser') {
      final locale = SignTalkScope.preferencesOf(context).speechLocale;
      await _call.startBrowserSharing(locale);
    }
  }

  void _showSnack(String message) {
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(message), behavior: SnackBarBehavior.floating),
    );
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: _call,
      builder: (context, _) {
        final mediaConnected =
            _call.connectionState == CallConnectionState.connected;
        final seeingThem = _call.hasRemoteVideo;

        return ColoredBox(
          color: const Color(0xFF0B0B0C),
          child: SafeArea(
            child: Column(
              children: [
                _VideoCallTopBar(
                  title: widget.contactName,
                  onClose: () => unawaited(_closeCall()),
                ),
                if (_partnerTyped != null)
                  Padding(
                    padding: const EdgeInsets.fromLTRB(16, 0, 16, 4),
                    child: Text(
                      _partnerTyped!,
                      textAlign: TextAlign.center,
                      style: const TextStyle(
                        color: Colors.white,
                        fontSize: 16,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                if (seeingThem)
                  Padding(
                    padding: const EdgeInsets.fromLTRB(12, 0, 12, 6),
                    child: _IslStatusToolbar(
                      enabled: _islEnabled,
                      stageLabel: _islStageLabel,
                      statusText: _gestureStatus,
                      captionsVisible: _captionsVisible,
                      showHistory: _showCaptionHistory,
                      engine: _islEngine,
                      remoteEnabled: _remoteIslEnabled,
                      onToggleIsl: () => unawaited(_toggleIslEnabled()),
                      onToggleCaptions: () =>
                          setState(() => _captionsVisible = !_captionsVisible),
                      onToggleHistory: () => setState(
                        () => _showCaptionHistory = !_showCaptionHistory,
                      ),
                      onClearCaptions: _clearAllCaptions,
                      onSelectEngine: (e) => unawaited(_switchIslEngine(e)),
                      onToggleRemote: _toggleRemoteIslEnabled,
                    ),
                  ),
                if (!seeingThem)
                  Expanded(
                    child: _OutgoingCallBody(
                      name: widget.contactName,
                      note: _callNote ??
                          (widget.outgoing ? 'Calling…' : 'Connecting…'),
                    ),
                  )
                else
                  Expanded(
                    child: Padding(
                      padding: const EdgeInsets.fromLTRB(8, 0, 8, 4),
                      child: ClipRRect(
                        borderRadius: BorderRadius.circular(16),
                        child: _CallVideoStack(
                          call: _call,
                          mediaConnected: mediaConnected,
                          showRemotePlaceholder: true,
                          localCaption: _captionsVisible
                              ? (_localPartialCaption ?? _localGestureCaption)
                              : null,
                          localConfidence: _localGestureConfidence,
                          remoteCaption: _captionsVisible
                              ? (_remotePartialCaption ?? _remoteGestureCaption)
                              : null,
                        ),
                      ),
                    ),
                  ),
                if (_captionsVisible && _captionHistory.isNotEmpty)
                  _UnifiedCaptionPanel(
                    entries: _captionHistory,
                    expanded: _showCaptionHistory,
                    onToggleExpanded: () => setState(
                      () => _showCaptionHistory = !_showCaptionHistory,
                    ),
                    onClear: _clearAllCaptions,
                  ),
                if (_captionsVisible && _call.canCaption) _SpeechStrip(call: _call),
                if (_call.isActive)
                  Padding(
                    padding: const EdgeInsets.fromLTRB(12, 0, 12, 8),
                    child: TextField(
                      controller: _quickCaption,
                      style: const TextStyle(color: Colors.white),
                      textInputAction: TextInputAction.send,
                      onSubmitted: (_) => unawaited(_sendQuickCaption()),
                      decoration: InputDecoration(
                        hintText: 'Type a message',
                        hintStyle: const TextStyle(color: Colors.white54),
                        filled: true,
                        fillColor: Colors.white10,
                        suffixIcon: IconButton(
                          onPressed: () => unawaited(_sendQuickCaption()),
                          icon: const Icon(Icons.send, color: Colors.white),
                        ),
                        border: OutlineInputBorder(
                          borderRadius: BorderRadius.circular(24),
                          borderSide: BorderSide.none,
                        ),
                      ),
                    ),
                  ),
                _CallControls(
                  captionAction: _call.canCaption
                      ? () => unawaited(_toggleCaptions())
                      : null,
                  sharing: _call.sharing,
                  islEnabled: _islEnabled,
                  onToggleIsl: () => unawaited(_toggleIslEnabled()),
                  enabled: true,
                  micOn: _call.micEnabled,
                  cameraOn: _call.cameraEnabled,
                  onDark: true,
                  onToggleMic: () => unawaited(_toggleMic()),
                  onToggleCamera: () => unawaited(_toggleCamera()),
                  onEnd: () => unawaited(_closeCall()),
                ),
              ],
            ),
          ),
        );
      },
    );
  }
}

class _OutgoingCallBody extends StatelessWidget {
  const _OutgoingCallBody({required this.name, required this.note});

  final String name;
  final String note;

  @override
  Widget build(BuildContext context) {
    final initial = name.trim().isEmpty ? '?' : name.trim()[0].toUpperCase();
    return Column(
      children: [
        const Spacer(),
        CircleAvatar(
          radius: 54,
          backgroundColor: SignTalkColors.primaryBlue,
          child: Text(
            initial,
            style: const TextStyle(
              color: Colors.white,
              fontSize: 42,
              fontWeight: FontWeight.w700,
            ),
          ),
        ),
        const SizedBox(height: 20),
        Text(
          name,
          textAlign: TextAlign.center,
          style: const TextStyle(
            color: Colors.white,
            fontSize: 28,
            fontWeight: FontWeight.w700,
          ),
        ),
        const SizedBox(height: 8),
        Text(
          note,
          textAlign: TextAlign.center,
          style: const TextStyle(color: Colors.white70, fontSize: 16),
        ),
        const Spacer(),
      ],
    );
  }
}

class _VideoCallTopBar extends StatelessWidget {
  const _VideoCallTopBar({
    required this.title,
    required this.onClose,
  });

  final String title;
  final VoidCallback onClose;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(4, 4, 4, 0),
      child: Row(
        children: [
          IconButton(
            onPressed: onClose,
            icon: const Icon(Icons.close, color: Colors.white),
            tooltip: 'End call',
          ),
          Expanded(
            child: Text(
              title,
              textAlign: TextAlign.center,
              style: const TextStyle(
                fontSize: 16,
                fontWeight: FontWeight.w600,
                color: Colors.white,
              ),
            ),
          ),
          const SizedBox(width: 48),
        ],
      ),
    );
  }
}

class _CallVideoStack extends StatelessWidget {
  const _CallVideoStack({
    required this.call,
    required this.mediaConnected,
    required this.showRemotePlaceholder,
    this.localCaption,
    this.localConfidence,
    this.remoteCaption,
  });

  final WebRtcCallService call;
  final bool mediaConnected;
  final bool showRemotePlaceholder;
  final String? localCaption;
  final double? localConfidence;
  final String? remoteCaption;

  @override
  Widget build(BuildContext context) {
    return Stack(
      fit: StackFit.expand,
      children: [
        ColoredBox(
          color: const Color(0xFF1C1C1E),
          child: call.remoteRenderer.srcObject != null
              ? RTCVideoView(
                  call.remoteRenderer,
                  objectFit: RTCVideoViewObjectFit.RTCVideoViewObjectFitCover,
                )
              : (showRemotePlaceholder
                    ? Center(
                        child: Padding(
                          padding: const EdgeInsets.all(24),
                          child: Text(
                            mediaConnected
                                ? 'Waiting for remote video…'
                                : 'Remote participant',
                            style: const TextStyle(
                              color: Colors.white70,
                              fontSize: 13,
                            ),
                            textAlign: TextAlign.center,
                          ),
                        ),
                      )
                    : null),
        ),
        if (remoteCaption != null)
          Positioned(
            left: 8,
            right: 8,
            bottom: 8,
            child: _GestureCaptionChip(
              text: remoteCaption!,
              tone: _CaptionTone.remote,
            ),
          ),
        Positioned(
          right: 10,
          top: 10,
          child: DecoratedBox(
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(12),
              border: Border.all(color: Colors.white24, width: 1.5),
              boxShadow: const [
                BoxShadow(
                  color: Color(0x66000000),
                  blurRadius: 8,
                  offset: Offset(0, 2),
                ),
              ],
            ),
            child: ClipRRect(
              borderRadius: BorderRadius.circular(10),
              child: SizedBox(
                width: 92,
                height: 124,
                child: Stack(
                  fit: StackFit.expand,
                  children: [
                    ColoredBox(
                      color: Colors.black54,
                      child: call.localRenderer.srcObject != null
                          ? RTCVideoView(call.localRenderer, mirror: true)
                          : const Center(
                              child: Icon(
                                Icons.videocam_off,
                                color: Colors.white54,
                                size: 26,
                              ),
                            ),
                    ),
                    if (localCaption != null)
                      Positioned(
                        left: 2,
                        right: 2,
                        bottom: 2,
                        child: _GestureCaptionChip(
                          text: localConfidence != null && localConfidence! > 0
                              ? '$localCaption · ${(localConfidence! * 100).round()}%'
                              : localCaption!,
                          tone: _CaptionTone.local,
                          compact: true,
                        ),
                      ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ],
    );
  }
}

enum _CaptionTone { local, remote }

class _GestureCaptionChip extends StatelessWidget {
  const _GestureCaptionChip({
    required this.text,
    required this.tone,
    this.compact = false,
  });

  final String text;
  final _CaptionTone tone;
  final bool compact;

  @override
  Widget build(BuildContext context) {
    final bg = tone == _CaptionTone.local
        ? SignTalkColors.primaryBlue.withValues(alpha: 0.92)
        : Colors.black.withValues(alpha: 0.72);
    return DecoratedBox(
      decoration: BoxDecoration(
        color: bg,
        borderRadius: BorderRadius.circular(compact ? 6 : 10),
        border: Border.all(color: Colors.white24),
      ),
      child: Padding(
        padding: EdgeInsets.symmetric(
          horizontal: compact ? 4 : 10,
          vertical: compact ? 3 : 6,
        ),
        child: Text(
          text,
          maxLines: compact ? 2 : 4,
          overflow: TextOverflow.ellipsis,
          textAlign: TextAlign.center,
          style: TextStyle(
            color: Colors.white,
            fontSize: compact ? 9 : 18,
            fontWeight: FontWeight.w600,
            height: 1.2,
          ),
        ),
      ),
    );
  }
}

class _CallControls extends StatelessWidget {
  const _CallControls({
    required this.enabled,
    required this.micOn,
    required this.captionAction,
    required this.sharing,
    required this.islEnabled,
    required this.onToggleIsl,
    required this.cameraOn,
    required this.onDark,
    required this.onToggleMic,
    required this.onToggleCamera,
    required this.onEnd,
  });

  final bool enabled;
  final bool micOn;
  final VoidCallback? captionAction;
  final bool sharing;
  final bool islEnabled;
  final VoidCallback onToggleIsl;
  final bool cameraOn;
  final bool onDark;
  final VoidCallback onToggleMic;
  final VoidCallback onToggleCamera;
  final VoidCallback onEnd;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 10, horizontal: 12),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.spaceEvenly,
        children: [
          _RoundBtn(
            icon: micOn ? Icons.mic : Icons.mic_off,
            label: micOn ? 'Mute' : 'Unmute',
            onDark: onDark,
            onTap: enabled ? onToggleMic : null,
          ),
          _RoundBtn(
            icon: cameraOn ? Icons.videocam : Icons.videocam_off,
            label: cameraOn ? 'Video off' : 'Video on',
            onDark: onDark,
            onTap: enabled ? onToggleCamera : null,
          ),
          _RoundBtn(
            icon: islEnabled ? Icons.pan_tool : Icons.pan_tool_outlined,
            label: islEnabled ? 'Stop ISL' : 'Enable ISL',
            color: islEnabled ? const Color(0xFF1F9D73) : null,
            onDark: onDark,
            onTap: enabled ? onToggleIsl : null,
          ),
          if (captionAction != null)
            _RoundBtn(
              icon: sharing
                  ? Icons.closed_caption
                  : Icons.closed_caption_outlined,
              label: sharing ? 'Stop CC' : 'Share CC',
              color: sharing ? SignTalkColors.primaryBlue : null,
              onDark: onDark,
              onTap: captionAction,
            ),
          _RoundBtn(
            icon: Icons.call_end,
            label: 'End',
            color: SignTalkColors.callRed,
            onDark: onDark,
            onTap: onEnd,
          ),
        ],
      ),
    );
  }
}

class _IslStatusToolbar extends StatelessWidget {
  const _IslStatusToolbar({
    required this.enabled,
    required this.stageLabel,
    required this.statusText,
    required this.captionsVisible,
    required this.showHistory,
    required this.engine,
    required this.remoteEnabled,
    required this.onToggleIsl,
    required this.onToggleCaptions,
    required this.onToggleHistory,
    required this.onClearCaptions,
    required this.onSelectEngine,
    required this.onToggleRemote,
  });

  final bool enabled;
  final String stageLabel;
  final String statusText;
  final bool captionsVisible;
  final bool showHistory;
  final String engine;
  final bool remoteEnabled;
  final VoidCallback onToggleIsl;
  final VoidCallback onToggleCaptions;
  final VoidCallback onToggleHistory;
  final VoidCallback onClearCaptions;
  final ValueChanged<String> onSelectEngine;
  final VoidCallback onToggleRemote;

  Color _dotColor() {
    switch (stageLabel) {
      case 'Recognizing signs':
        return const Color(0xFF38D39F);
      case 'Processing':
      case 'Initializing model':
      case 'Loading MediaPipe':
        return const Color(0xFFF5B942);
      case 'Error':
        return const Color(0xFFF87171);
      default:
        return enabled ? const Color(0xFF38BDF8) : Colors.white38;
    }
  }

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
      decoration: BoxDecoration(
        color: Colors.white.withValues(alpha: 0.08),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: Colors.white12),
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Row(
            children: [
              Container(
                width: 8,
                height: 8,
                decoration: BoxDecoration(
                  color: _dotColor(),
                  shape: BoxShape.circle,
                ),
              ),
              const SizedBox(width: 6),
              Expanded(
                child: Text(
                  enabled ? '$stageLabel · $statusText' : statusText,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(fontSize: 11, color: Colors.white70),
                ),
              ),
              IconButton(
                visualDensity: VisualDensity.compact,
                padding: EdgeInsets.zero,
                constraints: const BoxConstraints(minWidth: 28, minHeight: 28),
                tooltip: captionsVisible ? 'Hide captions' : 'Show captions',
                icon: Icon(
                  captionsVisible ? Icons.subtitles : Icons.subtitles_off,
                  color: Colors.white70,
                  size: 16,
                ),
                onPressed: onToggleCaptions,
              ),
              IconButton(
                visualDensity: VisualDensity.compact,
                padding: EdgeInsets.zero,
                constraints: const BoxConstraints(minWidth: 28, minHeight: 28),
                tooltip: showHistory ? 'Hide history' : 'Caption history',
                icon: Icon(
                  showHistory ? Icons.expand_less : Icons.history,
                  color: Colors.white70,
                  size: 16,
                ),
                onPressed: onToggleHistory,
              ),
              IconButton(
                visualDensity: VisualDensity.compact,
                padding: EdgeInsets.zero,
                constraints: const BoxConstraints(minWidth: 28, minHeight: 28),
                tooltip: 'Clear captions',
                icon: const Icon(
                  Icons.delete_outline,
                  color: Colors.white70,
                  size: 16,
                ),
                onPressed: onClearCaptions,
              ),
              PopupMenuButton<String>(
                tooltip: 'ISL options',
                icon: const Icon(Icons.tune, color: Colors.white70, size: 16),
                color: const Color(0xFF1C2430),
                onSelected: (value) {
                  if (value == 'toggle_remote') {
                    onToggleRemote();
                  } else if (value == 'toggle_isl') {
                    onToggleIsl();
                  } else {
                    onSelectEngine(value);
                  }
                },
                itemBuilder: (_) => [
                  PopupMenuItem(
                    value: 'signsense',
                    child: Text(
                      '${engine == "signsense" ? "✓ " : ""}SignSence Hybrid (45)',
                      style: const TextStyle(color: Colors.white, fontSize: 13),
                    ),
                  ),
                  PopupMenuItem(
                    value: 'include_lstm',
                    child: Text(
                      '${engine == "include_lstm" ? "✓ " : ""}Legacy BiLSTM (262)',
                      style: const TextStyle(color: Colors.white, fontSize: 13),
                    ),
                  ),
                  const PopupMenuDivider(),
                  PopupMenuItem(
                    value: 'toggle_remote',
                    child: Text(
                      '${remoteEnabled ? "✓ " : ""}Process remote video (optional)',
                      style: const TextStyle(color: Colors.white, fontSize: 13),
                    ),
                  ),
                ],
              ),
            ],
          ),
        ],
      ),
    );
  }
}

class _UnifiedCaptionPanel extends StatelessWidget {
  const _UnifiedCaptionPanel({
    required this.entries,
    required this.expanded,
    required this.onToggleExpanded,
    required this.onClear,
  });

  final List<UnifiedCaptionEntry> entries;
  final bool expanded;
  final VoidCallback onToggleExpanded;
  final VoidCallback onClear;

  String _formatTime(int ms) {
    final dt = DateTime.fromMillisecondsSinceEpoch(ms);
    final h = dt.hour.toString().padLeft(2, '0');
    final m = dt.minute.toString().padLeft(2, '0');
    final s = dt.second.toString().padLeft(2, '0');
    return '$h:$m:$s';
  }

  @override
  Widget build(BuildContext context) {
    final visible = expanded ? entries.reversed.take(12).toList() : [entries.last];
    return Container(
      width: double.infinity,
      margin: const EdgeInsets.fromLTRB(8, 0, 8, 6),
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
      constraints: BoxConstraints(maxHeight: expanded ? 156 : 54),
      decoration: BoxDecoration(
        color: const Color(0xE6141A22),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: Colors.white12),
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Row(
            children: [
              const Text(
                'Live Captions',
                style: TextStyle(
                  color: Colors.white54,
                  fontSize: 10,
                  fontWeight: FontWeight.w600,
                ),
              ),
              const Spacer(),
              InkWell(
                onTap: onToggleExpanded,
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                  child: Text(
                    expanded ? 'Compact' : 'History (${entries.length})',
                    style: const TextStyle(color: Color(0xFF38BDF8), fontSize: 10),
                  ),
                ),
              ),
              InkWell(
                onTap: onClear,
                child: const Padding(
                  padding: EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                  child: Text(
                    'Clear',
                    style: TextStyle(color: Colors.white54, fontSize: 10),
                  ),
                ),
              ),
            ],
          ),
          Flexible(
            child: ListView.builder(
              shrinkWrap: true,
              reverse: expanded,
              itemCount: visible.length,
              itemBuilder: (_, idx) {
                final item = visible[idx];
                final isIsl = item.origin == CaptionOrigin.isl;
                final badgeColor = isIsl
                    ? const Color(0xFF38D39F)
                    : const Color(0xFF38BDF8);
                return Padding(
                  padding: const EdgeInsets.symmetric(vertical: 2),
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Container(
                        padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 1),
                        decoration: BoxDecoration(
                          color: badgeColor.withValues(alpha: 0.2),
                          borderRadius: BorderRadius.circular(4),
                          border: Border.all(color: badgeColor.withValues(alpha: 0.5)),
                        ),
                        child: Text(
                          isIsl ? 'ISL' : 'Speech-to-Text',
                          style: TextStyle(
                            color: badgeColor,
                            fontSize: 9,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                      ),
                      const SizedBox(width: 6),
                      Expanded(
                        child: Text.rich(
                          TextSpan(
                            children: [
                              TextSpan(
                                text: '${item.speakerLabel}: ',
                                style: TextStyle(
                                  color: item.isLocal
                                      ? const Color(0xFF9DC9FF)
                                      : const Color(0xFF8CE5C4),
                                  fontWeight: FontWeight.w700,
                                ),
                              ),
                              TextSpan(text: item.text),
                              if (item.confidence != null && item.confidence! > 0)
                                TextSpan(
                                  text: ' (${(item.confidence! * 100).round()}%)',
                                  style: const TextStyle(color: Colors.white54, fontSize: 10),
                                ),
                            ],
                          ),
                          style: TextStyle(
                            color: item.isFinal ? Colors.white : Colors.white70,
                            fontSize: 12,
                          ),
                        ),
                      ),
                      const SizedBox(width: 6),
                      Text(
                        _formatTime(item.timestampMs),
                        style: const TextStyle(color: Colors.white38, fontSize: 9),
                      ),
                    ],
                  ),
                );
              },
            ),
          ),
        ],
      ),
    );
  }
}

class _RoundBtn extends StatelessWidget {
  const _RoundBtn({
    required this.icon,
    required this.label,
    required this.onTap,
    required this.onDark,
    this.color,
  });

  final IconData icon;
  final String label;
  final VoidCallback? onTap;
  final bool onDark;
  final Color? color;

  @override
  Widget build(BuildContext context) {
    final disabled = onTap == null;
    final bg =
        color ??
        (disabled
            ? (onDark
                  ? Colors.white12
                  : SignTalkColors.border.withValues(alpha: 0.5))
            : (onDark
                  ? Colors.white.withValues(alpha: 0.14)
                  : SignTalkColors.card));
    final iconColor = disabled
        ? SignTalkColors.secondaryText
        : (color != null
              ? Colors.white
              : (onDark ? Colors.white : SignTalkColors.primaryText));
    final labelColor = onDark ? Colors.white70 : SignTalkColors.secondaryText;

    return Semantics(
      button: true,
      enabled: !disabled,
      label: label,
      excludeSemantics: true,
      onTap: onTap,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Material(
            color: bg,
            shape: const CircleBorder(),
            child: InkWell(
              onTap: onTap,
              customBorder: const CircleBorder(),
              child: SizedBox(
                width: 52,
                height: 52,
                child: Icon(icon, color: iconColor, size: 24),
              ),
            ),
          ),
          const SizedBox(height: 4),
          Text(
            label,
            style: TextStyle(fontSize: 11, color: labelColor),
            textAlign: TextAlign.center,
          ),
        ],
      ),
    );
  }
}
class _SpeechStrip extends StatefulWidget {
  const _SpeechStrip({required this.call});
  final WebRtcCallService call;

  @override
  State<_SpeechStrip> createState() => _SpeechStripState();
}

class _SpeechStripState extends State<_SpeechStrip> {
  late final StreamSubscription<SpeechCaptionMessage> _sub;
  final _lines = <bool, SpeechCaptionMessage>{};
  final _expiry = <bool, Timer>{};

  @override
  void initState() {
    super.initState();
    _sub = widget.call.speechCaptions.listen((msg) {
      if (!mounted || (msg.local && !widget.call.sharing)) return;
      setState(() => _lines[msg.local] = msg);
      _expiry[msg.local]?.cancel();
      _expiry[msg.local] = Timer(const Duration(seconds: 6), () {
        if (mounted) setState(() => _lines.remove(msg.local));
      });
    });
  }

  @override
  void didUpdateWidget(_SpeechStrip oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!widget.call.sharing) {
      _expiry.remove(true)?.cancel();
      _lines.remove(true);
    }
  }

  @override
  void dispose() {
    unawaited(_sub.cancel());
    for (final timer in _expiry.values) {
      timer.cancel();
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final call = widget.call;
    final status =
        call.captionError ??
        (call.sharing && !_lines.containsKey(true)
            ? (call.captionReady
                  ? 'Sharing captions - listening...'
                  : 'Connecting to Gemini...')
            : null);
    if (_lines.isEmpty && status == null) return const SizedBox.shrink();
    return Container(
      width: double.infinity,
      margin: const EdgeInsets.symmetric(horizontal: 8),
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
      decoration: BoxDecoration(
        color: const Color(0xff222329),
        borderRadius: BorderRadius.circular(12),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          for (final local in [false, true])
            if (_lines[local] case final msg?)
              Semantics(
                liveRegion: msg.isFinal,
                child: Text.rich(
                  TextSpan(
                    children: [
                      TextSpan(
                        text: local ? 'You  ' : 'Partner  ',
                        style: TextStyle(
                          color: local
                              ? const Color(0xff9dc9ff)
                              : const Color(0xff8ce5c4),
                          fontWeight: FontWeight.bold,
                        ),
                      ),
                      TextSpan(
                        text: msg.text.length > 95
                            ? '... ${String.fromCharCodes(msg.text.runes.toList().reversed.take(90).toList().reversed)}'
                            : msg.text,
                      ),
                    ],
                  ),
                  style: TextStyle(
                    color: msg.isFinal ? Colors.white : Colors.white70,
                    fontSize: 16,
                  ),
                ),
              ),
          if (status != null)
            Text(
              status,
              style: const TextStyle(color: Colors.white, fontSize: 13),
            ),
        ],
      ),
    );
  }
}
