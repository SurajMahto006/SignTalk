import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../app/sign_talk_scope.dart';
import '../../services/auth/auth_service.dart';
import '../../services/communication/chat_time.dart';
import '../../services/communication/conversation_store.dart';
import '../../services/contacts/contact_item.dart';
import '../../services/isl/include_gloss_phrases.dart';
import '../../services/isl/text_to_sign_reference.dart';
import '../../services/speech/speech_recognition_service.dart';
import '../../services/speech/text_to_speech_service.dart';
import '../../services/webrtc/call_presence.dart';
import '../../theme/sign_talk_colors.dart';
import '../settings/trust_center_pages.dart';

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
  static const _reactionChoices = ['👍', '❤️', '😂', '😮', '😢', '🙏'];

  final _inputController = TextEditingController();
  final _searchController = TextEditingController();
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

  // Priority 5 & 6 states: reply, edit, search, starred filter, multi-select & smart scroll.
  StoredChatMessage? _replyTarget;
  StoredChatMessage? _editingMessage;
  bool _searchOpen = false;
  String _searchQuery = '';
  int _activeMatchCursor = 0;
  bool _starredOnly = false;
  final Set<String> _selectedIds = {};
  final Map<String, GlobalKey> _messageKeys = {};

  bool _isNearBottom = true;
  bool _showJumpToLatest = false;
  int _unreadBelowCount = 0;
  int _knownMessageCount = 0;
  bool _markedInitialRead = false;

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
    if (!_markedInitialRead) {
      _markedInitialRead = true;
      WidgetsBinding.instance.addPostFrameCallback((_) => _markRead());
    }
  }

  @override
  void initState() {
    super.initState();
    _scrollController.addListener(_onScrollChanged);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _bindSpeechForComposer();
      _applyDraftFromScope();
      _markRead();
    });
  }

  @override
  void didUpdateWidget(covariant ConversationsScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.contactName != widget.contactName) {
      _replyTarget = null;
      _editingMessage = null;
      _selectedIds.clear();
      _searchOpen = false;
      _searchQuery = '';
      _starredOnly = false;
      _unreadBelowCount = 0;
      _knownMessageCount = 0;
      WidgetsBinding.instance.addPostFrameCallback((_) => _markRead());
    }
  }

  void _markRead() {
    if (!mounted) return;
    unawaited(
      SignTalkScope.of(context).conversations.markConversationRead(
        ownerId: _ownerId,
        contactName: widget.contactName,
      ),
    );
  }

  void _onScrollChanged() {
    if (!_scrollController.hasClients) return;
    final pos = _scrollController.position;
    final distFromBottom = pos.maxScrollExtent - pos.pixels;
    final nearBottom = distFromBottom <= 72;
    final shouldShowJump = distFromBottom > 120;
    if (nearBottom != _isNearBottom || shouldShowJump != _showJumpToLatest) {
      setState(() {
        _isNearBottom = nearBottom;
        _showJumpToLatest = shouldShowJump;
        if (nearBottom) {
          _unreadBelowCount = 0;
        }
      });
    }
    if (nearBottom) _markRead();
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
    _scrollController.removeListener(_onScrollChanged);
    _inputController.dispose();
    _searchController.dispose();
    _scrollController.dispose();
    super.dispose();
  }

  void _scrollToBottom({bool force = true}) {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!_scrollController.hasClients) return;
      if (!force && !_isNearBottom) return;
      _scrollController.animateTo(
        _scrollController.position.maxScrollExtent,
        duration: const Duration(milliseconds: 220),
        curve: Curves.easeOut,
      );
      if (mounted && (_unreadBelowCount > 0 || _showJumpToLatest)) {
        setState(() {
          _unreadBelowCount = 0;
          _showJumpToLatest = false;
          _isNearBottom = true;
        });
      }
      _markRead();
    });
  }

  void _jumpToMessageId(String messageId) {
    final key = _messageKeys[messageId];
    final ctx = key?.currentContext;
    if (ctx != null) {
      Scrollable.ensureVisible(
        ctx,
        duration: const Duration(milliseconds: 260),
        alignment: 0.4,
        curve: Curves.easeOut,
      );
    }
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

    final editing = _editingMessage;
    if (editing != null) {
      setState(() {
        _editingMessage = null;
        _inputController.clear();
        _showEmojiBar = false;
        _showSignBar = false;
      });
      final ok = await scope.conversations.editMessage(
        ownerId: _ownerId,
        contactName: widget.contactName,
        messageId: editing.id,
        newBody: text,
      );
      if (mounted && !ok) {
        _showSnack('Could not edit that message.');
      }
      return;
    }

    final kind = _pendingRecognizedSign
        ? ChatMessageKind.recognizedSign
        : (_pendingSpoken ? ChatMessageKind.spoken : ChatMessageKind.typed);

    final reply = _replyTarget;
    final replyRef = reply == null
        ? null
        : MessageReplyRef(
            messageId: reply.cloudId ?? reply.id,
            senderLabel: reply.fromMe
                ? 'You'
                : (targetContact?.name ?? widget.contactName),
            snippet: reply.deletedForEveryone
                ? 'Original message was deleted'
                : (reply.body.length > 140
                      ? '${reply.body.substring(0, 140)}…'
                      : reply.body),
            kind: reply.kind,
          );

    _pendingRecognizedSign = false;
    _pendingSpoken = false;

    final ownerId = _ownerId;
    setState(() {
      _inputController.clear();
      _replyTarget = null;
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
        replyTo: replyRef,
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
        replyTo: replyRef,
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
    _scrollToBottom(force: true);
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
                    Icons.search_rounded,
                    color: _primaryBlue,
                  ),
                  title: const Text('Search messages'),
                  subtitle: const Text('Find text inside this conversation'),
                  onTap: () {
                    Navigator.pop(ctx);
                    setState(() {
                      _searchOpen = true;
                      _activeMatchCursor = 0;
                    });
                  },
                ),
                SwitchListTile(
                  secondary: Icon(
                    _starredOnly ? Icons.star_rounded : Icons.star_outline_rounded,
                    color: _starredOnly ? const Color(0xFFD97706) : _primaryBlue,
                  ),
                  title: const Text('Starred messages only'),
                  subtitle: const Text('Filter thread to saved important items'),
                  activeThumbColor: _primaryBlue,
                  value: _starredOnly,
                  onChanged: (v) {
                    setModalState(() {});
                    setState(() => _starredOnly = v);
                  },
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
                const Divider(height: 8),
                Builder(
                  builder: (_) {
                    final privacy = SignTalkScope.privacyOf(context);
                    final targetHandle =
                        contact?.username ?? widget.contactName;
                    final blocked = privacy.isBlocked(
                      ownerId: _ownerId,
                      targetIdentifier: targetHandle,
                    );
                    return Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        ListTile(
                          leading: Icon(
                            blocked
                                ? Icons.lock_open_outlined
                                : Icons.block_outlined,
                            color: SignTalkColors.callRed,
                          ),
                          title: Text(
                            blocked
                                ? 'Unblock ${contact?.name ?? widget.contactName}'
                                : 'Block ${contact?.name ?? widget.contactName}',
                          ),
                          onTap: () async {
                            Navigator.pop(ctx);
                            if (blocked) {
                              await privacy.unblockUser(
                                ownerId: _ownerId,
                                targetUserId: targetHandle,
                                targetUid: contact?.authUid ?? '',
                              );
                              if (mounted) {
                                _showSnack(
                                  'Unblocked ${contact?.name ?? widget.contactName}.',
                                );
                              }
                            } else {
                              final err = await privacy.blockUser(
                                ownerId: _ownerId,
                                targetUserId: targetHandle,
                                targetUid: contact?.authUid ?? '',
                                targetName: contact?.name ?? widget.contactName,
                              );
                              if (mounted) {
                                _showSnack(
                                  err ??
                                      'Blocked ${contact?.name ?? widget.contactName}.',
                                );
                              }
                            }
                          },
                        ),
                        ListTile(
                          leading: const Icon(
                            Icons.flag_outlined,
                            color: SignTalkColors.callRed,
                          ),
                          title: const Text('Report user'),
                          onTap: () {
                            Navigator.pop(ctx);
                            unawaited(
                              showSafetyReportDialog(
                                context,
                                targetType: 'user',
                                targetUserId: targetHandle,
                                targetUid: contact?.authUid ?? '',
                              ),
                            );
                          },
                        ),
                      ],
                    );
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

  String get _actorReactionKey {
    final uid = SignTalkScope.of(context).contactsService?.isCloudBound == true
        ? _ownerId
        : _ownerId;
    return uid.trim().toLowerCase();
  }

  void _setReplyTarget(StoredChatMessage msg) {
    if (msg.deletedForEveryone) return;
    setState(() {
      _editingMessage = null;
      _replyTarget = msg;
    });
  }

  void _startEditing(StoredChatMessage msg) {
    if (!msg.fromMe || msg.deletedForEveryone || msg.kind == 'call') return;
    setState(() {
      _replyTarget = null;
      _editingMessage = msg;
      _inputController.text = msg.body;
      _inputController.selection = TextSelection.collapsed(
        offset: _inputController.text.length,
      );
    });
  }

  void _toggleReaction(StoredChatMessage msg, String emoji) {
    if (msg.deletedForEveryone) return;
    unawaited(
      SignTalkScope.of(context).conversations.toggleReaction(
        ownerId: _ownerId,
        contactName: widget.contactName,
        actorKey: _actorReactionKey,
        messageId: msg.id,
        emoji: emoji,
      ),
    );
  }

  void _toggleSelection(StoredChatMessage msg) {
    setState(() {
      if (_selectedIds.contains(msg.id)) {
        _selectedIds.remove(msg.id);
      } else {
        _selectedIds.add(msg.id);
      }
    });
  }

  Future<void> _showMessageActions(
    StoredChatMessage msg,
    ContactItem? currentContact,
  ) async {
    final scope = SignTalkScope.of(context);
    final actorKey = _actorReactionKey;
    final myReaction = msg.reactions[actorKey] ??
        (msg.reactions.values.isNotEmpty && !msg.deletedForEveryone
            ? msg.reactions[msg.reactions.keys.firstWhere(
                (k) => k == actorKey,
                orElse: () => '',
              )]
            : null);
    final canTextActions = !msg.deletedForEveryone && msg.kind != 'call';

    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
      ),
      builder: (ctx) => SafeArea(
        child: SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(12, 10, 12, 16),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Container(
                width: 36,
                height: 4,
                margin: const EdgeInsets.only(bottom: 10),
                decoration: BoxDecoration(
                  color: SignTalkColors.border,
                  borderRadius: BorderRadius.circular(2),
                ),
              ),
              if (!msg.deletedForEveryone)
                Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 8,
                    vertical: 6,
                  ),
                  child: SingleChildScrollView(
                    scrollDirection: Axis.horizontal,
                    child: Row(
                      children: [
                        for (final emoji in _reactionChoices)
                          Padding(
                            padding: const EdgeInsets.symmetric(horizontal: 4),
                            child: InkWell(
                              borderRadius: BorderRadius.circular(20),
                              onTap: () {
                                Navigator.pop(ctx);
                                _toggleReaction(msg, emoji);
                              },
                              child: Container(
                                padding: const EdgeInsets.all(8),
                                decoration: BoxDecoration(
                                  color: myReaction == emoji
                                      ? const Color(0xFFDCECFF)
                                      : const Color(0xFFF5F6F8),
                                  shape: BoxShape.circle,
                                  border: Border.all(
                                    color: myReaction == emoji
                                        ? _primaryBlue
                                        : Colors.transparent,
                                  ),
                                ),
                                child: Text(
                                  emoji,
                                  style: const TextStyle(fontSize: 22),
                                ),
                              ),
                            ),
                          ),
                      ],
                    ),
                  ),
                ),
              if (!msg.deletedForEveryone) const Divider(height: 12),
              if (!msg.deletedForEveryone)
                ListTile(
                  leading: const Icon(Icons.reply_rounded, color: _primaryBlue),
                  title: const Text('Reply'),
                  onTap: () {
                    Navigator.pop(ctx);
                    _setReplyTarget(msg);
                  },
                ),
              if (canTextActions) ...[
                ListTile(
                  leading: const Icon(Icons.forward_rounded, color: _primaryBlue),
                  title: const Text('Forward'),
                  onTap: () {
                    Navigator.pop(ctx);
                    unawaited(_showForwardSheet(msg));
                  },
                ),
                ListTile(
                  leading: const Icon(Icons.copy_rounded, color: SignTalkColors.primaryText),
                  title: const Text('Copy text'),
                  onTap: () async {
                    Navigator.pop(ctx);
                    await Clipboard.setData(ClipboardData(text: msg.body));
                    if (mounted) _showSnack('Copied to clipboard.');
                  },
                ),
              ],
              if (!msg.deletedForEveryone)
                ListTile(
                  leading: Icon(
                    msg.starred ? Icons.star_rounded : Icons.star_outline_rounded,
                    color: const Color(0xFFD97706),
                  ),
                  title: Text(msg.starred ? 'Unstar message' : 'Star message'),
                  onTap: () {
                    Navigator.pop(ctx);
                    unawaited(
                      scope.conversations.toggleStar(
                        ownerId: _ownerId,
                        contactName: widget.contactName,
                        messageId: msg.id,
                      ),
                    );
                  },
                ),
              if (msg.fromMe && canTextActions)
                ListTile(
                  leading: const Icon(Icons.edit_outlined, color: _primaryBlue),
                  title: const Text('Edit message'),
                  onTap: () {
                    Navigator.pop(ctx);
                    _startEditing(msg);
                  },
                ),
              ListTile(
                leading: const Icon(
                  Icons.info_outline_rounded,
                  color: SignTalkColors.secondaryText,
                ),
                title: const Text('Message info'),
                onTap: () {
                  Navigator.pop(ctx);
                  _showMessageInfoSheet(msg, currentContact);
                },
              ),
              ListTile(
                leading: const Icon(
                  Icons.checklist_rounded,
                  color: SignTalkColors.secondaryText,
                ),
                title: const Text('Select messages'),
                onTap: () {
                  Navigator.pop(ctx);
                  _toggleSelection(msg);
                },
              ),
              ListTile(
                leading: const Icon(
                  Icons.delete_outline_rounded,
                  color: SignTalkColors.callRed,
                ),
                title: const Text('Delete for me'),
                onTap: () {
                  Navigator.pop(ctx);
                  unawaited(_confirmDelete(msg, everyone: false));
                },
              ),
              if (msg.fromMe && !msg.deletedForEveryone && msg.kind != 'call')
                ListTile(
                  leading: const Icon(
                    Icons.delete_forever_outlined,
                    color: SignTalkColors.callRed,
                  ),
                  title: const Text('Delete for everyone'),
                  onTap: () {
                    Navigator.pop(ctx);
                    unawaited(_confirmDelete(msg, everyone: true));
                  },
                ),
              ListTile(
                leading: const Icon(
                  Icons.flag_outlined,
                  color: SignTalkColors.callRed,
                ),
                title: Text(msg.kind == 'call' ? 'Report call' : 'Report message'),
                onTap: () {
                  Navigator.pop(ctx);
                  final targetHandle =
                      currentContact?.username ?? widget.contactName;
                  unawaited(
                    showSafetyReportDialog(
                      context,
                      targetType: msg.kind == 'call' ? 'call' : 'message',
                      targetUserId: targetHandle,
                      targetUid: currentContact?.authUid ?? '',
                      targetMessageId: msg.kind == 'call'
                          ? ''
                          : (msg.cloudId ?? msg.id),
                      targetCallId: msg.kind == 'call'
                          ? (msg.callMeta?['callId']?.toString() ?? msg.id)
                          : '',
                      messageSnippet: msg.kind == 'call' ? '' : msg.body,
                    ),
                  );
                },
              ),
            ],
          ),
        ),
      ),
    );
  }

  Future<void> _confirmDelete(
    StoredChatMessage msg, {
    required bool everyone,
  }) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(everyone ? 'Delete for everyone?' : 'Delete for me?'),
        content: Text(
          everyone
              ? 'This removes the message content for both participants.'
              : 'This removes the message only from your view.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            style: FilledButton.styleFrom(
              backgroundColor: SignTalkColors.callRed,
            ),
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('Delete'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    final store = SignTalkScope.of(context).conversations;
    if (everyone) {
      await store.deleteForEveryone(
        ownerId: _ownerId,
        contactName: widget.contactName,
        messageId: msg.id,
      );
    } else {
      await store.deleteForMe(
        ownerId: _ownerId,
        contactName: widget.contactName,
        messageId: msg.id,
      );
    }
  }

  Future<void> _showForwardSheet(StoredChatMessage msg) async {
    final scope = SignTalkScope.of(context);
    final service = scope.contactsService;
    final ownerId = _ownerId;
    final cloudBound = service != null && service.isCloudBound;
    final cloudPeers = cloudBound ? service.savedContacts : const <ContactItem>[];
    final localPeers = cloudBound
        ? const <String>[]
        : scope.contacts.contactsFor(ownerId);

    await showModalBottomSheet<void>(
      context: context,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
      ),
      builder: (ctx) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Padding(
              padding: EdgeInsets.fromLTRB(16, 14, 16, 8),
              child: Text(
                'Forward to contact',
                style: TextStyle(
                  fontSize: 16,
                  fontWeight: FontWeight.w700,
                  color: SignTalkColors.primaryText,
                ),
              ),
            ),
            const Divider(height: 1),
            if (cloudPeers.isEmpty && localPeers.isEmpty)
              const Padding(
                padding: EdgeInsets.all(24),
                child: Text('No accepted contacts available.'),
              )
            else
              Flexible(
                child: ListView(
                  shrinkWrap: true,
                  children: [
                    for (final c in cloudPeers)
                      ListTile(
                        leading: _ContactAvatar(
                          name: c.name,
                          photoUrl: c.photoUrl,
                          isOnline: c.isPresenceOnline(),
                        ),
                        title: Text(c.name),
                        subtitle: Text(c.displayHandle),
                        onTap: () async {
                          Navigator.pop(ctx);
                          await scope.conversations.sendSharedMessage(
                            ownerId: ownerId,
                            peerUserId: c.username,
                            peerAuthUid: c.authUid,
                            kind: msg.kind,
                            body: msg.body,
                            createdAt: DateTime.now(),
                            forwarded: true,
                          );
                          if (mounted) _showSnack('Forwarded to ${c.name}.');
                        },
                      ),
                    for (final name in localPeers)
                      ListTile(
                        leading: _ContactAvatar(name: name),
                        title: Text(name),
                        onTap: () async {
                          Navigator.pop(ctx);
                          await scope.conversations.append(
                            ownerId: ownerId,
                            contactName: name,
                            kind: msg.kind,
                            body: msg.body,
                            createdAt: DateTime.now(),
                            fromMe: true,
                            forwarded: true,
                          );
                          if (mounted) _showSnack('Forwarded to $name.');
                        },
                      ),
                  ],
                ),
              ),
          ],
        ),
      ),
    );
  }

  void _showMessageInfoSheet(StoredChatMessage msg, ContactItem? contact) {
    final typeLabel = switch (msg.kind) {
      'recognizedSign' => 'ISL Sign-to-Text',
      'spoken' => 'Speech-to-Text',
      'call' => 'Call event',
      _ => 'Typed message',
    };
    final deliveryLabel = msg.sendFailed
        ? 'Failed to sync — saved locally on device'
        : (msg.cloudId != null
              ? 'Synced & delivered to shared conversation'
              : 'Saved locally on device');
    showModalBottomSheet<void>(
      context: context,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
      ),
      builder: (ctx) => SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(20, 14, 20, 20),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Text(
                'Message Info',
                style: TextStyle(
                  fontSize: 17,
                  fontWeight: FontWeight.w800,
                  color: SignTalkColors.primaryText,
                ),
              ),
              const SizedBox(height: 12),
              _InfoRow(
                label: 'Sender',
                value: msg.fromMe ? 'You' : (contact?.name ?? widget.contactName),
              ),
              _InfoRow(label: 'Type', value: typeLabel),
              _InfoRow(
                label: 'Sent',
                value:
                    '${chatDayLabel(msg.createdAt.toLocal(), DateTime.now())}, ${_formatTime(msg.createdAt.toLocal())}',
              ),
              if (msg.editedAt != null)
                _InfoRow(
                  label: 'Edited',
                  value:
                      '${chatDayLabel(msg.editedAt!.toLocal(), DateTime.now())}, ${_formatTime(msg.editedAt!.toLocal())}',
                ),
              _InfoRow(label: 'Delivery', value: deliveryLabel),
              if (msg.forwarded)
                const _InfoRow(label: 'Provenance', value: 'Forwarded message'),
            ],
          ),
        ),
      ),
    );
  }

  Future<void> _handleMultiDelete(List<StoredChatMessage> messages) async {
    final ids = _selectedIds.toList();
    setState(() => _selectedIds.clear());
    final store = SignTalkScope.of(context).conversations;
    for (final id in ids) {
      await store.deleteForMe(
        ownerId: _ownerId,
        contactName: widget.contactName,
        messageId: id,
      );
    }
    if (mounted) _showSnack('Removed ${ids.length} message(s) from your view.');
  }

  @override
  Widget build(BuildContext context) {
    final contactsService = SignTalkScope.of(context).contactsService;
    final currentContact = contactsService?.contactByIdentifier(
      widget.contactName,
    );
    final privacy = SignTalkScope.privacyOf(context);
    final lockedUntilAccepted =
        contactsService != null &&
        contactsService.isCloudBound &&
        currentContact == null;

    return ListenableBuilder(
      listenable: privacy,
      builder: (context, _) {
        final isBlocked = privacy.isBlocked(
          ownerId: _ownerId,
          targetIdentifier: currentContact?.username ?? widget.contactName,
        );
        return ColoredBox(
      color: _chatBg,
      child: Column(
        children: [
          if (_selectedIds.isNotEmpty)
            _SelectionHeaderBar(
              count: _selectedIds.length,
              onClose: () => setState(() => _selectedIds.clear()),
              onCopy: () async {
                final all = SignTalkScope.of(context).conversations.messagesFor(
                  ownerId: _ownerId,
                  contactName: widget.contactName,
                );
                final picked = all
                    .where((m) => _selectedIds.contains(m.id) && !m.deletedForEveryone)
                    .map((m) => m.body)
                    .join('\n');
                setState(() => _selectedIds.clear());
                if (picked.isNotEmpty) {
                  await Clipboard.setData(ClipboardData(text: picked));
                  if (mounted) _showSnack('Copied selected text.');
                }
              },
              onStar: () {
                final store = SignTalkScope.of(context).conversations;
                final ids = _selectedIds.toList();
                setState(() => _selectedIds.clear());
                for (final id in ids) {
                  unawaited(
                    store.toggleStar(
                      ownerId: _ownerId,
                      contactName: widget.contactName,
                      messageId: id,
                    ),
                  );
                }
              },
              onDelete: () {
                final all = SignTalkScope.of(context).conversations.messagesFor(
                  ownerId: _ownerId,
                  contactName: widget.contactName,
                );
                unawaited(_handleMultiDelete(all));
              },
            )
          else
            _ConversationsHeader(
              contactName: widget.contactName,
              showBackButton: widget.showBackButton,
              onBack: widget.onBack,
              onTapProfile: (contact) => _showContactInfoSheet(contact),
              onAudioCall: isBlocked ? null : widget.onOpenAudioCall,
              onVideoCall: isBlocked
                  ? () => _showSnack('Unblock this user before calling.')
                  : widget.onOpenVideoCall,
              onMore: (contact) => _showMoreOptions(contact),
            ),
          const Divider(height: 1, color: SignTalkColors.border),
          Expanded(
            child: ListenableBuilder(
              listenable: SignTalkScope.of(context).conversations,
              builder: (context, _) {
                final allMessages = SignTalkScope.of(context).conversations
                    .messagesFor(
                      ownerId: _ownerId,
                      contactName: widget.contactName,
                    );

                // Track new messages without hijacking scroll if user is reading history.
                if (allMessages.length > _knownMessageCount) {
                  final delta = allMessages.length - _knownMessageCount;
                  final latestFromPeer =
                      allMessages.isNotEmpty && !allMessages.last.fromMe;
                  _knownMessageCount = allMessages.length;
                  if (_isNearBottom) {
                    _scrollToBottom(force: true);
                  } else if (latestFromPeer) {
                    WidgetsBinding.instance.addPostFrameCallback((_) {
                      if (mounted) {
                        setState(() => _unreadBelowCount += delta);
                      }
                    });
                  }
                } else if (allMessages.length != _knownMessageCount) {
                  _knownMessageCount = allMessages.length;
                }

                if (allMessages.isEmpty) {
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

                final visibleMessages = _starredOnly
                    ? allMessages.where((m) => m.starred).toList()
                    : allMessages;
                final queryClean = _searchQuery.trim().toLowerCase();
                final matchedIndices = <int>[
                  if (queryClean.isNotEmpty)
                    for (var i = 0; i < visibleMessages.length; i++)
                      if (!visibleMessages[i].deletedForEveryone &&
                          visibleMessages[i].body.toLowerCase().contains(queryClean))
                        i,
                ];
                final activeMatchedMsgIdx = matchedIndices.isEmpty
                    ? -1
                    : matchedIndices[_activeMatchCursor.clamp(0, matchedIndices.length - 1)];

                return Column(
                  children: [
                    if (_searchOpen)
                      _SearchMessagesBar(
                        controller: _searchController,
                        matchCount: matchedIndices.length,
                        currentMatch: matchedIndices.isEmpty
                            ? 0
                            : _activeMatchCursor.clamp(0, matchedIndices.length - 1) + 1,
                        onChanged: (q) => setState(() {
                          _searchQuery = q;
                          _activeMatchCursor = 0;
                        }),
                        onPrev: matchedIndices.isEmpty
                            ? null
                            : () {
                                setState(() {
                                  _activeMatchCursor =
                                      (_activeMatchCursor - 1 + matchedIndices.length) %
                                      matchedIndices.length;
                                });
                                _jumpToMessageId(
                                  visibleMessages[matchedIndices[_activeMatchCursor]].id,
                                );
                              },
                        onNext: matchedIndices.isEmpty
                            ? null
                            : () {
                                setState(() {
                                  _activeMatchCursor =
                                      (_activeMatchCursor + 1) % matchedIndices.length;
                                });
                                _jumpToMessageId(
                                  visibleMessages[matchedIndices[_activeMatchCursor]].id,
                                );
                              },
                        onClose: () => setState(() {
                          _searchOpen = false;
                          _searchQuery = '';
                          _searchController.clear();
                        }),
                      ),
                    if (_starredOnly)
                      Container(
                        width: double.infinity,
                        color: const Color(0xFFFFFBEB),
                        padding: const EdgeInsets.symmetric(
                          horizontal: 14,
                          vertical: 6,
                        ),
                        child: Row(
                          children: [
                            const Icon(
                              Icons.star_rounded,
                              size: 16,
                              color: Color(0xFFD97706),
                            ),
                            const SizedBox(width: 6),
                            Expanded(
                              child: Text(
                                'Showing ${visibleMessages.length} starred message(s)',
                                style: const TextStyle(
                                  fontSize: 12.5,
                                  fontWeight: FontWeight.w600,
                                  color: Color(0xFF92400E),
                                ),
                              ),
                            ),
                            TextButton(
                              onPressed: () => setState(() => _starredOnly = false),
                              style: TextButton.styleFrom(
                                visualDensity: VisualDensity.compact,
                                padding: const EdgeInsets.symmetric(horizontal: 8),
                              ),
                              child: const Text('Show all'),
                            ),
                          ],
                        ),
                      ),
                    Expanded(
                      child: visibleMessages.isEmpty
                          ? const Center(
                              child: Text(
                                'No starred messages yet.',
                                style: TextStyle(color: SignTalkColors.secondaryText),
                              ),
                            )
                          : Stack(
                              children: [
                                LayoutBuilder(
                                  builder: (context, listConstraints) {
                                    final maxBubbleWidth = math.min(
                                      listConstraints.maxWidth * 0.78,
                                      560.0,
                                    );
                                    return ListView.builder(
                                      controller: _scrollController,
                                      padding: const EdgeInsets.fromLTRB(12, 12, 12, 16),
                                      itemCount: visibleMessages.length,
                                      itemBuilder: (context, index) {
                                        final saved = visibleMessages[index];
                                        final key = _messageKeys.putIfAbsent(
                                          saved.id,
                                          () => GlobalKey(),
                                        );
                                        if (saved.cloudId != null) {
                                          _messageKeys[saved.cloudId!] = key;
                                        }
                                        final date = saved.createdAt.toLocal();
                                        final prev = index > 0 ? visibleMessages[index - 1] : null;
                                        final prevDate = prev?.createdAt.toLocal();
                                        final firstOfDay =
                                            prevDate == null ||
                                            !DateUtils.isSameDay(prevDate, date);
                                        final groupedWithPrev =
                                            !firstOfDay &&
                                            prev != null &&
                                            prev.fromMe == saved.fromMe &&
                                            prev.kind != 'call' &&
                                            saved.kind != 'call';
                                        final isHighlighted = index == activeMatchedMsgIdx;
                                        final isSelected = _selectedIds.contains(saved.id);
                                        final replySnippet = saved.replyTo == null
                                            ? null
                                            : ConversationStore.resolveReplySnippet(
                                                allMessages,
                                                saved.replyTo!,
                                              );

                                        return Column(
                                          key: key,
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
                                                top: firstOfDay
                                                    ? 0
                                                    : (groupedWithPrev ? 3 : 10),
                                              ),
                                              child: saved.kind == 'call'
                                                  ? _CallHistoryCard(
                                                      summary: saved.body,
                                                      timeLabel: _formatTime(date),
                                                      callMeta: saved.callMeta,
                                                      starred: saved.starred,
                                                      onCallBack: () {
                                                        final media = saved.callMeta?['mediaType']
                                                            ?.toString();
                                                        if (media == 'audio' &&
                                                            widget.onOpenAudioCall != null) {
                                                          widget.onOpenAudioCall!();
                                                        } else {
                                                          widget.onOpenVideoCall();
                                                        }
                                                      },
                                                      onLongPress: () => _showMessageActions(
                                                        saved,
                                                        currentContact,
                                                      ),
                                                    )
                                                  : _SwipeToReplyRow(
                                                      enabled: !saved.deletedForEveryone &&
                                                          _selectedIds.isEmpty,
                                                      onReply: () => _setReplyTarget(saved),
                                                      child: _InteractiveBubbleContainer(
                                                        selected: isSelected,
                                                        highlighted: isHighlighted,
                                                        onTap: _selectedIds.isNotEmpty
                                                            ? () => _toggleSelection(saved)
                                                            : null,
                                                        onLongPress: () => _showMessageActions(
                                                          saved,
                                                          currentContact,
                                                        ),
                                                        onSecondaryTap: () =>
                                                            _showMessageActions(
                                                              saved,
                                                              currentContact,
                                                            ),
                                                        child: _ChatBubble(
                                                          maxWidth: maxBubbleWidth,
                                                          stored: saved,
                                                          timeLabel: _formatTime(date),
                                                          resolvedReplySnippet: replySnippet,
                                                          onTapReplyQuote: saved.replyTo == null
                                                              ? null
                                                              : () => _jumpToMessageId(
                                                                    saved.replyTo!.messageId,
                                                                  ),
                                                          onTapReaction: (emoji) =>
                                                              _toggleReaction(saved, emoji),
                                                          onSpeak: () =>
                                                              unawaited(_speakMessage(saved.body)),
                                                        ),
                                                      ),
                                                    ),
                                            ),
                                          ],
                                        );
                                      },
                                    );
                                  },
                                ),
                                if (_showJumpToLatest || _unreadBelowCount > 0)
                                  Positioned(
                                    right: 12,
                                    bottom: 10,
                                    child: Material(
                                      elevation: 3,
                                      borderRadius: BorderRadius.circular(20),
                                      color: Colors.white,
                                      child: InkWell(
                                        borderRadius: BorderRadius.circular(20),
                                        onTap: () => _scrollToBottom(force: true),
                                        child: Container(
                                          padding: const EdgeInsets.symmetric(
                                            horizontal: 12,
                                            vertical: 7,
                                          ),
                                          decoration: BoxDecoration(
                                            borderRadius: BorderRadius.circular(20),
                                            border: Border.all(color: SignTalkColors.border),
                                          ),
                                          child: Row(
                                            mainAxisSize: MainAxisSize.min,
                                            children: [
                                              const Icon(
                                                Icons.keyboard_arrow_down_rounded,
                                                size: 18,
                                                color: _primaryBlue,
                                              ),
                                              const SizedBox(width: 4),
                                              Text(
                                                _unreadBelowCount > 0
                                                    ? '$_unreadBelowCount new'
                                                    : 'Latest',
                                                style: const TextStyle(
                                                  fontSize: 12,
                                                  fontWeight: FontWeight.w700,
                                                  color: _primaryBlue,
                                                ),
                                              ),
                                            ],
                                          ),
                                        ),
                                      ),
                                    ),
                                  ),
                              ],
                            ),
                    ),
                  ],
                );
              },
            ),
          ),
          if (isBlocked)
            Container(
              width: double.infinity,
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
              color: const Color(0xFFFEF2F2),
              child: Row(
                children: [
                  const Icon(
                    Icons.block_outlined,
                    size: 18,
                    color: SignTalkColors.callRed,
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      'You blocked ${currentContact?.name ?? widget.contactName}. Unblock to resume calls and messages.',
                      style: const TextStyle(
                        fontSize: 12.5,
                        fontWeight: FontWeight.w600,
                        color: SignTalkColors.callRed,
                      ),
                    ),
                  ),
                  TextButton(
                    onPressed: () => unawaited(
                      privacy.unblockUser(
                        ownerId: _ownerId,
                        targetUserId:
                            currentContact?.username ?? widget.contactName,
                        targetUid: currentContact?.authUid ?? '',
                      ),
                    ),
                    child: const Text('Unblock'),
                  ),
                ],
              ),
            )
          else if (lockedUntilAccepted)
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
            if (_editingMessage != null)
              _ReplyEditBanner(
                icon: Icons.edit_outlined,
                title: 'Editing message',
                preview: _editingMessage!.body,
                onCancel: () => setState(() {
                  _editingMessage = null;
                  _inputController.clear();
                }),
              )
            else if (_replyTarget != null)
              _ReplyEditBanner(
                icon: Icons.reply_rounded,
                title: _replyTarget!.fromMe
                    ? 'Replying to You'
                    : 'Replying to ${currentContact?.name ?? widget.contactName}',
                preview: _replyTarget!.body,
                onCancel: () => setState(() => _replyTarget = null),
              ),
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
              editing: _editingMessage != null,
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
      },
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
        padding: EdgeInsets.fromLTRB(showBackButton ? 2 : 14, 6, 4, 6),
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
                padding: EdgeInsets.zero,
                constraints: const BoxConstraints(minWidth: 40, minHeight: 44),
                onPressed: onBack,
              ),
            Expanded(
              child: InkWell(
                onTap: () => onTapProfile(contact),
                borderRadius: BorderRadius.circular(10),
                child: Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 2,
                    vertical: 4,
                  ),
                  child: Row(
                    children: [
                      _ContactAvatar(
                        name: displayTitle,
                        photoUrl: contact?.photoUrl ?? '',
                        isOnline: isOnline,
                      ),
                      const SizedBox(width: 8),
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
                padding: EdgeInsets.zero,
                constraints: const BoxConstraints(minWidth: 40, minHeight: 44),
                onPressed: onAudioCall,
              ),
            IconButton(
              icon: const Icon(
                Icons.videocam_outlined,
                color: _ConversationsScreenState._primaryBlue,
                size: 23,
              ),
              tooltip: 'Video call $displayTitle',
              padding: EdgeInsets.zero,
              constraints: const BoxConstraints(minWidth: 40, minHeight: 44),
              onPressed: onVideoCall,
            ),
            IconButton(
              icon: const Icon(
                Icons.more_vert_rounded,
                color: SignTalkColors.secondaryText,
                size: 22,
              ),
              tooltip: 'Conversation options',
              padding: EdgeInsets.zero,
              constraints: const BoxConstraints(minWidth: 40, minHeight: 44),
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
    required this.stored,
    required this.timeLabel,
    required this.maxWidth,
    required this.onSpeak,
    required this.onTapReaction,
    this.resolvedReplySnippet,
    this.onTapReplyQuote,
  });

  final StoredChatMessage stored;
  final String timeLabel;
  final double maxWidth;
  final VoidCallback onSpeak;
  final ValueChanged<String> onTapReaction;
  final String? resolvedReplySnippet;
  final VoidCallback? onTapReplyQuote;

  @override
  Widget build(BuildContext context) {
    final fromMe = stored.fromMe;
    final deleted = stored.deletedForEveryone;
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

    final kind = ChatMessageKind.values.firstWhere(
      (k) => k.name == stored.kind,
      orElse: () => ChatMessageKind.typed,
    );
    final showSourceBadge = !deleted && kind != ChatMessageKind.typed;
    final sourceIcon = kind == ChatMessageKind.recognizedSign
        ? Icons.back_hand_outlined
        : Icons.mic_none_outlined;
    final sourceLabel = kind == ChatMessageKind.recognizedSign
        ? 'Signed'
        : 'Spoken';

    final reactionCounts = <String, int>{};
    for (final emoji in stored.reactions.values) {
      if (emoji.isNotEmpty) {
        reactionCounts[emoji] = (reactionCounts[emoji] ?? 0) + 1;
      }
    }

    return Align(
      alignment: fromMe ? Alignment.centerRight : Alignment.centerLeft,
      child: Column(
        crossAxisAlignment: fromMe
            ? CrossAxisAlignment.end
            : CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          ConstrainedBox(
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
                      if (!deleted && stored.forwarded) ...[
                        const Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Icon(
                              Icons.shortcut_rounded,
                              size: 13,
                              color: SignTalkColors.secondaryText,
                            ),
                            SizedBox(width: 4),
                            Text(
                              'Forwarded',
                              style: TextStyle(
                                fontSize: 11,
                                fontStyle: FontStyle.italic,
                                color: SignTalkColors.secondaryText,
                              ),
                            ),
                          ],
                        ),
                        const SizedBox(height: 3),
                      ],
                      if (!deleted && stored.replyTo != null) ...[
                        InkWell(
                          onTap: onTapReplyQuote,
                          borderRadius: BorderRadius.circular(8),
                          child: Container(
                            padding: const EdgeInsets.fromLTRB(8, 5, 8, 5),
                            decoration: BoxDecoration(
                              color: fromMe
                                  ? Colors.white.withValues(alpha: 0.65)
                                  : const Color(0xFFF3F5F8),
                              borderRadius: BorderRadius.circular(8),
                              border: const Border(
                                left: BorderSide(
                                  color: _ConversationsScreenState._primaryBlue,
                                  width: 3,
                                ),
                              ),
                            ),
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Text(
                                  stored.replyTo!.senderLabel,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: const TextStyle(
                                    fontSize: 11.5,
                                    fontWeight: FontWeight.w700,
                                    color:
                                        _ConversationsScreenState._primaryBlue,
                                  ),
                                ),
                                const SizedBox(height: 1),
                                Text(
                                  resolvedReplySnippet ?? stored.replyTo!.snippet,
                                  maxLines: 2,
                                  overflow: TextOverflow.ellipsis,
                                  style: const TextStyle(
                                    fontSize: 12,
                                    color: SignTalkColors.secondaryText,
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ),
                        const SizedBox(height: 6),
                      ],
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
                          deleted ? 'This message was deleted' : stored.body,
                          softWrap: true,
                          style: TextStyle(
                            fontSize: 15.5,
                            height: 1.38,
                            fontStyle: deleted
                                ? FontStyle.italic
                                : FontStyle.normal,
                            color: deleted
                                ? SignTalkColors.secondaryText
                                : SignTalkColors.primaryText,
                          ),
                        ),
                      ),
                      const SizedBox(height: 4),
                      Align(
                        alignment: Alignment.centerRight,
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            if (!deleted)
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
                            if (stored.starred) ...[
                              const SizedBox(width: 3),
                              const Icon(
                                Icons.star_rounded,
                                size: 13,
                                color: Color(0xFFD97706),
                              ),
                            ],
                            if (!deleted && stored.editedAt != null) ...[
                              const SizedBox(width: 4),
                              const Text(
                                'Edited',
                                style: TextStyle(
                                  fontSize: 11,
                                  color: SignTalkColors.secondaryText,
                                ),
                              ),
                            ],
                            const SizedBox(width: 6),
                            Text(
                              timeLabel,
                              style: const TextStyle(
                                fontSize: 11.5,
                                color: SignTalkColors.secondaryText,
                              ),
                            ),
                            if (fromMe && stored.sendFailed) ...[
                              const SizedBox(width: 4),
                              const Icon(
                                Icons.error_outline_rounded,
                                size: 14,
                                color: SignTalkColors.callRed,
                              ),
                            ] else if (fromMe && stored.cloudId != null) ...[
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
          if (!deleted && reactionCounts.isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(top: 3),
              child: Wrap(
                spacing: 4,
                children: [
                  for (final entry in reactionCounts.entries)
                    InkWell(
                      onTap: () => onTapReaction(entry.key),
                      borderRadius: BorderRadius.circular(12),
                      child: Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 7,
                          vertical: 2,
                        ),
                        decoration: BoxDecoration(
                          color: Colors.white,
                          borderRadius: BorderRadius.circular(12),
                          border: Border.all(color: SignTalkColors.border),
                        ),
                        child: Text(
                          entry.value > 1
                              ? '${entry.key} ${entry.value}'
                              : entry.key,
                          style: const TextStyle(fontSize: 12.5),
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

class _SwipeToReplyRow extends StatefulWidget {
  const _SwipeToReplyRow({
    required this.enabled,
    required this.onReply,
    required this.child,
  });

  final bool enabled;
  final VoidCallback onReply;
  final Widget child;

  @override
  State<_SwipeToReplyRow> createState() => _SwipeToReplyRowState();
}

class _SwipeToReplyRowState extends State<_SwipeToReplyRow> {
  double _dragX = 0;

  @override
  Widget build(BuildContext context) {
    if (!widget.enabled) return widget.child;
    return GestureDetector(
      behavior: HitTestBehavior.translucent,
      onHorizontalDragUpdate: (details) {
        if (details.delta.dx > 0 || _dragX > 0) {
          setState(() {
            _dragX = (_dragX + details.delta.dx).clamp(0.0, 56.0);
          });
        }
      },
      onHorizontalDragEnd: (_) {
        if (_dragX >= 36) {
          widget.onReply();
        }
        if (_dragX != 0) {
          setState(() => _dragX = 0);
        }
      },
      onHorizontalDragCancel: () {
        if (_dragX != 0) setState(() => _dragX = 0);
      },
      child: Stack(
        alignment: Alignment.centerLeft,
        children: [
          if (_dragX > 6)
            Opacity(
              opacity: (_dragX / 44).clamp(0.0, 1.0),
              child: const Padding(
                padding: EdgeInsets.only(left: 4),
                child: Icon(
                  Icons.reply_rounded,
                  size: 20,
                  color: _ConversationsScreenState._primaryBlue,
                ),
              ),
            ),
          Transform.translate(
            offset: Offset(_dragX, 0),
            child: widget.child,
          ),
        ],
      ),
    );
  }
}

class _InteractiveBubbleContainer extends StatelessWidget {
  const _InteractiveBubbleContainer({
    required this.selected,
    required this.highlighted,
    required this.onLongPress,
    required this.onSecondaryTap,
    required this.child,
    this.onTap,
  });

  final bool selected;
  final bool highlighted;
  final VoidCallback? onTap;
  final VoidCallback onLongPress;
  final VoidCallback onSecondaryTap;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      behavior: HitTestBehavior.translucent,
      onTap: onTap,
      onLongPress: onLongPress,
      onSecondaryTap: onSecondaryTap,
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 140),
        padding: const EdgeInsets.symmetric(horizontal: 2, vertical: 1),
        decoration: BoxDecoration(
          color: selected
              ? const Color(0x26087BEA)
              : (highlighted ? const Color(0x26F59E0B) : Colors.transparent),
          borderRadius: BorderRadius.circular(14),
        ),
        child: child,
      ),
    );
  }
}

class _CallHistoryCard extends StatelessWidget {
  const _CallHistoryCard({
    required this.summary,
    required this.timeLabel,
    required this.callMeta,
    required this.starred,
    required this.onCallBack,
    required this.onLongPress,
  });

  final String summary;
  final String timeLabel;
  final Map<String, dynamic>? callMeta;
  final bool starred;
  final VoidCallback onCallBack;
  final VoidCallback onLongPress;

  @override
  Widget build(BuildContext context) {
    final media = callMeta?['mediaType']?.toString() ?? 'video';
    final isAudio = media == 'audio' || callMeta?['audioOnly'] == true;
    final outcome = callMeta?['outcome']?.toString() ?? 'completed';
    final isWarning =
        outcome == 'missed' || outcome == 'declined' || outcome == 'failed';

    return Center(
      child: GestureDetector(
        onLongPress: onLongPress,
        onSecondaryTap: onLongPress,
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 360),
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
            decoration: BoxDecoration(
              color: Colors.white,
              borderRadius: BorderRadius.circular(12),
              border: Border.all(color: SignTalkColors.border),
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                CircleAvatar(
                  radius: 16,
                  backgroundColor: isWarning
                      ? const Color(0xFFFEE2E2)
                      : const Color(0xFFEAF3FF),
                  child: Icon(
                    isAudio
                        ? Icons.call_outlined
                        : Icons.videocam_outlined,
                    size: 16,
                    color: isWarning
                        ? SignTalkColors.callRed
                        : _ConversationsScreenState._primaryBlue,
                  ),
                ),
                const SizedBox(width: 10),
                Flexible(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Flexible(
                            child: Text(
                              summary,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: const TextStyle(
                                fontSize: 13,
                                fontWeight: FontWeight.w700,
                                color: SignTalkColors.primaryText,
                              ),
                            ),
                          ),
                          if (starred) ...[
                            const SizedBox(width: 4),
                            const Icon(
                              Icons.star_rounded,
                              size: 13,
                              color: Color(0xFFD97706),
                            ),
                          ],
                        ],
                      ),
                      Text(
                        timeLabel,
                        style: const TextStyle(
                          fontSize: 11.5,
                          color: SignTalkColors.secondaryText,
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(width: 8),
                TextButton(
                  onPressed: onCallBack,
                  style: TextButton.styleFrom(
                    visualDensity: VisualDensity.compact,
                    padding: const EdgeInsets.symmetric(horizontal: 8),
                  ),
                  child: const Text('Call back'),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _ReplyEditBanner extends StatelessWidget {
  const _ReplyEditBanner({
    required this.icon,
    required this.title,
    required this.preview,
    required this.onCancel,
  });

  final IconData icon;
  final String title;
  final String preview;
  final VoidCallback onCancel;

  @override
  Widget build(BuildContext context) {
    return Container(
      width: double.infinity,
      color: Colors.white,
      padding: const EdgeInsets.fromLTRB(12, 8, 8, 4),
      child: Container(
        padding: const EdgeInsets.fromLTRB(10, 6, 4, 6),
        decoration: BoxDecoration(
          color: const Color(0xFFF3F6FA),
          borderRadius: BorderRadius.circular(10),
          border: const Border(
            left: BorderSide(
              color: _ConversationsScreenState._primaryBlue,
              width: 3,
            ),
          ),
        ),
        child: Row(
          children: [
            Icon(
              icon,
              size: 16,
              color: _ConversationsScreenState._primaryBlue,
            ),
            const SizedBox(width: 8),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    title,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      fontSize: 12,
                      fontWeight: FontWeight.w700,
                      color: _ConversationsScreenState._primaryBlue,
                    ),
                  ),
                  Text(
                    preview,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      fontSize: 12.5,
                      color: SignTalkColors.secondaryText,
                    ),
                  ),
                ],
              ),
            ),
            IconButton(
              onPressed: onCancel,
              tooltip: 'Cancel',
              icon: const Icon(Icons.close, size: 18),
              constraints: const BoxConstraints(minWidth: 36, minHeight: 36),
            ),
          ],
        ),
      ),
    );
  }
}

class _SelectionHeaderBar extends StatelessWidget {
  const _SelectionHeaderBar({
    required this.count,
    required this.onClose,
    required this.onCopy,
    required this.onStar,
    required this.onDelete,
  });

  final int count;
  final VoidCallback onClose;
  final VoidCallback onCopy;
  final VoidCallback onStar;
  final VoidCallback onDelete;

  @override
  Widget build(BuildContext context) {
    return Material(
      color: const Color(0xFFEAF3FF),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 6),
        child: Row(
          children: [
            IconButton(
              onPressed: onClose,
              tooltip: 'Cancel selection',
              icon: const Icon(Icons.close),
              constraints: const BoxConstraints(minWidth: 48, minHeight: 48),
            ),
            Expanded(
              child: Text(
                '$count selected',
                style: const TextStyle(
                  fontSize: 16,
                  fontWeight: FontWeight.w700,
                  color: SignTalkColors.primaryText,
                ),
              ),
            ),
            IconButton(
              onPressed: onStar,
              tooltip: 'Star selected',
              icon: const Icon(Icons.star_outline_rounded),
              constraints: const BoxConstraints(minWidth: 48, minHeight: 48),
            ),
            IconButton(
              onPressed: onCopy,
              tooltip: 'Copy selected',
              icon: const Icon(Icons.copy_rounded),
              constraints: const BoxConstraints(minWidth: 48, minHeight: 48),
            ),
            IconButton(
              onPressed: onDelete,
              tooltip: 'Delete selected',
              icon: const Icon(Icons.delete_outline_rounded, color: SignTalkColors.callRed),
              constraints: const BoxConstraints(minWidth: 48, minHeight: 48),
            ),
          ],
        ),
      ),
    );
  }
}

class _SearchMessagesBar extends StatelessWidget {
  const _SearchMessagesBar({
    required this.controller,
    required this.matchCount,
    required this.currentMatch,
    required this.onChanged,
    required this.onClose,
    this.onPrev,
    this.onNext,
  });

  final TextEditingController controller;
  final int matchCount;
  final int currentMatch;
  final ValueChanged<String> onChanged;
  final VoidCallback? onPrev;
  final VoidCallback? onNext;
  final VoidCallback onClose;

  @override
  Widget build(BuildContext context) {
    return Container(
      color: Colors.white,
      padding: const EdgeInsets.fromLTRB(12, 6, 8, 6),
      child: Row(
        children: [
          Expanded(
            child: TextField(
              controller: controller,
              autofocus: true,
              onChanged: onChanged,
              decoration: InputDecoration(
                hintText: 'Search in conversation…',
                isDense: true,
                filled: true,
                fillColor: const Color(0xFFF5F6F8),
                prefixIcon: const Icon(Icons.search, size: 18),
                contentPadding: const EdgeInsets.symmetric(
                  horizontal: 10,
                  vertical: 8,
                ),
                border: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(12),
                  borderSide: BorderSide.none,
                ),
              ),
            ),
          ),
          if (controller.text.trim().isNotEmpty) ...[
            const SizedBox(width: 8),
            Text(
              '$currentMatch/$matchCount',
              style: const TextStyle(
                fontSize: 12.5,
                fontWeight: FontWeight.w600,
                color: SignTalkColors.secondaryText,
              ),
            ),
            IconButton(
              onPressed: onPrev,
              tooltip: 'Previous match',
              icon: const Icon(Icons.keyboard_arrow_up_rounded),
              constraints: const BoxConstraints(minWidth: 36, minHeight: 36),
            ),
            IconButton(
              onPressed: onNext,
              tooltip: 'Next match',
              icon: const Icon(Icons.keyboard_arrow_down_rounded),
              constraints: const BoxConstraints(minWidth: 36, minHeight: 36),
            ),
          ],
          IconButton(
            onPressed: onClose,
            tooltip: 'Close search',
            icon: const Icon(Icons.close),
            constraints: const BoxConstraints(minWidth: 36, minHeight: 36),
          ),
        ],
      ),
    );
  }
}

class _InfoRow extends StatelessWidget {
  const _InfoRow({required this.label, required this.value});

  final String label;
  final String value;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 5),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(
            width: 88,
            child: Text(
              label,
              style: const TextStyle(
                fontSize: 13,
                fontWeight: FontWeight.w600,
                color: SignTalkColors.secondaryText,
              ),
            ),
          ),
          Expanded(
            child: Text(
              value,
              style: const TextStyle(
                fontSize: 13.5,
                color: SignTalkColors.primaryText,
              ),
            ),
          ),
        ],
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
    this.editing = false,
  });

  final TextEditingController controller;
  final bool dictating;
  final bool showEmoji;
  final bool showSign;
  final bool editing;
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
                    child: SizedBox(
                      width: 48,
                      height: 48,
                      child: Icon(
                        editing ? Icons.check_rounded : Icons.send_rounded,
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
