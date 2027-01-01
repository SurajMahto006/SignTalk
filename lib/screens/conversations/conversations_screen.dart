import 'dart:async';

import 'package:flutter/material.dart';

import '../../app/sign_talk_scope.dart';
import '../../services/auth/auth_service.dart';
import '../../services/communication/chat_time.dart';
import '../../services/contacts/contact_item.dart';
import '../../services/isl/text_to_sign_reference.dart';
import '../../services/webrtc/call_presence.dart';
import '../../services/speech/speech_recognition_service.dart';
import '../../services/speech/text_to_speech_service.dart';
import '../../theme/sign_talk_colors.dart';

enum ConversationInputMode { type, speak, translate }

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
  });

  final String contactName;
  final VoidCallback onOpenVideoCall;
  final VoidCallback? onOpenAudioCall;
  final VoidCallback onBack;
  final CallPresence presence;
  final VoidCallback? onOpenSignToText;

  @override
  State<ConversationsScreen> createState() => _ConversationsScreenState();
}

class _ConversationsScreenState extends State<ConversationsScreen> {
  final _inputController = TextEditingController();
  final _scrollController = ScrollController();

  ConversationInputMode _mode = ConversationInputMode.type;
  bool _dictating = false;
  String _speechStatus = '';
  String _dictationBase = '';
  bool _dictationEdited = false;
  final List<StreamSubscription<dynamic>> _speechSubs = [];

  String get _ownerId => SignTalkScope.of(context).authService.currentUser?.userId ?? AuthService.demoUserId;
  bool _speakAfterSend = true;
  bool _loadedSpeakPreference = false;
  String? _translateHint;
  bool _pendingRecognizedSign = false;
  SpeechRecognitionService? _speechRecognition;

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
    if (draft.asSpoken) {
      _mode = ConversationInputMode.speak;
    } else {
      _mode = ConversationInputMode.type;
    }
    setState(() {});
  }

  void _bindSpeechForComposer() {
    final speech = SignTalkScope.of(context).speechRecognition;
    _speechSubs
      ..add(speech.statusStream.listen((status) {
        if (mounted && _mode == ConversationInputMode.speak) setState(() => _speechStatus = status);
      }))
      ..add(speech.partialTranscriptStream.listen((text) {
        if (_mode != ConversationInputMode.speak || !_dictating || _dictationEdited) return;
        setState(() {
          _inputController.text = [_dictationBase, text.trim()].where((part) => part.isNotEmpty).join(' ');
          _inputController.selection = TextSelection.collapsed(offset: _inputController.text.length);
        });
      }))
      ..add(
        speech.finalTranscriptStream.listen((text) {
          if (_mode != ConversationInputMode.speak || text.trim().isEmpty || _dictationEdited) {
            return;
          }
          setState(() {
            _dictationBase = [_dictationBase, text.trim()].where((part) => part.isNotEmpty).join(' ');
            _inputController.text = _dictationBase;
            _inputController.selection = TextSelection.collapsed(offset: _inputController.text.length);
          });
        }),
      )
      ..add(
        speech.errorStream.listen((e) {
          if (_mode == ConversationInputMode.speak) {
            _showSnack(e);
            setState(() => _dictating = false);
          }
        }),
      )
      ..add(
        speech.listeningStream.listen((listening) {
          if (_mode == ConversationInputMode.speak &&
              !listening &&
              _dictating) {
            setState(() => _dictating = false);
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
        duration: const Duration(milliseconds: 250),
        curve: Curves.easeOut,
      );
    });
  }

  Future<void> _sendMessage() async {
    final scope = SignTalkScope.of(context);
    final text = _inputController.text.trim();

    if (_mode == ConversationInputMode.translate && text.isEmpty) {
      _showSnack(
        'Type text to see text-to-sign glossary hints, or send recognized sign text.',
      );
      return;
    }

    if (_mode == ConversationInputMode.speak && text.isEmpty) {
      await _startDictation(scope);
      return;
    }

    if (text.isEmpty) {
      _showSnack('Please type a message first or switch to Speak mode.');
      return;
    }

    if (_mode == ConversationInputMode.speak) {
      await scope.speechRecognition.stopListening();
      if (!mounted) return;
      _dictating = false;
    }

    final kind = _pendingRecognizedSign
        ? ChatMessageKind.recognizedSign
        : switch (_mode) {
            ConversationInputMode.speak => ChatMessageKind.spoken,
            _ => ChatMessageKind.typed,
          };
    _pendingRecognizedSign = false;

    final contactsService = scope.contactsService;
    final cloudBound = contactsService != null && contactsService.isCloudBound;
    final targetContact = contactsService?.contactByIdentifier(widget.contactName);
    if (cloudBound && targetContact == null) {
      _showSnack('Accept the connection request before messaging this user.');
      return;
    }

    final ownerId = _ownerId;
    setState(() {
      _inputController.clear();
      _translateHint = null;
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
      } else if (mounted && !sent.delivered) {
        _showSnack('Saved on this phone. The message could not be sent.');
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

  Future<void> _startDictation(SignTalkScope scope) async {
    final speech = scope.speechRecognition;
    await speech.preferGemini();
    if (!mounted) return;
    final ok = await speech.initialize();
    if (!ok) {
      _showSnack('Speech recognition is unavailable in this browser.');
      return;
    }
    setState(() {
      _dictationBase = _inputController.text.trim();
      _dictationEdited = false;
      _dictating = true;
    });
    await speech.startListening();
    final granted = speech.lastPermissionGranted;
    if (granted != null) {
      scope.permissionStatus.reportMicrophone(
        granted: granted,
        detail: granted
            ? 'Used in Conversations (Speak mode)'
            : 'Denied in browser',
      );
    }
    _showSnack('Listening… speak, then tap send again to post as Spoken Text.');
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

  void _showMoreOptions() {
    showModalBottomSheet<void>(
      context: context,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
      ),
      builder: (ctx) => SafeArea(
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: 12),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Container(
                width: 36,
                height: 4,
                margin: const EdgeInsets.only(bottom: 12),
                decoration: BoxDecoration(
                  color: SignTalkColors.border,
                  borderRadius: BorderRadius.circular(2),
                ),
              ),
              ListTile(
                leading: const Icon(
                  Icons.waving_hand_outlined,
                  color: SignTalkColors.primaryBlue,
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
                  if (store.messagesFor(ownerId: ownerId, contactName: widget.contactName).isEmpty) {
                    _showSnack('No messages to clear.');
                    return;
                  }
                  try {
                    await store.clearMessages(ownerId: ownerId, contactName: widget.contactName);
                  } catch (_) {
                    if (mounted) _showSnack('Cleared on this device. Cloud deletion failed.');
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
    );
  }

  @override
  Widget build(BuildContext context) {
    return Column(
      children: [
        _ConversationsHeader(
          contactName: widget.contactName,
          onBack: widget.onBack,
          onAudioCall: widget.onOpenAudioCall ?? widget.onOpenVideoCall,
          onVideoCall: widget.onOpenVideoCall,
          onMore: _showMoreOptions,
        ),
        Expanded(
          child: ListenableBuilder(
            listenable: SignTalkScope.of(context).conversations,
            builder: (context, _) {
              final messages = SignTalkScope.of(context).conversations.messagesFor(
                ownerId: _ownerId, contactName: widget.contactName,
              );
              return messages.isEmpty
              ? _EmptyConversation(
                  contactName: widget.contactName,
                  onVideoCall: widget.onOpenVideoCall,
                  onSayHello: () {
                    _inputController.text =
                        'Hello! I am using SignTalk to communicate.';
                    unawaited(_sendMessage());
                  },
                )
              : ListView.builder(
                  controller: _scrollController,
                  padding: const EdgeInsets.fromLTRB(16, 12, 16, 12),
                  itemCount: messages.length,
                  itemBuilder: (context, index) {
                    final saved = messages[index];
                    final date = saved.createdAt.toLocal();
                    final firstOfDay = index == 0 || !DateUtils.isSameDay(
                      messages[index - 1].createdAt.toLocal(), date,
                    );
                    final kind = ChatMessageKind.values.firstWhere(
                      (kind) => kind.name == saved.kind,
                      orElse: () => ChatMessageKind.typed,
                    );
                    return Column(children: [
                      if (firstOfDay)
                        Padding(
                          padding: const EdgeInsets.symmetric(vertical: 8),
                          child: _DatePill(label: chatDayLabel(date, DateTime.now())),
                        ),
                      Padding(
                        padding: const EdgeInsets.only(bottom: 12),
                        child: _MessageBubble(
                          message: ChatMessage(
                            body: saved.body,
                            kind: kind,
                            timeLabel: _formatTime(date),
                            fromMe: saved.fromMe,
                            showDelivered: kind == ChatMessageKind.recognizedSign,
                          ),
                          onSpeak: () => unawaited(_speakMessage(saved.body)),
                        ),
                      ),
                    ]);
                  },
                );
            },
          ),
        ),
        if (_mode == ConversationInputMode.translate && _translateHint != null)
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16),
            child: Text(
              _translateHint!,
              style: Theme.of(context).textTheme.bodySmall,
            ),
          ),
        if (_mode == ConversationInputMode.speak && _speechStatus.isNotEmpty)
          Text('$_speechStatus • Speech may be processed online.'),
        if (SignTalkScope.contactsOf(context).isCloudBound &&
            !SignTalkScope.contactsOf(context).isContact(widget.contactName))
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
        else
          _ComposerSection(
            mode: _mode,
            dictating: _dictating,
            speakAfterSend: _speakAfterSend,
            controller: _inputController,
            onSpeakAfterSendChanged: (v) {
              setState(() => _speakAfterSend = v);
              unawaited(
                SignTalkScope.preferencesOf(context).setSpokenOutputEnabled(v),
              );
            },
            onTextChanged: (v) => setState(() {
              if (_mode == ConversationInputMode.speak && _dictating) {
                _dictationEdited = true;
              }
              _translateHint = _mode == ConversationInputMode.translate
                  ? TextToSignReference.hintForText(v)
                  : null;
            }),
            onModeChanged: (mode) {
              setState(() {
                _mode = mode;
                _translateHint = mode == ConversationInputMode.translate
                    ? TextToSignReference.hintForText(_inputController.text)
                    : null;
              });
              if (mode != ConversationInputMode.speak) {
                unawaited(
                  SignTalkScope.of(context).speechRecognition.stopListening(),
                );
                setState(() => _dictating = false);
              }
            },
            onSend: () => unawaited(_sendMessage()),
          ),
      ],
    );
  }
}

class _ConversationsHeader extends StatelessWidget {
  const _ConversationsHeader({
    required this.contactName,
    required this.onBack,
    required this.onAudioCall,
    required this.onVideoCall,
    required this.onMore,
  });

  final String contactName;
  final VoidCallback onBack;
  final VoidCallback onAudioCall;
  final VoidCallback onVideoCall;
  final VoidCallback onMore;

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
    final displayHandle = contact?.displayHandle ??
        '@${contactName.toLowerCase().replaceAll(RegExp(r'\s+'), '_')}';
    final isCloud = SignTalkScope.of(context).contactsService?.isCloudBound == true;
    final isOnline = contact != null ? contact.isPresenceOnline() : !isCloud;
    final statusLabel = contact != null
        ? contact.presenceLabel()
        : (isCloud ? 'Offline' : 'Offline Demo');

    return Padding(
      padding: const EdgeInsets.fromLTRB(14, 10, 12, 12),
      child: Row(
        children: [
          _HeaderIconButton(
            icon: Icons.arrow_back_ios_new,
            tooltip: 'Back to chats',
            onPressed: onBack,
          ),
          const SizedBox(width: 10),
          _ContactAvatar(
            name: displayTitle,
            photoUrl: contact?.photoUrl ?? '',
            isOnline: isOnline,
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Flexible(
                      child: Text(
                        displayTitle,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          fontSize: 16.5,
                          fontWeight: FontWeight.w800,
                          color: SignTalkColors.primaryText,
                        ),
                      ),
                    ),
                    const SizedBox(width: 6),
                    Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 6,
                        vertical: 1.5,
                      ),
                      decoration: BoxDecoration(
                        color: SignTalkColors.blueTint,
                        borderRadius: BorderRadius.circular(6),
                      ),
                      child: Text(
                        displayHandle,
                        style: const TextStyle(
                          fontSize: 10,
                          fontWeight: FontWeight.w700,
                          color: SignTalkColors.primaryBlue,
                        ),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 2),
                Row(
                  children: [
                    if (isOnline) ...[
                      Container(
                        width: 8,
                        height: 8,
                        decoration: BoxDecoration(
                          color: SignTalkColors.successGreen,
                          shape: BoxShape.circle,
                          boxShadow: [
                            BoxShadow(
                              color: SignTalkColors.successGreen
                                  .withValues(alpha: 0.5),
                              blurRadius: 4,
                              spreadRadius: 1,
                            ),
                          ],
                        ),
                      ),
                      const SizedBox(width: 5),
                    ],
                    Flexible(
                      child: Text(
                        statusLabel,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 12,
                          fontWeight:
                              isOnline ? FontWeight.w700 : FontWeight.w500,
                          color: isOnline
                              ? SignTalkColors.successGreen
                              : SignTalkColors.secondaryText,
                        ),
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ),
          _HeaderIconButton(
            icon: Icons.phone_in_talk_rounded,
            tooltip: 'Audio call $displayTitle',
            onPressed: onAudioCall,
          ),
          const SizedBox(width: 8),
          _HeaderIconButton(
            icon: Icons.videocam_rounded,
            tooltip: 'Video call $displayTitle',
            onPressed: onVideoCall,
          ),
          const SizedBox(width: 6),
          _HeaderIconButton(
            icon: Icons.more_vert_rounded,
            tooltip: 'Conversation options',
            onPressed: onMore,
          ),
        ],
      ),
    );
  }
}

class _HeaderIconButton extends StatelessWidget {
  const _HeaderIconButton({
    required this.icon,
    required this.tooltip,
    required this.onPressed,
  });

  final IconData icon;
  final String tooltip;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) {
    return Material(
      color: SignTalkColors.blueTint,
      shape: const CircleBorder(),
      child: InkWell(
        onTap: onPressed,
        customBorder: const CircleBorder(),
        child: SizedBox(
          width: 44,
          height: 44,
          child: Tooltip(
            message: tooltip,
            child: Icon(icon, color: SignTalkColors.primaryBlue, size: 20),
          ),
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
          radius: 23,
          backgroundColor: SignTalkColors.primaryBlue,
          foregroundImage: hasPhoto ? NetworkImage(photoUrl) : null,
          child: Text(
            initials.isEmpty ? '?' : initials,
            style: const TextStyle(
              color: Colors.white,
              fontSize: 15,
              fontWeight: FontWeight.w800,
            ),
          ),
        ),
        if (isOnline)
          Positioned(
            right: -1,
            bottom: -1,
            child: Container(
              width: 13,
              height: 13,
              decoration: BoxDecoration(
                color: SignTalkColors.successGreen,
                shape: BoxShape.circle,
                border: Border.all(color: Colors.white, width: 2),
              ),
            ),
          ),
      ],
    );
  }
}

class _OnlineDot extends StatelessWidget {
  const _OnlineDot();

  @override
  Widget build(BuildContext context) {
    return Container(
      width: 8,
      height: 8,
      decoration: BoxDecoration(
        color: SignTalkColors.successGreen,
        shape: BoxShape.circle,
        boxShadow: [
          BoxShadow(
            color: SignTalkColors.successGreen.withValues(alpha: 0.5),
            blurRadius: 4,
            spreadRadius: 1,
          ),
        ],
      ),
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
        color: SignTalkColors.card.withValues(alpha: 0.9),
        borderRadius: BorderRadius.circular(999),
        border: Border.all(color: SignTalkColors.border.withValues(alpha: 0.7)),
      ),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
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

class _MessageBubble extends StatelessWidget {
  const _MessageBubble({required this.message, required this.onSpeak});

  final ChatMessage message;
  final VoidCallback onSpeak;

  @override
  Widget build(BuildContext context) {
    final bubble = switch (message.kind) {
      ChatMessageKind.typed => _TypedBubble(message: message, onSpeak: onSpeak),
      ChatMessageKind.recognizedSign =>
        _SignBubble(message: message, onSpeak: onSpeak),
      ChatMessageKind.spoken => _SpokenBubble(
        message: message,
        onSpeak: onSpeak,
      ),
    };
    return Align(
      alignment: message.fromMe ? Alignment.centerRight : Alignment.centerLeft,
      child: ConstrainedBox(
        constraints: BoxConstraints(
          maxWidth: MediaQuery.sizeOf(context).width * 0.78,
        ),
        child: bubble,
      ),
    );
  }
}

class _TypedBubble extends StatelessWidget {
  const _TypedBubble({required this.message, required this.onSpeak});

  final ChatMessage message;
  final VoidCallback onSpeak;

  @override
  Widget build(BuildContext context) {
    return _BubbleCard(
      background: SignTalkColors.card,
      borderColor: SignTalkColors.border.withValues(alpha: 0.6),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            message.fromMe ? 'You (Typed Text)' : 'Partner (Typed Text)',
            style: const TextStyle(
              fontSize: 12,
              fontWeight: FontWeight.w500,
              color: SignTalkColors.secondaryText,
            ),
          ),
          const SizedBox(height: 6),
          Text(
            message.body,
            style: const TextStyle(
              fontSize: 14.5,
              height: 1.45,
              color: SignTalkColors.primaryText,
            ),
          ),
          Row(
            mainAxisAlignment: MainAxisAlignment.end,
            children: [
              IconButton(
                onPressed: onSpeak,
                icon: const Icon(Icons.volume_up_outlined, size: 18),
                color: SignTalkColors.primaryBlue,
                padding: EdgeInsets.zero,
                constraints: const BoxConstraints(minWidth: 32, minHeight: 32),
                tooltip: 'Speak message',
              ),
              Text(
                message.timeLabel,
                style: const TextStyle(
                  fontSize: 11,
                  color: SignTalkColors.secondaryText,
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

class _SignBubble extends StatelessWidget {
  const _SignBubble({required this.message, required this.onSpeak});

  final ChatMessage message;
  final VoidCallback onSpeak;

  @override
  Widget build(BuildContext context) {
    return _BubbleCard(
      background: SignTalkColors.tintBlue,
      borderColor: SignTalkColors.tintBlueBorder,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Container(
                width: 40,
                height: 40,
                decoration: const BoxDecoration(
                  color: SignTalkColors.primaryBlue,
                  shape: BoxShape.circle,
                ),
                child: const Icon(
                  Icons.back_hand_outlined,
                  color: Colors.white,
                  size: 22,
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        const Icon(
                          Icons.info_outline,
                          size: 14,
                          color: SignTalkColors.primaryBlue,
                        ),
                        const SizedBox(width: 4),
                        Text(
                          'Recognized Sign',
                          style: TextStyle(
                            fontSize: 12,
                            fontWeight: FontWeight.w600,
                            color: SignTalkColors.primaryBlue,
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 6),
                    Text(
                      message.body,
                      style: const TextStyle(
                        fontSize: 14.5,
                        height: 1.35,
                        color: SignTalkColors.primaryText,
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
          Row(
            mainAxisAlignment: MainAxisAlignment.end,
            children: [
              IconButton(
                onPressed: onSpeak,
                icon: const Icon(Icons.volume_up_outlined, size: 18),
                color: SignTalkColors.primaryBlue,
                padding: EdgeInsets.zero,
                constraints: const BoxConstraints(minWidth: 32, minHeight: 32),
                tooltip: 'Speak message',
              ),
              Text(
                message.timeLabel,
                style: const TextStyle(
                  fontSize: 11,
                  color: SignTalkColors.secondaryText,
                ),
              ),
              if (message.showDelivered) ...[
                const SizedBox(width: 4),
                const Icon(
                  Icons.done_all,
                  size: 16,
                  color: SignTalkColors.primaryBlue,
                ),
              ],
            ],
          ),
        ],
      ),
    );
  }
}

class _SpokenBubble extends StatelessWidget {
  const _SpokenBubble({required this.message, required this.onSpeak});

  final ChatMessage message;
  final VoidCallback onSpeak;

  @override
  Widget build(BuildContext context) {
    return _BubbleCard(
      background: SignTalkColors.card,
      borderColor: SignTalkColors.border.withValues(alpha: 0.6),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Container(
                width: 40,
                height: 40,
                decoration: const BoxDecoration(
                  color: SignTalkColors.tintBlue,
                  shape: BoxShape.circle,
                ),
                child: const Icon(
                  Icons.mic_none_outlined,
                  color: SignTalkColors.primaryBlue,
                  size: 22,
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    const Row(
                      children: [
                        Icon(
                          Icons.mic_none_outlined,
                          size: 14,
                          color: SignTalkColors.primaryBlue,
                        ),
                        SizedBox(width: 4),
                        Text(
                          'Spoken Text',
                          style: TextStyle(
                            fontSize: 12,
                            fontWeight: FontWeight.w600,
                            color: SignTalkColors.primaryBlue,
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 6),
                    Text(
                      message.body,
                      style: const TextStyle(
                        fontSize: 14.5,
                        height: 1.35,
                        color: SignTalkColors.primaryText,
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
          Row(
            mainAxisAlignment: MainAxisAlignment.end,
            children: [
              IconButton(
                onPressed: onSpeak,
                icon: const Icon(Icons.volume_up_outlined, size: 18),
                color: SignTalkColors.primaryBlue,
                padding: EdgeInsets.zero,
                constraints: const BoxConstraints(minWidth: 32, minHeight: 32),
                tooltip: 'Speak again',
              ),
              Text(
                message.timeLabel,
                style: const TextStyle(
                  fontSize: 11,
                  color: SignTalkColors.secondaryText,
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

class _BubbleCard extends StatelessWidget {
  const _BubbleCard({
    required this.child,
    required this.background,
    required this.borderColor,
  });

  final Widget child;
  final Color background;
  final Color borderColor;

  @override
  Widget build(BuildContext context) {
    return DecoratedBox(
      decoration: BoxDecoration(
        color: background,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: borderColor),
      ),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 14, 16, 12),
        child: child,
      ),
    );
  }
}

class _ComposerSection extends StatelessWidget {
  const _ComposerSection({
    required this.mode,
    required this.dictating,
    required this.speakAfterSend,
    required this.controller,
    required this.onSpeakAfterSendChanged,
    required this.onTextChanged,
    required this.onModeChanged,
    required this.onSend,
  });

  final ConversationInputMode mode;
  final bool dictating;
  final bool speakAfterSend;
  final TextEditingController controller;
  final ValueChanged<bool> onSpeakAfterSendChanged;
  final ValueChanged<String> onTextChanged;
  final ValueChanged<ConversationInputMode> onModeChanged;
  final VoidCallback onSend;

  @override
  Widget build(BuildContext context) {
    return Container(
      margin: const EdgeInsets.fromLTRB(12, 8, 12, 12),
      padding: const EdgeInsets.fromLTRB(14, 14, 14, 12),
      decoration: BoxDecoration(
        color: SignTalkColors.card,
        borderRadius: BorderRadius.circular(24),
        border: Border.all(color: SignTalkColors.border),
        boxShadow: const [SignTalkColors.cardShadow],
      ),
      child: Column(
        children: [
          Row(
            children: [
              Expanded(
                child: _ModePill(
                  label: 'Type',
                  icon: Icons.keyboard_outlined,
                  selected: mode == ConversationInputMode.type,
                  onTap: () => onModeChanged(ConversationInputMode.type),
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: _ModePill(
                  label: 'Speak',
                  icon: Icons.mic_none_outlined,
                  selected: mode == ConversationInputMode.speak,
                  onTap: () => onModeChanged(ConversationInputMode.speak),
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: _ModePill(
                  label: 'Translate',
                  icon: Icons.tune,
                  selected: mode == ConversationInputMode.translate,
                  onTap: () => onModeChanged(ConversationInputMode.translate),
                ),
              ),
            ],
          ),
          Material(
            color: Colors.transparent,
            child: SwitchListTile(
              contentPadding: EdgeInsets.zero,
              dense: true,
              activeThumbColor: SignTalkColors.primaryBlue,
              secondary: const Icon(
                Icons.volume_up_rounded,
                color: SignTalkColors.primaryBlue,
              ),
              title: const Text(
                'Speak aloud after send',
                style: TextStyle(fontSize: 13),
              ),
              value: speakAfterSend,
              onChanged: onSpeakAfterSendChanged,
            ),
          ),
          const SizedBox(height: 6),
          Row(
            children: [
              Expanded(
                child: TextField(
                  controller: controller,
                  onChanged: onTextChanged,
                  onSubmitted: (_) => onSend(),
                  decoration: InputDecoration(
                    hintText: switch (mode) {
                      ConversationInputMode.speak =>
                        dictating
                            ? 'Listening…'
                            : 'Tap send to dictate, then send again',
                      ConversationInputMode.translate =>
                        'Text-to-sign glossary (type hello, thankyou…)',
                      _ => 'Type a message...',
                    },
                    prefixIcon: const Icon(
                      Icons.sentiment_satisfied_alt_outlined,
                      color: SignTalkColors.secondaryText,
                    ),
                    filled: true,
                    fillColor: SignTalkColors.card,
                    contentPadding: const EdgeInsets.symmetric(
                      horizontal: 20,
                      vertical: 12,
                    ),
                    border: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(999),
                      borderSide: const BorderSide(
                        color: SignTalkColors.border,
                      ),
                    ),
                    enabledBorder: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(999),
                      borderSide: const BorderSide(
                        color: SignTalkColors.border,
                      ),
                    ),
                    focusedBorder: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(999),
                      borderSide: const BorderSide(
                        color: SignTalkColors.primaryBlue,
                      ),
                    ),
                  ),
                ),
              ),
              const SizedBox(width: 10),
              Material(
                color: SignTalkColors.primaryBlue,
                shape: const CircleBorder(),
                elevation: 2,
                child: InkWell(
                  onTap: onSend,
                  customBorder: const CircleBorder(),
                  child: const SizedBox(
                    width: 48,
                    height: 48,
                    child: Icon(
                      Icons.send_rounded,
                      color: Colors.white,
                      size: 21,
                    ),
                  ),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

class _ModePill extends StatelessWidget {
  const _ModePill({
    required this.label,
    required this.icon,
    required this.selected,
    required this.onTap,
  });

  final String label;
  final IconData icon;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return Material(
      color: selected ? SignTalkColors.primaryBlue : SignTalkColors.card,
      borderRadius: BorderRadius.circular(999),
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(999),
        child: Ink(
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(999),
            border: Border.all(
              color: selected
                  ? SignTalkColors.primaryBlue
                  : SignTalkColors.border.withValues(alpha: 0.8),
            ),
          ),
          child: Padding(
            padding: const EdgeInsets.symmetric(vertical: 11, horizontal: 8),
            child: Row(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                Icon(
                  icon,
                  size: 19,
                  color: selected ? Colors.white : SignTalkColors.primaryBlue,
                ),
                const SizedBox(width: 6),
                Flexible(
                  child: Text(
                    label,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 13,
                      fontWeight: selected ? FontWeight.w600 : FontWeight.w500,
                      color: selected
                          ? Colors.white
                          : SignTalkColors.primaryText,
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _EmptyConversation extends StatelessWidget {
  const _EmptyConversation({
    this.contactName,
    this.onVideoCall,
    this.onSayHello,
  });

  final String? contactName;
  final VoidCallback? onVideoCall;
  final VoidCallback? onSayHello;

  @override
  Widget build(BuildContext context) {
    final name = contactName ?? 'your contact';
    return Center(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(20, 16, 20, 20),
        child: SingleChildScrollView(
          child: Column(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              const _ConversationIllustration(),
              const SizedBox(height: 12),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 6),
                decoration: BoxDecoration(
                  color: SignTalkColors.successGreen.withValues(alpha: 0.12),
                  borderRadius: BorderRadius.circular(20),
                  border: Border.all(
                    color: SignTalkColors.successGreen.withValues(alpha: 0.3),
                  ),
                ),
                child: const Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    _OnlineDot(),
                    SizedBox(width: 6),
                    Text(
                      'Connected • Online in your account',
                      style: TextStyle(
                        fontSize: 12,
                        fontWeight: FontWeight.w700,
                        color: SignTalkColors.successGreen,
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 12),
              RichText(
                textAlign: TextAlign.center,
                text: TextSpan(
                  style: const TextStyle(
                    fontSize: 22,
                    fontWeight: FontWeight.w800,
                    color: SignTalkColors.primaryText,
                  ),
                  children: [
                    const TextSpan(text: 'Chat & Call with '),
                    TextSpan(
                      text: name,
                      style: const TextStyle(color: SignTalkColors.primaryBlue),
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 10),
              Text(
                'This contact is saved in your SignTalk account.\n'
                'Make a live video call with ISL sign translation or send a message below.',
                textAlign: TextAlign.center,
                style: const TextStyle(
                  color: SignTalkColors.secondaryText,
                  fontSize: 13.5,
                  height: 1.45,
                ),
              ),
              const SizedBox(height: 18),
              Wrap(
                spacing: 12,
                runSpacing: 10,
                alignment: WrapAlignment.center,
                children: [
                  if (onVideoCall != null)
                    FilledButton.icon(
                      onPressed: onVideoCall,
                      icon: const Icon(Icons.videocam_rounded, size: 18),
                      label: Text('Video Call $name'),
                      style: FilledButton.styleFrom(
                        backgroundColor: SignTalkColors.primaryBlue,
                        padding: const EdgeInsets.symmetric(
                          horizontal: 18,
                          vertical: 12,
                        ),
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(14),
                        ),
                      ),
                    ),
                  if (onSayHello != null)
                    OutlinedButton.icon(
                      onPressed: onSayHello,
                      icon: const Icon(
                        Icons.waving_hand_rounded,
                        size: 17,
                        color: Color(0xFFF5A623),
                      ),
                      label: const Text('Say Hello 👋'),
                      style: OutlinedButton.styleFrom(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 16,
                          vertical: 12,
                        ),
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(14),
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

class _ConversationIllustration extends StatelessWidget {
  const _ConversationIllustration();

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      height: 205,
      width: 300,
      child: CustomPaint(
        painter: _ConversationIllustrationPainter(),
        child: const SizedBox.expand(),
      ),
    );
  }
}

class _ConversationIllustrationPainter extends CustomPainter {
  @override
  void paint(Canvas canvas, Size size) {
    final blue = Paint()..color = SignTalkColors.primaryBlue;
    final dark = Paint()..color = const Color(0xFF3A2530);
    final skin = Paint()..color = const Color(0xFFFFC49F);
    final cream = Paint()..color = const Color(0xFFFFE6D3);
    final hair = Paint()..color = const Color(0xFF2C1D2B);
    final white = Paint()..color = Colors.white;

    canvas.drawOval(
      Rect.fromLTWH(25, 40, size.width - 50, size.height - 32),
      Paint()..color = const Color(0xFFF0F6FF),
    );
    canvas.drawRRect(
      RRect.fromRectAndRadius(
        Rect.fromLTWH(102, 4, 96, 50),
        const Radius.circular(14),
      ),
      Paint()..color = const Color(0xFFE7F0FF),
    );
    _drawHand(canvas, const Offset(132, 18), blue);
    _drawHand(canvas, const Offset(165, 18), blue);
    canvas.drawRRect(
      RRect.fromRectAndRadius(
        Rect.fromLTWH(164, 72, 92, 50),
        const Radius.circular(14),
      ),
      white,
    );
    canvas.drawRRect(
      RRect.fromRectAndRadius(
        Rect.fromLTWH(174, 83, 24, 28),
        const Radius.circular(5),
      ),
      blue,
    );
    final letterPainter = TextPainter(
      text: const TextSpan(
        text: 'A',
        style: TextStyle(
          color: Colors.white,
          fontSize: 18,
          fontWeight: FontWeight.w800,
        ),
      ),
      textDirection: TextDirection.ltr,
    )..layout();
    letterPainter.paint(canvas, const Offset(181, 87));
    canvas.drawRRect(
      RRect.fromRectAndRadius(
        Rect.fromLTWH(205, 86, 38, 5),
        const Radius.circular(4),
      ),
      Paint()..color = const Color(0xFFB8C2D4),
    );
    canvas.drawRRect(
      RRect.fromRectAndRadius(
        Rect.fromLTWH(205, 98, 29, 5),
        const Radius.circular(4),
      ),
      Paint()..color = const Color(0xFFB8C2D4),
    );

    canvas.drawOval(Rect.fromLTWH(58, 73, 65, 66), skin);
    canvas.drawOval(Rect.fromLTWH(53, 67, 75, 38), dark);
    canvas.drawPath(
      Path()
        ..moveTo(48, 124)
        ..quadraticBezierTo(85, 103, 130, 127)
        ..lineTo(143, 199)
        ..lineTo(39, 199)
        ..close(),
      blue,
    );
    canvas.drawOval(Rect.fromLTWH(76, 91, 8, 11), dark);
    canvas.drawOval(Rect.fromLTWH(101, 91, 8, 11), dark);
    canvas.drawArc(
      Rect.fromLTWH(78, 98, 29, 22),
      0,
      3.14,
      false,
      Paint()
        ..color = dark.color
        ..strokeWidth = 3
        ..style = PaintingStyle.stroke,
    );
    canvas.drawLine(
      const Offset(92, 139),
      const Offset(127, 113),
      skin
        ..strokeWidth = 12
        ..strokeCap = StrokeCap.round,
    );
    canvas.drawLine(
      const Offset(129, 111),
      const Offset(131, 83),
      skin
        ..strokeWidth = 10
        ..strokeCap = StrokeCap.round,
    );
    canvas.drawCircle(const Offset(131, 79), 6, skin);
    canvas.drawLine(
      const Offset(131, 80),
      const Offset(137, 68),
      skin
        ..strokeWidth = 7
        ..strokeCap = StrokeCap.round,
    );

    canvas.drawOval(Rect.fromLTWH(215, 106, 55, 61), skin);
    canvas.drawOval(Rect.fromLTWH(209, 99, 67, 42), hair);
    canvas.drawPath(
      Path()
        ..moveTo(209, 151)
        ..quadraticBezierTo(242, 130, 277, 157)
        ..lineTo(286, 199)
        ..lineTo(199, 199)
        ..close(),
      cream,
    );
    canvas.drawOval(Rect.fromLTWH(226, 127, 7, 10), dark);
    canvas.drawOval(Rect.fromLTWH(249, 127, 7, 10), dark);
    canvas.drawArc(
      Rect.fromLTWH(227, 134, 25, 18),
      0,
      3.14,
      false,
      Paint()
        ..color = dark.color
        ..strokeWidth = 3
        ..style = PaintingStyle.stroke,
    );
  }

  void _drawHand(Canvas canvas, Offset origin, Paint paint) {
    canvas.drawCircle(origin + const Offset(0, 17), 10, paint);
    for (var i = 0; i < 4; i++) {
      canvas.drawLine(
        origin + Offset(i * 7 - 10, 15),
        origin + Offset(i * 7 - 10, i == 1 ? -1 : 5),
        paint
          ..strokeWidth = 5
          ..strokeCap = StrokeCap.round,
      );
    }
  }

  @override
  bool shouldRepaint(covariant CustomPainter oldDelegate) => false;
}
