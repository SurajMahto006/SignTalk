import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_webrtc/flutter_webrtc.dart';

import '../../app/sign_talk_scope.dart';
import '../../services/auth/auth_service.dart';
import '../../services/cloud/cloud_database.dart';
import '../../services/speech/text_to_speech_service.dart';
import '../../services/webrtc/call_presence.dart';
import '../../services/webrtc/webrtc_call_config.dart';
import '../../services/gesture/gesture_detection.dart';
import '../../services/isl/include_gloss_phrases.dart';
import '../../services/isl/isl_browser_recognizer.dart';
import '../../services/webrtc/webrtc_call_service.dart';
import '../../theme/sign_talk_colors.dart';
import '../settings/trust_center_pages.dart';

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
    this.audioOnly = false,
    this.onSimultaneousIncoming,
  });

  final String contactName;
  final String peerUserId;
  final String roomId;
  final bool outgoing;
  final CallPresence presence;
  final VoidCallback onClose;
  final bool audioOnly;
  final VoidCallback? onSimultaneousIncoming;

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
  bool _gesturePipelineActive = false;
  bool _remotePipelineActive = false;
  String _gestureStatus = 'Signs idle';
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
  bool _connectStarted = false;
  String? _callNote;
  String? _partnerTyped;
  bool _remoteSurfaceNudged = false;
  Timer? _callDurationTimer;
  Duration _callElapsed = Duration.zero;
  DateTime? _initiatedAt;
  DateTime? _ringingAckAt;
  DateTime? _answeredAt;
  StreamSubscription<({String roomId, String fromUserId})>? _ringingSub;
  StreamSubscription<({String roomId, bool accepted, String reason})>?
  _answerSub;
  StreamSubscription<
    ({String roomId, String reason, String initiator, DateTime endedAt})
  >?
  _endedSub;
  StreamSubscription<SpeechCaptionMessage>? _typedSub;

  @override
  void initState() {
    super.initState();
    _initiatedAt = DateTime.now();
    _call.addListener(_syncGesturePipelineWithCall);
    _endedSub = widget.presence.callEnded.listen((ended) {
      if (ended.roomId != widget.roomId || _closing || !mounted) return;
      unawaited(
        _closeCall(
          fromRemoteEnd: true,
          remoteReason: ended.reason,
        ),
      );
    });
    _remoteGestureSub = _call.gestureCaptions.listen((msg) {
      _lastSignaledRemoteAt = DateTime.now();
      unawaited(_onRemoteGestureCaption(msg));
    });
    _remoteIslSub = _call.islCaptions.listen((islMsg) {
      _lastSignaledRemoteAt = DateTime.now();
      final text = islMsg.sentence.isNotEmpty ? islMsg.sentence : islMsg.word;
      if (text.isNotEmpty) {
        unawaited(_onRemoteGestureCaption(GestureCaptionMessage(
          fromParticipantId: islMsg.fromParticipantId,
          gesture: islMsg.word,
          label: text,
          score: islMsg.confidence,
        )));
      }
    });
    _typedSub = _call.speechCaptions.listen((message) {
      if (!mounted || _closing) return;
      setState(() => _partnerTyped = message.text);
      unawaited(_applyPartnerCaption(message.text));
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
      if (mounted) {
        setState(
          () => _callNote = widget.audioOnly
              ? 'Calling ${widget.contactName} (Audio)…'
              : 'Calling ${widget.contactName}…',
        );
      }
      final decision = Completer<({bool accepted, String reason})?>();
      final ringingAck = Completer<bool>();
      _ringingSub = widget.presence.ringing.listen((ack) {
        if (ack.roomId != widget.roomId || _closing) return;
        _ringingAckAt ??= DateTime.now();
        if (!ringingAck.isCompleted) ringingAck.complete(true);
        if (mounted && !decision.isCompleted) {
          setState(
            () => _callNote =
                'Waiting for ${widget.contactName} to answer…',
          );
        }
      });
      _answerSub = widget.presence.responses.listen((answer) {
        if (answer.roomId != widget.roomId || _closing || decision.isCompleted) {
          return;
        }
        if (answer.accepted) _answeredAt ??= DateTime.now();
        if (!ringingAck.isCompleted) ringingAck.complete(true);
        decision.complete((accepted: answer.accepted, reason: answer.reason));
      });
      final outcome = await widget.presence.inviteWithReason(
        toUserId: widget.peerUserId,
        fromName: fromName,
        fromPhotoUrl: CloudDatabase.instance.currentPhotoUrl,
        audioOnly: widget.audioOnly,
        roomId: widget.roomId,
      );
      if (!mounted || _closing) return;
      if (!outcome.delivered) {
        await _ringingSub?.cancel();
        _ringingSub = null;
        await _answerSub?.cancel();
        _answerSub = null;
        if (outcome.reason == 'simultaneous' &&
            widget.onSimultaneousIncoming != null) {
          widget.onSimultaneousIncoming!();
          return;
        }
        setState(() {
          _callNote = switch (outcome.reason) {
            'busy' => '${widget.contactName} is on another call.',
            'simultaneous' => '${widget.contactName} is calling you right now.',
            'caller_busy' => 'You already have an active call.',
            _ => '${widget.contactName} is offline right now.',
          };
        });
        return;
      }

      if (CloudDatabase.instance.ready && me != null) {
        unawaited(
          CloudDatabase.instance.createInitialCallRecord(
            callId: widget.roomId,
            callerUserId: me.userId,
            callerName: fromName,
            recipientUserId: widget.peerUserId,
            recipientName: widget.contactName,
            mediaType: widget.audioOnly ? 'audio' : 'video',
            initiatedAt: _initiatedAt ?? DateTime.now(),
          ),
        );
      }

      // Require genuine recipient ringing ACK within 12s before claiming Ringing.
      final gotAck = await ringingAck.future.timeout(
        const Duration(seconds: 12),
        onTimeout: () => false,
      );
      if (!mounted || _closing) return;
      if (!gotAck && !decision.isCompleted) {
        widget.presence.cancelCall(
          toUserId: widget.peerUserId,
          roomId: widget.roomId,
        );
        await _ringingSub?.cancel();
        _ringingSub = null;
        await _answerSub?.cancel();
        _answerSub = null;
        setState(
          () => _callNote =
              'Couldn’t reach ${widget.contactName} — user unavailable.',
        );
        return;
      }

      final answer = await decision.future.timeout(
        const Duration(seconds: 35),
        onTimeout: () => null,
      );
      if (!mounted || _closing) return;
      if (answer == null) {
        widget.presence.cancelCall(
          toUserId: widget.peerUserId,
          roomId: widget.roomId,
        );
        setState(() => _callNote = 'No answer — please try again.');
        return;
      }
      if (!answer.accepted) {
        setState(
          () => _callNote = answer.reason == 'unreachable'
              ? '${widget.contactName} became unavailable.'
              : 'Call declined',
        );
        return;
      }
    } else {
      _answeredAt ??= DateTime.now();
    }
    await _connect();
  }

  Future<void> _connect() async {
    if (_closing) return;
    _connectStarted = true;
    try {
      await _releaseCameraPreviewForCall();
      await _call.connectToRoom(
        signalingUrl: WebRtcCallConfig.signalingUrlForPage(),
        roomId: widget.roomId,
        asHost: widget.outgoing,
        videoEnabled: !widget.audioOnly,
      );
    } on ArgumentError catch (e) {
      if (mounted && !_closing) {
        setState(() => _callNote = e.message ?? 'Could not start the call');
      }
    }
  }

  void _syncGesturePipelineWithCall() {
    if (_closing) return;
    if (_connectStarted &&
        _call.connectionState == CallConnectionState.ended) {
      unawaited(
        _closeCall(
          fromRemoteEnd: true,
          remoteReason: _call.terminalReason ?? 'HANGUP',
        ),
      );
      return;
    }
    if (_call.connectionState == CallConnectionState.connected) {
      if (_callDurationTimer == null) {
        _callElapsed = Duration.zero;
        _callDurationTimer = Timer.periodic(const Duration(seconds: 1), (_) {
          if (!mounted || _closing) return;
          setState(() => _callElapsed += const Duration(seconds: 1));
        });
      }
    } else if (_callDurationTimer != null) {
      _callDurationTimer?.cancel();
      _callDurationTimer = null;
    }

    final localShould = _call.isActive && _call.hasLocalVideo;
    if (localShould && !_gesturePipelineActive) {
      unawaited(_startGesturePipeline());
    } else if (!localShould && _gesturePipelineActive) {
      _stopLocalGesturePipeline();
    }

    final remoteShould =
        _call.connectionState == CallConnectionState.connected &&
        _call.hasRemoteVideo;
    if (remoteShould && !_remotePipelineActive) {
      unawaited(_startRemoteGesturePipeline());
    } else if (!remoteShould && _remotePipelineActive) {
      _stopRemoteGesturePipeline();
    }
  }

  Future<void> _startGesturePipeline() async {
    if (_closing) return;
    if (_gesturePipelineActive) return;
    if (!_signs.isSupported) {
      if (!mounted || _closing) return;
      setState(() => _gestureStatus = 'Signs: Chrome/web only');
      return;
    }
    if (!mounted || _closing) return;
    setState(() => _gestureStatus = 'Loading the 262-word sign model…');
    final ready = await _signs.init();
    if (!mounted || _closing) return;
    if (!ready) {
      setState(() => _gestureStatus = 'Sign model failed to load');
      return;
    }
    var started = false;
    var lastVideoId = '';
    for (var attempt = 0; attempt < 24; attempt++) {
      if (!mounted || _closing || !_call.isActive) return;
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
      setState(
        () => _gestureStatus =
            'Could not read the camera ($lastVideoId). Retrying…',
      );
      Future<void>.delayed(const Duration(seconds: 2), () {
        if (mounted &&
            !_closing &&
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
      const Duration(milliseconds: 200),
      (_) => _pollLocalGesture(),
    );
    setState(
      () => _gestureStatus =
          'Reading your signs (262 words) for ${widget.contactName}.',
    );
  }

  void _stopLocalGesturePipeline() {
    _gesturePollTimer?.cancel();
    _gesturePollTimer = null;
    _signs.stop();
    _gesturePipelineActive = false;
    if (mounted && !_closing) {
      setState(() => _gestureStatus = 'Signs stopped');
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
    if (_closing || !_remotePipelineActive) return;
    final hit = _signs.consumeRemote();
    if (hit == null || !hit.isRecognized || hit.word == null) return;
    // If peer is already relaying live captions over signaling, skip local remote-video duplicate.
    final lastSignaled = _lastSignaledRemoteAt;
    if (lastSignaled != null &&
        DateTime.now().difference(lastSignaled) < const Duration(seconds: 3)) {
      return;
    }
    final word = hit.word!.trim();
    if (word.isEmpty) return;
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
    if (_closing) return;
    final hit = _signs.consume();
    if (hit == null) return;
    if (hit.status == 'error') {
      if (mounted && !_closing) {
        setState(() => _gestureStatus = 'Recognizer: ${hit.message ?? "error"}');
      }
      return;
    }
    if (hit.isUncertain && hit.word != null) {
      if (mounted && !_closing) {
        setState(() => _gestureStatus = 'Detecting "${hit.word}"… hold steady');
      }
      return;
    }
    if (!hit.isRecognized || hit.word == null) return;

    final caption = hit.word!.trim();
    if (caption.isEmpty) return;
    final now = DateTime.now();
    if (_lastSentWord == caption &&
        _lastSentAt != null &&
        now.difference(_lastSentAt!) < const Duration(milliseconds: 1200)) {
      return;
    }

    final sent = _call.sendGestureCaption(
      gesture: caption,
      label: caption,
      score: hit.score,
    );
    if (!sent) {
      if (mounted && !_closing) {
        setState(
          () => _gestureStatus =
              'Error — call is not joined, so the word was not sent',
        );
      }
      return;
    }

    _lastSentWord = caption;
    _lastSentAt = now;
    if (mounted && !_closing) {
      setState(() {
        _localGestureCaption = caption;
        _gestureStatus = 'Sent “$caption” to ${widget.contactName}';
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
    _callDurationTimer?.cancel();
    _callDurationTimer = null;
    _call.removeListener(_syncGesturePipelineWithCall);
    unawaited(_remoteGestureSub?.cancel());
    unawaited(_remoteIslSub?.cancel());
    unawaited(_ringingSub?.cancel());
    unawaited(_answerSub?.cancel());
    unawaited(_endedSub?.cancel());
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

  Future<void> _closeCall({
    bool fromRemoteEnd = false,
    String? remoteReason,
  }) async {
    if (_closing) return;
    _closing = true;
    _callDurationTimer?.cancel();
    _callDurationTimer = null;
    final hadConnected = _callElapsed > Duration.zero ||
        _call.connectionState == CallConnectionState.connected;

    String outcomeKey;
    if (hadConnected && remoteReason != 'NETWORK_LOST') {
      outcomeKey = 'completed';
    } else if (remoteReason != null && remoteReason.isNotEmpty) {
      outcomeKey = switch (remoteReason.toUpperCase()) {
        'DECLINED' => 'declined',
        'CANCELLED' => 'cancelled',
        'NO_ANSWER' => 'missed',
        'UNREACHABLE' => 'unavailable',
        'BUSY' => 'busy',
        'CONNECT_FAILED' || 'NETWORK_LOST' => 'failed',
        _ => hadConnected ? 'completed' : 'ended',
      };
    } else if (_call.connectionState == CallConnectionState.failed) {
      outcomeKey = 'failed';
    } else {
      final note = (_callNote ?? '').toLowerCase();
      if (note.contains('declined')) {
        outcomeKey = 'declined';
      } else if (note.contains('no answer')) {
        outcomeKey = 'missed';
      } else if (note.contains('unavailable') || note.contains('offline') || note.contains('reach')) {
        outcomeKey = 'unavailable';
      } else if (note.contains('another call')) {
        outcomeKey = 'busy';
      } else {
        outcomeKey = widget.outgoing && !_connectStarted ? 'cancelled' : 'completed';
      }
    }

    final durationSec = hadConnected ? _callElapsed.inSeconds : 0;
    final outcomeLabel = switch (outcomeKey) {
      'completed' => hadConnected
          ? 'Call ended (${_callElapsed.inMinutes.toString().padLeft(2, '0')}:${(_callElapsed.inSeconds % 60).toString().padLeft(2, '0')})'
          : 'Call ended',
      'declined' => 'Call declined',
      'missed' => 'No answer',
      'unavailable' => 'Unavailable',
      'busy' => 'Busy',
      'failed' => 'Connection failed',
      _ => 'Call cancelled',
    };

    if (!fromRemoteEnd) {
      if (widget.outgoing && _call.connectionState == CallConnectionState.idle && !_connectStarted) {
        widget.presence.cancelCall(
          toUserId: widget.peerUserId,
          roomId: widget.roomId,
        );
      } else {
        widget.presence.endCall(
          roomId: widget.roomId,
          toUserId: widget.peerUserId,
          reason: _call.connectionState == CallConnectionState.failed
              ? 'CONNECT_FAILED'
              : 'HANGUP',
        );
      }
    }

    _call.stopSharing(notify: false);
    final scope = SignTalkScope.of(context);
    unawaited(scope.textToSpeech.stop());
    widget.onClose();

    if (fromRemoteEnd && mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(outcomeLabel),
          behavior: SnackBarBehavior.floating,
        ),
      );
    }

    if (!_callWasLogged) {
      _callWasLogged = true;
      final me = scope.authService.currentUser;
      final myId = me?.userId ?? AuthService.demoUserId;
      final myName = me?.name ?? myId;
      final myUid = CloudDatabase.instance.currentAuthUid ?? '';
      await scope.activityLogs.addCall(
        ownerId: myId,
        contactName: widget.contactName,
        roomId: widget.roomId,
        outcome: outcomeLabel,
        audioOnly: widget.audioOnly,
        outgoing: widget.outgoing,
        durationSec: durationSec,
        statusKey: outcomeKey,
      );
      if (myId != AuthService.demoUserId && myId != 'demo' && CloudDatabase.instance.ready) {
        unawaited(
          CloudDatabase.instance.saveCanonicalCallRecord(
            callId: widget.roomId,
            callerUserId: widget.outgoing ? myId : widget.peerUserId,
            callerName: widget.outgoing ? myName : widget.contactName,
            recipientUserId: widget.outgoing ? widget.peerUserId : myId,
            recipientName: widget.outgoing ? widget.contactName : myName,
            mediaType: widget.audioOnly ? 'audio' : 'video',
            outcome: outcomeKey,
            initiatorUserId: fromRemoteEnd ? widget.peerUserId : myId,
            connectedDurationSec: durationSec,
            initiatedAt: _initiatedAt ?? DateTime.now(),
            ringingAckAt: _ringingAckAt,
            answeredAt: _answeredAt,
            endedAt: DateTime.now(),
            callerUid: widget.outgoing ? myUid : null,
            recipientUid: widget.outgoing ? null : myUid,
          ),
        );
      }
    }
    _call.removeListener(_syncGesturePipelineWithCall);
    await _remoteGestureSub?.cancel();
    _remoteGestureSub = null;
    await _remoteIslSub?.cancel();
    _remoteIslSub = null;
    await _endedSub?.cancel();
    _endedSub = null;
    _stopGesturePipeline();
    if (mounted) {
      await _call.hangUp(
        notify: false,
        notifyPeer: !fromRemoteEnd && _connectStarted,
        reason: _call.connectionState == CallConnectionState.failed
            ? 'CONNECT_FAILED'
            : 'HANGUP',
      );
    }
  }

  Future<void> _toggleCaptions() async {
    if (_call.sharing) {
      _call.stopSharing();
      return;
    }
    if (!SignTalkScope.preferencesOf(context).captionsEnabled) {
      _showSnack('Enable Captions in Settings to view live captions.');
      return;
    }
    if (!_call.micEnabled || !_call.hasLocalAudio) {
      _showSnack('Unmute your microphone to share captions.');
      return;
    }
    final owner = SignTalkScope.authOf(context).currentUser?.userId ??
        AuthService.demoUserId;
    final allowDemoGemini = WebRtcCallConfig.allowUnpaidGeminiDemoCaptions &&
        SignTalkScope.privacyOf(context).settingsFor(owner).externalAiEnabled;
    final allowed = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        scrollable: true,
        title: const Text('Share live captions?'),
        content: Text(
          allowDemoGemini
              ? 'Choose Browser speech or Gemini (Demo Only). Audio may leave this device when speech sharing is active. Muting or ending your call stops sharing.'
              : 'Live speech recognition sends audio via your browser speech service (unpaid Gemini captions are disabled for private call privacy). Muting or ending your call stops sharing.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('Cancel'),
          ),
          if (allowDemoGemini)
            TextButton(
              onPressed: () => Navigator.pop(ctx, 'gemini'),
              child: const Text('Gemini (Demo Only)'),
            ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, 'browser'),
            child: const Text('Browser Speech'),
          ),
        ],
      ),
    );
    if (!mounted || _closing) return;
    if (allowed == 'gemini' && allowDemoGemini) {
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

  Future<void> _showCallSafetyMenu() async {
    final choice = await showModalBottomSheet<String>(
      context: context,
      builder: (ctx) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            ListTile(
              leading: const Icon(Icons.flag_outlined, color: SignTalkColors.callRed),
              title: Text('Report ${widget.contactName} / Call'),
              onTap: () => Navigator.pop(ctx, 'report'),
            ),
            ListTile(
              leading: const Icon(Icons.block_outlined, color: SignTalkColors.callRed),
              title: Text('Block ${widget.contactName} & End Call'),
              onTap: () => Navigator.pop(ctx, 'block'),
            ),
          ],
        ),
      ),
    );
    if (!mounted || choice == null) return;
    final owner = SignTalkScope.authOf(context).currentUser?.userId ??
        AuthService.demoUserId;
    if (choice == 'report') {
      await showSafetyReportDialog(
        context,
        targetType: 'call',
        targetUserId: widget.peerUserId,
        targetCallId: widget.roomId,
      );
      if (mounted &&
          SignTalkScope.privacyOf(context).isBlocked(
            ownerId: owner,
            targetIdentifier: widget.peerUserId,
          )) {
        await _closeCall();
      }
      return;
    }
    if (choice == 'block') {
      await SignTalkScope.privacyOf(context).blockUser(
        ownerId: owner,
        targetUserId: widget.peerUserId,
        targetName: widget.contactName,
        reason: 'Blocked during call',
      );
      await _closeCall();
    }
  }

  @override
  Widget build(BuildContext context) {
    final prefs = SignTalkScope.preferencesOf(context);
    return ListenableBuilder(
      listenable: Listenable.merge([_call, prefs]),
      builder: (context, _) {
        final captionsEnabled = prefs.captionsEnabled;
        final mediaConnected =
            _call.connectionState == CallConnectionState.connected;
        final mediaFailed = _call.connectionState == CallConnectionState.failed;
        final seeingThem = _call.hasRemoteVideo;
        if (seeingThem && !_remoteSurfaceNudged) {
          _remoteSurfaceNudged = true;
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (mounted && !_closing) _call.notifyVideoSurfaceMounted();
          });
        } else if (!seeingThem) {
          _remoteSurfaceNudged = false;
        }

        final statusLine = mediaFailed
            ? (_call.errorMessage ?? 'Call connection failed')
            : (!mediaConnected
                  ? (_call.statusMessage ??
                        _callNote ??
                        (widget.outgoing ? 'Calling…' : 'Connecting…'))
                  : _gestureStatus);

        final durationLabel = mediaConnected
            ? ' • ${_callElapsed.inMinutes.toString().padLeft(2, '0')}:${(_callElapsed.inSeconds % 60).toString().padLeft(2, '0')}'
            : '';

        return ColoredBox(
          color: const Color(0xFF0B0B0C),
          child: SafeArea(
            child: Column(
              children: [
                _VideoCallTopBar(
                  title: (widget.audioOnly
                          ? '${widget.contactName} (Audio)'
                          : widget.contactName) +
                      durationLabel,
                  onClose: () => unawaited(_closeCall()),
                  onSafetyTap: () => unawaited(_showCallSafetyMenu()),
                ),
                if (captionsEnabled && _partnerTyped != null)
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
                    padding: const EdgeInsets.fromLTRB(16, 0, 16, 6),
                    child: Text(
                      statusLine,
                      textAlign: TextAlign.center,
                      style: TextStyle(
                        fontSize: 12,
                        color: mediaFailed
                            ? const Color(0xFFFCA5A5)
                            : Colors.white70,
                      ),
                    ),
                  ),
                if (!seeingThem)
                  Expanded(
                    child: _OutgoingCallBody(
                      name: widget.contactName,
                      note: mediaFailed
                          ? (_call.errorMessage ?? 'Call connection failed')
                          : (mediaConnected
                                ? (widget.audioOnly
                                      ? 'Audio connected'
                                      : (_call.statusMessage ?? 'Connected'))
                                : (_callNote ??
                                      _call.statusMessage ??
                                      (widget.outgoing
                                          ? 'Calling…'
                                          : 'Connecting…'))),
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
                          peerName: widget.contactName,
                          mediaConnected: mediaConnected,
                          showRemotePlaceholder: true,
                          localCaption:
                              captionsEnabled ? _localGestureCaption : null,
                          remoteCaption:
                              captionsEnabled ? _remoteGestureCaption : null,
                        ),
                      ),
                    ),
                  ),
                if (captionsEnabled && _call.canCaption)
                  _SpeechStrip(call: _call, peerName: widget.contactName),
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
                  enabled: true,
                  micOn: _call.micEnabled,
                  cameraOn: _call.cameraEnabled,
                  onDark: true,
                  onToggleMic: () => unawaited(_toggleMic()),
                  onToggleCamera: () => unawaited(_toggleCamera()),
                  onFlipCamera:
                      (_call.cameraEnabled && _call.hasLocalVideo)
                      ? () => unawaited(_call.switchCamera())
                      : null,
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
    return LayoutBuilder(
      builder: (context, constraints) {
        return SingleChildScrollView(
          padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 16),
          child: ConstrainedBox(
            constraints: BoxConstraints(
              minHeight: (constraints.maxHeight - 32).clamp(0, double.infinity),
            ),
            child: Column(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                CircleAvatar(
                  radius: constraints.maxHeight < 340 ? 36 : 52,
                  backgroundColor: SignTalkColors.primaryBlue,
                  child: Text(
                    initial,
                    style: TextStyle(
                      color: Colors.white,
                      fontSize: constraints.maxHeight < 340 ? 28 : 40,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ),
                const SizedBox(height: 16),
                Text(
                  name,
                  textAlign: TextAlign.center,
                  style: const TextStyle(
                    color: Colors.white,
                    fontSize: 26,
                    fontWeight: FontWeight.w700,
                  ),
                ),
                const SizedBox(height: 8),
                Text(
                  note,
                  textAlign: TextAlign.center,
                  style: const TextStyle(color: Colors.white70, fontSize: 15.5),
                ),
              ],
            ),
          ),
        );
      },
    );
  }
}

class _VideoCallTopBar extends StatelessWidget {
  const _VideoCallTopBar({
    required this.title,
    required this.onClose,
    this.onSafetyTap,
  });

  final String title;
  final VoidCallback onClose;
  final VoidCallback? onSafetyTap;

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
          if (onSafetyTap != null)
            IconButton(
              onPressed: onSafetyTap,
              icon: const Icon(Icons.shield_outlined, color: Colors.white70),
              tooltip: 'Safety, report and block',
            )
          else
            const SizedBox(width: 48),
        ],
      ),
    );
  }
}

class _CallVideoStack extends StatefulWidget {
  const _CallVideoStack({
    required this.call,
    required this.peerName,
    required this.mediaConnected,
    required this.showRemotePlaceholder,
    this.localCaption,
    this.remoteCaption,
  });

  final WebRtcCallService call;
  final String peerName;
  final bool mediaConnected;
  final bool showRemotePlaceholder;
  final String? localCaption;
  final String? remoteCaption;

  @override
  State<_CallVideoStack> createState() => _CallVideoStackState();
}

class _CallVideoStackState extends State<_CallVideoStack> {
  Offset? _pipOffset;

  @override
  Widget build(BuildContext context) {
    final call = widget.call;
    final mediaConnected = widget.mediaConnected;
    final showRemotePlaceholder = widget.showRemotePlaceholder;
    final localCaption = widget.localCaption;
    final remoteCaption = widget.remoteCaption;

    return LayoutBuilder(
      builder: (context, constraints) {
        const pipWidth = 92.0;
        const pipHeight = 124.0;
        final maxX = (constraints.maxWidth - pipWidth - 10).clamp(10.0, 2000.0);
        final maxY = (constraints.maxHeight - pipHeight - 10).clamp(10.0, 2000.0);
        final defaultPos = Offset(maxX, 10);
        final pos = _pipOffset == null
            ? defaultPos
            : Offset(
                _pipOffset!.dx.clamp(10.0, maxX),
                _pipOffset!.dy.clamp(10.0, maxY),
              );

        return Stack(
          fit: StackFit.expand,
          children: [
            ColoredBox(
              color: const Color(0xFF1C1C1E),
              child: (call.remoteRenderer.srcObject != null &&
                      call.remoteCameraEnabled)
                  ? RTCVideoView(
                      call.remoteRenderer,
                      objectFit: RTCVideoViewObjectFit.RTCVideoViewObjectFitCover,
                    )
                  : (showRemotePlaceholder
                        ? Center(
                            child: Padding(
                              padding: const EdgeInsets.all(24),
                              child: Text(
                                !call.remoteCameraEnabled
                                    ? '${widget.peerName} turned off their camera'
                                    : (mediaConnected
                                          ? 'Waiting for ${widget.peerName}’s video…'
                                          : 'Connecting…'),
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
            Positioned(
              left: 10,
              top: 10,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  if (call.qualityBadge != null)
                    DecoratedBox(
                      decoration: BoxDecoration(
                        color: Colors.black.withValues(alpha: 0.65),
                        borderRadius: BorderRadius.circular(999),
                      ),
                      child: Padding(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 10,
                          vertical: 4,
                        ),
                        child: Text(
                          call.qualityBadge!,
                          style: const TextStyle(
                            color: Colors.white,
                            fontSize: 11.5,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ),
                    ),
                  if (call.remoteMicMuted) ...[
                    const SizedBox(height: 6),
                    DecoratedBox(
                      decoration: BoxDecoration(
                        color: Colors.black.withValues(alpha: 0.72),
                        borderRadius: BorderRadius.circular(999),
                      ),
                      child: Padding(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 10,
                          vertical: 5,
                        ),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            const Icon(
                              Icons.mic_off,
                              size: 14,
                              color: Color(0xFFFCA5A5),
                            ),
                            const SizedBox(width: 5),
                            Text(
                              '${widget.peerName} muted',
                              style: const TextStyle(
                                color: Colors.white,
                                fontSize: 12,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ],
                ],
              ),
            ),
            if (call.connectionState == CallConnectionState.failed)
              Center(
                child: Padding(
                  padding: const EdgeInsets.all(24),
                  child: DecoratedBox(
                    decoration: BoxDecoration(
                      color: Colors.black.withValues(alpha: 0.78),
                      borderRadius: BorderRadius.circular(14),
                      border: Border.all(
                        color: Colors.redAccent.withValues(alpha: 0.6),
                      ),
                    ),
                    child: Padding(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 16,
                        vertical: 12,
                      ),
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          const Icon(
                            Icons.error_outline_rounded,
                            color: Color(0xFFFCA5A5),
                            size: 28,
                          ),
                          const SizedBox(height: 8),
                          Text(
                            call.errorMessage ?? 'Video connection failed',
                            textAlign: TextAlign.center,
                            style: const TextStyle(
                              color: Colors.white,
                              fontSize: 13.5,
                              fontWeight: FontWeight.w500,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              )
            else if (!mediaConnected)
              Center(
                child: DecoratedBox(
                  decoration: BoxDecoration(
                    color: Colors.black.withValues(alpha: 0.65),
                    borderRadius: BorderRadius.circular(999),
                  ),
                  child: Padding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 14,
                      vertical: 8,
                    ),
                    child: Text(
                      call.statusMessage ?? 'Connecting remote video…',
                      textAlign: TextAlign.center,
                      style: const TextStyle(
                        color: Colors.white,
                        fontSize: 13,
                        fontWeight: FontWeight.w500,
                      ),
                    ),
                  ),
                ),
              ),
            if (remoteCaption != null)
              Positioned(
                left: 8,
                right: 8,
                bottom: 8,
                child: _GestureCaptionChip(
                  text: remoteCaption,
                  tone: _CaptionTone.remote,
                ),
              ),
            Positioned(
              left: pos.dx,
              top: pos.dy,
              child: Semantics(
                label: 'Self camera preview (drag to reposition)',
                child: GestureDetector(
                  onPanUpdate: (details) {
                    setState(() {
                      _pipOffset = Offset(
                        (pos.dx + details.delta.dx).clamp(10.0, maxX),
                        (pos.dy + details.delta.dy).clamp(10.0, maxY),
                      );
                    });
                  },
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
                        width: pipWidth,
                        height: pipHeight,
                        child: Stack(
                          fit: StackFit.expand,
                          children: [
                            ColoredBox(
                              color: Colors.black54,
                              child: (call.localRenderer.srcObject != null &&
                                      call.hasLocalVideo)
                                  ? RTCVideoView(
                                      call.localRenderer,
                                      mirror: call.cameraFacingFront,
                                    )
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
                                  text: localCaption,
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
              ),
            ),
          ],
        );
      },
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
    final scale = SignTalkScope.preferencesOf(context).textScaleFactor;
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
            fontSize: (compact ? 13.0 : 18.0) * scale,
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
    required this.cameraOn,
    required this.onDark,
    required this.onToggleMic,
    required this.onToggleCamera,
    this.onFlipCamera,
    required this.onEnd,
  });

  final bool enabled;
  final bool micOn;
  final VoidCallback? captionAction;
  final bool sharing;
  final bool cameraOn;
  final bool onDark;
  final VoidCallback onToggleMic;
  final VoidCallback onToggleCamera;
  final VoidCallback? onFlipCamera;
  final VoidCallback onEnd;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 10, horizontal: 12),
      child: Wrap(
        alignment: WrapAlignment.spaceEvenly,
        spacing: 16,
        runSpacing: 10,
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
          if (onFlipCamera != null)
            _RoundBtn(
              icon: Icons.cameraswitch_outlined,
              label: 'Flip',
              onDark: onDark,
              onTap: enabled ? onFlipCamera : null,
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
  const _SpeechStrip({required this.call, required this.peerName});
  final WebRtcCallService call;
  final String peerName;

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
                        text: local ? 'You  ' : '${widget.peerName}  ',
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
