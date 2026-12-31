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
import '../services/contacts/contacts_service.dart';
import '../services/permissions/device_permission_status.dart';
import '../services/webrtc/call_presence.dart';
import '../theme/sign_talk_colors.dart';

class MainShell extends StatefulWidget {
  const MainShell({super.key, required this.permissionStatus});

  final DevicePermissionStatus permissionStatus;

  @override
  State<MainShell> createState() => _MainShellState();
}

class _MainShellState extends State<MainShell> {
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
  final _presence = CallPresence();
  StreamSubscription<IncomingCall>? _incomingSub;
  StreamSubscription<LiveChatMessage>? _chatSub;
  String? _syncedCloudUserId;
  AuthService? _authListened;
  ContactsService? _contactsListened;

  static const _tabLabels = ['Home', 'Logs', 'Chats', 'Settings'];

  @override
  void initState() {
    super.initState();
    _incomingSub = _presence.incoming.listen((call) {
      if (!mounted) return;
      if (_videoCallOpen) {
        _presence.respond(
          toUserId: call.fromUserId,
          accepted: false,
          roomId: call.roomId,
        );
        return;
      }
      setState(() => _incoming = call);
    });
    _chatSub = _presence.chats.listen((chat) {
      if (!mounted) return;
      final scope = SignTalkScope.of(context);
      final me =
          scope.authService.currentUser?.userId ?? AuthService.demoUserId;
      final senderKey = chat.fromUserId.trim().isNotEmpty
          ? chat.fromUserId.trim()
          : chat.fromName.trim();
      if (senderKey.isEmpty) return;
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
    if (contactsService != null && !identical(_contactsListened, contactsService)) {
      _contactsListened?.removeListener(_syncContactsToBook);
      _contactsListened = contactsService;
      contactsService.addListener(_syncContactsToBook);
    }
    _syncPresence();
    _syncContactsToBook();
  }

  @override
  void dispose() {
    _authListened?.removeListener(_syncPresence);
    _contactsListened?.removeListener(_syncContactsToBook);
    unawaited(_incomingSub?.cancel());
    unawaited(_chatSub?.cancel());
    _presence.dispose();
    super.dispose();
  }

  void _syncContactsToBook() {
    final service = _contactsListened;
    if (service == null || !mounted) return;
    final scope = SignTalkScope.of(context);
    final ownerId = scope.authService.currentUser?.userId ?? AuthService.demoUserId;
    for (final c in service.savedContacts) {
      final key = c.username.trim().isNotEmpty ? c.username.trim() : c.name.trim();
      if (key.isNotEmpty) {
        unawaited(scope.contacts.ensure(ownerId: ownerId, name: c.name));
      }
    }
  }

  void _syncPresence() {
    final id = _authListened?.currentUser?.userId;
    if (id == null || id.trim().isEmpty) {
      _presence.stop();
      _syncedCloudUserId = null;
      return;
    }
    _presence.start(id);
    if (_syncedCloudUserId != id &&
        id != AuthService.demoUserId &&
        id != 'demo') {
      _syncedCloudUserId = id;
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
    final appWidth = viewportWidth < 390
        ? viewportWidth
        : (viewportWidth < 760 ? 520.0 : 640.0);
    final canPopShell = _selectedIndex == 0 &&
        _activeTool == null &&
        !_videoCallOpen &&
        _incoming == null &&
        _chatContact == null;
    return PopScope(
      canPop: canPopShell,
      onPopInvokedWithResult: (didPop, _) {
        if (didPop) return;
        setState(() {
          if (_videoCallOpen) {
            _videoCallOpen = false;
          } else if (_incoming != null) {
            _incoming = null;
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
        child: Center(
          child: SizedBox(
            width: appWidth,
            child: DecoratedBox(
              decoration: const BoxDecoration(color: SignTalkColors.background),
              child: Column(
                children: [
                  Expanded(
                    child: _incoming != null && !_videoCallOpen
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
                            onClose: () =>
                                setState(() => _videoCallOpen = false),
                          )
                        : _activeTool == 'contacts'
                        ? ContactsScreen(
                            onBack: _closeTool,
                            onOpenChat: (name) {
                              _closeTool();
                              _openContactConversation(name);
                            },
                            onOpenVideoCall: (name) {
                              _closeTool();
                              _openContactVideoCall(name);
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
                            onSendToConversations:
                                _sendSpeechTextToConversation,
                          )
                        : _activeTool == 'learn'
                        ? LearnIslScreen(onBack: _closeTool)
                        : _buildTabBody(),
                  ),
                  if (!_videoCallOpen && _incoming == null)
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

  void _openContacts() => setState(() => _activeTool = 'contacts');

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
    final name = _chatContact ?? _contactName;
    _startCall(name);
  }

  void _openAudioCall() {
    final name = _chatContact ?? _contactName;
    _startCall(name, audioOnly: true);
  }

  void _openContactVideoCall(String contactName) => _startCall(contactName);

  String _resolvePeerUserId(String contactName) {
    try {
      final saved = SignTalkScope.contactsOf(context).savedContacts;
      final clean = contactName.replaceAll('@', '').toLowerCase().trim();
      for (final c in saved) {
        if (c.name.toLowerCase().trim() == clean ||
            c.username.toLowerCase().trim() == clean) {
          return c.username;
        }
      }
    } catch (_) {}
    return contactName;
  }

  void _startCall(
    String contactName, {
    bool outgoing = true,
    bool audioOnly = false,
    String? peerUserId,
    String? roomId,
  }) {
    final peer = peerUserId ?? _resolvePeerUserId(contactName);
    setState(() {
      _activeTool = null;
      _chatContact = contactName;
      _contactName = contactName;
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
    _presence.respond(
      toUserId: call.fromUserId,
      accepted: true,
      roomId: call.roomId,
    );
    _startCall(
      call.fromName,
      outgoing: false,
      peerUserId: call.fromUserId,
      roomId: call.roomId,
    );
  }

  void _declineIncoming() {
    final call = _incoming;
    if (call == null) return;
    _presence.respond(
      toUserId: call.fromUserId,
      accepted: false,
      roomId: call.roomId,
    );
    setState(() => _incoming = null);
  }

  void _openContactConversation(String contactName) {
    setState(() {
      _activeTool = null;
      _chatContact = contactName;
      _contactName = contactName;
      _selectedIndex = 2;
      _conversationsSession++;
    });
  }

  Widget _buildTabBody() {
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
      1 => LogsScreen(onOpenConversation: _openContactConversation),
      2 => _chatContact == null
          ? ContactListScreen(onOpenContact: _openContactConversation)
          : ConversationsScreen(
              key: ValueKey('$_conversationsSession-$_chatContact'),
              contactName: _chatContact!,
              onOpenAudioCall: _openAudioCall,
              onOpenVideoCall: _openVideoCall,
              onBack: () => setState(() => _chatContact = null),
              presence: _presence,
            ),
      3 => SettingsScreen(permissionStatus: widget.permissionStatus),
      _ => _TabPlaceholder(title: _tabLabels[_selectedIndex]),
    };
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
        padding: const EdgeInsets.fromLTRB(16, 8, 16, 20),
        child: Row(
          mainAxisAlignment: MainAxisAlignment.spaceAround,
          children: [
            _NavItem(
              label: 'Home',
              icon: Icons.home,
              selectedIcon: Icons.home,
              filledWhenSelected: true,
              selected: selectedIndex == 0,
              onTap: () => onSelected(0),
            ),
            _NavItem(
              label: 'Logs',
              icon: Icons.history_outlined,
              selectedIcon: Icons.history,
              selected: selectedIndex == 1,
              onTap: () => onSelected(1),
            ),
            _NavItem(
              label: 'Chats',
              icon: Icons.chat_bubble_outline,
              selectedIcon: Icons.chat_bubble,
              selected: selectedIndex == 2,
              onTap: () => onSelected(2),
            ),
            _NavItem(
              label: 'Settings',
              icon: Icons.settings_outlined,
              selectedIcon: Icons.settings,
              selected: selectedIndex == 3,
              onTap: () => onSelected(3),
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

    return Material(
      color: Colors.transparent,
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(8),
        child: SizedBox(
          width: 70,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(
                iconData,
                size: 22,
                color: color,
                fill: selected && filledWhenSelected ? 1.0 : 0.0,
              ),
              const SizedBox(height: 4),
              Text(
                label,
                style: TextStyle(
                  fontSize: 10,
                  fontWeight: selected ? FontWeight.w600 : FontWeight.w500,
                  color: color,
                ),
              ),
            ],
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
    return ColoredBox(
      color: const Color(0xFF0B0B0C),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 28),
        child: Column(
          children: [
            const Spacer(),
            CircleAvatar(
              radius: 52,
              backgroundColor: SignTalkColors.primaryBlue,
              child: Text(
                initial,
                style: const TextStyle(
                  color: Colors.white,
                  fontSize: 40,
                  fontWeight: FontWeight.w700,
                ),
              ),
            ),
            const SizedBox(height: 22),
            Text(
              call.fromName,
              textAlign: TextAlign.center,
              style: const TextStyle(
                color: Colors.white,
                fontSize: 28,
                fontWeight: FontWeight.w700,
              ),
            ),
            const SizedBox(height: 8),
            const Text(
              'Incoming video call',
              style: TextStyle(color: Colors.white70, fontSize: 16),
            ),
            const Spacer(),
            Row(
              mainAxisAlignment: MainAxisAlignment.spaceEvenly,
              children: [
                _RoundCallButton(
                  color: SignTalkColors.callRed,
                  icon: Icons.call_end,
                  label: 'Decline',
                  onPressed: onDecline,
                ),
                _RoundCallButton(
                  color: const Color(0xFF22C55E),
                  icon: Icons.videocam,
                  label: 'Accept',
                  onPressed: onAccept,
                ),
              ],
            ),
            const SizedBox(height: 36),
          ],
        ),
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
