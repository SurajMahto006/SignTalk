import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../../app/sign_talk_scope.dart';
import '../../services/auth/auth_service.dart';
import '../../services/communication/chat_time.dart';
import '../../services/contacts/contact_item.dart';
import '../../services/isl/include_gloss_phrases.dart';
import '../../services/isl/text_to_sign_reference.dart';
import '../../services/speech/speech_recognition_service.dart';
import '../../services/speech/text_to_speech_service.dart';
import '../../services/webrtc/call_presence.dart';
import '../../theme/sign_talk_colors.dart';

enum ChatMessageKind { typed, recognizedSign, spoken }

class ChatMessage {
  ChatMessage({
    required this.kind,
    required this.body,
    required this.timeLabel,
    this.fromMe = true,
    this.showDelivered = false,
  });

  final ChatMessageKind kind;
  final String body;
  final String timeLabel;
  final bool fromMe;
  final bool showDelivered;
}

class ConversationsScreen extends StatefulWidget {
  const ConversationsScreen({
    super.key,
    required this.contactName,
    required this.onOpenVideoCall,
    required this.onBack,
    required this.presence,
    this.onOpenAudioCall,
    this.onOpenSignToText,
    this.showBackButton = true,
  });

  final String contactName;
  final VoidCallback onOpenVideoCall;
  final VoidCallback? onOpenAudioCall;
  final VoidCallback onBack;
  final CallPresence presence;
  final VoidCallback? onOpenSignToText;
  final bool showBackButton;

  @override
  State<ConversationsScreen> createState() => _ConversationsScreenState();
}

class _ConversationsScreenState extends State<ConversationsScreen> {
  static const _primaryBlue = Color(0xFF087BEA);
  static const _chatBg = Color(0xFFF5F6F8);
  static const _sentBubble = Color(0xFFDCECFF);
  static const _receivedBubble = Color(0xFFFFFFFF);
  static const _onlineGreen = Color(0xFF16A34A);

  final _inputController = TextEditingController();
  final _scrollController = ScrollController();

  bool _dictating = false;
  bool _showEmojiBar = false;
  bool _showSignBar = false;
  String _speechStatus = '';
  String _dictationBase = '';
  bool _dictationEdited = false;
  bool _pendingRecognizedSign = false;
  bool _pendingSpoken = false;
  bool _speakAfterSend = false;
  bool _loadedSpeakPreference = false;
  String? _translateHint;
  final List<StreamSubscription<dynamic>> _speechSubs = [];
  SpeechRecognitionService? _speechRecognition;

  String get _ownerId =>
      SignTalkScope.of(context).authService.currentUser?.userId ??
      AuthService.demoUserId;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _speechRecognition ??= SignTalkScope.of(context).speechRecognition;
    if (!_loadedSpeakPreference) {
      _speakAfterSend = SignTalkScope.preferencesOf(context)
          .spokenOutputEnabled;
      _loadedSpeakPreference = true;
    }
  }

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _bindSpeechForComposer();
      _applyDraftFromScope();
    });
  }

  void _applyDraftFromScope() {
    final draft = SignTalkScope.of(context).conversationDraft.consume();
    if (draft == null) return;
    _inputController.text = draft.text;
    _pendingRecognizedSign = draft.asRecognizedSign;
    _pendingSpoken = draft.asSpoken;
    setState(() {});
  }

  void _bindSpeechForComposer() {
    final speech = SignTalkScope.of(context).speechRecognition;
    _speechSubs
      ..add(
        speech.statusStream.listen((status) {
          if (mounted && _dictating) {
            setState(() => _speechStatus = status);
          }
        }),
      )
      ..add(
        speech.partialTranscriptStream.listen((text) {
          if (!_dictating || _dictationEdited) return;
          setState(() {
            _inputController.text = [
              _dictationBase,
              text.trim(),
            ].where((part) => part.isNotEmpty).join(' ');
            _inputController.selection = TextSelection.collapsed(
              offset: _inputController.text.length,
            );
          });
        }),
      )
      ..add(
        speech.finalTranscriptStream.listen((text) {
          if (text.trim().isEmpty || _dictationEdited) return;
          setState(() {
            _pendingSpoken = true;
            _dictationBase = [
              _dictationBase,
              text.trim(),
            ].where((part) => part.isNotEmpty).join(' ');
            _inputController.text = _dictationBase;
            _inputController.selection = TextSelection.collapsed(
              offset: _inputController.text.length,
            );
          });
        }),
      )
      ..add(
        speech.errorStream.listen((e) {
          if (_dictating) {
            _showSnack(e);
            setState(() {
              _dictating = false;
              _speechStatus = '';
            });
          }
        }),
      )
      ..add(
        speech.listeningStream.listen((listening) {
          if (!listening && _dictating) {
            setState(() {
              _dictating = false;
              _speechStatus = '';
            });
          }
        }),
      );
  }

  @override
  void dispose() {
    for (final sub in _speechSubs) {
      unawaited(sub.cancel());
    }
    final speech = _speechRecognition;
    if (speech != null) {
      unawaited(speech.stopListening());
    }
    _inputController.dispose();
    _scrollController.dispose();
    super.dispose();
  }

  void _scrollToBottom() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!_scrollController.hasClients) return;
      _scrollController.animateTo(
        _scrollController.position.maxScrollExtent,
        duration: const Duration(milliseconds: 220),
        curve: Curves.easeOut,
      );
    });
  }

  Future<void> _sendMessage() async {
    final scope = SignTalkScope.of(context);
    final text = _inputController.text.trim();
    if (text.isEmpty) {
      _showSnack('Type a message first, or tap Mic / Sign to compose.');
      return;
    }

    if (_dictating) {
      await scope.speechRecognition.stopListening();
      if (!mounted) return;
      setState(() {
        _dictating = false;
        _speechStatus = '';
      });
    }

    final contactsService = scope.contactsService;
    final cloudBound = contactsService != null && contactsService.isCloudBound;
    final targetContact = contactsService?.contactByIdentifier(
      widget.contactName,
    );
    if (cloudBound && targetContact == null) {
      _showSnack('Accept the connection request before messaging this user.');
      return;
    }

    final kind = _pendingRecognizedSign
        ? ChatMessageKind.recognizedSign
        : (_pendingSpoken ? ChatMessageKind.spoken : ChatMessageKind.typed);

    _pendingRecognizedSign = false;
    _pendingSpoken = false;

    final ownerId = _ownerId;
    setState(() {
      _inputController.clear();
      _translateHint = null;
      _showEmojiBar = false;
      _showSignBar = false;
    });

    final me = scope.authService.currentUser;
    if (cloudBound && targetContact != null) {
      final ok = await scope.conversations.sendSharedMessage(
        ownerId: ownerId,
        peerUserId: targetContact.username,
        peerAuthUid: targetContact.authUid,
        kind: kind.name,
        body: text,
        createdAt: DateTime.now(),
      );
      if (mounted && !ok) {
        _showSnack('Message saved locally — check your internet connection.');
      }
    } else {
      final targetPeerId = targetContact?.username ?? widget.contactName;
      await scope.conversations.append(
        ownerId: ownerId,
        contactName: widget.contactName,
        kind: kind.name,
        body: text,
        createdAt: DateTime.now(),
        fromMe: true,
      );
      final sent = await widget.presence.sendChat(
        toUserId: targetPeerId,
        fromName: (me?.name.trim().isNotEmpty ?? false)
            ? me!.name.trim()
            : (me?.userId ?? 'Someone'),
        body: text,
      );
      if (mounted && !sent.delivered && sent.queued) {
        _showSnack('${widget.contactName} will see this when they open SignTalk.');
      }
    }

    await scope.activityLogs.addChat(
      ownerId: ownerId,
      contactName: targetContact?.username ?? widget.contactName,
      preview: text,
    );
    _scrollToBottom();
    if (!mounted) return;
    SignTalkScope.preferencesOf(context).triggerHapticIfEnabled();

    if (_speakAfterSend) {
      await _speakMessage(text);
    }
  }

  Future<void> _toggleMicDictation() async {
    final scope = SignTalkScope.of(context);
    final speech = scope.speechRecognition;
    if (_dictating) {
      await speech.stopListening();
      if (!mounted) return;
      setState(() {
        _dictating = false;
        _speechStatus = '';
      });
      return;
    }

    await speech.preferGemini();
    if (!mounted) return;
    final ok = await speech.initialize();
    if (!ok) {
      _showSnack('Speech recognition is unavailable in this browser.');
      return;
    }
    setState(() {
      _showEmojiBar = false;
      _showSignBar = false;
      _dictationBase = _inputController.text.trim();
      _dictationEdited = false;
      _pendingSpoken = true;
      _dictating = true;
      _speechStatus = 'Listening… speak, review text, then tap Send';
    });
    await speech.startListening();
    final granted = speech.lastPermissionGranted;
    if (granted != null) {
      scope.permissionStatus.reportMicrophone(
        granted: granted,
        detail: granted
            ? 'Used in Conversations dictation'
            : 'Denied in browser',
      );
    }
  }

  void _toggleSignInputBar() {
    setState(() {
      _showSignBar = !_showSignBar;
      _showEmojiBar = false;
      _translateHint = _showSignBar
          ? TextToSignReference.hintForText(_inputController.text)
          : null;
    });
  }

  void _insertTextAtCursor(String snippet, {bool markAsSign = false}) {
    final current = _inputController.text;
    final next = current.trim().isEmpty
        ? snippet
        : '${current.trimRight()} $snippet';
    setState(() {
      _inputController.text = next;
      _inputController.selection = TextSelection.collapsed(offset: next.length);
      if (markAsSign) _pendingRecognizedSign = true;
      if (_showSignBar) {
        _translateHint = TextToSignReference.hintForText(next);
      }
    });
  }

  Future<void> _speakMessage(String body) async {
    final prefs = SignTalkScope.preferencesOf(context);
    final tts = SignTalkScope.of(context).textToSpeech;
    if (!prefs.spokenOutputEnabled) {
      _showSnack('Spoken output is off in Settings.');
      return;
    }
    await tts.setLanguage(prefs.speechLocale);
    final outcome = await tts.speak(body, enabled: prefs.spokenOutputEnabled);
    if (outcome == SpeakOutcome.failed || outcome == SpeakOutcome.unavailable) {
      _showSnack('Could not speak this message.');
    }
  }

  String _formatTime(DateTime time) {
    final hour = time.hour > 12
        ? time.hour - 12
        : (time.hour == 0 ? 12 : time.hour);
    final minute = time.minute.toString().padLeft(2, '0');
    final suffix = time.hour >= 12 ? 'PM' : 'AM';
    return '$hour:$minute $suffix';
  }

  void _showSnack(String message) {
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(message), behavior: SnackBarBehavior.floating),
    );
  }

  void _showContactInfoSheet(ContactItem? contact) {
    final displayName = contact?.name ?? widget.contactName;
    final handle = contact?.displayHandle ??
        '@${widget.contactName.toLowerCase().replaceAll(RegExp(r'\s+'), '_')}';
    final isCloud = SignTalkScope.of(context).contactsService?.isCloudBound == true;
    final isOnline = contact != null ? contact.isPresenceOnline() : !isCloud;
    final statusText = contact != null
        ? contact.presenceLabel()
        : (isCloud ? 'Offline' : 'Local Demo Contact');
    final hasPhoto = contact != null && contact.photoUrl.trim().isNotEmpty;

    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
      ),
      builder: (ctx) => SafeArea(
        child: ConstrainedBox(
          constraints: BoxConstraints(
            maxHeight: MediaQuery.sizeOf(ctx).height * 0.85,
          ),
          child: SingleChildScrollView(
            padding: const EdgeInsets.fromLTRB(20, 14, 20, 24),
            child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Container(
                width: 36,
                height: 4,
                margin: const EdgeInsets.only(bottom: 16),
                decoration: BoxDecoration(
                  color: SignTalkColors.border,
                  borderRadius: BorderRadius.circular(2),
                ),
              ),
              CircleAvatar(
                radius: 34,
                backgroundColor: _primaryBlue,
                foregroundImage:
                    hasPhoto ? NetworkImage(contact.photoUrl) : null,
                child: Text(
                  displayName.trim().isEmpty
                      ? '?'
                      : displayName.trim()[0].toUpperCase(),
                  style: const TextStyle(
                    color: Colors.white,
                    fontSize: 24,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
              const SizedBox(height: 12),
              Text(
                displayName,
                style: const TextStyle(
                  fontSize: 19,
                  fontWeight: FontWeight.w800,
                  color: SignTalkColors.primaryText,
                ),
              ),
              const SizedBox(height: 4),
              Text(
                handle,
                style: const TextStyle(
                  fontSize: 14,
                  fontWeight: FontWeight.w600,
                  color: _primaryBlue,
                ),
              ),
              if (contact != null && contact.role.trim().isNotEmpty) ...[
                const SizedBox(height: 4),
                Text(
                  contact.role,
                  style: const TextStyle(
                    fontSize: 13,
                    color: SignTalkColors.secondaryText,
                  ),
                ),
              ],
              const SizedBox(height: 8),
              Row(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  if (isOnline) ...[
                    Container(
                      width: 8,
                      height: 8,
                      decoration: const BoxDecoration(
                        color: _onlineGreen,
                        shape: BoxShape.circle,
                      ),
                    ),
                    const SizedBox(width: 6),
                  ],
                  Text(
                    statusText,
                    style: TextStyle(
                      fontSize: 13,
                      fontWeight: isOnline ? FontWeight.w600 : FontWeight.w500,
                      color: isOnline
                          ? _onlineGreen
                          : SignTalkColors.secondaryText,
                    ),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    ),
    );
  }

  void _showMoreOptions(ContactItem? contact) {
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
      ),
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setModalState) => SafeArea(
          child: ConstrainedBox(
            constraints: BoxConstraints(
              maxHeight: MediaQuery.sizeOf(ctx).height * 0.85,
            ),
            child: SingleChildScrollView(
              padding: const EdgeInsets.symmetric(vertical: 12),
              child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Container(
                  width: 36,
                  height: 4,
                  margin: const EdgeInsets.only(bottom: 8),
                  decoration: BoxDecoration(
                    color: SignTalkColors.border,
                    borderRadius: BorderRadius.circular(2),
                  ),
                ),
                ListTile(
                  leading: const Icon(
                    Icons.person_outline_rounded,
                    color: _primaryBlue,
                  ),
                  title: const Text('Contact info'),
                  subtitle: const Text('View @username and presence'),
                  onTap: () {
                    Navigator.pop(ctx);
                    _showContactInfoSheet(contact);
                  },
                ),
                SwitchListTile(
                  secondary: const Icon(
                    Icons.volume_up_outlined,
                    color: _primaryBlue,
                  ),
                  title: const Text('Speak aloud after send'),
                  subtitle: const Text('Read sent messages using text-to-speech'),
                  activeThumbColor: _primaryBlue,
                  value: _speakAfterSend,
                  onChanged: (v) {
                    setModalState(() {});
                    setState(() => _speakAfterSend = v);
                    unawaited(
                      SignTalkScope.preferencesOf(
                        context,
                      ).setSpokenOutputEnabled(v),
                    );
                  },
                ),
                ListTile(
                  leading: const Icon(
                    Icons.waving_hand_outlined,
                    color: _primaryBlue,
                  ),
                  title: const Text('Insert quick greeting'),
                  subtitle: const Text(
                    'Add "Hello! I am using SignTalk." to composer',
                  ),
                  onTap: () {
                    Navigator.pop(ctx);
                    setState(() {
                      _inputController.text =
                          'Hello! I am using SignTalk to communicate.';
                    });
                    _showSnack('Greeting inserted into composer.');
                  },
                ),
                ListTile(
                  leading: const Icon(
                    Icons.delete_outline,
                    color: SignTalkColors.callRed,
                  ),
                  title: const Text('Clear conversation messages'),
                  onTap: () async {
                    Navigator.pop(ctx);
                    final store = SignTalkScope.of(context).conversations;
                    final ownerId = _ownerId;
                    if (store
                        .messagesFor(
                          ownerId: ownerId,
                          contactName: widget.contactName,
                        )
                        .isEmpty) {
                      _showSnack('No messages to clear.');
                      return;
                    }
                    try {
                      await store.clearMessages(
                        ownerId: ownerId,
                        contactName: widget.contactName,
                      );
                    } catch (_) {
                      if (mounted) {
                        _showSnack(
                          'Cleared on this device. Cloud deletion failed.',
                        );
                      }
                      return;
                    }
                    if (!mounted) return;
                    setState(() => _translateHint = null);
                    _showSnack('Conversation cleared.');
                  },
                ),
              ],
            ),
          ),
        ),
      ),
    ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final contactsService = SignTalkScope.of(context).contactsService;
    final currentContact = contactsService?.contactByIdentifier(
      widget.contactName,
    );
    final lockedUntilAccepted =
        contactsService != null &&
        contactsService.isCloudBound &&
        currentContact == null;

    return ColoredBox(
      color: _chatBg,
      child: Column(
        children: [
          _ConversationsHeader(
            contactName: widget.contactName,
            showBackButton: widget.showBackButton,
            onBack: widget.onBack,
            onTapProfile: (contact) => _showContactInfoSheet(contact),
            onAudioCall: widget.onOpenAudioCall,
            onVideoCall: widget.onOpenVideoCall,
            onMore: (contact) => _showMoreOptions(contact),
          ),
          const Divider(height: 1, color: SignTalkColors.border),
          Expanded(
            child: ListenableBuilder(
              listenable: SignTalkScope.of(context).conversations,
              builder: (context, _) {
                final messages = SignTalkScope.of(context).conversations
                    .messagesFor(
                      ownerId: _ownerId,
                      contactName: widget.contactName,
                    );
                if (messages.isEmpty) {
                  return _EmptyConversation(
                    contactName: currentContact?.name ?? widget.contactName,
                    isOnline: currentContact?.isPresenceOnline() ?? false,
                    presenceLabel: currentContact?.presenceLabel(),
                    onVideoCall: widget.onOpenVideoCall,
                    onSayHello: lockedUntilAccepted
                        ? null
                        : () {
                            _inputController.text =
                                'Hello! I am using SignTalk to communicate.';
                            unawaited(_sendMessage());
                          },
                  );
                }

                return LayoutBuilder(
                  builder: (context, listConstraints) {
                    final maxBubbleWidth = math.min(
                      listConstraints.maxWidth * 0.78,
                      560.0,
                    );
                    return ListView.builder(
                      controller: _scrollController,
                      padding: const EdgeInsets.fromLTRB(12, 12, 12, 12),
                      itemCount: messages.length,
                      itemBuilder: (context, index) {
                        final saved = messages[index];
                        final date = saved.createdAt.toLocal();
                        final prev = index > 0 ? messages[index - 1] : null;
                        final prevDate = prev?.createdAt.toLocal();
                        final firstOfDay =
                            prevDate == null ||
                            !DateUtils.isSameDay(prevDate, date);
                        final groupedWithPrev =
                            !firstOfDay &&
                            prev != null &&
                            prev.fromMe == saved.fromMe;
                        final kind = ChatMessageKind.values.firstWhere(
                          (k) => k.name == saved.kind,
                          orElse: () => ChatMessageKind.typed,
                        );
                        return Column(
                          children: [
                            if (firstOfDay)
                              Padding(
                                padding: const EdgeInsets.symmetric(
                                  vertical: 10,
                                ),
                                child: _DatePill(
                                  label: chatDayLabel(date, DateTime.now()),
                                ),
                              ),
                            Padding(
                              padding: EdgeInsets.only(
                                top: firstOfDay ? 0 : (groupedWithPrev ? 3 : 10),
                              ),
                              child: _ChatBubble(
                                maxWidth: maxBubbleWidth,
                                message: ChatMessage(
                                  body: saved.body,
                                  kind: kind,
                                  timeLabel: _formatTime(date),
                                  fromMe: saved.fromMe,
                                  showDelivered:
                                      saved.fromMe && saved.cloudId != null,
                                ),
                                onSpeak: () =>
                                    unawaited(_speakMessage(saved.body)),
                              ),
                            ),
                          ],
                        );
                      },
                    );
                  },
                );
              },
            ),
          ),
          if (lockedUntilAccepted)
            Container(
              width: double.infinity,
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
              color: const Color(0xFFFFFBEB),
              child: const Text(
                'Messaging is unlocked once both users accept the connection request.',
                textAlign: TextAlign.center,
                style: TextStyle(
                  fontSize: 13,
                  fontWeight: FontWeight.w600,
                  color: Color(0xFF92400E),
                ),
              ),
            )
          else ...[
            if (_dictating && _speechStatus.isNotEmpty)
              _ComposerStatusStrip(
                icon: Icons.mic,
                color: SignTalkColors.callRed,
                text: '$_speechStatus • Review before sending',
                onClose: () => unawaited(_toggleMicDictation()),
              ),
            if (_showSignBar)
              _SignQuickStrip(
                hint: _translateHint,
                onInsertSignPhrase: (phrase) =>
                    _insertTextAtCursor(phrase, markAsSign: true),
                onOpenCameraSign: widget.onOpenSignToText,
                onClose: _toggleSignInputBar,
              ),
            if (_showEmojiBar)
              _EmojiQuickStrip(
                onSelect: (emoji) => _insertTextAtCursor(emoji),
              ),
            _CompactComposer(
              controller: _inputController,
              dictating: _dictating,
              showEmoji: _showEmojiBar,
              showSign: _showSignBar,
              onTextChanged: (v) => setState(() {
                if (_dictating) _dictationEdited = true;
                if (_showSignBar) {
                  _translateHint = TextToSignReference.hintForText(v);
                }
              }),
              onToggleEmoji: () => setState(() {
                _showEmojiBar = !_showEmojiBar;
                if (_showEmojiBar) _showSignBar = false;
              }),
              onToggleSign: _toggleSignInputBar,
              onToggleMic: () => unawaited(_toggleMicDictation()),
              onSend: () => unawaited(_sendMessage()),
            ),
          ],
        ],
      ),
    );
  }
}

class _ConversationsHeader extends StatelessWidget {
  const _ConversationsHeader({
    required this.contactName,
    required this.showBackButton,
    required this.onBack,
    required this.onTapProfile,
    required this.onAudioCall,
    required this.onVideoCall,
    required this.onMore,
  });

  final String contactName;
  final bool showBackButton;
  final VoidCallback onBack;
  final ValueChanged<ContactItem?> onTapProfile;
  final VoidCallback? onAudioCall;
  final VoidCallback onVideoCall;
  final ValueChanged<ContactItem?> onMore;

  @override
  Widget build(BuildContext context) {
    final contactsService = SignTalkScope.of(context).contactsService;
    if (contactsService == null) {
      return _buildHeaderContent(context, null);
    }
    return ListenableBuilder(
      listenable: contactsService,
      builder: (context, _) => _buildHeaderContent(
        context,
        contactsService.contactByIdentifier(contactName),
      ),
    );
  }

  Widget _buildHeaderContent(BuildContext context, ContactItem? contact) {
    final displayTitle = contact?.name ?? contactName;
    final isCloud =
        SignTalkScope.of(context).contactsService?.isCloudBound == true;
    final isOnline = contact != null ? contact.isPresenceOnline() : !isCloud;
    final statusLabel = contact != null
        ? contact.presenceLabel()
        : (isCloud ? 'Offline' : 'Offline Demo');

    return Material(
      color: Colors.white,
      child: Padding(
        padding: EdgeInsets.fromLTRB(showBackButton ? 4 : 14, 6, 6, 6),
        child: Row(
          children: [
            if (showBackButton)
              IconButton(
                icon: const Icon(
                  Icons.arrow_back_ios_new_rounded,
                  size: 20,
                  color: SignTalkColors.primaryText,
                ),
                tooltip: 'Back to chats',
                constraints: const BoxConstraints(minWidth: 48, minHeight: 48),
                onPressed: onBack,
              ),
            Expanded(
              child: InkWell(
                onTap: () => onTapProfile(contact),
                borderRadius: BorderRadius.circular(10),
                child: Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 4,
                    vertical: 4,
                  ),
                  child: Row(
                    children: [
                      _ContactAvatar(
                        name: displayTitle,
                        photoUrl: contact?.photoUrl ?? '',
                        isOnline: isOnline,
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Text(
                              displayTitle,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: const TextStyle(
                                fontSize: 16.5,
                                fontWeight: FontWeight.w700,
                                color: SignTalkColors.primaryText,
                              ),
                            ),
                            const SizedBox(height: 1),
                            Row(
                              children: [
                                if (isOnline) ...[
                                  Container(
                                    width: 7,
                                    height: 7,
                                    decoration: const BoxDecoration(
                                      color: _ConversationsScreenState._onlineGreen,
                                      shape: BoxShape.circle,
                                    ),
                                  ),
                                  const SizedBox(width: 5),
                                ],
                                Expanded(
                                  child: Text(
                                    statusLabel,
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: TextStyle(
                                      fontSize: 12,
                                      fontWeight: isOnline
                                          ? FontWeight.w600
                                          : FontWeight.w400,
                                      color: isOnline
                                          ? _ConversationsScreenState._onlineGreen
                                          : SignTalkColors.secondaryText,
                                    ),
                                  ),
                                ),
                              ],
                            ),
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
            if (onAudioCall != null)
              IconButton(
                icon: const Icon(
                  Icons.call_outlined,
                  color: SignTalkColors.primaryText,
                  size: 21,
                ),
                tooltip: 'Audio call $displayTitle',
                constraints: const BoxConstraints(minWidth: 48, minHeight: 48),
                onPressed: onAudioCall,
              ),
            IconButton(
              icon: const Icon(
                Icons.videocam_outlined,
                color: _ConversationsScreenState._primaryBlue,
                size: 24,
              ),
              tooltip: 'Video call $displayTitle',
              constraints: const BoxConstraints(minWidth: 48, minHeight: 48),
              onPressed: onVideoCall,
            ),
            IconButton(
              icon: const Icon(
                Icons.more_vert_rounded,
                color: SignTalkColors.secondaryText,
                size: 22,
              ),
              tooltip: 'Conversation options',
              constraints: const BoxConstraints(minWidth: 48, minHeight: 48),
              onPressed: () => onMore(contact),
            ),
          ],
        ),
      ),
    );
  }
}

class _ContactAvatar extends StatelessWidget {
  const _ContactAvatar({
    required this.name,
    this.photoUrl = '',
    this.isOnline = false,
  });

  final String name;
  final String photoUrl;
  final bool isOnline;

  @override
  Widget build(BuildContext context) {
    final initials = name
        .trim()
        .split(RegExp(r'\s+'))
        .where((word) => word.isNotEmpty)
        .take(2)
        .map((word) => word[0].toUpperCase())
        .join();
    final hasPhoto = photoUrl.trim().isNotEmpty;
    return Stack(
      clipBehavior: Clip.none,
      children: [
        CircleAvatar(
          radius: 20,
          backgroundColor: _ConversationsScreenState._primaryBlue,
          foregroundImage: hasPhoto ? NetworkImage(photoUrl) : null,
          child: Text(
            initials.isEmpty ? '?' : initials,
            style: const TextStyle(
              color: Colors.white,
              fontSize: 14,
              fontWeight: FontWeight.w700,
            ),
          ),
        ),
        if (isOnline)
          Positioned(
            right: -1,
            bottom: -1,
            child: Container(
              width: 11,
              height: 11,
              decoration: BoxDecoration(
                color: _ConversationsScreenState._onlineGreen,
                shape: BoxShape.circle,
                border: Border.all(color: Colors.white, width: 2),
              ),
            ),
          ),
      ],
    );
  }
}

class _DatePill extends StatelessWidget {
  const _DatePill({required this.label});

  final String label;

  @override
  Widget build(BuildContext context) {
    return DecoratedBox(
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(999),
        border: Border.all(color: SignTalkColors.border),
      ),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 5),
        child: Text(
          label,
          style: const TextStyle(
            fontSize: 12,
            fontWeight: FontWeight.w500,
            color: SignTalkColors.secondaryText,
          ),
        ),
      ),
    );
  }
}

class _ChatBubble extends StatelessWidget {
  const _ChatBubble({
    required this.message,
    required this.maxWidth,
    required this.onSpeak,
  });

  final ChatMessage message;
  final double maxWidth;
  final VoidCallback onSpeak;

  @override
  Widget build(BuildContext context) {
    final fromMe = message.fromMe;
    final bgColor = fromMe
        ? _ConversationsScreenState._sentBubble
        : _ConversationsScreenState._receivedBubble;
    final borderColor = fromMe
        ? const Color(0xFFC5DCFB)
        : SignTalkColors.border;

    final radius = BorderRadius.only(
      topLeft: const Radius.circular(14),
      topRight: const Radius.circular(14),
      bottomLeft: Radius.circular(fromMe ? 14 : 4),
      bottomRight: Radius.circular(fromMe ? 4 : 14),
    );

    final showSourceBadge = message.kind != ChatMessageKind.typed;
    final sourceIcon = message.kind == ChatMessageKind.recognizedSign
        ? Icons.back_hand_outlined
        : Icons.mic_none_outlined;
    final sourceLabel = message.kind == ChatMessageKind.recognizedSign
        ? 'Signed'
        : 'Spoken';

    return Align(
      alignment: fromMe ? Alignment.centerRight : Alignment.centerLeft,
      child: ConstrainedBox(
        constraints: BoxConstraints(maxWidth: maxWidth, minWidth: 88),
        child: DecoratedBox(
          decoration: BoxDecoration(
            color: bgColor,
            borderRadius: radius,
            border: Border.all(color: borderColor, width: 0.8),
          ),
          child: Padding(
            padding: const EdgeInsets.fromLTRB(12, 8, 10, 6),
            child: IntrinsicWidth(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                mainAxisSize: MainAxisSize.min,
                children: [
                  if (showSourceBadge) ...[
                    Align(
                      alignment: Alignment.centerLeft,
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(
                            sourceIcon,
                            size: 13,
                            color: _ConversationsScreenState._primaryBlue,
                          ),
                          const SizedBox(width: 4),
                          Text(
                            sourceLabel,
                            style: const TextStyle(
                              fontSize: 11.5,
                              fontWeight: FontWeight.w600,
                              color: _ConversationsScreenState._primaryBlue,
                            ),
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(height: 4),
                  ],
                  Align(
                    alignment: Alignment.centerLeft,
                    child: Text(
                      message.body,
                      softWrap: true,
                      style: const TextStyle(
                        fontSize: 15.5,
                        height: 1.38,
                        color: SignTalkColors.primaryText,
                      ),
                    ),
                  ),
                  const SizedBox(height: 4),
                  Align(
                    alignment: Alignment.centerRight,
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Semantics(
                          button: true,
                          label: 'Speak message',
                          child: InkWell(
                            onTap: onSpeak,
                            borderRadius: BorderRadius.circular(12),
                            child: const Tooltip(
                              message: 'Speak message',
                              child: Padding(
                                padding: EdgeInsets.symmetric(
                                  horizontal: 4,
                                  vertical: 2,
                                ),
                                child: Icon(
                                  Icons.volume_up_outlined,
                                  size: 16,
                                  color: SignTalkColors.secondaryText,
                                ),
                              ),
                            ),
                          ),
                        ),
                        const SizedBox(width: 6),
                        Text(
                          message.timeLabel,
                          style: const TextStyle(
                            fontSize: 11.5,
                            color: SignTalkColors.secondaryText,
                          ),
                        ),
                        if (fromMe && message.showDelivered) ...[
                          const SizedBox(width: 4),
                          const Icon(
                            Icons.done_rounded,
                            size: 15,
                            color: _ConversationsScreenState._primaryBlue,
                          ),
                        ],
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _CompactComposer extends StatelessWidget {
  const _CompactComposer({
    required this.controller,
    required this.dictating,
    required this.showEmoji,
    required this.showSign,
    required this.onTextChanged,
    required this.onToggleEmoji,
    required this.onToggleSign,
    required this.onToggleMic,
    required this.onSend,
  });

  final TextEditingController controller;
  final bool dictating;
  final bool showEmoji;
  final bool showSign;
  final ValueChanged<String> onTextChanged;
  final VoidCallback onToggleEmoji;
  final VoidCallback onToggleSign;
  final VoidCallback onToggleMic;
  final VoidCallback onSend;

  @override
  Widget build(BuildContext context) {
    return DecoratedBox(
      decoration: const BoxDecoration(
        color: Colors.white,
        border: Border(top: BorderSide(color: SignTalkColors.border)),
      ),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(6, 6, 8, 8),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.end,
          children: [
            IconButton(
              onPressed: onToggleEmoji,
              tooltip: 'Emoji',
              constraints: const BoxConstraints(minWidth: 44, minHeight: 48),
              padding: EdgeInsets.zero,
              icon: Icon(
                Icons.sentiment_satisfied_alt_outlined,
                color: showEmoji
                    ? _ConversationsScreenState._primaryBlue
                    : SignTalkColors.secondaryText,
                size: 22,
              ),
            ),
            IconButton(
              onPressed: onToggleSign,
              tooltip: 'Sign language input',
              constraints: const BoxConstraints(minWidth: 44, minHeight: 48),
              padding: EdgeInsets.zero,
              icon: Icon(
                Icons.back_hand_outlined,
                color: showSign
                    ? _ConversationsScreenState._primaryBlue
                    : SignTalkColors.secondaryText,
                size: 21,
              ),
            ),
            Expanded(
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxHeight: 120),
                child: TextField(
                  controller: controller,
                  onChanged: onTextChanged,
                  minLines: 1,
                  maxLines: 5,
                  keyboardType: TextInputType.multiline,
                  textInputAction: TextInputAction.send,
                  onSubmitted: (_) => onSend(),
                  style: const TextStyle(fontSize: 15.5),
                  decoration: InputDecoration(
                    hintText: dictating ? 'Listening…' : 'Message',
                    hintStyle: const TextStyle(
                      fontSize: 15,
                      color: SignTalkColors.secondaryText,
                    ),
                    filled: true,
                    fillColor: const Color(0xFFF5F6F8),
                    isDense: true,
                    contentPadding: const EdgeInsets.symmetric(
                      horizontal: 14,
                      vertical: 11,
                    ),
                    border: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(22),
                      borderSide: BorderSide.none,
                    ),
                  ),
                ),
              ),
            ),
            IconButton(
              onPressed: onToggleMic,
              tooltip: dictating ? 'Stop voice input' : 'Speech to text',
              constraints: const BoxConstraints(minWidth: 44, minHeight: 48),
              padding: EdgeInsets.zero,
              icon: Icon(
                dictating ? Icons.stop_circle_outlined : Icons.mic_none_rounded,
                color: dictating
                    ? SignTalkColors.callRed
                    : SignTalkColors.secondaryText,
                size: 23,
              ),
            ),
            const SizedBox(width: 2),
            Tooltip(
              message: 'Send message',
              child: Semantics(
                button: true,
                label: 'Send message',
                child: Material(
                  color: _ConversationsScreenState._primaryBlue,
                  shape: const CircleBorder(),
                  child: InkWell(
                    onTap: onSend,
                    customBorder: const CircleBorder(),
                    child: const SizedBox(
                      width: 48,
                      height: 48,
                      child: Icon(
                        Icons.send_rounded,
                        color: Colors.white,
                        size: 20,
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _ComposerStatusStrip extends StatelessWidget {
  const _ComposerStatusStrip({
    required this.icon,
    required this.color,
    required this.text,
    required this.onClose,
  });

  final IconData icon;
  final Color color;
  final String text;
  final VoidCallback onClose;

  @override
  Widget build(BuildContext context) {
    return Container(
      width: double.infinity,
      color: Colors.white,
      padding: const EdgeInsets.fromLTRB(14, 6, 8, 2),
      child: Row(
        children: [
          Icon(icon, size: 16, color: color),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              text,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: 12.5,
                fontWeight: FontWeight.w600,
                color: color,
              ),
            ),
          ),
          IconButton(
            onPressed: onClose,
            icon: const Icon(Icons.close, size: 18),
            constraints: const BoxConstraints(minWidth: 36, minHeight: 36),
          ),
        ],
      ),
    );
  }
}

class _EmojiQuickStrip extends StatelessWidget {
  const _EmojiQuickStrip({required this.onSelect});

  final ValueChanged<String> onSelect;

  static const _emojis = ['👋', '👍', '🙏', '❤️', '😊', '🎉', '🤝', '👌', '❓'];

  @override
  Widget build(BuildContext context) {
    return Container(
      width: double.infinity,
      color: Colors.white,
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
      child: SingleChildScrollView(
        scrollDirection: Axis.horizontal,
        child: Row(
          children: [
            for (final e in _emojis)
              InkWell(
                onTap: () => onSelect(e),
                borderRadius: BorderRadius.circular(8),
                child: Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 10,
                    vertical: 6,
                  ),
                  child: Text(e, style: const TextStyle(fontSize: 20)),
                ),
              ),
          ],
        ),
      ),
    );
  }
}

class _SignQuickStrip extends StatelessWidget {
  const _SignQuickStrip({
    required this.hint,
    required this.onInsertSignPhrase,
    required this.onOpenCameraSign,
    required this.onClose,
  });

  final String? hint;
  final ValueChanged<String> onInsertSignPhrase;
  final VoidCallback? onOpenCameraSign;
  final VoidCallback onClose;

  @override
  Widget build(BuildContext context) {
    const glosses = <({String label, String gloss})>[
      (label: 'HELLO', gloss: 'hello'),
      (label: 'THANK YOU', gloss: 'thankyou'),
      (label: 'GOOD MORNING', gloss: 'goodmorning'),
      (label: 'GOOD NIGHT', gloss: 'goodnight'),
      (label: 'FRIEND', gloss: 'friend'),
    ];
    return Container(
      width: double.infinity,
      decoration: const BoxDecoration(
        color: Colors.white,
        border: Border(top: BorderSide(color: SignTalkColors.border)),
      ),
      padding: const EdgeInsets.fromLTRB(12, 4, 8, 4),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          Row(
            children: [
              const Icon(
                Icons.back_hand_outlined,
                size: 16,
                color: _ConversationsScreenState._primaryBlue,
              ),
              const SizedBox(width: 6),
              const Expanded(
                child: Text(
                  'Sign Input — preview & edit before sending',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.w700,
                    color: _ConversationsScreenState._primaryBlue,
                  ),
                ),
              ),
              if (onOpenCameraSign != null)
                TextButton.icon(
                  onPressed: onOpenCameraSign,
                  icon: const Icon(Icons.videocam_outlined, size: 15),
                  label: const Text('Camera Sign'),
                  style: TextButton.styleFrom(
                    visualDensity: VisualDensity.compact,
                    tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                    padding: const EdgeInsets.symmetric(
                      horizontal: 8,
                      vertical: 4,
                    ),
                    textStyle: const TextStyle(
                      fontSize: 12,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ),
              IconButton(
                onPressed: onClose,
                icon: const Icon(Icons.close, size: 18),
                constraints: const BoxConstraints(minWidth: 32, minHeight: 32),
                padding: EdgeInsets.zero,
                visualDensity: VisualDensity.compact,
              ),
            ],
          ),
          if (hint != null && hint!.trim().isNotEmpty) ...[
            Text(
              hint!,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(
                fontSize: 11.5,
                color: SignTalkColors.secondaryText,
              ),
            ),
            const SizedBox(height: 4),
          ],
          SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            child: Row(
              children: [
                for (final item in glosses)
                  Padding(
                    padding: const EdgeInsets.only(right: 6),
                    child: ActionChip(
                      label: Text(item.label),
                      visualDensity: VisualDensity.compact,
                      materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
                      labelStyle: const TextStyle(
                        fontSize: 11.5,
                        fontWeight: FontWeight.w600,
                        color: SignTalkColors.primaryText,
                      ),
                      backgroundColor: const Color(0xFFF5F6F8),
                      side: const BorderSide(color: SignTalkColors.border),
                      onPressed: () => onInsertSignPhrase(
                        IncludeGlossPhrases.toTemplateSentence([item.gloss]),
                      ),
                    ),
                  ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _EmptyConversation extends StatelessWidget {
  const _EmptyConversation({
    required this.contactName,
    required this.isOnline,
    this.presenceLabel,
    this.onVideoCall,
    this.onSayHello,
  });

  final String contactName;
  final bool isOnline;
  final String? presenceLabel;
  final VoidCallback? onVideoCall;
  final VoidCallback? onSayHello;

  @override
  Widget build(BuildContext context) {
    final initial = contactName.trim().isEmpty
        ? '?'
        : contactName.trim()[0].toUpperCase();
    return Center(
      child: SingleChildScrollView(
        padding: const EdgeInsets.all(24),
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 400),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              CircleAvatar(
                radius: 32,
                backgroundColor: _ConversationsScreenState._primaryBlue,
                child: Text(
                  initial,
                  style: const TextStyle(
                    color: Colors.white,
                    fontSize: 24,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
              const SizedBox(height: 12),
              Text(
                contactName,
                textAlign: TextAlign.center,
                style: const TextStyle(
                  fontSize: 18,
                  fontWeight: FontWeight.w800,
                  color: SignTalkColors.primaryText,
                ),
              ),
              if (presenceLabel != null) ...[
                const SizedBox(height: 4),
                Text(
                  presenceLabel!,
                  style: TextStyle(
                    fontSize: 12.5,
                    fontWeight: isOnline ? FontWeight.w600 : FontWeight.w400,
                    color: isOnline
                        ? _ConversationsScreenState._onlineGreen
                        : SignTalkColors.secondaryText,
                  ),
                ),
              ],
              const SizedBox(height: 10),
              const Text(
                'Send a message using typing, speech, or sign language, or start a live video call.',
                textAlign: TextAlign.center,
                style: TextStyle(
                  color: SignTalkColors.secondaryText,
                  fontSize: 13.5,
                  height: 1.4,
                ),
              ),
              const SizedBox(height: 16),
              Wrap(
                spacing: 10,
                runSpacing: 8,
                alignment: WrapAlignment.center,
                children: [
                  if (onVideoCall != null)
                    FilledButton.icon(
                      onPressed: onVideoCall,
                      icon: const Icon(Icons.videocam_outlined, size: 18),
                      label: const Text('Video Call'),
                      style: FilledButton.styleFrom(
                        backgroundColor: _ConversationsScreenState._primaryBlue,
                        minimumSize: const Size(0, 44),
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(12),
                        ),
                      ),
                    ),
                  if (onSayHello != null)
                    OutlinedButton.icon(
                      onPressed: onSayHello,
                      icon: const Icon(Icons.waving_hand_outlined, size: 17),
                      label: const Text('Say Hello 👋'),
                      style: OutlinedButton.styleFrom(
                        minimumSize: const Size(0, 44),
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(12),
                        ),
                      ),
                    ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}
