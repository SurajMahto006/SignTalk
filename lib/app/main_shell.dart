import 'dart:async';

import 'package:flutter/material.dart';

import 'sign_talk_scope.dart';
import '../screens/contacts/contacts_screen.dart';
import '../screens/conversations/contact_list_screen.dart';
import '../screens/conversations/conversations_screen.dart';
import '../screens/conversations/video_call_screen.dart';
import '../screens/home/home_screen.dart';
import '../screens/learn/learn_isl_screen.dart';
import '../screens/logs/logs_screen.dart';
import '../screens/settings/settings_screen.dart';
import '../screens/translate/sign_to_text_screen.dart';
import '../screens/translate/speech_to_text_screen.dart';
import '../services/auth/auth_service.dart';
import '../services/cloud/cloud_database.dart';
import '../services/cloud/web_unload_stub.dart'
    if (dart.library.js_interop) '../services/cloud/web_unload_web.dart';
import '../services/contacts/contact_item.dart';
import '../services/contacts/contacts_service.dart';
import '../services/permissions/device_permission_status.dart';
import '../services/privacy/privacy_safety_service.dart';
import '../services/webrtc/call_presence.dart';
import '../theme/sign_talk_colors.dart';
import '../widgets/sign_talk_logo.dart';

class MainShell extends StatefulWidget {
  const MainShell({super.key, required this.permissionStatus});

  final DevicePermissionStatus permissionStatus;

  @override
  State<MainShell> createState() => _MainShellState();
}

class _MainShellState extends State<MainShell> with WidgetsBindingObserver {
  int _selectedIndex = 0;
  bool _videoCallOpen = false;
  bool _outgoingCall = true;
  bool _audioOnlyCall = false;
  String? _activeTool;
  int _conversationsSession = 0;
  String? _chatContact;
  String _contactName = 'Demo contact';
  String _peerUserId = '';
  String _callRoomId = '';
  IncomingCall? _incoming;
  Timer? _incomingTimeout;
  Timer? _presenceHeartbeat;
  final _presence = CallPresence();
  StreamSubscription<IncomingCall>? _incomingSub;
  StreamSubscription<({String roomId, String fromUserId, String reason})>?
  _cancelSub;
  StreamSubscription<PresenceEvent>? _presenceSub;
  StreamSubscription<LiveChatMessage>? _chatSub;
  final Map<String, StreamSubscription<List<Map<String, dynamic>>>>
  _sharedChatSubs = {};
  StreamSubscription<List<Map<String, dynamic>>>? _cloudCallSub;
  String? _syncedCloudUserId;
  AuthService? _authListened;
  ContactsService? _contactsListened;
  PrivacySafetyService? _privacyListened;
  int _contactsInitialTab = 0;

  static const _tabLabels = ['Home', 'Logs', 'Chats', 'Settings'];

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    registerPageUnloadHandler(() {
      final uid = _syncedCloudUserId;
      if (uid != null && uid.isNotEmpty) {
        unawaited(CloudDatabase.instance.updatePresence(userId: uid, online: false));
      }
    });

    _incomingSub = _presence.incoming.listen((call) {
      if (!mounted) return;
      final scope = SignTalkScope.of(context);
      final prefs = SignTalkScope.preferencesOf(context);
      final privacy = SignTalkScope.privacyOf(context);
      final me = scope.authService.currentUser?.userId ?? AuthService.demoUserId;
      final pSettings = privacy.settingsFor(me);
      if (privacy.isBlocked(ownerId: me, targetIdentifier: call.fromUserId)) {
        _presence.respond(
          toUserId: call.fromUserId,
          accepted: false,
          roomId: call.roomId,
        );
        return;
      }
      if ((!prefs.allowUnknownCallers || pSettings.contactsOnlyCalls) &&
          scope.contactsService?.isCloudBound == true &&
          scope.contactsService?.isContact(call.fromUserId) != true) {
        _presence.respond(
          toUserId: call.fromUserId,
          accepted: false,
          roomId: call.roomId,
        );
        return;
      }
      if (_videoCallOpen) {
        _presence.respond(
          toUserId: call.fromUserId,
          accepted: false,
          roomId: call.roomId,
        );
        return;
      }
      if (_incoming?.roomId == call.roomId) return;
      // Close any modal bottom sheet or dialog so incoming call popup always surfaces immediately.
      Navigator.of(context).popUntil((route) => route.isFirst);
      _incomingTimeout?.cancel();
      _incomingTimeout = Timer(const Duration(seconds: 35), () {
        if (!mounted) return;
        final missed = _incoming;
        if (missed != null && missed.roomId == call.roomId) {
          setState(() => _incoming = null);
          _notifyMissedCall(missed);
        }
      });
      setState(() => _incoming = call);
      _presence.acknowledgeRinging(
        toUserId: call.fromUserId,
        roomId: call.roomId,
      );
    });

    _cancelSub = _presence.cancellations.listen((cancel) {
      if (!mounted) return;
      final current = _incoming;
      if (current != null && current.roomId == cancel.roomId) {
        _incomingTimeout?.cancel();
        _incomingTimeout = null;
        setState(() => _incoming = null);
        if (cancel.reason != 'handled_elsewhere' && cancel.reason != 'ended') {
          _notifyMissedCall(current);
        }
      }
    });

    _presenceSub = _presence.presenceUpdates.listen((event) {
      if (!mounted) return;
      SignTalkScope.contactsOf(context).applyLivePresence(
        userId: event.userId,
        online: event.online,
        lastSeen: event.lastSeen,
      );
    });

    _chatSub = _presence.chats.listen((chat) {
      if (!mounted) return;
      final scope = SignTalkScope.of(context);
      final me =
          scope.authService.currentUser?.userId ?? AuthService.demoUserId;
      final senderKey = chat.fromUserId.trim().isNotEmpty
          ? chat.fromUserId.trim().toLowerCase()
          : chat.fromName.trim();
      if (senderKey.isEmpty) return;
      if (SignTalkScope.privacyOf(context).isBlocked(
        ownerId: me,
        targetIdentifier: senderKey,
      )) {
        return;
      }
      if (scope.contactsService?.isCloudBound == true &&
          scope.contactsService?.isContact(senderKey) != true) {
        return;
      }
      unawaited(scope.contacts.ensure(ownerId: me, name: senderKey));
      unawaited(
        scope.conversations.append(
          ownerId: me,
          contactName: senderKey,
          kind: 'typed',
          body: chat.body,
          createdAt: DateTime.now(),
          fromMe: false,
        ),
      );
      unawaited(
        scope.activityLogs.addChat(
          ownerId: me,
          contactName: senderKey,
          preview: chat.body,
        ),
      );
    });
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    final uid = _syncedCloudUserId;
    if (uid == null || uid.isEmpty) return;
    if (state == AppLifecycleState.resumed) {
      unawaited(CloudDatabase.instance.updatePresence(userId: uid, online: true));
      _presence.start(uid);
    } else if (state == AppLifecycleState.paused ||
        state == AppLifecycleState.detached) {
      unawaited(CloudDatabase.instance.updatePresence(userId: uid, online: false));
    }
  }

  void _notifyMissedCall(IncomingCall call) {
    if (!mounted) return;
    final kind = call.audioOnly ? 'audio' : 'video';
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text('Missed $kind call from ${call.fromName} (@${call.fromUserId})'),
        behavior: SnackBarBehavior.floating,
      ),
    );
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final scope = SignTalkScope.of(context);
    final auth = scope.authService;
    if (!identical(_authListened, auth)) {
      _authListened?.removeListener(_syncPresence);
      _authListened = auth;
      auth.addListener(_syncPresence);
    }
    final contactsService = scope.contactsService;
    if (contactsService != null &&
        !identical(_contactsListened, contactsService)) {
      _contactsListened?.removeListener(_syncContactsToBook);
      _contactsListened = contactsService;
      contactsService.addListener(_syncContactsToBook);
    }
    final privacy = SignTalkScope.privacyOf(context);
    if (!identical(_privacyListened, privacy)) {
      _privacyListened?.removeListener(_syncPrivacyState);
      _privacyListened = privacy;
      privacy.addListener(_syncPrivacyState);
    }
    _syncPresence();
    _syncContactsToBook();
    _syncPrivacyState();
  }

  void _syncPrivacyState() {
    if (!mounted) return;
    final scope = SignTalkScope.of(context);
    final privacy = SignTalkScope.privacyOf(context);
    final ownerId =
        scope.authService.currentUser?.userId ?? AuthService.demoUserId;
    final blocked = privacy.blockedHandlesFor(ownerId);
    final settings = privacy.settingsFor(ownerId);
    _contactsListened?.updateBlockedHandles(blocked);
    _presence.syncBlockedUsers(blocked);
    _presence.setPresencePrivacy(
      shareOnline: settings.shareOnlineStatus,
      shareLastSeen: settings.shareLastSeen,
    );
    if (_videoCallOpen &&
        privacy.isBlocked(ownerId: ownerId, targetIdentifier: _peerUserId)) {
      setState(() => _videoCallOpen = false);
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _incomingTimeout?.cancel();
    _presenceHeartbeat?.cancel();
    for (final sub in _sharedChatSubs.values) {
      unawaited(sub.cancel());
    }
    _sharedChatSubs.clear();
    unawaited(_cloudCallSub?.cancel());
    _cloudCallSub = null;
    _authListened?.removeListener(_syncPresence);
    _contactsListened?.removeListener(_syncContactsToBook);
    _privacyListened?.removeListener(_syncPrivacyState);
    _contactsListened?.unbind(notify: false);
    _privacyListened?.unbind();
    unawaited(_incomingSub?.cancel());
    unawaited(_cancelSub?.cancel());
    unawaited(_presenceSub?.cancel());
    unawaited(_chatSub?.cancel());
    _presence.dispose();
    super.dispose();
  }

  void _syncContactsToBook() {
    final service = _contactsListened;
    if (service == null || !mounted) return;
    final scope = SignTalkScope.of(context);
    final user = scope.authService.currentUser;
    final ownerId = user?.userId ?? AuthService.demoUserId;
    final isDemo = ownerId == AuthService.demoUserId || ownerId == 'demo';

    if (service.isCloudBound && !isDemo) {
      final handles = [
        for (final c in service.savedContacts)
          if (c.username.trim().isNotEmpty) c.username.trim().toLowerCase(),
      ];
      unawaited(scope.contacts.syncAcceptedHandles(ownerId, handles));
      _presence.subscribePresence(handles);
      _syncSharedChatListeners(ownerId, handles);
      return;
    }

    for (final c in service.savedContacts) {
      final key = c.username.trim().isNotEmpty ? c.username.trim() : c.name.trim();
      if (key.isNotEmpty) {
        unawaited(scope.contacts.ensure(ownerId: ownerId, name: key));
      }
    }
  }

  void _syncSharedChatListeners(String ownerId, List<String> peerHandles) {
    final needed = peerHandles.toSet();
    for (final existing in _sharedChatSubs.keys.toList()) {
      if (!needed.contains(existing)) {
        unawaited(_sharedChatSubs.remove(existing)?.cancel());
      }
    }
    for (final peer in needed) {
      if (_sharedChatSubs.containsKey(peer)) continue;
      _sharedChatSubs[peer] = CloudDatabase.instance
          .watchSharedMessages(userA: ownerId, userB: peer)
          .listen((docs) {
        if (!mounted) return;
        final scope = SignTalkScope.of(context);
        unawaited(
          scope.conversations.applySharedSnapshot(
            ownerId: ownerId,
            peerUserId: peer,
            docs: docs,
          ),
        );
      });
    }
  }

  void _syncPresence() {
    final user = _authListened?.currentUser;
    final id = user?.userId;
    if (user == null || id == null || id.trim().isEmpty) {
      _presence.stop();
      _presenceHeartbeat?.cancel();
      _presenceHeartbeat = null;
      _incomingTimeout?.cancel();
      _incomingTimeout = null;
      if (_incoming != null || _videoCallOpen) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (!mounted) return;
          setState(() {
            _incoming = null;
            _videoCallOpen = false;
          });
        });
      }
      _contactsListened?.unbind(notify: false);
      _privacyListened?.unbind();
      for (final sub in _sharedChatSubs.values) {
        unawaited(sub.cancel());
      }
      _sharedChatSubs.clear();
      unawaited(_cloudCallSub?.cancel());
      _cloudCallSub = null;
      _syncedCloudUserId = null;
      return;
    }

    final onlineAllowed = SignTalkScope.preferencesOf(context).sharePresence &&
        SignTalkScope.privacyOf(context).settingsFor(id).shareOnlineStatus;
    _presence.start(id);
    if (_syncedCloudUserId != id &&
        id != AuthService.demoUserId &&
        id != 'demo') {
      _syncedCloudUserId = id;
      SignTalkScope.privacyOf(context).bindCloudUser(user);
      unawaited(
        CloudDatabase.instance.syncPublicProfile(
          userId: user.userId,
          name: user.name,
          role: user.role,
          online: onlineAllowed,
        ),
      );
      _presenceHeartbeat?.cancel();
      _presenceHeartbeat = Timer.periodic(const Duration(seconds: 25), (_) {
        final show = SignTalkScope.preferencesOf(context).sharePresence;
        unawaited(CloudDatabase.instance.updatePresence(userId: id, online: show));
      });
      _contactsListened?.bindUser(
        user,
        onIncomingNotification: (req) {
          if (!mounted) return;
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(
              content: Text(
                'Connection request from ${req.user.name} (${req.user.displayHandle})',
              ),
              behavior: SnackBarBehavior.floating,
              action: SnackBarAction(
                label: 'View',
                onPressed: () {
                  setState(() {
                    _contactsInitialTab = 1;
                    _activeTool = 'contacts';
                  });
                },
              ),
            ),
          );
        },
      );
      unawaited(_cloudCallSub?.cancel());
      final authUid = CloudDatabase.instance.currentAuthUid ?? '';
      if (authUid.isNotEmpty) {
        _cloudCallSub = CloudDatabase.instance.watchCloudCalls(authUid).listen((
          docs,
        ) {
          if (!mounted) return;
          unawaited(
            SignTalkScope.of(context).activityLogs.mergeCloudCalls(
              ownerId: id,
              docs: docs,
            ),
          );
        });
      }
      unawaited(_hydrateCloudData(id));
    }
  }

  Future<void> _hydrateCloudData(String ownerId) async {
    if (!mounted) return;
    final scope = SignTalkScope.of(context);
    await scope.contacts.syncFromCloud(ownerId);
    if (!mounted) return;
    await scope.conversations.syncFromCloud(
      ownerId: ownerId,
      contacts: scope.contacts.contactsFor(ownerId),
    );
  }

  @override
  Widget build(BuildContext context) {
    final viewportWidth = MediaQuery.sizeOf(context).width;
    final useSidebar = viewportWidth >= 840;
    final expandedSidebar = viewportWidth >= 1120;
    final canPopShell = _selectedIndex == 0 &&
        _activeTool == null &&
        !_videoCallOpen &&
        _incoming == null &&
        _chatContact == null;

    final hideBottomNav =
        _videoCallOpen ||
        _incoming != null ||
        (!useSidebar && _selectedIndex == 2 && _chatContact != null);

    final mainContent = _incoming != null && !_videoCallOpen
        ? _IncomingCallView(
            call: _incoming!,
            onAccept: _acceptIncoming,
            onDecline: _declineIncoming,
          )
        : _videoCallOpen
        ? VideoCallScreen(
            contactName: _contactName,
            peerUserId: _peerUserId,
            roomId: _callRoomId,
            outgoing: _outgoingCall,
            audioOnly: _audioOnlyCall,
            presence: _presence,
            onSimultaneousIncoming: () {
              if (!mounted) return;
              setState(() => _videoCallOpen = false);
            },
            onClose: () => setState(() => _videoCallOpen = false),
          )
        : _activeTool == 'contacts'
        ? ContactsScreen(
            initialTabIndex: _contactsInitialTab,
            onBack: _closeTool,
            onOpenChat: (handleOrName) {
              _closeTool();
              _openContactConversation(handleOrName);
            },
            onOpenVideoCall: (handleOrName) {
              _closeTool();
              _openContactVideoCall(handleOrName);
            },
          )
        : _activeTool == 'sign'
        ? SignToTextScreen(
            onBack: _closeTool,
            onOpenSettings: _openSettings,
            onSendToConversations: _sendSignTextToConversation,
          )
        : _activeTool == 'speech'
        ? SpeechToTextScreen(
            onBack: _closeTool,
            onOpenSettings: _openSettings,
            onSendToConversations: _sendSpeechTextToConversation,
          )
        : _activeTool == 'learn'
        ? LearnIslScreen(onBack: _closeTool)
        : _buildTabBody(splitPaneChat: useSidebar);

    return PopScope(
      canPop: canPopShell,
      onPopInvokedWithResult: (didPop, _) {
        if (didPop) return;
        if (_incoming != null) {
          _declineIncoming();
          return;
        }
        setState(() {
          if (_videoCallOpen) {
            _videoCallOpen = false;
          } else if (_activeTool != null) {
            _activeTool = null;
          } else if (_chatContact != null) {
            _chatContact = null;
          } else if (_selectedIndex != 0) {
            _selectedIndex = 0;
          }
        });
      },
      child: Scaffold(
        backgroundColor: SignTalkColors.background,
        body: SafeArea(
          child: useSidebar && !_videoCallOpen && _incoming == null
              ? Row(
                  children: [
                    _DesktopSidebar(
                      expanded: expandedSidebar,
                      selectedIndex: _activeTool == null ? _selectedIndex : -1,
                      activeTool: _activeTool,
                      onSelectTab: _onTabSelected,
                      onSelectContacts: _openContacts,
                      onSelectSign: _openSignToText,
                      onSelectSpeech: _openSpeechToText,
                      onSelectLearn: _openLearn,
                    ),
                    Expanded(
                      child: Center(
                        child: ConstrainedBox(
                          constraints: const BoxConstraints(maxWidth: 1080),
                          child: mainContent,
                        ),
                      ),
                    ),
                  ],
                )
              : Center(
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: 720),
                    child: DecoratedBox(
                      decoration: const BoxDecoration(
                        color: SignTalkColors.background,
                      ),
                      child: Column(
                        children: [
                          Expanded(child: mainContent),
                          if (!hideBottomNav)
                            _SignTalkBottomNav(
                              selectedIndex: _selectedIndex,
                              onSelected: _onTabSelected,
                            ),
                        ],
                      ),
                    ),
                  ),
                ),
        ),
      ),
    );
  }

  void _onTabSelected(int index) {
    setState(() {
      _activeTool = null;
      _selectedIndex = index;
    });
  }

  void _openConversations() => setState(() {
    _activeTool = null;
    _chatContact = null;
    _selectedIndex = 2;
  });

  void _openSettings() => setState(() {
    _activeTool = null;
    _selectedIndex = 3;
  });

  void _openSignToText() => setState(() => _activeTool = 'sign');

  void _openSpeechToText() => setState(() => _activeTool = 'speech');

  void _openLearn() => setState(() => _activeTool = 'learn');

  void _openContacts() => setState(() {
    _contactsInitialTab = 0;
    _activeTool = 'contacts';
  });

  void _closeTool() => setState(() => _activeTool = null);

  void _sendSignTextToConversation(
    String text, {
    bool asRecognizedSign = false,
  }) {
    SignTalkScope.of(context).conversationDraft
        .stage(text, asRecognizedSign: asRecognizedSign);
    setState(() {
      _activeTool = null;
      _selectedIndex = 2;
    });
  }

  void _sendSpeechTextToConversation(String text) {
    SignTalkScope.of(context).conversationDraft.stage(text, asSpoken: true);
    setState(() {
      _activeTool = null;
      _selectedIndex = 2;
    });
  }

  void _openVideoCall() {
    final target = _chatContact ?? _contactName;
    _startCall(target);
  }

  void _openAudioCall() {
    final target = _chatContact ?? _contactName;
    _startCall(target, audioOnly: true);
  }

  void _openContactVideoCall(String contactIdentifier) =>
      _startCall(contactIdentifier);

  ContactItem? _findSavedContact(String identifier) {
    try {
      return SignTalkScope.contactsOf(context).contactByIdentifier(identifier);
    } catch (_) {
      return null;
    }
  }

  String _resolvePeerUserId(String identifier) {
    final found = _findSavedContact(identifier);
    if (found != null && found.username.trim().isNotEmpty) {
      return found.username.trim().toLowerCase();
    }
    return identifier.replaceAll('@', '').trim().toLowerCase();
  }

  void _startCall(
    String contactIdentifier, {
    bool outgoing = true,
    bool audioOnly = false,
    String? peerUserId,
    String? displayName,
    String? roomId,
  }) {
    final contact = _findSavedContact(contactIdentifier);
    final peer = peerUserId ?? _resolvePeerUserId(contactIdentifier);
    final label = displayName ?? contact?.name ?? contactIdentifier;
    final threadKey = contact?.username ?? contactIdentifier;
    _incomingTimeout?.cancel();
    setState(() {
      _activeTool = null;
      _chatContact = threadKey;
      _contactName = label;
      _peerUserId = peer;
      _callRoomId = roomId ?? newCallRoomId();
      _outgoingCall = outgoing;
      _audioOnlyCall = audioOnly;
      _selectedIndex = 2;
      _incoming = null;
      _videoCallOpen = true;
    });
  }

  void _acceptIncoming() {
    final call = _incoming;
    if (call == null) return;
    _incomingTimeout?.cancel();
    _incomingTimeout = null;
    _presence.respond(
      toUserId: call.fromUserId,
      accepted: true,
      roomId: call.roomId,
    );
    _startCall(
      call.fromUserId,
      outgoing: false,
      audioOnly: call.audioOnly,
      peerUserId: call.fromUserId,
      displayName: call.fromName,
      roomId: call.roomId,
    );
  }

  void _declineIncoming() {
    final call = _incoming;
    if (call == null) return;
    _incomingTimeout?.cancel();
    _incomingTimeout = null;
    _presence.respond(
      toUserId: call.fromUserId,
      accepted: false,
      roomId: call.roomId,
    );
    setState(() => _incoming = null);
  }

  void _openContactConversation(String contactIdentifier) {
    final contact = _findSavedContact(contactIdentifier);
    final key = contact?.username ?? contactIdentifier;
    final label = contact?.name ?? contactIdentifier;
    setState(() {
      _activeTool = null;
      _chatContact = key;
      _contactName = label;
      _selectedIndex = 2;
      _conversationsSession++;
    });
  }

  Widget _buildTabBody({required bool splitPaneChat}) {
    return switch (_selectedIndex) {
      0 => HomeScreen(
        onSignToTextTap: _openSignToText,
        onSpeechToTextTap: _openSpeechToText,
        onOpenConversations: _openConversations,
        onOpenContacts: _openContacts,
        onOpenLogs: () => _onTabSelected(1),
        onProfileTap: _openSettings,
        onLearnTap: _openLearn,
      ),
      1 => LogsScreen(
        onOpenConversation: _openContactConversation,
        onCallBack: (name, {bool audioOnly = false}) =>
            _startCall(name, audioOnly: audioOnly),
      ),
      2 => splitPaneChat
          ? Row(
              children: [
                SizedBox(
                  width: 310,
                  child: ContactListScreen(
                    selectedContactId: _chatContact,
                    onOpenContact: _openContactConversation,
                  ),
                ),
                const VerticalDivider(width: 1, color: SignTalkColors.border),
                Expanded(
                  child: _chatContact == null
                      ? const _DesktopChatPlaceholder()
                      : ConversationsScreen(
                          key: ValueKey('$_conversationsSession-$_chatContact'),
                          contactName: _chatContact!,
                          showBackButton: false,
                          onOpenAudioCall: _openAudioCall,
                          onOpenVideoCall: _openVideoCall,
                          onOpenSignToText: _openSignToText,
                          onBack: () => setState(() => _chatContact = null),
                          presence: _presence,
                        ),
                ),
              ],
            )
          : (_chatContact == null
                ? ContactListScreen(onOpenContact: _openContactConversation)
                : ConversationsScreen(
                    key: ValueKey('$_conversationsSession-$_chatContact'),
                    contactName: _chatContact!,
                    showBackButton: true,
                    onOpenAudioCall: _openAudioCall,
                    onOpenVideoCall: _openVideoCall,
                    onOpenSignToText: _openSignToText,
                    onBack: () => setState(() => _chatContact = null),
                    presence: _presence,
                  )),
      3 => SettingsScreen(permissionStatus: widget.permissionStatus),
      _ => _TabPlaceholder(title: _tabLabels[_selectedIndex]),
    };
  }
}

class _DesktopChatPlaceholder extends StatelessWidget {
  const _DesktopChatPlaceholder();

  @override
  Widget build(BuildContext context) {
    return ColoredBox(
      color: const Color(0xFFF5F6F8),
      child: Center(
        child: Padding(
          padding: const EdgeInsets.all(32),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const SignTalkLogo(size: 64, borderRadius: 16),
              const SizedBox(height: 16),
              const Text(
                'Select a conversation',
                style: TextStyle(
                  fontSize: 19,
                  fontWeight: FontWeight.w700,
                  color: SignTalkColors.primaryText,
                ),
              ),
              const SizedBox(height: 6),
              const Text(
                'Choose a connected contact on the left to chat, speak, translate signs, or start a video call.',
                textAlign: TextAlign.center,
                style: TextStyle(
                  fontSize: 13.5,
                  color: SignTalkColors.secondaryText,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _TabPlaceholder extends StatelessWidget {
  const _TabPlaceholder({required this.title});

  final String title;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 24),
      child: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          Icon(
            Icons.construction_outlined,
            size: 48,
            color: SignTalkColors.secondaryText.withValues(alpha: 0.6),
          ),
          const SizedBox(height: 16),
          Text(
            title,
            style: Theme.of(context).textTheme.titleMedium
                ?.copyWith(fontSize: 20),
            textAlign: TextAlign.center,
          ),
          const SizedBox(height: 8),
          Text(
            'This screen will be implemented in a later task.',
            style: Theme.of(context).textTheme.bodyMedium,
            textAlign: TextAlign.center,
          ),
        ],
      ),
    );
  }
}

class _DesktopSidebar extends StatelessWidget {
  const _DesktopSidebar({
    required this.expanded,
    required this.selectedIndex,
    required this.activeTool,
    required this.onSelectTab,
    required this.onSelectContacts,
    required this.onSelectSign,
    required this.onSelectSpeech,
    required this.onSelectLearn,
  });

  final bool expanded;
  final int selectedIndex;
  final String? activeTool;
  final ValueChanged<int> onSelectTab;
  final VoidCallback onSelectContacts;
  final VoidCallback onSelectSign;
  final VoidCallback onSelectSpeech;
  final VoidCallback onSelectLearn;

  @override
  Widget build(BuildContext context) {
    return Container(
      width: expanded ? 228 : 80,
      decoration: const BoxDecoration(
        color: SignTalkColors.card,
        border: Border(right: BorderSide(color: SignTalkColors.border)),
      ),
      padding: EdgeInsets.symmetric(
        horizontal: expanded ? 14 : 10,
        vertical: 16,
      ),
      child: Column(
        crossAxisAlignment:
            expanded ? CrossAxisAlignment.stretch : CrossAxisAlignment.center,
        children: [
          Row(
            mainAxisAlignment: expanded
                ? MainAxisAlignment.start
                : MainAxisAlignment.center,
            children: [
              const SignTalkLogo(size: 38, borderRadius: 10),
              if (expanded) ...[
                const SizedBox(width: 10),
                const Expanded(
                  child: Text(
                    'SignTalk',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 18,
                      fontWeight: FontWeight.w800,
                      color: SignTalkColors.primaryText,
                    ),
                  ),
                ),
              ],
            ],
          ),
          const SizedBox(height: 20),
          _SidebarItem(
            expanded: expanded,
            icon: Icons.home_outlined,
            selectedIcon: Icons.home_rounded,
            label: 'Home',
            selected: selectedIndex == 0 && activeTool == null,
            onTap: () => onSelectTab(0),
          ),
          _SidebarItem(
            expanded: expanded,
            icon: Icons.chat_bubble_outline,
            selectedIcon: Icons.chat_bubble,
            label: 'Chats',
            selected: selectedIndex == 2 && activeTool == null,
            onTap: () => onSelectTab(2),
          ),
          _SidebarItem(
            expanded: expanded,
            icon: Icons.people_alt_outlined,
            selectedIcon: Icons.people_alt,
            label: 'Contacts',
            selected: activeTool == 'contacts',
            onTap: onSelectContacts,
          ),
          _SidebarItem(
            expanded: expanded,
            icon: Icons.history_outlined,
            selectedIcon: Icons.history,
            label: 'Logs',
            selected: selectedIndex == 1 && activeTool == null,
            onTap: () => onSelectTab(1),
          ),
          const Divider(height: 24, color: SignTalkColors.border),
          _SidebarItem(
            expanded: expanded,
            icon: Icons.back_hand_outlined,
            selectedIcon: Icons.back_hand,
            label: 'Sign to Text',
            selected: activeTool == 'sign',
            onTap: onSelectSign,
          ),
          _SidebarItem(
            expanded: expanded,
            icon: Icons.mic_none_outlined,
            selectedIcon: Icons.mic,
            label: 'Speech to Text',
            selected: activeTool == 'speech',
            onTap: onSelectSpeech,
          ),
          _SidebarItem(
            expanded: expanded,
            icon: Icons.menu_book_outlined,
            selectedIcon: Icons.menu_book,
            label: 'Learn ISL',
            selected: activeTool == 'learn',
            onTap: onSelectLearn,
          ),
          const Spacer(),
          _SidebarItem(
            expanded: expanded,
            icon: Icons.settings_outlined,
            selectedIcon: Icons.settings,
            label: 'Settings',
            selected: selectedIndex == 3 && activeTool == null,
            onTap: () => onSelectTab(3),
          ),
        ],
      ),
    );
  }
}

class _SidebarItem extends StatelessWidget {
  const _SidebarItem({
    required this.expanded,
    required this.icon,
    required this.selectedIcon,
    required this.label,
    required this.selected,
    required this.onTap,
  });

  final bool expanded;
  final IconData icon;
  final IconData selectedIcon;
  final String label;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final fg = selected
        ? SignTalkColors.primaryBlue
        : SignTalkColors.secondaryText;
    return Padding(
      padding: const EdgeInsets.only(bottom: 4),
      child: Tooltip(
        message: expanded ? '' : label,
        child: Material(
          color: selected ? SignTalkColors.blueTint : Colors.transparent,
          borderRadius: BorderRadius.circular(10),
          child: InkWell(
            onTap: onTap,
            borderRadius: BorderRadius.circular(10),
            child: ConstrainedBox(
              constraints: const BoxConstraints(minHeight: 48),
              child: Padding(
                padding: EdgeInsets.symmetric(
                  horizontal: expanded ? 12 : 14,
                  vertical: 10,
                ),
                child: Row(
                  mainAxisAlignment: expanded
                      ? MainAxisAlignment.start
                      : MainAxisAlignment.center,
                  children: [
                    Icon(selected ? selectedIcon : icon, size: 21, color: fg),
                    if (expanded) ...[
                      const SizedBox(width: 12),
                      Expanded(
                        child: Text(
                          label,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 13.5,
                            fontWeight:
                                selected ? FontWeight.w700 : FontWeight.w500,
                            color: selected
                                ? SignTalkColors.primaryBlue
                                : SignTalkColors.primaryText,
                          ),
                        ),
                      ),
                    ],
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _SignTalkBottomNav extends StatelessWidget {
  const _SignTalkBottomNav({
    required this.selectedIndex,
    required this.onSelected,
  });

  final int selectedIndex;
  final ValueChanged<int> onSelected;

  @override
  Widget build(BuildContext context) {
    return DecoratedBox(
      decoration: const BoxDecoration(
        color: SignTalkColors.card,
        border: Border(top: BorderSide(color: SignTalkColors.border)),
      ),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(8, 6, 8, 12),
        child: Row(
          children: [
            Expanded(
              child: _NavItem(
                label: 'Home',
                icon: Icons.home_outlined,
                selectedIcon: Icons.home,
                filledWhenSelected: true,
                selected: selectedIndex == 0,
                onTap: () => onSelected(0),
              ),
            ),
            Expanded(
              child: _NavItem(
                label: 'Logs',
                icon: Icons.history_outlined,
                selectedIcon: Icons.history,
                selected: selectedIndex == 1,
                onTap: () => onSelected(1),
              ),
            ),
            Expanded(
              child: _NavItem(
                label: 'Chats',
                icon: Icons.chat_bubble_outline,
                selectedIcon: Icons.chat_bubble,
                selected: selectedIndex == 2,
                onTap: () => onSelected(2),
              ),
            ),
            Expanded(
              child: _NavItem(
                label: 'Settings',
                icon: Icons.settings_outlined,
                selectedIcon: Icons.settings,
                selected: selectedIndex == 3,
                onTap: () => onSelected(3),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _NavItem extends StatelessWidget {
  const _NavItem({
    required this.label,
    required this.icon,
    required this.selectedIcon,
    required this.selected,
    required this.onTap,
    this.filledWhenSelected = false,
  });

  final String label;
  final IconData icon;
  final IconData selectedIcon;
  final bool selected;
  final VoidCallback onTap;
  final bool filledWhenSelected;

  @override
  Widget build(BuildContext context) {
    final color = selected
        ? SignTalkColors.primaryBlue
        : SignTalkColors.secondaryText;
    final iconData = selected ? selectedIcon : icon;

    return Semantics(
      selected: selected,
      button: true,
      label: label,
      child: Material(
        color: Colors.transparent,
        child: InkWell(
          onTap: onTap,
          borderRadius: BorderRadius.circular(10),
          child: ConstrainedBox(
            constraints: const BoxConstraints(minHeight: 48),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 6),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  Icon(
                    iconData,
                    size: 22,
                    color: color,
                    fill: selected && filledWhenSelected ? 1.0 : 0.0,
                  ),
                  const SizedBox(height: 3),
                  FittedBox(
                    fit: BoxFit.scaleDown,
                    child: Text(
                      label,
                      maxLines: 1,
                      style: TextStyle(
                        fontSize: 11,
                        fontWeight:
                            selected ? FontWeight.w700 : FontWeight.w500,
                        color: color,
                      ),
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

class _IncomingCallView extends StatelessWidget {
  const _IncomingCallView({
    required this.call,
    required this.onAccept,
    required this.onDecline,
  });

  final IncomingCall call;
  final VoidCallback onAccept;
  final VoidCallback onDecline;

  @override
  Widget build(BuildContext context) {
    final initial = call.fromName.trim().isEmpty
        ? '?'
        : call.fromName.trim()[0].toUpperCase();
    final hasPhoto = call.fromPhotoUrl.trim().isNotEmpty;
    return ColoredBox(
      color: const Color(0xFF0B0B0C),
      child: LayoutBuilder(
        builder: (context, constraints) {
          return SingleChildScrollView(
            padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 20),
            child: ConstrainedBox(
              constraints: BoxConstraints(
                minHeight: (constraints.maxHeight - 40).clamp(0, double.infinity),
              ),
              child: Column(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  const SizedBox(height: 12),
                  Column(
                    children: [
                      CircleAvatar(
                        radius: 48,
                        backgroundColor: SignTalkColors.primaryBlue,
                        foregroundImage:
                            hasPhoto ? NetworkImage(call.fromPhotoUrl) : null,
                        child: Text(
                          initial,
                          style: const TextStyle(
                            color: Colors.white,
                            fontSize: 36,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                      ),
                      const SizedBox(height: 18),
                      Text(
                        call.fromName,
                        textAlign: TextAlign.center,
                        style: const TextStyle(
                          color: Colors.white,
                          fontSize: 26,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                      const SizedBox(height: 6),
                      Text(
                        '@${call.fromUserId}',
                        textAlign: TextAlign.center,
                        style: const TextStyle(
                          color: Colors.white70,
                          fontSize: 15,
                          fontWeight: FontWeight.w500,
                        ),
                      ),
                      const SizedBox(height: 12),
                      Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 14,
                          vertical: 6,
                        ),
                        decoration: BoxDecoration(
                          color: Colors.white12,
                          borderRadius: BorderRadius.circular(999),
                        ),
                        child: Text(
                          call.audioOnly
                              ? 'Incoming audio call'
                              : 'Incoming video call',
                          style: const TextStyle(
                            color: Colors.white,
                            fontSize: 14,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 24),
                  Padding(
                    padding: const EdgeInsets.only(bottom: 16),
                    child: Wrap(
                      alignment: WrapAlignment.spaceEvenly,
                      spacing: 48,
                      runSpacing: 16,
                      children: [
                        _RoundCallButton(
                          color: SignTalkColors.callRed,
                          icon: Icons.call_end,
                          label: 'Decline',
                          onPressed: onDecline,
                        ),
                        _RoundCallButton(
                          color: const Color(0xFF22C55E),
                          icon: call.audioOnly ? Icons.call : Icons.videocam,
                          label: 'Accept',
                          onPressed: onAccept,
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          );
        },
      ),
    );
  }
}

class _RoundCallButton extends StatelessWidget {
  const _RoundCallButton({
    required this.color,
    required this.icon,
    required this.label,
    required this.onPressed,
  });

  final Color color;
  final IconData icon;
  final String label;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) {
    return Column(
      children: [
        Material(
          color: color,
          shape: const CircleBorder(),
          child: InkWell(
            customBorder: const CircleBorder(),
            onTap: onPressed,
            child: SizedBox(
              width: 68,
              height: 68,
              child: Icon(icon, color: Colors.white, size: 30),
            ),
          ),
        ),
        const SizedBox(height: 8),
        Text(label, style: const TextStyle(color: Colors.white70)),
      ],
    );
  }
}
