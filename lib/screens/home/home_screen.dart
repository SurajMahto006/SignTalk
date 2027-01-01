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
    final name = user?.name.trim().split(RegExp(r'\s+')).first ?? 'User';

    return LayoutBuilder(
      builder: (context, constraints) {
        final width = constraints.maxWidth;
        final isTabletOrDesktop = width >= 700;
        final isCompactPhone = width < 360;
        final horizontalPad = isTabletOrDesktop
            ? 24.0
            : (isCompactPhone ? 12.0 : 16.0);

        return SingleChildScrollView(
          padding: EdgeInsets.fromLTRB(horizontalPad, 10, horizontalPad, 24),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
            _HomeHeader(
              compact: isCompactPhone,
              onProfileTap: onProfileTap,
              onNotificationsTap: () => unawaited(showNoticeSheet(context)),
            ),
            SizedBox(height: isCompactPhone ? 12 : 16),
            if (isTabletOrDesktop)
              IntrinsicHeight(
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Expanded(
                      flex: 3,
                      child: _HeroBanner(
                        userName: name,
                        compact: false,
                        onStartConversation: onOpenConversations,
                      ),
                    ),
                    const SizedBox(width: 14),
                    Expanded(
                      flex: 2,
                      child: Column(
                        children: [
                          Expanded(
                            child: _FindByUsernameCard(
                              compact: false,
                              onOpenContacts:
                                  onOpenContacts ?? onOpenConversations,
                            ),
                          ),
                          const SizedBox(height: 12),
                          _ConversationCard(onTap: onOpenConversations),
                        ],
                      ),
                    ),
                  ],
                ),
              )
            else ...[
              _HeroBanner(
                userName: name,
                compact: isCompactPhone,
                onStartConversation: onOpenConversations,
              ),
              const SizedBox(height: 12),
              _FindByUsernameCard(
                compact: isCompactPhone,
                onOpenContacts: onOpenContacts ?? onOpenConversations,
              ),
            ],
            SizedBox(height: isCompactPhone ? 18 : 22),
            _SectionHeading(
              title: 'Translation & Chat Tools',
              actionLabel: 'See all',
              onAction: onSignToTextTap,
            ),
            const SizedBox(height: 10),
            if (width >= 560)
              Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Expanded(
                    child: _ToolCard(
                      title: 'Sign to Text',
                      subtitle:
                          'Translate ISL gestures into text in real time.',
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
                      subtitle: 'Dictate and edit live captions in real time.',
                      icon: Icons.mic_none_outlined,
                      color: const Color(0xFF0D9F76),
                      tint: const Color(0xFFE8FAF4),
                      onTap: onSpeechToTextTap,
                    ),
                  ),
                ],
              )
            else ...[
              _ToolCard(
                title: 'Sign to Text',
                subtitle: 'Translate ISL gestures into text in real time.',
                icon: Icons.back_hand_outlined,
                color: SignTalkColors.primaryBlue,
                tint: SignTalkColors.blueTint,
                onTap: onSignToTextTap,
              ),
              const SizedBox(height: 10),
              _ToolCard(
                title: 'Speech to Text',
                subtitle: 'Dictate and edit live captions in real time.',
                icon: Icons.mic_none_outlined,
                color: const Color(0xFF0D9F76),
                tint: const Color(0xFFE8FAF4),
                onTap: onSpeechToTextTap,
              ),
            ],
            if (!isTabletOrDesktop) ...[
              const SizedBox(height: 10),
              _ConversationCard(onTap: onOpenConversations),
            ],
            SizedBox(height: isCompactPhone ? 18 : 22),
            _SectionHeading(
              title: 'Quick Actions',
              actionLabel: 'Settings',
              onAction: onProfileTap,
            ),
            const SizedBox(height: 10),
            _QuickActions(
              columns: width >= 580 ? 4 : 2,
              onContacts: onOpenContacts ?? onOpenConversations,
              onHistory: onOpenLogs ?? onOpenConversations,
              onLearn: onLearnTap ?? onSignToTextTap,
              onSettings: onProfileTap ?? onOpenConversations,
            ),
          ],
          ),
        );
      },
    );
  }
}

class _HomeHeader extends StatelessWidget {
  const _HomeHeader({
    required this.compact,
    required this.onProfileTap,
    required this.onNotificationsTap,
  });

  final bool compact;
  final VoidCallback? onProfileTap;
  final VoidCallback onNotificationsTap;

  @override
  Widget build(BuildContext context) {
    final user = SignTalkScope.authOf(context).currentUser;
    final initials = _initials(user?.name ?? 'User');
    return Row(
      children: [
        SignTalkLogo(
          size: compact ? 38 : 44,
          borderRadius: 11,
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
                  fontSize: compact ? 20 : 22,
                  fontWeight: FontWeight.w800,
                  letterSpacing: -0.5,
                  color: SignTalkColors.primaryText,
                ),
              ),
              const Text(
                'ISL, speech & video calls',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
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

class _HeroBanner extends StatelessWidget {
  const _HeroBanner({
    required this.userName,
    required this.compact,
    required this.onStartConversation,
  });

  final String userName;
  final bool compact;
  final VoidCallback onStartConversation;

  @override
  Widget build(BuildContext context) {
    return Container(
      decoration: BoxDecoration(
        color: const Color(0xFF1D4ED8),
        borderRadius: BorderRadius.circular(18),
        border: Border.all(color: const Color(0xFF1E40AF)),
      ),
      padding: EdgeInsets.all(compact ? 16 : 20),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        children: [
          Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                'Welcome back, $userName',
                style: const TextStyle(
                  color: Color(0xFFDBEAFE),
                  fontSize: 12.5,
                  fontWeight: FontWeight.w600,
                ),
              ),
              SizedBox(height: compact ? 6 : 8),
              Text(
                'Communication,\nwithout barriers.',
                style: TextStyle(
                  color: Colors.white,
                  fontSize: compact ? 22 : 26,
                  height: 1.15,
                  fontWeight: FontWeight.w800,
                  letterSpacing: -0.5,
                ),
              ),
              const SizedBox(height: 8),
              const Text(
                'Use sign language, speech, and text to connect across devices.',
                style: TextStyle(
                  color: Color(0xFFEFF6FF),
                  height: 1.38,
                  fontSize: 13.5,
                ),
              ),
            ],
          ),
          SizedBox(height: compact ? 14 : 16),
          FilledButton.icon(
            onPressed: onStartConversation,
            icon: const Icon(Icons.chat_bubble_outline_rounded, size: 18),
            label: const Text('Connect now'),
            style: FilledButton.styleFrom(
              backgroundColor: Colors.white,
              foregroundColor: const Color(0xFF1D4ED8),
              minimumSize: const Size(0, 44),
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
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
      ),
    );
  }
}

class _FindByUsernameCard extends StatelessWidget {
  const _FindByUsernameCard({
    required this.compact,
    required this.onOpenContacts,
  });

  final bool compact;
  final VoidCallback onOpenContacts;

  @override
  Widget build(BuildContext context) {
    int pendingCount = 0;
    try {
      pendingCount = SignTalkScope.contactsOf(context).pendingIncomingCount;
    } catch (_) {}

    return Material(
      color: SignTalkColors.card,
      borderRadius: BorderRadius.circular(16),
      child: InkWell(
        onTap: onOpenContacts,
        borderRadius: BorderRadius.circular(16),
        child: Container(
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(16),
            border: Border.all(color: SignTalkColors.border),
          ),
          padding: EdgeInsets.all(compact ? 14 : 16),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.center,
            children: [
              Container(
                width: 44,
                height: 44,
                decoration: BoxDecoration(
                  color: SignTalkColors.blueTint,
                  borderRadius: BorderRadius.circular(12),
                ),
                child: const Icon(
                  Icons.person_add_alt_1_rounded,
                  color: SignTalkColors.primaryBlue,
                  size: 22,
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    Wrap(
                      crossAxisAlignment: WrapCrossAlignment.center,
                      spacing: 6,
                      runSpacing: 4,
                      children: [
                        const Text(
                          'Find by Username',
                          style: TextStyle(
                            fontSize: 15,
                            fontWeight: FontWeight.w700,
                            color: SignTalkColors.primaryText,
                          ),
                        ),
                        if (pendingCount > 0)
                          Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 7,
                              vertical: 2,
                            ),
                            decoration: BoxDecoration(
                              color: SignTalkColors.callRed,
                              borderRadius: BorderRadius.circular(999),
                            ),
                            child: Text(
                              '$pendingCount pending',
                              style: const TextStyle(
                                color: Colors.white,
                                fontSize: 10.5,
                                fontWeight: FontWeight.w700,
                              ),
                            ),
                          ),
                      ],
                    ),
                    const SizedBox(height: 3),
                    const Text(
                      'Send a request using an exact @username to chat and call.',
                      style: TextStyle(
                        fontSize: 12.5,
                        height: 1.35,
                        color: SignTalkColors.secondaryText,
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 10),
              Container(
                padding: const EdgeInsets.symmetric(
                  horizontal: 12,
                  vertical: 9,
                ),
                decoration: BoxDecoration(
                  color: SignTalkColors.blueTint,
                  borderRadius: BorderRadius.circular(10),
                  border: Border.all(color: SignTalkColors.tintBlueBorder),
                ),
                child: const Text(
                  'Find',
                  style: TextStyle(
                    color: SignTalkColors.primaryBlue,
                    fontSize: 13,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
            ],
          ),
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
    return Row(
      children: [
        Expanded(
          child: Text(
            title,
            style: const TextStyle(
              fontSize: 17,
              fontWeight: FontWeight.w800,
              color: SignTalkColors.primaryText,
            ),
          ),
        ),
        TextButton.icon(
          onPressed: onAction,
          iconAlignment: IconAlignment.end,
          icon: const Icon(Icons.chevron_right_rounded, size: 18),
          label: Text(actionLabel),
          style: TextButton.styleFrom(
            foregroundColor: SignTalkColors.primaryBlue,
            minimumSize: const Size(48, 40),
            padding: const EdgeInsets.symmetric(horizontal: 6),
            textStyle: const TextStyle(
              fontSize: 13.5,
              fontWeight: FontWeight.w700,
            ),
          ),
        ),
      ],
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
      color: Colors.white,
      borderRadius: BorderRadius.circular(16),
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(16),
        child: Container(
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(16),
            border: Border.all(color: SignTalkColors.border),
          ),
          padding: const EdgeInsets.all(14),
          child: Row(
            children: [
              Container(
                width: 48,
                height: 48,
                decoration: BoxDecoration(
                  color: tint,
                  borderRadius: BorderRadius.circular(12),
                ),
                child: Icon(icon, color: color, size: 24),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      title,
                      style: const TextStyle(
                        fontSize: 15.5,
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

class _ConversationCard extends StatelessWidget {
  const _ConversationCard({required this.onTap});

  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return Material(
      color: Colors.white,
      borderRadius: BorderRadius.circular(16),
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(16),
        child: Container(
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(16),
            border: Border.all(color: SignTalkColors.border),
          ),
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 13),
          child: Row(
            children: [
              Container(
                width: 46,
                height: 46,
                decoration: BoxDecoration(
                  color: SignTalkColors.speechPurpleBg,
                  borderRadius: BorderRadius.circular(12),
                ),
                child: const Icon(
                  Icons.chat_bubble_outline_rounded,
                  color: SignTalkColors.speechPurple,
                  size: 22,
                ),
              ),
              const SizedBox(width: 12),
              const Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      'Start a Conversation',
                      style: TextStyle(
                        fontSize: 15.5,
                        fontWeight: FontWeight.w700,
                        color: SignTalkColors.primaryText,
                      ),
                    ),
                    SizedBox(height: 2),
                    Text(
                      'Chat and call connected users with text, voice, or signs.',
                      style: TextStyle(
                        fontSize: 12.5,
                        height: 1.35,
                        color: SignTalkColors.secondaryText,
                      ),
                    ),
                  ],
                ),
              ),
              const Icon(
                Icons.chevron_right_rounded,
                color: SignTalkColors.speechPurple,
                size: 22,
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _QuickActions extends StatelessWidget {
  const _QuickActions({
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
        Icons.people_alt_outlined,
        'Contacts',
        'Requests & saved people',
        onContacts,
        SignTalkColors.blueTint,
      ),
      (
        Icons.history_rounded,
        'History',
        'Calls & chats',
        onHistory,
        SignTalkColors.speechPurpleBg,
      ),
      (
        Icons.menu_book_outlined,
        'Learn ISL',
        'Sign clips & reference',
        onLearn,
        const Color(0xFFFFF4E5),
      ),
      (
        Icons.settings_outlined,
        'Settings',
        'Accessibility & account',
        onSettings,
        const Color(0xFFF1F5F9),
      ),
    ];

    Widget buildCard(({
      IconData icon,
      String title,
      String subtitle,
      VoidCallback onTap,
      Color tint,
    }) item) {
      return Material(
        color: SignTalkColors.card,
        borderRadius: BorderRadius.circular(14),
        child: InkWell(
          onTap: item.onTap,
          borderRadius: BorderRadius.circular(14),
          child: Container(
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(14),
              border: Border.all(color: SignTalkColors.border),
            ),
            padding: const EdgeInsets.all(12),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                Container(
                  width: 36,
                  height: 36,
                  decoration: BoxDecoration(
                    color: item.tint,
                    borderRadius: BorderRadius.circular(10),
                  ),
                  child: Icon(
                    item.icon,
                    color: SignTalkColors.primaryBlue,
                    size: 19,
                  ),
                ),
                const SizedBox(height: 10),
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
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    fontSize: 11.5,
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

    final mapped = [
      for (final a in actions)
        (icon: a.$1, title: a.$2, subtitle: a.$3, onTap: a.$4, tint: a.$5),
    ];

    if (columns >= 4) {
      return IntrinsicHeight(
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            for (var i = 0; i < mapped.length; i++) ...[
              Expanded(child: buildCard(mapped[i])),
              if (i < mapped.length - 1) const SizedBox(width: 10),
            ],
          ],
        ),
      );
    }

    return Column(
      children: [
        IntrinsicHeight(
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Expanded(child: buildCard(mapped[0])),
              const SizedBox(width: 10),
              Expanded(child: buildCard(mapped[1])),
            ],
          ),
        ),
        const SizedBox(height: 10),
        IntrinsicHeight(
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Expanded(child: buildCard(mapped[2])),
              const SizedBox(width: 10),
              Expanded(child: buildCard(mapped[3])),
            ],
          ),
        ),
      ],
    );
  }
}
