import 'dart:async';

import 'package:flutter/material.dart';

import '../../app/sign_talk_scope.dart';
import '../../theme/sign_talk_colors.dart';
import '../../widgets/notice_sheet.dart';
import '../../widgets/sign_talk_logo.dart';

class HomeScreen extends StatelessWidget {
  const HomeScreen({
    super.key,
    required this.onSignToTextTap,
    required this.onSpeechToTextTap,
    required this.onOpenConversations,
    this.onOpenContacts,
    this.onOpenLogs,
    this.onProfileTap,
    this.onLearnTap,
  });

  final VoidCallback onSignToTextTap;
  final VoidCallback onSpeechToTextTap;
  final VoidCallback onOpenConversations;
  final VoidCallback? onOpenContacts;
  final VoidCallback? onOpenLogs;
  final VoidCallback? onProfileTap;
  final VoidCallback? onLearnTap;

  @override
  Widget build(BuildContext context) {
    final user = SignTalkScope.authOf(context).currentUser;
    final contactsService = SignTalkScope.of(context).contactsService;
    final rawName = user?.name.trim() ?? '';
    final firstName =
        rawName.isEmpty ? 'User' : rawName.split(RegExp(r'\s+')).first;
    final userHandle = (user?.userId ?? '').trim().isNotEmpty
        ? '@${user!.userId.trim()}'
        : '';

    Widget buildWithCounts(int pendingCount, int savedCount) {
      return LayoutBuilder(
        builder: (context, constraints) {
          final width = constraints.maxWidth;
          final textScale = MediaQuery.textScalerOf(context).scale(1.0);
          final isCompactPhone = width < 360;
          final isDesktop = width >= 880;
          final isTablet = width >= 600 && width < 880;
          final horizontalPad = isDesktop
              ? 24.0
              : (isTablet ? 20.0 : (isCompactPhone ? 12.0 : 16.0));
          final verticalGap = isCompactPhone ? 14.0 : 18.0;

          final openContactsAction = onOpenContacts ?? onOpenConversations;
          final openLogsAction = onOpenLogs ?? onOpenConversations;
          final openLearnAction = onLearnTap ?? onSignToTextTap;
          final openSettingsAction = onProfileTap ?? onOpenConversations;

          return SingleChildScrollView(
            padding: EdgeInsets.fromLTRB(
              horizontalPad,
              isDesktop ? 16 : 10,
              horizontalPad,
              24,
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                _HomeTopBar(
                  compact: isCompactPhone,
                  userHandle: userHandle,
                  onProfileTap: onProfileTap,
                  onNotificationsTap: () => unawaited(showNoticeSheet(context)),
                ),
                SizedBox(height: isCompactPhone ? 14 : 18),
                if (isDesktop)
                  _DesktopDashboardBody(
                    firstName: firstName,
                    userHandle: userHandle,
                    pendingCount: pendingCount,
                    savedCount: savedCount,
                    textScale: textScale,
                    onStartConversation: onOpenConversations,
                    onOpenContacts: openContactsAction,
                    onSignToTextTap: onSignToTextTap,
                    onSpeechToTextTap: onSpeechToTextTap,
                    onOpenLogs: openLogsAction,
                    onLearnTap: openLearnAction,
                    onSettingsTap: openSettingsAction,
                  )
                else if (isTablet)
                  _TabletDashboardBody(
                    firstName: firstName,
                    pendingCount: pendingCount,
                    textScale: textScale,
                    onStartConversation: onOpenConversations,
                    onOpenContacts: openContactsAction,
                    onSignToTextTap: onSignToTextTap,
                    onSpeechToTextTap: onSpeechToTextTap,
                    onOpenLogs: openLogsAction,
                    onLearnTap: openLearnAction,
                    onSettingsTap: openSettingsAction,
                  )
                else
                  _MobileDashboardBody(
                    width: width,
                    compact: isCompactPhone,
                    firstName: firstName,
                    pendingCount: pendingCount,
                    textScale: textScale,
                    verticalGap: verticalGap,
                    onStartConversation: onOpenConversations,
                    onOpenContacts: openContactsAction,
                    onSignToTextTap: onSignToTextTap,
                    onSpeechToTextTap: onSpeechToTextTap,
                    onOpenLogs: openLogsAction,
                    onLearnTap: openLearnAction,
                    onSettingsTap: openSettingsAction,
                  ),
              ],
            ),
          );
        },
      );
    }

    if (contactsService == null) {
      return buildWithCounts(0, 0);
    }
    return ListenableBuilder(
      listenable: contactsService,
      builder: (context, _) => buildWithCounts(
        contactsService.pendingIncomingCount,
        contactsService.savedContacts.length,
      ),
    );
  }
}

class _HomeTopBar extends StatelessWidget {
  const _HomeTopBar({
    required this.compact,
    required this.userHandle,
    required this.onProfileTap,
    required this.onNotificationsTap,
  });

  final bool compact;
  final String userHandle;
  final VoidCallback? onProfileTap;
  final VoidCallback onNotificationsTap;

  @override
  Widget build(BuildContext context) {
    final user = SignTalkScope.authOf(context).currentUser;
    final initials = _initials(user?.name ?? 'User');
    return Row(
      children: [
        SignTalkLogo(
          size: compact ? 36 : 42,
          borderRadius: 10,
          padding: 2,
        ),
        SizedBox(width: compact ? 8 : 10),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                'SignTalk',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: compact ? 19 : 21,
                  fontWeight: FontWeight.w800,
                  letterSpacing: -0.4,
                  color: SignTalkColors.primaryText,
                ),
              ),
              Text(
                userHandle.isNotEmpty
                    ? userHandle
                    : 'ISL, speech & video calls',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(
                  fontSize: 12,
                  fontWeight: FontWeight.w500,
                  color: SignTalkColors.secondaryText,
                ),
              ),
            ],
          ),
        ),
        _RoundIconButton(
          icon: Icons.notifications_none_rounded,
          tooltip: 'Notifications',
          onTap: onNotificationsTap,
        ),
        const SizedBox(width: 8),
        Semantics(
          button: true,
          label: 'Open profile and settings',
          child: Material(
            color: SignTalkColors.primaryBlue,
            shape: const CircleBorder(),
            child: InkWell(
              onTap: onProfileTap,
              customBorder: const CircleBorder(),
              child: SizedBox(
                width: 48,
                height: 48,
                child: Center(
                  child: Text(
                    initials,
                    style: const TextStyle(
                      color: Colors.white,
                      fontWeight: FontWeight.w700,
                      fontSize: 14,
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      ],
    );
  }

  String _initials(String name) {
    final parts = name.trim().split(RegExp(r'\s+'));
    if (parts.length > 1 && parts.first.isNotEmpty && parts[1].isNotEmpty) {
      return '${parts.first[0]}${parts[1][0]}'.toUpperCase();
    }
    final trimmed = name.trim();
    return trimmed.isEmpty ? '?' : trimmed[0].toUpperCase();
  }
}

class _RoundIconButton extends StatelessWidget {
  const _RoundIconButton({
    required this.icon,
    required this.tooltip,
    required this.onTap,
  });

  final IconData icon;
  final String tooltip;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return Material(
      color: SignTalkColors.card,
      shape: const CircleBorder(
        side: BorderSide(color: SignTalkColors.border),
      ),
      child: IconButton(
        tooltip: tooltip,
        onPressed: onTap,
        constraints: const BoxConstraints.tightFor(width: 48, height: 48),
        padding: EdgeInsets.zero,
        icon: Icon(icon, color: SignTalkColors.primaryText, size: 22),
      ),
    );
  }
}

class _MobileDashboardBody extends StatelessWidget {
  const _MobileDashboardBody({
    required this.width,
    required this.compact,
    required this.firstName,
    required this.pendingCount,
    required this.textScale,
    required this.verticalGap,
    required this.onStartConversation,
    required this.onOpenContacts,
    required this.onSignToTextTap,
    required this.onSpeechToTextTap,
    required this.onOpenLogs,
    required this.onLearnTap,
    required this.onSettingsTap,
  });

  final double width;
  final bool compact;
  final String firstName;
  final int pendingCount;
  final double textScale;
  final double verticalGap;
  final VoidCallback onStartConversation;
  final VoidCallback onOpenContacts;
  final VoidCallback onSignToTextTap;
  final VoidCallback onSpeechToTextTap;
  final VoidCallback onOpenLogs;
  final VoidCallback onLearnTap;
  final VoidCallback onSettingsTap;

  @override
  Widget build(BuildContext context) {
    final twoColActions = width >= 350 && textScale <= 1.35;
    final twoColTools = width >= 520 && textScale <= 1.25;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _GreetingBlock(
          firstName: firstName,
          supporting: 'Ready to sign, speak, or start a video call.',
          compact: compact,
        ),
        const SizedBox(height: 14),
        _PrimaryConversationButton(onTap: onStartConversation),
        const SizedBox(height: 10),
        _FindPeopleRow(
          pendingCount: pendingCount,
          onTap: onOpenContacts,
        ),
        SizedBox(height: verticalGap),
        _SectionHeading(
          title: 'Communication Tools',
          actionLabel: 'Sign camera',
          onAction: onSignToTextTap,
        ),
        const SizedBox(height: 10),
        if (twoColTools)
          IntrinsicHeight(
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Expanded(
                  child: _ToolCard(
                    title: 'Sign to Text',
                    subtitle: 'Translate ISL gestures with your camera.',
                    icon: Icons.back_hand_outlined,
                    color: SignTalkColors.primaryBlue,
                    tint: SignTalkColors.blueTint,
                    onTap: onSignToTextTap,
                  ),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: _ToolCard(
                    title: 'Speech to Text',
                    subtitle: 'Dictate voice into readable captions.',
                    icon: Icons.mic_none_outlined,
                    color: const Color(0xFF0D9F76),
                    tint: const Color(0xFFE8FAF4),
                    onTap: onSpeechToTextTap,
                  ),
                ),
              ],
            ),
          )
        else ...[
          _ToolCard(
            title: 'Sign to Text',
            subtitle: 'Translate ISL gestures with your camera.',
            icon: Icons.back_hand_outlined,
            color: SignTalkColors.primaryBlue,
            tint: SignTalkColors.blueTint,
            onTap: onSignToTextTap,
          ),
          const SizedBox(height: 10),
          _ToolCard(
            title: 'Speech to Text',
            subtitle: 'Dictate voice into readable captions.',
            icon: Icons.mic_none_outlined,
            color: const Color(0xFF0D9F76),
            tint: const Color(0xFFE8FAF4),
            onTap: onSpeechToTextTap,
          ),
        ],
        SizedBox(height: verticalGap),
        _SectionHeading(
          title: 'Shortcuts',
          actionLabel: 'Settings',
          onAction: onSettingsTap,
        ),
        const SizedBox(height: 10),
        _QuickActionsGrid(
          columns: twoColActions ? 2 : 1,
          onContacts: onOpenContacts,
          onHistory: onOpenLogs,
          onLearn: onLearnTap,
          onSettings: onSettingsTap,
        ),
      ],
    );
  }
}

class _TabletDashboardBody extends StatelessWidget {
  const _TabletDashboardBody({
    required this.firstName,
    required this.pendingCount,
    required this.textScale,
    required this.onStartConversation,
    required this.onOpenContacts,
    required this.onSignToTextTap,
    required this.onSpeechToTextTap,
    required this.onOpenLogs,
    required this.onLearnTap,
    required this.onSettingsTap,
  });

  final String firstName;
  final int pendingCount;
  final double textScale;
  final VoidCallback onStartConversation;
  final VoidCallback onOpenContacts;
  final VoidCallback onSignToTextTap;
  final VoidCallback onSpeechToTextTap;
  final VoidCallback onOpenLogs;
  final VoidCallback onLearnTap;
  final VoidCallback onSettingsTap;

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _WorkspaceWelcomeStrip(
          firstName: firstName,
          supporting:
              'Connect with sign language, live speech captions, and video calls.',
          pendingCount: pendingCount,
          onStartConversation: onStartConversation,
          onOpenContacts: onOpenContacts,
        ),
        const SizedBox(height: 20),
        _SectionHeading(
          title: 'Communication Tools',
          actionLabel: 'Sign camera',
          onAction: onSignToTextTap,
        ),
        const SizedBox(height: 10),
        IntrinsicHeight(
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Expanded(
                child: _ToolCard(
                  title: 'Sign to Text',
                  subtitle: 'Translate ISL gestures with your camera.',
                  icon: Icons.back_hand_outlined,
                  color: SignTalkColors.primaryBlue,
                  tint: SignTalkColors.blueTint,
                  onTap: onSignToTextTap,
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: _ToolCard(
                  title: 'Speech to Text',
                  subtitle: 'Dictate voice into readable captions.',
                  icon: Icons.mic_none_outlined,
                  color: const Color(0xFF0D9F76),
                  tint: const Color(0xFFE8FAF4),
                  onTap: onSpeechToTextTap,
                ),
              ),
            ],
          ),
        ),
        const SizedBox(height: 20),
        _SectionHeading(
          title: 'Workspace Shortcuts',
          actionLabel: 'Settings',
          onAction: onSettingsTap,
        ),
        const SizedBox(height: 10),
        _QuickActionsGrid(
          columns: textScale <= 1.25 ? 4 : 2,
          onContacts: onOpenContacts,
          onHistory: onOpenLogs,
          onLearn: onLearnTap,
          onSettings: onSettingsTap,
        ),
      ],
    );
  }
}

class _DesktopDashboardBody extends StatelessWidget {
  const _DesktopDashboardBody({
    required this.firstName,
    required this.userHandle,
    required this.pendingCount,
    required this.savedCount,
    required this.textScale,
    required this.onStartConversation,
    required this.onOpenContacts,
    required this.onSignToTextTap,
    required this.onSpeechToTextTap,
    required this.onOpenLogs,
    required this.onLearnTap,
    required this.onSettingsTap,
  });

  final String firstName;
  final String userHandle;
  final int pendingCount;
  final int savedCount;
  final double textScale;
  final VoidCallback onStartConversation;
  final VoidCallback onOpenContacts;
  final VoidCallback onSignToTextTap;
  final VoidCallback onSpeechToTextTap;
  final VoidCallback onOpenLogs;
  final VoidCallback onLearnTap;
  final VoidCallback onSettingsTap;

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _WorkspaceWelcomeStrip(
          firstName: firstName,
          supporting:
              'Connect across devices using Indian Sign Language recognition, live speech captions, and real-time calls.',
          pendingCount: pendingCount,
          onStartConversation: onStartConversation,
          onOpenContacts: onOpenContacts,
        ),
        const SizedBox(height: 22),
        Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Expanded(
              flex: 7,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  _SectionHeading(
                    title: 'Communication Tools',
                    actionLabel: 'Open Sign to Text',
                    onAction: onSignToTextTap,
                  ),
                  const SizedBox(height: 10),
                  IntrinsicHeight(
                    child: Row(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        Expanded(
                          child: _ToolCard(
                            title: 'Sign to Text',
                            subtitle:
                                'Translate live ISL hand and pose gestures into captions.',
                            icon: Icons.back_hand_outlined,
                            color: SignTalkColors.primaryBlue,
                            tint: SignTalkColors.blueTint,
                            onTap: onSignToTextTap,
                          ),
                        ),
                        const SizedBox(width: 12),
                        Expanded(
                          child: _ToolCard(
                            title: 'Speech to Text',
                            subtitle:
                                'Transcribe spoken audio and send edited text.',
                            icon: Icons.mic_none_outlined,
                            color: const Color(0xFF0D9F76),
                            tint: const Color(0xFFE8FAF4),
                            onTap: onSpeechToTextTap,
                          ),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(height: 18),
                  _SectionHeading(
                    title: 'Practice & History',
                    actionLabel: 'Settings',
                    onAction: onSettingsTap,
                  ),
                  const SizedBox(height: 10),
                  _QuickActionsGrid(
                    columns: textScale <= 1.25 ? 4 : 2,
                    onContacts: onOpenContacts,
                    onHistory: onOpenLogs,
                    onLearn: onLearnTap,
                    onSettings: onSettingsTap,
                  ),
                ],
              ),
            ),
            const SizedBox(width: 18),
            Expanded(
              flex: 4,
              child: _DesktopConnectionsPanel(
                userHandle: userHandle,
                savedCount: savedCount,
                pendingCount: pendingCount,
                onOpenContacts: onOpenContacts,
                onOpenChats: onStartConversation,
                onOpenSettings: onSettingsTap,
              ),
            ),
          ],
        ),
      ],
    );
  }
}

class _GreetingBlock extends StatelessWidget {
  const _GreetingBlock({
    required this.firstName,
    required this.supporting,
    required this.compact,
  });

  final String firstName;
  final String supporting;
  final bool compact;

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          'Hello, $firstName!',
          style: TextStyle(
            fontSize: compact ? 21 : 24,
            fontWeight: FontWeight.w800,
            height: 1.18,
            letterSpacing: -0.4,
            color: SignTalkColors.primaryText,
          ),
        ),
        const SizedBox(height: 4),
        Text(
          supporting,
          style: const TextStyle(
            fontSize: 13.5,
            height: 1.38,
            color: SignTalkColors.secondaryText,
          ),
        ),
      ],
    );
  }
}

class _WorkspaceWelcomeStrip extends StatelessWidget {
  const _WorkspaceWelcomeStrip({
    required this.firstName,
    required this.supporting,
    required this.pendingCount,
    required this.onStartConversation,
    required this.onOpenContacts,
  });

  final String firstName;
  final String supporting;
  final int pendingCount;
  final VoidCallback onStartConversation;
  final VoidCallback onOpenContacts;

  @override
  Widget build(BuildContext context) {
    final textScale = MediaQuery.textScalerOf(context).scale(1.0);
    return LayoutBuilder(
      builder: (context, constraints) {
        final stackActions = constraints.maxWidth < 740 || textScale > 1.2;

        final greetingColumn = Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              'Hello, $firstName!',
              style: const TextStyle(
                fontSize: 25,
                fontWeight: FontWeight.w800,
                height: 1.18,
                letterSpacing: -0.4,
                color: SignTalkColors.primaryText,
              ),
            ),
            const SizedBox(height: 6),
            Text(
              supporting,
              style: const TextStyle(
                fontSize: 14,
                height: 1.4,
                color: SignTalkColors.secondaryText,
              ),
            ),
          ],
        );

        final actionsWrap = Wrap(
          spacing: 10,
          runSpacing: 10,
          alignment: stackActions ? WrapAlignment.start : WrapAlignment.end,
          children: [
            FilledButton.icon(
              onPressed: onStartConversation,
              icon: const Icon(Icons.chat_bubble_outline_rounded, size: 18),
              label: const Text('Start a Conversation'),
              style: FilledButton.styleFrom(
                backgroundColor: const Color(0xFF087BEA),
                foregroundColor: Colors.white,
                minimumSize: const Size(0, 48),
                padding: const EdgeInsets.symmetric(
                  horizontal: 18,
                  vertical: 12,
                ),
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(10),
                ),
                textStyle: const TextStyle(
                  fontSize: 14,
                  fontWeight: FontWeight.w700,
                ),
              ),
            ),
            OutlinedButton.icon(
              onPressed: onOpenContacts,
              icon: const Icon(Icons.person_add_alt_1_rounded, size: 18),
              label: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  const Flexible(child: Text('Find by Username')),
                  if (pendingCount > 0) ...[
                    const SizedBox(width: 6),
                    _PendingBadge(count: pendingCount),
                  ],
                ],
              ),
              style: OutlinedButton.styleFrom(
                foregroundColor: SignTalkColors.primaryText,
                side: const BorderSide(color: SignTalkColors.border),
                minimumSize: const Size(0, 48),
                padding: const EdgeInsets.symmetric(
                  horizontal: 16,
                  vertical: 12,
                ),
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(10),
                ),
                textStyle: const TextStyle(
                  fontSize: 14,
                  fontWeight: FontWeight.w700,
                ),
              ),
            ),
          ],
        );

        return Container(
          decoration: BoxDecoration(
            color: SignTalkColors.card,
            borderRadius: BorderRadius.circular(14),
            border: Border.all(color: SignTalkColors.border),
          ),
          padding: const EdgeInsets.all(20),
          child: stackActions
              ? Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    greetingColumn,
                    const SizedBox(height: 16),
                    actionsWrap,
                  ],
                )
              : Row(
                  crossAxisAlignment: CrossAxisAlignment.center,
                  children: [
                    Expanded(flex: 5, child: greetingColumn),
                    const SizedBox(width: 20),
                    Expanded(
                      flex: 5,
                      child: Align(
                        alignment: Alignment.centerRight,
                        child: actionsWrap,
                      ),
                    ),
                  ],
                ),
        );
      },
    );
  }
}

class _PrimaryConversationButton extends StatelessWidget {
  const _PrimaryConversationButton({required this.onTap});

  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return FilledButton(
      onPressed: onTap,
      style: FilledButton.styleFrom(
        backgroundColor: const Color(0xFF087BEA),
        foregroundColor: Colors.white,
        minimumSize: const Size(double.infinity, 52),
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 13),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
      ),
      child: const Row(
        children: [
          Icon(Icons.chat_bubble_outline_rounded, size: 20),
          SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'Start a Conversation',
                  style: TextStyle(
                    fontSize: 15,
                    fontWeight: FontWeight.w700,
                  ),
                ),
                SizedBox(height: 1),
                Text(
                  'Open chats, captions, and video calls',
                  style: TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.w400,
                    color: Color(0xFFE0EEFF),
                  ),
                ),
              ],
            ),
          ),
          Icon(Icons.arrow_forward_rounded, size: 19),
        ],
      ),
    );
  }
}

class _FindPeopleRow extends StatelessWidget {
  const _FindPeopleRow({
    required this.pendingCount,
    required this.onTap,
  });

  final int pendingCount;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return Material(
      color: SignTalkColors.card,
      borderRadius: BorderRadius.circular(12),
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(12),
        child: Container(
          constraints: const BoxConstraints(minHeight: 54),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(12),
            border: Border.all(color: SignTalkColors.border),
          ),
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
          child: Row(
            children: [
              Container(
                width: 38,
                height: 38,
                decoration: BoxDecoration(
                  color: SignTalkColors.blueTint,
                  borderRadius: BorderRadius.circular(10),
                ),
                child: const Icon(
                  Icons.person_add_alt_1_rounded,
                  color: SignTalkColors.primaryBlue,
                  size: 20,
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Wrap(
                      spacing: 6,
                      runSpacing: 4,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      children: [
                        const Text(
                          'Find by Username',
                          style: TextStyle(
                            fontSize: 14.5,
                            fontWeight: FontWeight.w700,
                            color: SignTalkColors.primaryText,
                          ),
                        ),
                        if (pendingCount > 0) _PendingBadge(count: pendingCount),
                      ],
                    ),
                    const SizedBox(height: 2),
                    const Text(
                      'Add a connection by @username',
                      style: TextStyle(
                        fontSize: 12.5,
                        color: SignTalkColors.secondaryText,
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 8),
              const Icon(
                Icons.chevron_right_rounded,
                color: SignTalkColors.chevron,
                size: 22,
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _DesktopConnectionsPanel extends StatelessWidget {
  const _DesktopConnectionsPanel({
    required this.userHandle,
    required this.savedCount,
    required this.pendingCount,
    required this.onOpenContacts,
    required this.onOpenChats,
    required this.onOpenSettings,
  });

  final String userHandle;
  final int savedCount;
  final int pendingCount;
  final VoidCallback onOpenContacts;
  final VoidCallback onOpenChats;
  final VoidCallback onOpenSettings;

  @override
  Widget build(BuildContext context) {
    return Container(
      decoration: BoxDecoration(
        color: SignTalkColors.card,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: SignTalkColors.border),
      ),
      padding: const EdgeInsets.all(16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              const Expanded(
                child: Text(
                  'People & Account',
                  style: TextStyle(
                    fontSize: 16,
                    fontWeight: FontWeight.w800,
                    color: SignTalkColors.primaryText,
                  ),
                ),
              ),
              if (pendingCount > 0) _PendingBadge(count: pendingCount),
            ],
          ),
          const SizedBox(height: 6),
          Text(
            userHandle.isNotEmpty
                ? 'Signed in as $userHandle'
                : 'Manage contacts and device settings',
            style: const TextStyle(
              fontSize: 12.5,
              color: SignTalkColors.secondaryText,
            ),
          ),
          const SizedBox(height: 14),
          const Divider(height: 1, color: SignTalkColors.border),
          const SizedBox(height: 12),
          _PanelRowButton(
            icon: Icons.people_outline_rounded,
            title: 'Connected people',
            subtitle: savedCount > 0
                ? '$savedCount connected'
                : 'Search @username to connect',
            onTap: onOpenContacts,
          ),
          const SizedBox(height: 8),
          _PanelRowButton(
            icon: Icons.video_call_outlined,
            title: 'Calls & messages',
            subtitle: 'Open live chat or start a call',
            onTap: onOpenChats,
          ),
          const SizedBox(height: 8),
          _PanelRowButton(
            icon: Icons.tune_rounded,
            title: 'Accessibility & captions',
            subtitle: 'Configure voice speed and captions',
            onTap: onOpenSettings,
          ),
        ],
      ),
    );
  }
}

class _PanelRowButton extends StatelessWidget {
  const _PanelRowButton({
    required this.icon,
    required this.title,
    required this.subtitle,
    required this.onTap,
  });

  final IconData icon;
  final String title;
  final String subtitle;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return Material(
      color: const Color(0xFFF8FAFC),
      borderRadius: BorderRadius.circular(10),
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(10),
        child: Container(
          constraints: const BoxConstraints(minHeight: 52),
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
          child: Row(
            children: [
              Icon(icon, size: 20, color: SignTalkColors.primaryBlue),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      title,
                      style: const TextStyle(
                        fontSize: 13.5,
                        fontWeight: FontWeight.w700,
                        color: SignTalkColors.primaryText,
                      ),
                    ),
                    Text(
                      subtitle,
                      style: const TextStyle(
                        fontSize: 12,
                        color: SignTalkColors.secondaryText,
                      ),
                    ),
                  ],
                ),
              ),
              const Icon(
                Icons.chevron_right_rounded,
                size: 18,
                color: SignTalkColors.chevron,
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _PendingBadge extends StatelessWidget {
  const _PendingBadge({required this.count});

  final int count;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
      decoration: BoxDecoration(
        color: SignTalkColors.callRed,
        borderRadius: BorderRadius.circular(999),
      ),
      child: Text(
        '$count pending',
        style: const TextStyle(
          color: Colors.white,
          fontSize: 11,
          fontWeight: FontWeight.w700,
        ),
      ),
    );
  }
}

class _SectionHeading extends StatelessWidget {
  const _SectionHeading({
    required this.title,
    required this.actionLabel,
    required this.onAction,
  });

  final String title;
  final String actionLabel;
  final VoidCallback? onAction;

  @override
  Widget build(BuildContext context) {
    final titleWidget = Text(
      title,
      style: const TextStyle(
        fontSize: 16.5,
        fontWeight: FontWeight.w800,
        color: SignTalkColors.primaryText,
      ),
    );
    final actionWidget = TextButton.icon(
      onPressed: onAction,
      iconAlignment: IconAlignment.end,
      icon: const Icon(Icons.chevron_right_rounded, size: 18),
      label: Text(actionLabel),
      style: TextButton.styleFrom(
        foregroundColor: SignTalkColors.primaryBlue,
        minimumSize: const Size(48, 44),
        padding: const EdgeInsets.symmetric(horizontal: 6),
        textStyle: const TextStyle(
          fontSize: 13,
          fontWeight: FontWeight.w700,
        ),
      ),
    );

    return LayoutBuilder(
      builder: (context, constraints) {
        final textScale = MediaQuery.textScalerOf(context).scale(1.0);
        if (constraints.maxWidth < 340 && textScale > 1.2) {
          return Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [titleWidget, actionWidget],
          );
        }
        return Row(
          children: [
            Expanded(child: titleWidget),
            actionWidget,
          ],
        );
      },
    );
  }
}

class _ToolCard extends StatelessWidget {
  const _ToolCard({
    required this.title,
    required this.subtitle,
    required this.icon,
    required this.color,
    required this.tint,
    required this.onTap,
  });

  final String title;
  final String subtitle;
  final IconData icon;
  final Color color;
  final Color tint;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return Material(
      color: SignTalkColors.card,
      borderRadius: BorderRadius.circular(12),
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(12),
        child: Container(
          constraints: const BoxConstraints(minHeight: 72),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(12),
            border: Border.all(color: SignTalkColors.border),
          ),
          padding: const EdgeInsets.all(14),
          child: Row(
            children: [
              Container(
                width: 44,
                height: 44,
                decoration: BoxDecoration(
                  color: tint,
                  borderRadius: BorderRadius.circular(10),
                ),
                child: Icon(icon, color: color, size: 22),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    Text(
                      title,
                      style: const TextStyle(
                        fontSize: 15,
                        fontWeight: FontWeight.w700,
                        color: SignTalkColors.primaryText,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      subtitle,
                      style: const TextStyle(
                        fontSize: 12.5,
                        height: 1.35,
                        color: SignTalkColors.secondaryText,
                      ),
                    ),
                  ],
                ),
              ),
              Icon(Icons.chevron_right_rounded, color: color, size: 22),
            ],
          ),
        ),
      ),
    );
  }
}

class _QuickActionsGrid extends StatelessWidget {
  const _QuickActionsGrid({
    required this.columns,
    required this.onContacts,
    required this.onHistory,
    required this.onLearn,
    required this.onSettings,
  });

  final int columns;
  final VoidCallback onContacts;
  final VoidCallback onHistory;
  final VoidCallback onLearn;
  final VoidCallback onSettings;

  @override
  Widget build(BuildContext context) {
    final actions = [
      (
        icon: Icons.people_alt_outlined,
        title: 'Contacts',
        subtitle: 'Requests & saved people',
        onTap: onContacts,
        tint: SignTalkColors.blueTint,
      ),
      (
        icon: Icons.history_rounded,
        title: 'History',
        subtitle: 'Calls & transcripts',
        onTap: onHistory,
        tint: SignTalkColors.speechPurpleBg,
      ),
      (
        icon: Icons.menu_book_outlined,
        title: 'Learn ISL',
        subtitle: 'Sign clips & reference',
        onTap: onLearn,
        tint: const Color(0xFFFFF4E5),
      ),
      (
        icon: Icons.settings_outlined,
        title: 'Settings',
        subtitle: 'Accessibility & account',
        onTap: onSettings,
        tint: const Color(0xFFF1F5F9),
      ),
    ];

    Widget buildCard(
      ({
        IconData icon,
        String title,
        String subtitle,
        VoidCallback onTap,
        Color tint,
      }) item,
    ) {
      return Material(
        color: SignTalkColors.card,
        borderRadius: BorderRadius.circular(12),
        child: InkWell(
          onTap: item.onTap,
          borderRadius: BorderRadius.circular(12),
          child: Container(
            constraints: const BoxConstraints(minHeight: 84),
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(12),
              border: Border.all(color: SignTalkColors.border),
            ),
            padding: const EdgeInsets.all(12),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                Container(
                  width: 34,
                  height: 34,
                  decoration: BoxDecoration(
                    color: item.tint,
                    borderRadius: BorderRadius.circular(8),
                  ),
                  child: Icon(
                    item.icon,
                    color: SignTalkColors.primaryBlue,
                    size: 18,
                  ),
                ),
                const SizedBox(height: 8),
                Text(
                  item.title,
                  style: const TextStyle(
                    fontSize: 14,
                    fontWeight: FontWeight.w700,
                    color: SignTalkColors.primaryText,
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  item.subtitle,
                  style: const TextStyle(
                    fontSize: 12,
                    height: 1.3,
                    color: SignTalkColors.secondaryText,
                  ),
                ),
              ],
            ),
          ),
        ),
      );
    }

    if (columns >= 4) {
      return IntrinsicHeight(
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            for (var i = 0; i < actions.length; i++) ...[
              Expanded(child: buildCard(actions[i])),
              if (i < actions.length - 1) const SizedBox(width: 10),
            ],
          ],
        ),
      );
    }

    if (columns == 1) {
      return Column(
        children: [
          for (var i = 0; i < actions.length; i++) ...[
            buildCard(actions[i]),
            if (i < actions.length - 1) const SizedBox(height: 10),
          ],
        ],
      );
    }

    return Column(
      children: [
        IntrinsicHeight(
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Expanded(child: buildCard(actions[0])),
              const SizedBox(width: 10),
              Expanded(child: buildCard(actions[1])),
            ],
          ),
        ),
        const SizedBox(height: 10),
        IntrinsicHeight(
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Expanded(child: buildCard(actions[2])),
              const SizedBox(width: 10),
              Expanded(child: buildCard(actions[3])),
            ],
          ),
        ),
      ],
    );
  }
}
