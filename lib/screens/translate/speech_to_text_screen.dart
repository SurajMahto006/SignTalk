import 'dart:async';

import 'package:flutter/material.dart';

import '../../app/sign_talk_scope.dart';
import '../../services/speech/speech_recognition_service.dart';
import '../../services/speech/speech_transcript_controller.dart';
import '../../theme/sign_talk_colors.dart';

class SpeechToTextScreen extends StatefulWidget {
  const SpeechToTextScreen({
    super.key,
    required this.onBack,
    required this.onSendToConversations,
    this.onOpenSettings,
  });

  final VoidCallback onBack;
  final void Function(String text) onSendToConversations;
  final VoidCallback? onOpenSettings;

  @override
  State<SpeechToTextScreen> createState() => _SpeechToTextScreenState();
}

class _SpeechToTextScreenState extends State<SpeechToTextScreen> {
  final _transcript = SpeechTranscriptController();
  final _textController = TextEditingController();
  String _statusMessage = 'Ready to listen';
  bool _isPaused = false;
  bool _isListening = false;
  bool _available = false;
  bool _cameraActive = false;
  String? _cameraError;
  String? _lastError;

  final List<StreamSubscription<dynamic>> _subs = [];
  SpeechRecognitionService? _speech;
  Timer? _captionRestart;

  @override
  void initState() {
    super.initState();
    _textController.addListener(() {
      if (_textController.text != _transcript.text) {
        _transcript.onUserEdited(_textController.text);
      }
    });
    _transcript.addListener(_syncFieldFromTranscript);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) unawaited(_openCameraAndCaptions());
    });
  }

  void _syncFieldFromTranscript() {
    final next = _transcript.text;
    if (_textController.text != next) {
      _textController.text = next;
      _textController.selection = TextSelection.collapsed(offset: next.length);
    }
    if (mounted) setState(() {});
  }

  Future<void> _bindSpeech() async {
    final scope = SignTalkScope.of(context);
    final speech = _speech = scope.speechRecognition;
    speech.setLocale(SignTalkScope.preferencesOf(context).speechLocale);

    _subs
      ..add(speech.statusStream.listen((s) {
        setState(() => _statusMessage = s);
        if (s.startsWith('Listening') && speech.lastPermissionGranted == true) {
          scope.permissionStatus.reportMicrophone(granted: true, detail: 'Speech to Text');
        }
      }))
      ..add(speech.partialTranscriptStream.listen(_transcript.applyPartial))
      ..add(speech.finalTranscriptStream.listen(_transcript.applyFinal))
      ..add(speech.errorStream.listen((e) {
        final network = e.toLowerCase().contains('network') || e.contains('400');
        _lastError = network
            ? 'Captions need Chrome and an internet connection. Your camera can stay on.'
            : e;
        if (!network) _showSnack(_lastError!);
        setState(() {});
      }))
      ..add(speech.listeningStream.listen((listening) {
        setState(() => _isListening = listening);
        _captionRestart?.cancel();
        if (!listening && !_isPaused && _lastError == null) {
          _captionRestart = Timer(const Duration(milliseconds: 500), () {
            if (mounted && !_isListening && _lastError == null && !_isPaused) {
              unawaited(_speech?.startListening());
            }
          });
        }
      }));

    final ok = await speech.initialize();
    if (!mounted) return;
    setState(() {
      _available = ok;
      if (!ok) _statusMessage = 'Speech recognition unavailable';
    });
  }

  Future<void> _openCameraAndCaptions() async {
    await SignTalkScope.of(context).speechRecognition.preferGemini();
    if (!mounted) return;
    await _bindSpeech();
    if (!mounted) return;
    final scope = SignTalkScope.of(context);
    // Camera permission and preview startup must never block the microphone.
    unawaited(_startListening());
    final camera = scope.cameraPreview;
    final started = camera.isActive || await camera.start();
    if (!mounted) {
      if (started) await camera.stop();
      return;
    }
    scope.permissionStatus.reportCamera(
      granted: camera.lastPermissionGranted ?? started,
      detail: started ? 'Speech captions' : camera.lastError,
    );
    setState(() {
      _cameraActive = started;
      _cameraError = started ? null : 'Camera unavailable. You can still use captions.';
    });
  }

  @override
  void deactivate() {
    _captionRestart?.cancel();
    _isPaused = true;
    final preview = SignTalkScope.of(context).cameraPreview;
    unawaited(preview.stop());
    SignTalkScope.of(context).textToSpeech.stop();
    unawaited(_speech?.stopListening());
    super.deactivate();
  }

  @override
  void dispose() {
    for (final sub in _subs) {
      unawaited(sub.cancel());
    }
    _captionRestart?.cancel();
    unawaited(_speech?.stopListening());
    _transcript.removeListener(_syncFieldFromTranscript);
    _transcript.dispose();
    _textController.dispose();
    super.dispose();
  }

  Future<void> _startListening() async {
    SignTalkScope.preferencesOf(context).triggerHapticIfEnabled();
    final scope = SignTalkScope.of(context);
    final speech = scope.speechRecognition;
    if (!_available) {
      _showSnack(_statusMessage);
      return;
    }
    if (_isPaused) {
      _showSnack('Tap Resume before starting again.');
      return;
    }
    _transcript.onListenStarted();
    setState(() => _lastError = null);
    await speech.startListening();
    if (!mounted) return;
  }

  Future<void> _togglePause() async {
    final speech = SignTalkScope.of(context).speechRecognition;
    if (_isPaused || _lastError != null) {
      await speech.preferGemini();
      if (!mounted) return;
      setState(() => _isPaused = false);
      await _startListening();
    } else {
      setState(() => _isPaused = true);
      _captionRestart?.cancel();
      await speech.stopListening();
    }
  }

  void _clearTranscript() {
    SignTalkScope.of(context).speechRecognition.clearSession();
    _transcript.clear();
    _textController.clear();
    setState(() {});
  }

  Future<void> _stopSpeaking() async {
    await SignTalkScope.of(context).textToSpeech.stop();
  }

  void _sendToConversations() {
    final text = _textController.text.trim();
    if (text.isEmpty) {
      _showSnack('Add or dictate text first.');
      return;
    }
    widget.onSendToConversations(text);
    _showSnack('Sent to Conversations — review and send the message there.');
  }

  void _showSnack(String message) {
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(message), behavior: SnackBarBehavior.floating),
    );
  }

  @override
  Widget build(BuildContext context) {
    final tts = SignTalkScope.of(context).textToSpeech;
    final captionsEnabled = SignTalkScope.preferencesOf(context).captionsEnabled;
    final statusText = _isPaused ? 'Paused' : (_lastError ?? _statusMessage);

    return ListenableBuilder(
      listenable: tts,
      builder: (context, _) {
        return LayoutBuilder(
          builder: (context, constraints) {
            final shortViewport = constraints.maxHeight < 500;
            final cameraWidget = Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16),
              child: _TalkingCamera(
                cameraActive: _cameraActive,
                viewType: SignTalkScope.of(context).cameraPreview.viewType,
                errorMessage: _cameraError,
                caption: !captionsEnabled
                    ? 'Captions hidden in Settings'
                    : (_textController.text.trim().isEmpty
                          ? statusText
                          : _textController.text),
              ),
            );
            final controlsWidget = Padding(
              padding: const EdgeInsets.fromLTRB(16, 10, 16, 12),
              child: Column(
                children: [
                  Text(statusText, textAlign: TextAlign.center),
                  const Text(
                    'Speech may be processed online.',
                    textAlign: TextAlign.center,
                  ),
                  const SizedBox(height: 6),
                  Row(
                    children: [
                      Expanded(
                        child: OutlinedButton(
                          onPressed: () => unawaited(_togglePause()),
                          style: OutlinedButton.styleFrom(
                            minimumSize: const Size(0, 44),
                          ),
                          child: Text(
                            _lastError != null && !_isPaused
                                ? 'Retry captions'
                                : _isPaused
                                    ? 'Resume captions'
                                    : 'Pause captions',
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: OutlinedButton(
                          onPressed: _clearTranscript,
                          style: OutlinedButton.styleFrom(
                            minimumSize: const Size(0, 44),
                          ),
                          child: const Text('Clear'),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 8),
                  FilledButton(
                    onPressed: _sendToConversations,
                    style: FilledButton.styleFrom(
                      minimumSize: const Size.fromHeight(46),
                    ),
                    child: const Text('Send to Conversations'),
                  ),
                  if (tts.isSpeaking)
                    TextButton(
                      onPressed: () => unawaited(_stopSpeaking()),
                      child: const Text('Stop speaking'),
                    ),
                ],
              ),
            );

            if (shortViewport) {
              return ListView(
                children: [
                  Padding(
                    padding: const EdgeInsets.fromLTRB(16, 4, 16, 8),
                    child: _ScreenHeader(
                      onBack: widget.onBack,
                      onSettings: widget.onOpenSettings ??
                          () => _showSnack(
                            'Open the Settings tab for speech preferences.',
                          ),
                    ),
                  ),
                  SizedBox(height: 220, child: cameraWidget),
                  controlsWidget,
                ],
              );
            }

            return Column(
              children: [
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 4, 16, 8),
                  child: _ScreenHeader(
                    onBack: widget.onBack,
                    onSettings: widget.onOpenSettings ??
                        () => _showSnack(
                          'Open the Settings tab for speech preferences.',
                        ),
                  ),
                ),
                Expanded(child: cameraWidget),
                controlsWidget,
              ],
            );
          },
        );
      },
    );
  }
}

class _ScreenHeader extends StatelessWidget {
  const _ScreenHeader({required this.onBack, required this.onSettings});

  final VoidCallback onBack;
  final VoidCallback onSettings;

  @override
  Widget build(BuildContext context) {
    return Row(
      children: [
        Material(
          color: Colors.transparent,
          child: InkWell(
            onTap: onBack,
            borderRadius: BorderRadius.circular(24),
            child: const SizedBox(
              width: 48,
              height: 48,
              child: Icon(Icons.arrow_back_ios_new, size: 20, color: SignTalkColors.primaryText),
            ),
          ),
        ),
        const Expanded(
          child: Text(
            'Speech to Text',
            textAlign: TextAlign.center,
            style: TextStyle(fontSize: 18, fontWeight: FontWeight.w700, color: SignTalkColors.primaryText),
          ),
        ),
        Material(
          color: Colors.transparent,
          child: InkWell(
            onTap: onSettings,
            borderRadius: BorderRadius.circular(24),
            child: const SizedBox(
              width: 48,
              height: 48,
              child: Icon(Icons.settings_outlined, size: 22, color: SignTalkColors.primaryText),
            ),
          ),
        ),
      ],
    );
  }
}

class _TalkingCamera extends StatelessWidget {
  const _TalkingCamera({
    required this.cameraActive,
    required this.viewType,
    required this.caption,
    this.errorMessage,
  });

  final bool cameraActive;
  final String? viewType;
  final String caption;
  final String? errorMessage;

  @override
  Widget build(BuildContext context) {
    return ClipRRect(
      borderRadius: BorderRadius.circular(22),
      child: Stack(
        fit: StackFit.expand,
        children: [
          if (cameraActive && viewType != null)
            HtmlElementView(viewType: viewType!)
          else
            ColoredBox(
              color: const Color(0xFF1C1C1E),
              child: Center(
                child: Padding(
                  padding: const EdgeInsets.all(24),
                  child: Text(
                    errorMessage ?? 'Opening your camera…',
                    textAlign: TextAlign.center,
                    style: const TextStyle(color: Colors.white, fontWeight: FontWeight.w600),
                  ),
                ),
              ),
            ),
          Positioned(
            left: 12,
            right: 12,
            bottom: 12,
            child: DecoratedBox(
              decoration: BoxDecoration(
                color: Colors.black.withValues(alpha: 0.72),
                borderRadius: BorderRadius.circular(14),
              ),
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
                child: Text(
                  caption,
                  maxLines: 5,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    color: Colors.white,
                    fontSize: 18,
                    height: 1.3,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}
