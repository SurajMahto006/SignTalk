import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../app/sign_talk_scope.dart';
import '../../services/auth/auth_service.dart';
import '../../services/cloud/cloud_database.dart';
import '../../services/privacy/data_export.dart';
import '../../services/privacy/policy_content.dart';
import '../../services/privacy/privacy_safety_service.dart';
import '../../services/webrtc/webrtc_call_config.dart';
import '../../theme/sign_talk_colors.dart';
import '../../widgets/sign_talk_logo.dart';

class _TrustScaffold extends StatelessWidget {
  const _TrustScaffold({
    required this.title,
    required this.child,
    this.actions,
  });

  final String title;
  final Widget child;
  final List<Widget>? actions;

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: SignTalkColors.background,
      appBar: AppBar(
        backgroundColor: Colors.white,
        foregroundColor: SignTalkColors.primaryText,
        elevation: 0,
        scrolledUnderElevation: 1,
        title: Text(
          title,
          style: const TextStyle(
            fontSize: 18,
            fontWeight: FontWeight.w700,
            color: SignTalkColors.primaryText,
          ),
        ),
        actions: actions,
        bottom: const PreferredSize(
          preferredSize: Size.fromHeight(1),
          child: Divider(height: 1, color: SignTalkColors.border),
        ),
      ),
      body: SafeArea(
        child: Align(
          alignment: Alignment.topCenter,
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 820),
            child: child,
          ),
        ),
      ),
    );
  }
}

class PolicyViewerScreen extends StatelessWidget {
  const PolicyViewerScreen({
    super.key,
    required this.document,
    this.footerWidget,
  });

  final PolicyDocument document;
  final Widget? footerWidget;

  @override
  Widget build(BuildContext context) {
    return _TrustScaffold(
      title: document.title,
      child: ListView(
        padding: const EdgeInsets.fromLTRB(16, 16, 16, 32),
        children: [
          Container(
            padding: const EdgeInsets.all(16),
            decoration: BoxDecoration(
              color: Colors.white,
              borderRadius: BorderRadius.circular(14),
              border: Border.all(color: SignTalkColors.border),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  document.subtitle,
                  style: const TextStyle(
                    fontSize: 14,
                    color: SignTalkColors.secondaryText,
                    height: 1.4,
                  ),
                ),
                const SizedBox(height: 10),
                Wrap(
                  spacing: 8,
                  runSpacing: 6,
                  children: [
                    _TagChip(
                      label: document.version,
                      bgColor: const Color(0xFFEAF3FF),
                      fgColor: SignTalkColors.primaryBlue,
                    ),
                    _TagChip(
                      label: 'Effective / Reviewed: ${document.effectiveDate}',
                      bgColor: const Color(0xFFF3F5F8),
                      fgColor: SignTalkColors.secondaryText,
                    ),
                  ],
                ),
              ],
            ),
          ),
          if (document.requiresOwnerGovernanceNotice) ...[
            const SizedBox(height: 12),
            Container(
              padding: const EdgeInsets.all(14),
              decoration: BoxDecoration(
                color: const Color(0xFFFFFBEB),
                borderRadius: BorderRadius.circular(12),
                border: Border.all(color: const Color(0xFFFDE68A)),
              ),
              child: const Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Icon(
                    Icons.gavel_outlined,
                    size: 18,
                    color: Color(0xFF92400E),
                  ),
                  SizedBox(width: 10),
                  Expanded(
                    child: SelectableText(
                      SignTalkPolicies.pendingGovernanceNotice,
                      style: TextStyle(
                        fontSize: 12.5,
                        height: 1.45,
                        color: Color(0xFF78350F),
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ],
          const SizedBox(height: 12),
          for (final section in document.sections) ...[
            Container(
              margin: const EdgeInsets.only(bottom: 12),
              padding: const EdgeInsets.all(16),
              decoration: BoxDecoration(
                color: Colors.white,
                borderRadius: BorderRadius.circular(14),
                border: Border.all(color: SignTalkColors.border),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  SelectableText(
                    section.heading,
                    style: const TextStyle(
                      fontSize: 15.5,
                      fontWeight: FontWeight.w700,
                      color: SignTalkColors.primaryText,
                    ),
                  ),
                  const SizedBox(height: 8),
                  SelectableText(
                    section.body,
                    style: const TextStyle(
                      fontSize: 14,
                      height: 1.52,
                      color: SignTalkColors.primaryText,
                    ),
                  ),
                ],
              ),
            ),
          ],
          if (footerWidget != null) ...[
            const SizedBox(height: 4),
            footerWidget!,
          ],
        ],
      ),
    );
  }
}

/// Public trust & legal hub accessible from Sign In / Registration without auth.
class TrustHubScreen extends StatelessWidget {
  const TrustHubScreen({super.key});

  @override
  Widget build(BuildContext context) {
    return _TrustScaffold(
      title: 'Trust & Legal Center',
      child: ListView(
        padding: const EdgeInsets.fromLTRB(16, 16, 16, 32),
        children: [
          Container(
            padding: const EdgeInsets.all(16),
            decoration: BoxDecoration(
              color: Colors.white,
              borderRadius: BorderRadius.circular(14),
              border: Border.all(color: SignTalkColors.border),
            ),
            child: const Row(
              children: [
                SignTalkLogo(size: 42, borderRadius: 10),
                SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        'SignTalk Transparency Center',
                        style: TextStyle(
                          fontSize: 16,
                          fontWeight: FontWeight.w700,
                          color: SignTalkColors.primaryText,
                        ),
                      ),
                      SizedBox(height: 3),
                      Text(
                        'Read SignTalk privacy, security, safety and AI documentation before signing in.',
                        style: TextStyle(
                          fontSize: 13,
                          color: SignTalkColors.secondaryText,
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(height: 14),
          Card(
            color: Colors.white,
            elevation: 0,
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(14),
              side: const BorderSide(color: SignTalkColors.border),
            ),
            child: Column(
              children: [
                for (var i = 0; i < SignTalkPolicies.allPublicPolicies.length; i++) ...[
                  if (i > 0) const Divider(height: 1, indent: 56),
                  ListTile(
                    minTileHeight: 56,
                    leading: Icon(
                      _iconForPolicy(SignTalkPolicies.allPublicPolicies[i].id),
                      color: SignTalkColors.primaryBlue,
                    ),
                    title: Text(
                      SignTalkPolicies.allPublicPolicies[i].title,
                      style: const TextStyle(
                        fontWeight: FontWeight.w600,
                        fontSize: 15,
                      ),
                    ),
                    subtitle: Text(
                      SignTalkPolicies.allPublicPolicies[i].subtitle,
                      style: const TextStyle(fontSize: 12.5),
                    ),
                    trailing: const Icon(Icons.chevron_right_rounded),
                    onTap: () => Navigator.of(context).push(
                      MaterialPageRoute<void>(
                        builder: (_) => PolicyViewerScreen(
                          document: SignTalkPolicies.allPublicPolicies[i],
                        ),
                      ),
                    ),
                  ),
                ],
              ],
            ),
          ),
        ],
      ),
    );
  }

  static IconData _iconForPolicy(String id) {
    return switch (id) {
      'privacy_policy' => Icons.privacy_tip_outlined,
      'terms_of_service' => Icons.description_outlined,
      'community_guidelines' => Icons.handshake_outlined,
      'security_encryption' => Icons.lock_outline_rounded,
      'ai_sign_transparency' => Icons.back_hand_outlined,
      'data_retention' => Icons.schedule_outlined,
      'cookies_local_storage' => Icons.storage_outlined,
      'accessibility_statement' => Icons.accessibility_new_outlined,
      _ => Icons.auto_awesome_outlined,
    };
  }
}

class PrivacyControlsScreen extends StatelessWidget {
  const PrivacyControlsScreen({super.key});

  @override
  Widget build(BuildContext context) {
    final scope = SignTalkScope.of(context);
    final privacy = SignTalkScope.privacyOf(context);
    final prefs = SignTalkScope.preferencesOf(context);
    final auth = SignTalkScope.authOf(context);

    return _TrustScaffold(
      title: 'Privacy Controls',
      child: ListenableBuilder(
        listenable: Listenable.merge([privacy, prefs, auth]),
        builder: (context, _) {
          final user = auth.currentUser;
          final ownerId = user?.userId ?? AuthService.demoUserId;
          final s = privacy.settingsFor(ownerId);
          final blockedCount = privacy.blockedFor(ownerId).length;
          final buildAllowsGemini =
              WebRtcCallConfig.allowUnpaidGeminiDemoCaptions;

          Future<void> save(PrivacySettings next) async {
            await privacy.updateSettings(
              ownerId: ownerId,
              next: next,
              cloudUser: user,
            );
          }

          return ListView(
            padding: const EdgeInsets.fromLTRB(16, 16, 16, 32),
            children: [
              _SectionCard(
                title: 'Presence & Discovery',
                subtitle: 'Synced per account to your public discovery profile and signaling status',
                children: [
                  _ToggleTile(
                    icon: Icons.circle_outlined,
                    title: 'Share Online Status',
                    subtitle: 'Let accepted contacts see when you are Active now',
                    value: s.shareOnlineStatus,
                    onChanged: (v) async {
                      await prefs.setSharePresence(v);
                      await save(s.copyWith(shareOnlineStatus: v));
                    },
                  ),
                  _ToggleTile(
                    icon: Icons.access_time_outlined,
                    title: 'Share Last Seen',
                    subtitle: 'Display approximate last-seen timestamp when offline',
                    value: s.shareLastSeen,
                    onChanged: (v) => save(s.copyWith(shareLastSeen: v)),
                  ),
                  _ToggleTile(
                    icon: Icons.search_outlined,
                    title: 'Searchable by @username',
                    subtitle: 'Allow other signed-in users to find you in user search',
                    value: s.profileSearchable,
                    onChanged: (v) => save(s.copyWith(profileSearchable: v)),
                  ),
                ],
              ),
              const SizedBox(height: 14),
              _SectionCard(
                title: 'Calls & Requests',
                subtitle: 'Enforced across Firestore rules and signaling server',
                children: [
                  _ToggleTile(
                    icon: Icons.phone_locked_outlined,
                    title: 'Contacts-Only Calls',
                    subtitle: 'Automatically reject incoming call popups from non-contacts',
                    value: s.contactsOnlyCalls,
                    onChanged: (v) async {
                      await prefs.setAllowUnknownCallers(!v);
                      await save(s.copyWith(contactsOnlyCalls: v));
                    },
                  ),
                  _ToggleTile(
                    icon: Icons.person_add_disabled_outlined,
                    title: 'Allow Connection Requests',
                    subtitle: 'Turn off to stop others from sending new connection requests',
                    value: s.allowContactRequests,
                    onChanged: (v) => save(s.copyWith(allowContactRequests: v)),
                  ),
                  _ToggleTile(
                    icon: Icons.done_all_outlined,
                    title: 'Read Receipts Preference',
                    subtitle: 'Currently saved as your preference only; SignTalk does not transmit read receipts yet',
                    value: s.readReceiptsEnabled,
                    onChanged: (v) => save(s.copyWith(readReceiptsEnabled: v)),
                  ),
                  ListTile(
                    minTileHeight: 56,
                    leading: const Icon(
                      Icons.block_outlined,
                      color: SignTalkColors.callRed,
                    ),
                    title: const Text(
                      'Blocked Accounts',
                      style: TextStyle(fontWeight: FontWeight.w600, fontSize: 15),
                    ),
                    subtitle: Text(
                      blockedCount == 0
                          ? 'No blocked users'
                          : '$blockedCount blocked account(s)',
                      style: const TextStyle(fontSize: 12.5),
                    ),
                    trailing: const Icon(Icons.chevron_right_rounded),
                    onTap: () => Navigator.of(context).push(
                      MaterialPageRoute<void>(
                        builder: (_) => const BlockedUsersScreen(),
                      ),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 14),
              _SectionCard(
                title: 'Modular Consent: AI & Diagnostics',
                subtitle: 'Optional features remain off unless explicitly enabled and may be withdrawn any time',
                children: [
                  _ToggleTile(
                    icon: Icons.auto_awesome_outlined,
                    title: 'Optional External AI Captions (Gemini)',
                    subtitle: buildAllowsGemini
                        ? 'Explicit opt-in recorded${s.aiConsentUpdatedAt != null ? ' (updated ${s.aiConsentUpdatedAt!.toLocal().toString().split('.').first})' : ''}. Turn off to withdraw anytime.'
                        : 'Hardened OFF in this build (ALLOW_UNPAID_GEMINI_DEMO_CAPTIONS=false) so private call audio is never sent to unpaid Gemini.',
                    value: buildAllowsGemini && s.externalAiEnabled,
                    onChanged: buildAllowsGemini
                        ? (v) => save(
                              s.copyWith(
                                externalAiEnabled: v,
                                aiConsentAccepted: v,
                                aiConsentUpdatedAt: DateTime.now().toUtc(),
                              ),
                            )
                        : null,
                  ),
                  _ToggleTile(
                    icon: Icons.analytics_outlined,
                    title: 'Include Sanitized Diagnostics in Bug Reports',
                    subtitle: 'Attach app version and audio/call telemetry summary only when submitting a bug report',
                    value: s.shareDiagnostics,
                    onChanged: (v) => save(s.copyWith(shareDiagnostics: v)),
                  ),
                ],
              ),
              const SizedBox(height: 12),
              if (scope.contactsService?.isCloudBound != true)
                const Padding(
                  padding: EdgeInsets.symmetric(horizontal: 4),
                  child: Text(
                    'Demo mode saves privacy settings on this device only. Sign in with Firebase to sync across devices.',
                    style: TextStyle(
                      fontSize: 12.5,
                      color: SignTalkColors.secondaryText,
                    ),
                  ),
                ),
            ],
          );
        },
      ),
    );
  }
}

class BlockedUsersScreen extends StatelessWidget {
  const BlockedUsersScreen({super.key});

  @override
  Widget build(BuildContext context) {
    final privacy = SignTalkScope.privacyOf(context);
    final auth = SignTalkScope.authOf(context);
    final ownerId = auth.currentUser?.userId ?? AuthService.demoUserId;

    return _TrustScaffold(
      title: 'Blocked Accounts',
      actions: [
        IconButton(
          tooltip: 'Block by @username',
          icon: const Icon(Icons.person_add_disabled_outlined),
          constraints: const BoxConstraints(minWidth: 48, minHeight: 48),
          onPressed: () => _promptBlockByHandle(context, ownerId),
        ),
      ],
      child: ListenableBuilder(
        listenable: privacy,
        builder: (context, _) {
          final list = privacy.blockedFor(ownerId);
          if (list.isEmpty) {
            return Center(
              child: Padding(
                padding: const EdgeInsets.all(24),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    const Icon(
                      Icons.shield_outlined,
                      size: 44,
                      color: SignTalkColors.primaryBlue,
                    ),
                    const SizedBox(height: 12),
                    const Text(
                      'No blocked accounts',
                      style: TextStyle(
                        fontSize: 17,
                        fontWeight: FontWeight.w700,
                        color: SignTalkColors.primaryText,
                      ),
                    ),
                    const SizedBox(height: 6),
                    const Text(
                      'Blocked accounts cannot call you, message you, view your online status, or send new connection requests.',
                      textAlign: TextAlign.center,
                      style: TextStyle(
                        fontSize: 13.5,
                        color: SignTalkColors.secondaryText,
                      ),
                    ),
                    const SizedBox(height: 16),
                    OutlinedButton.icon(
                      onPressed: () => _promptBlockByHandle(context, ownerId),
                      icon: const Icon(Icons.block_outlined),
                      label: const Text('Block a user by @username'),
                      style: OutlinedButton.styleFrom(
                        minimumSize: const Size(0, 48),
                      ),
                    ),
                  ],
                ),
              ),
            );
          }

          return ListView.separated(
            padding: const EdgeInsets.all(16),
            itemCount: list.length,
            separatorBuilder: (_, _) => const SizedBox(height: 8),
            itemBuilder: (context, index) {
              final entry = list[index];
              return Card(
                color: Colors.white,
                elevation: 0,
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(12),
                  side: const BorderSide(color: SignTalkColors.border),
                ),
                child: ListTile(
                  minTileHeight: 60,
                  leading: const CircleAvatar(
                    backgroundColor: Color(0xFFFEE2E2),
                    child: Icon(Icons.block_outlined, color: SignTalkColors.callRed),
                  ),
                  title: Text(
                    entry.blockedName,
                    style: const TextStyle(fontWeight: FontWeight.w700),
                  ),
                  subtitle: Text(
                    '@${entry.blockedUserId}',
                    style: const TextStyle(fontSize: 12.5),
                  ),
                  trailing: TextButton(
                    style: TextButton.styleFrom(
                      minimumSize: const Size(72, 48),
                    ),
                    onPressed: () async {
                      await privacy.unblockUser(
                        ownerId: ownerId,
                        targetUserId: entry.blockedUserId,
                        targetUid: entry.blockedUid,
                      );
                      if (context.mounted) {
                        ScaffoldMessenger.of(context).showSnackBar(
                          SnackBar(
                            content: Text('Unblocked @${entry.blockedUserId}.'),
                            behavior: SnackBarBehavior.floating,
                          ),
                        );
                      }
                    },
                    child: const Text('Unblock'),
                  ),
                ),
              );
            },
          );
        },
      ),
    );
  }

  Future<void> _promptBlockByHandle(BuildContext context, String ownerId) async {
    final ctrl = TextEditingController();
    final handle = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Block user'),
        content: TextField(
          controller: ctrl,
          autofocus: true,
          decoration: const InputDecoration(
            hintText: '@username',
            helperText: 'Blocks calls, messages, requests and presence.',
          ),
          onSubmitted: (v) => Navigator.pop(ctx, v),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('Cancel'),
          ),
          FilledButton(
            style: FilledButton.styleFrom(backgroundColor: SignTalkColors.callRed),
            onPressed: () => Navigator.pop(ctx, ctrl.text),
            child: const Text('Block'),
          ),
        ],
      ),
    );
    ctrl.dispose();
    if (handle == null || handle.trim().isEmpty || !context.mounted) return;
    final err = await SignTalkScope.privacyOf(context).blockUser(
      ownerId: ownerId,
      targetUserId: handle,
    );
    if (!context.mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(err ?? 'Blocked @${handle.trim().replaceAll('@', '').toLowerCase()}.'),
        behavior: SnackBarBehavior.floating,
      ),
    );
  }
}

class SafetyAndReportingScreen extends StatelessWidget {
  const SafetyAndReportingScreen({super.key});

  @override
  Widget build(BuildContext context) {
    final privacy = SignTalkScope.privacyOf(context);
    final ownerId =
        SignTalkScope.authOf(context).currentUser?.userId ??
        AuthService.demoUserId;

    return _TrustScaffold(
      title: 'Safety & Reporting',
      child: ListenableBuilder(
        listenable: privacy,
        builder: (context, _) {
          final reports = privacy.reportsFor(ownerId);
          return ListView(
            padding: const EdgeInsets.fromLTRB(16, 16, 16, 32),
            children: [
              Container(
                padding: const EdgeInsets.all(14),
                decoration: BoxDecoration(
                  color: const Color(0xFFFFFBEB),
                  borderRadius: BorderRadius.circular(12),
                  border: Border.all(color: const Color(0xFFFDE68A)),
                ),
                child: const Text(
                  'Moderation Workflow Transparency: Blocking a user acts immediately across Firestore security rules and real-time signaling. Submitted safety reports are saved securely to your account\'s report log for project-owner review; there is no staffed 24/7 moderation team or guaranteed response SLA during this research/beta phase.',
                  style: TextStyle(
                    fontSize: 13,
                    height: 1.45,
                    color: Color(0xFF78350F),
                  ),
                ),
              ),
              const SizedBox(height: 14),
              FilledButton.icon(
                onPressed: () => showSafetyReportDialog(context),
                icon: const Icon(Icons.flag_outlined),
                label: const Text('Submit a Safety Report'),
                style: FilledButton.styleFrom(
                  backgroundColor: SignTalkColors.primaryBlue,
                  minimumSize: const Size(double.infinity, 48),
                ),
              ),
              const SizedBox(height: 10),
              OutlinedButton.icon(
                onPressed: () => Navigator.of(context).push(
                  MaterialPageRoute<void>(
                    builder: (_) => const BlockedUsersScreen(),
                  ),
                ),
                icon: const Icon(Icons.block_outlined),
                label: Text(
                  'Manage Blocked Accounts (${privacy.blockedFor(ownerId).length})',
                ),
                style: OutlinedButton.styleFrom(
                  minimumSize: const Size(double.infinity, 48),
                ),
              ),
              const SizedBox(height: 20),
              const Text(
                'Your Submitted Reports',
                style: TextStyle(
                  fontSize: 15.5,
                  fontWeight: FontWeight.w700,
                  color: SignTalkColors.primaryText,
                ),
              ),
              const SizedBox(height: 8),
              if (reports.isEmpty)
                Container(
                  padding: const EdgeInsets.all(20),
                  decoration: BoxDecoration(
                    color: Colors.white,
                    borderRadius: BorderRadius.circular(12),
                    border: Border.all(color: SignTalkColors.border),
                  ),
                  child: const Text(
                    'No safety reports submitted from this account.',
                    style: TextStyle(color: SignTalkColors.secondaryText),
                  ),
                )
              else
                for (final r in reports)
                  Card(
                    color: Colors.white,
                    elevation: 0,
                    margin: const EdgeInsets.only(bottom: 8),
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(12),
                      side: const BorderSide(color: SignTalkColors.border),
                    ),
                    child: ListTile(
                      title: Text(
                        '${r.category.toUpperCase()} • ${r.targetType}${r.targetUserId.isNotEmpty ? ' (@${r.targetUserId})' : ''}',
                        style: const TextStyle(
                          fontWeight: FontWeight.w700,
                          fontSize: 13.5,
                        ),
                      ),
                      subtitle: Text(
                        'Ref: ${r.reportId} • Status: ${r.status}\n${r.description}',
                        maxLines: 3,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(fontSize: 12.5),
                      ),
                    ),
                  ),
            ],
          );
        },
      ),
    );
  }
}

Future<bool> showSafetyReportDialog(
  BuildContext context, {
  String targetType = 'user',
  String targetUserId = '',
  String targetUid = '',
  String targetMessageId = '',
  String targetCallId = '',
  String messageSnippet = '',
}) async {
  const categories = <(String id, String label)>[
    ('harassment', 'Harassment or bullying'),
    ('hate', 'Hate or discrimination'),
    ('threats', 'Threats or abuse'),
    ('impersonation', 'Impersonation'),
    ('fraud', 'Fraud or scam'),
    ('spam', 'Spam or unwanted calls'),
    ('non_consensual_recording', 'Non-consensual recording or sharing'),
    ('child_safety', 'Child safety concern'),
    ('sexual_exploitation', 'Sexual exploitation or harassment'),
    ('privacy_violation', 'Privacy violation'),
    ('call_issue', 'Call audio/video abuse or malfunction'),
    ('other', 'Other safety concern'),
  ];

  final targetCtrl = TextEditingController(text: targetUserId.replaceAll('@', ''));
  final descCtrl = TextEditingController();
  var selectedCategory = categories.first.$1;
  var includeSnippet = false;
  var alsoBlock = targetUserId.trim().isNotEmpty;

  final submitted = await showDialog<bool>(
    context: context,
    builder: (ctx) => StatefulBuilder(
      builder: (ctx, setState) => AlertDialog(
        title: Text('Report ${targetType == 'user' ? 'User' : targetType}'),
        content: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              const Text(
                'Evidence is minimized: SignTalk never uploads entire conversations, audio, or video recordings.',
                style: TextStyle(
                  fontSize: 12,
                  color: SignTalkColors.secondaryText,
                ),
              ),
              const SizedBox(height: 12),
              DropdownButtonFormField<String>(
                initialValue: selectedCategory,
                isExpanded: true,
                decoration: const InputDecoration(
                  labelText: 'Category',
                  border: OutlineInputBorder(),
                ),
                items: [
                  for (final c in categories)
                    DropdownMenuItem(value: c.$1, child: Text(c.$2)),
                ],
                onChanged: (v) {
                  if (v != null) setState(() => selectedCategory = v);
                },
              ),
              const SizedBox(height: 10),
              TextField(
                controller: targetCtrl,
                decoration: const InputDecoration(
                  labelText: 'Target @username',
                  border: OutlineInputBorder(),
                ),
              ),
              const SizedBox(height: 10),
              TextField(
                controller: descCtrl,
                maxLines: 3,
                maxLength: 1000,
                decoration: const InputDecoration(
                  labelText: 'Describe what happened',
                  border: OutlineInputBorder(),
                ),
              ),
              if (messageSnippet.trim().isNotEmpty)
                CheckboxListTile(
                  contentPadding: EdgeInsets.zero,
                  value: includeSnippet,
                  title: const Text(
                    'Attach this single reported message text',
                    style: TextStyle(fontSize: 13),
                  ),
                  subtitle: Text(
                    messageSnippet.trim(),
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(fontSize: 11.5),
                  ),
                  onChanged: (v) => setState(() => includeSnippet = v == true),
                ),
              if (targetCtrl.text.trim().isNotEmpty)
                SwitchListTile(
                  contentPadding: EdgeInsets.zero,
                  value: alsoBlock,
                  title: const Text(
                    'Also block this user immediately',
                    style: TextStyle(fontSize: 13.5),
                  ),
                  onChanged: (v) => setState(() => alsoBlock = v),
                ),
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            style: FilledButton.styleFrom(backgroundColor: SignTalkColors.callRed),
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('Submit Report'),
          ),
        ],
      ),
    ),
  );

  final handleClean = targetCtrl.text.trim().replaceAll('@', '').toLowerCase();
  final descClean = descCtrl.text.trim();
  targetCtrl.dispose();
  descCtrl.dispose();

  if (submitted != true || !context.mounted) return false;

  final scope = SignTalkScope.of(context);
  final privacy = SignTalkScope.privacyOf(context);
  final ownerId = scope.authService.currentUser?.userId ?? AuthService.demoUserId;
  final res = await privacy.submitSafetyReport(
    ownerId: ownerId,
    category: selectedCategory,
    targetType: targetType,
    targetUserId: handleClean,
    targetUid: targetUid,
    targetMessageId: targetMessageId,
    targetCallId: targetCallId,
    description: descClean.isEmpty ? 'Reported via SignTalk Safety tools' : descClean,
    evidenceSnippet: includeSnippet ? messageSnippet : '',
  );
  if (alsoBlock && handleClean.isNotEmpty) {
    await privacy.blockUser(
      ownerId: ownerId,
      targetUserId: handleClean,
      targetUid: targetUid,
      reason: selectedCategory,
    );
  }
  if (!context.mounted) return false;
  ScaffoldMessenger.of(context).showSnackBar(
    SnackBar(
      content: Text(
        res.error ??
            'Report submitted (Ref: ${res.reportId})${alsoBlock && handleClean.isNotEmpty ? ' and @$handleClean blocked' : ''}.',
      ),
      behavior: SnackBarBehavior.floating,
    ),
  );
  return res.ok;
}

class YourDataScreen extends StatefulWidget {
  const YourDataScreen({super.key});

  @override
  State<YourDataScreen> createState() => _YourDataScreenState();
}

class _YourDataScreenState extends State<YourDataScreen> {
  bool _busy = false;

  @override
  Widget build(BuildContext context) {
    final scope = SignTalkScope.of(context);
    final auth = scope.authService;
    final privacy = SignTalkScope.privacyOf(context);

    return _TrustScaffold(
      title: 'Your Data & Account',
      child: ListenableBuilder(
        listenable: Listenable.merge([auth, privacy, scope.activityLogs]),
        builder: (context, _) {
          final user = auth.currentUser;
          final ownerId = user?.userId ?? AuthService.demoUserId;
          final callCount = scope.activityLogs.entriesFor(ownerId).length;
          final threadCount = scope.conversations.contactNamesFor(ownerId).length;

          return ListView(
            padding: const EdgeInsets.fromLTRB(16, 16, 16, 32),
            children: [
              _SectionCard(
                title: 'Account & Profile Correction',
                subtitle: 'View and update your profile metadata',
                children: [
                  ListTile(
                    minTileHeight: 56,
                    leading: const Icon(Icons.person_outline, color: SignTalkColors.primaryBlue),
                    title: Text(user?.name ?? 'Demo User'),
                    subtitle: Text('@${user?.userId ?? 'demo_user'} • ${user?.role ?? 'ISL Communicator'}'),
                    trailing: TextButton(
                      style: TextButton.styleFrom(minimumSize: const Size(64, 48)),
                      onPressed: _busy ? null : () => _editProfileName(context, user?.name ?? ''),
                      child: const Text('Edit'),
                    ),
                  ),
                  if (user != null && user.email.isNotEmpty)
                    ListTile(
                      minTileHeight: 52,
                      leading: const Icon(Icons.mail_outline, color: SignTalkColors.secondaryText),
                      title: const Text('Email'),
                      subtitle: Text(user.email),
                    ),
                ],
              ),
              const SizedBox(height: 14),
              _SectionCard(
                title: 'Data Access, Export & Cleanup',
                subtitle: '$threadCount cached conversation(s) • $callCount activity record(s)',
                children: [
                  ListTile(
                    minTileHeight: 56,
                    leading: const Icon(Icons.download_outlined, color: SignTalkColors.primaryBlue),
                    title: const Text('Export Personal Data (JSON)'),
                    subtitle: const Text('Download and inspect profile, settings, chats, calls, blocks & reports'),
                    trailing: const Icon(Icons.chevron_right_rounded),
                    onTap: _busy ? null : () => _exportData(context),
                  ),
                  ListTile(
                    minTileHeight: 56,
                    leading: const Icon(Icons.history_toggle_off, color: SignTalkColors.primaryBlue),
                    title: const Text('Clear Account Call & Activity History'),
                    subtitle: const Text('Clears your local/account activity timeline (shared call cards remain in other participants\' views)'),
                    onTap: _busy ? null : () => _clearCallHistory(context, ownerId),
                  ),
                  ListTile(
                    minTileHeight: 56,
                    leading: const Icon(Icons.cleaning_services_outlined, color: SignTalkColors.primaryBlue),
                    title: const Text('Clear Local Browser Cache'),
                    subtitle: const Text('Removes offline messages, local privacy mirrors & temporary caches on this device'),
                    onTap: _busy ? null : () => _clearLocalCache(context, ownerId),
                  ),
                  ListTile(
                    minTileHeight: 56,
                    leading: const Icon(Icons.logout_rounded, color: SignTalkColors.secondaryText),
                    title: const Text('Sign Out Active Session'),
                    subtitle: const Text('Ends your Firebase/browser session on this device'),
                    onTap: _busy
                        ? null
                        : () async {
                            Navigator.of(context).popUntil((r) => r.isFirst);
                            await auth.logout();
                          },
                  ),
                ],
              ),
              const SizedBox(height: 14),
              _SectionCard(
                title: 'Account Deletion',
                subtitle: 'Requires recent authentication. Understand what is deleted vs retained.',
                children: [
                  const Padding(
                    padding: EdgeInsets.fromLTRB(16, 10, 16, 6),
                    child: Text(
                      'Deleting your account removes your Firebase Auth login, private /users profile, /user_privacy settings, public discovery profile, @username handle claim, and local browser caches. Shared messages inside other users\' conversations, shared /calls metadata, and immutable /safety_reports are NOT retroactively deleted from other accounts.',
                      style: TextStyle(
                        fontSize: 12.5,
                        height: 1.45,
                        color: SignTalkColors.secondaryText,
                      ),
                    ),
                  ),
                  Padding(
                    padding: const EdgeInsets.fromLTRB(16, 6, 16, 14),
                    child: FilledButton.icon(
                      style: FilledButton.styleFrom(
                        backgroundColor: SignTalkColors.callRed,
                        minimumSize: const Size(double.infinity, 48),
                      ),
                      onPressed: _busy ? null : () => _deleteAccountWithReauth(context),
                      icon: const Icon(Icons.delete_forever_outlined),
                      label: Text(_busy ? 'Processing…' : 'Delete Account & Data'),
                    ),
                  ),
                ],
              ),
            ],
          );
        },
      ),
    );
  }

  Future<void> _editProfileName(BuildContext context, String currentName) async {
    final ctrl = TextEditingController(text: currentName);
    final next = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Update display name'),
        content: TextField(
          controller: ctrl,
          autofocus: true,
          decoration: const InputDecoration(labelText: 'Full name'),
          onSubmitted: (v) => Navigator.pop(ctx, v),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.pop(ctx, ctrl.text), child: const Text('Save')),
        ],
      ),
    );
    ctrl.dispose();
    if (next == null || next.trim().isEmpty || !context.mounted) return;
    final res = await SignTalkScope.authOf(context).updateName(next);
    if (!context.mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(res.message ?? 'Profile updated.'),
        behavior: SnackBarBehavior.floating,
      ),
    );
  }

  Future<void> _exportData(BuildContext context) async {
    final scope = SignTalkScope.of(context);
    final user = scope.authService.currentUser;
    if (user == null) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Sign in first to export account data.')),
      );
      return;
    }
    final jsonStr = SignTalkScope.privacyOf(context).buildPersonalDataExportJson(
      user: user,
      contactsService: scope.contactsService,
      conversations: scope.conversations,
      activityLogs: scope.activityLogs,
    );
    final cleanHandle = user.userId.replaceAll(RegExp(r'[^a-zA-Z0-9_-]'), '');
    final downloaded = await downloadJsonFile(
      filename: 'signtalk-export-$cleanHandle.json',
      content: jsonStr,
    );
    if (!context.mounted) return;
    await showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(downloaded ? 'Data Export Downloaded' : 'Personal Data Export (JSON)'),
        content: SizedBox(
          width: 480,
          child: SingleChildScrollView(
            child: SelectableText(
              jsonStr,
              style: const TextStyle(fontFamily: 'monospace', fontSize: 11.5),
            ),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () async {
              await Clipboard.setData(ClipboardData(text: jsonStr));
              if (ctx.mounted) Navigator.pop(ctx);
            },
            child: const Text('Copy JSON'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('Close'),
          ),
        ],
      ),
    );
  }

  Future<void> _clearCallHistory(BuildContext context, String ownerId) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Clear call & activity history?'),
        content: const Text(
          'Removes activity timeline records saved for this account on this browser.',
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancel')),
          FilledButton(
            style: FilledButton.styleFrom(backgroundColor: SignTalkColors.callRed),
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('Clear'),
          ),
        ],
      ),
    );
    if (ok != true || !context.mounted) return;
    await SignTalkScope.of(context).activityLogs.clearOwner(ownerId);
    if (!context.mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(content: Text('Account activity history cleared.')),
    );
  }

  Future<void> _clearLocalCache(BuildContext context, String ownerId) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Clear local cached data?'),
        content: const Text(
          'Clears offline messages, activity logs, and local privacy cache for this account on this device without deleting your Firebase account.',
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Clear Cache')),
        ],
      ),
    );
    if (ok != true || !context.mounted) return;
    final scope = SignTalkScope.of(context);
    await scope.conversations.clearOwnerLocal(ownerId);
    await scope.activityLogs.clearOwner(ownerId);
    await scope.favoriteSigns.clearAll();
    if (!context.mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(content: Text('Local browser cache cleared for this account.')),
    );
  }

  Future<void> _deleteAccountWithReauth(BuildContext context) async {
    final scope = SignTalkScope.of(context);
    final user = scope.authService.currentUser;
    final ownerId = user?.userId ?? AuthService.demoUserId;
    final isCloud = CloudDatabase.instance.ready &&
        ownerId != AuthService.demoUserId &&
        ownerId != 'demo';

    final pwdCtrl = TextEditingController();
    var confirmChecked = false;
    final proceed = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setModalState) => AlertDialog(
          title: const Text('Confirm Account Deletion'),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Text(
                'This permanently deletes your profile, @username handle claim, and local account history.',
                style: TextStyle(fontSize: 13),
              ),
              if (isCloud && (user?.email.isNotEmpty ?? false)) ...[
                const SizedBox(height: 10),
                TextField(
                  controller: pwdCtrl,
                  obscureText: true,
                  decoration: const InputDecoration(
                    labelText: 'Password (if signed in with email/password)',
                    helperText: 'Leave blank if using Google or Phone OTP sign-in',
                    border: OutlineInputBorder(),
                  ),
                ),
              ],
              const SizedBox(height: 8),
              CheckboxListTile(
                contentPadding: EdgeInsets.zero,
                value: confirmChecked,
                title: const Text(
                  'I understand deletion cannot be undone.',
                  style: TextStyle(fontSize: 13),
                ),
                onChanged: (v) => setModalState(() => confirmChecked = v == true),
              ),
            ],
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancel')),
            FilledButton(
              style: FilledButton.styleFrom(backgroundColor: SignTalkColors.callRed),
              onPressed: confirmChecked ? () => Navigator.pop(ctx, true) : null,
              child: const Text('Delete Everything'),
            ),
          ],
        ),
      ),
    );

    final reauthPwd = pwdCtrl.text;
    pwdCtrl.dispose();
    if (proceed != true || !context.mounted) return;

    final privacy = SignTalkScope.privacyOf(context);
    setState(() => _busy = true);
    try {
      await scope.conversations.clearOwnerLocal(ownerId);
      await scope.contacts.clearOwner(ownerId);
      await scope.activityLogs.clearOwner(ownerId);
      await scope.favoriteSigns.clearAll();
      await privacy.clearOwnerLocal(ownerId);
      final cloudNotice = isCloud
          ? await CloudDatabase.instance.deleteAccountAndData(
              ownerId,
              reauthPassword: reauthPwd,
              useGoogleReauth: reauthPwd.isEmpty,
            )
          : null;
      if (cloudNotice != null) {
        if (context.mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(content: Text(cloudNotice), behavior: SnackBarBehavior.floating),
          );
        }
        return;
      }
      await scope.authService.logout();
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }
}

class HelpAndFeedbackScreen extends StatefulWidget {
  const HelpAndFeedbackScreen({super.key, this.initialBugMode = false});

  final bool initialBugMode;

  @override
  State<HelpAndFeedbackScreen> createState() => _HelpAndFeedbackScreenState();
}

class _HelpAndFeedbackScreenState extends State<HelpAndFeedbackScreen> {
  final _faqSearchCtrl = TextEditingController();
  final _titleCtrl = TextEditingController();
  final _descCtrl = TextEditingController();
  late String _kind = widget.initialBugMode ? 'bug' : 'feedback';
  bool _includeDiagnostics = false;
  bool _loadedDefaults = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (!_loadedDefaults) {
      _loadedDefaults = true;
      final owner =
          SignTalkScope.authOf(context).currentUser?.userId ??
          AuthService.demoUserId;
      _includeDiagnostics =
          SignTalkScope.privacyOf(context).settingsFor(owner).shareDiagnostics;
    }
  }

  @override
  void dispose() {
    _faqSearchCtrl.dispose();
    _titleCtrl.dispose();
    _descCtrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final query = _faqSearchCtrl.text.trim().toLowerCase();
    final faqs = SignTalkPolicies.faqItems
        .where(
          (f) =>
              query.isEmpty ||
              f.question.toLowerCase().contains(query) ||
              f.answer.toLowerCase().contains(query) ||
              f.category.toLowerCase().contains(query),
        )
        .toList();

    return _TrustScaffold(
      title: 'Help, FAQ & Feedback',
      child: ListView(
        padding: const EdgeInsets.fromLTRB(16, 16, 16, 32),
        children: [
          _SectionCard(
            title: 'Send Feedback or Report a Bug',
            subtitle: 'Stored securely for developer review without sensitive media or chat contents',
            children: [
              Padding(
                padding: const EdgeInsets.all(14),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    SegmentedButton<String>(
                      segments: const [
                        ButtonSegment(value: 'feedback', label: Text('Send Feedback'), icon: Icon(Icons.rate_review_outlined)),
                        ButtonSegment(value: 'bug', label: Text('Report a Bug'), icon: Icon(Icons.bug_report_outlined)),
                      ],
                      selected: {_kind},
                      onSelectionChanged: (s) => setState(() => _kind = s.first),
                    ),
                    const SizedBox(height: 12),
                    TextField(
                      controller: _titleCtrl,
                      maxLength: 120,
                      decoration: InputDecoration(
                        labelText: _kind == 'bug' ? 'Short bug summary' : 'Feedback topic',
                        border: const OutlineInputBorder(),
                      ),
                    ),
                    const SizedBox(height: 8),
                    TextField(
                      controller: _descCtrl,
                      maxLines: 3,
                      maxLength: 1500,
                      decoration: const InputDecoration(
                        labelText: 'Details & steps to reproduce',
                        border: OutlineInputBorder(),
                      ),
                    ),
                    CheckboxListTile(
                      contentPadding: EdgeInsets.zero,
                      value: _includeDiagnostics,
                      title: const Text(
                        'Include app version & sanitized runtime diagnostics',
                        style: TextStyle(fontSize: 13),
                      ),
                      onChanged: (v) => setState(() => _includeDiagnostics = v == true),
                    ),
                    const SizedBox(height: 8),
                    FilledButton(
                      style: FilledButton.styleFrom(
                        backgroundColor: SignTalkColors.primaryBlue,
                        minimumSize: const Size(double.infinity, 48),
                      ),
                      onPressed: () async {
                        if (_titleCtrl.text.trim().isEmpty || _descCtrl.text.trim().isEmpty) {
                          ScaffoldMessenger.of(context).showSnackBar(
                            const SnackBar(content: Text('Please enter a title and details.')),
                          );
                          return;
                        }
                        final owner =
                            SignTalkScope.authOf(context).currentUser?.userId ??
                            AuthService.demoUserId;
                        final res = await SignTalkScope.privacyOf(context).submitFeedback(
                          ownerId: owner,
                          kind: _kind,
                          title: _titleCtrl.text,
                          description: _descCtrl.text,
                          includeDiagnostics: _includeDiagnostics,
                          diagnosticsSummary:
                              'version=${SignTalkPolicies.appVersion}; platform=web; geminiGate=${WebRtcCallConfig.allowUnpaidGeminiDemoCaptions}',
                        );
                        if (!context.mounted) return;
                        _titleCtrl.clear();
                        _descCtrl.clear();
                        ScaffoldMessenger.of(context).showSnackBar(
                          SnackBar(
                            content: Text(
                              res.error ?? 'Submitted (Ref: ${res.reportId}). Thank you!',
                            ),
                            behavior: SnackBarBehavior.floating,
                          ),
                        );
                      },
                      child: Text(_kind == 'bug' ? 'Submit Bug Report' : 'Send Feedback'),
                    ),
                  ],
                ),
              ),
            ],
          ),
          const SizedBox(height: 16),
          TextField(
            controller: _faqSearchCtrl,
            onChanged: (_) => setState(() {}),
            decoration: InputDecoration(
              hintText: 'Search FAQ…',
              prefixIcon: const Icon(Icons.search),
              filled: true,
              fillColor: Colors.white,
              border: OutlineInputBorder(
                borderRadius: BorderRadius.circular(12),
                borderSide: const BorderSide(color: SignTalkColors.border),
              ),
            ),
          ),
          const SizedBox(height: 12),
          for (final item in faqs)
            Card(
              color: Colors.white,
              elevation: 0,
              margin: const EdgeInsets.only(bottom: 8),
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(12),
                side: const BorderSide(color: SignTalkColors.border),
              ),
              child: ExpansionTile(
                title: Text(
                  item.question,
                  style: const TextStyle(fontSize: 14.5, fontWeight: FontWeight.w600),
                ),
                subtitle: Text(
                  item.category,
                  style: const TextStyle(
                    fontSize: 11.5,
                    color: SignTalkColors.primaryBlue,
                  ),
                ),
                childrenPadding: const EdgeInsets.fromLTRB(16, 0, 16, 14),
                children: [
                  Text(
                    item.answer,
                    style: const TextStyle(fontSize: 13.5, height: 1.45),
                  ),
                ],
              ),
            ),
        ],
      ),
    );
  }
}

class AboutSignTalkScreen extends StatelessWidget {
  const AboutSignTalkScreen({super.key});

  @override
  Widget build(BuildContext context) {
    return _TrustScaffold(
      title: 'About SignTalk',
      child: ListView(
        padding: const EdgeInsets.fromLTRB(16, 16, 16, 32),
        children: [
          Container(
            padding: const EdgeInsets.all(20),
            decoration: BoxDecoration(
              color: Colors.white,
              borderRadius: BorderRadius.circular(14),
              border: Border.all(color: SignTalkColors.border),
            ),
            child: const Column(
              children: [
                SignTalkLogo(size: 64, borderRadius: 16),
                SizedBox(height: 12),
                Text(
                  'SignTalk',
                  style: TextStyle(
                    fontSize: 22,
                    fontWeight: FontWeight.w800,
                    color: SignTalkColors.primaryText,
                  ),
                ),
                SizedBox(height: 4),
                Text(
                  'Communication without barriers',
                  style: TextStyle(
                    fontSize: 14,
                    fontWeight: FontWeight.w600,
                    color: SignTalkColors.primaryBlue,
                  ),
                ),
                SizedBox(height: 6),
                Text(
                  'Version ${SignTalkPolicies.appVersion}',
                  style: TextStyle(
                    fontSize: 12.5,
                    color: SignTalkColors.secondaryText,
                  ),
                ),
                SizedBox(height: 12),
                Text(
                  'SignTalk is a final-year accessibility engineering research project built to help deaf, hard-of-hearing, and hearing participants communicate through multimodal messaging, WebRTC calling, captions, speech synthesis, and browser-based Indian Sign Language (ISL) word recognition.',
                  textAlign: TextAlign.center,
                  style: TextStyle(
                    fontSize: 13.5,
                    height: 1.48,
                    color: SignTalkColors.primaryText,
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(height: 14),
          _SectionCard(
            title: 'Verified Technologies & Acknowledgements',
            subtitle: 'Built with open frameworks and public research resources',
            children: [
              const ListTile(
                minTileHeight: 56,
                leading: Icon(Icons.layers_outlined, color: SignTalkColors.primaryBlue),
                title: Text('Application Stack'),
                subtitle: Text('Flutter Web, Firebase Auth, Cloud Firestore, Node.js WebSocket Signaling, WebRTC (DTLS-SRTP), MediaPipe Tasks, OpenHands BiLSTM'),
              ),
              ListTile(
                minTileHeight: 56,
                leading: const Icon(Icons.model_training_outlined, color: SignTalkColors.primaryBlue),
                title: const Text('Model & Dataset Acknowledgements'),
                subtitle: const Text('AI4Bharat INCLUDE dataset, OpenHands BiLSTM, Google MediaPipe'),
                trailing: const Icon(Icons.chevron_right_rounded),
                onTap: () => Navigator.of(context).push(
                  MaterialPageRoute<void>(
                    builder: (_) => const PolicyViewerScreen(
                      document: SignTalkPolicies.modelAcknowledgements,
                    ),
                  ),
                ),
              ),
              ListTile(
                minTileHeight: 56,
                leading: const Icon(Icons.article_outlined, color: SignTalkColors.primaryBlue),
                title: const Text('Open-Source Licenses'),
                subtitle: const Text('Inspect notices for Flutter & third-party Dart packages'),
                trailing: const Icon(Icons.chevron_right_rounded),
                onTap: () => showLicensePage(
                  context: context,
                  applicationName: 'SignTalk',
                  applicationVersion: SignTalkPolicies.appVersion,
                  applicationIcon: const Padding(
                    padding: EdgeInsets.all(8),
                    child: SignTalkLogo(size: 48, borderRadius: 12),
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 14),
          _SectionCard(
            title: 'Policies, Security & Support Links',
            children: [
              for (final doc in [
                SignTalkPolicies.privacyPolicy,
                SignTalkPolicies.termsOfService,
                SignTalkPolicies.communityGuidelines,
                SignTalkPolicies.securityAndEncryption,
                SignTalkPolicies.aiAndSignTransparency,
                SignTalkPolicies.accessibilityStatement,
              ])
                ListTile(
                  minTileHeight: 52,
                  title: Text(doc.title, style: const TextStyle(fontSize: 14.5, fontWeight: FontWeight.w600)),
                  trailing: const Icon(Icons.chevron_right_rounded),
                  onTap: () => Navigator.of(context).push(
                    MaterialPageRoute<void>(
                      builder: (_) => PolicyViewerScreen(document: doc),
                    ),
                  ),
                ),
              ListTile(
                minTileHeight: 52,
                title: const Text('Send Feedback & Support', style: TextStyle(fontSize: 14.5, fontWeight: FontWeight.w600)),
                trailing: const Icon(Icons.chevron_right_rounded),
                onTap: () => Navigator.of(context).push(
                  MaterialPageRoute<void>(
                    builder: (_) => const HelpAndFeedbackScreen(),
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

class _SectionCard extends StatelessWidget {
  const _SectionCard({
    required this.title,
    this.subtitle,
    required this.children,
  });

  final String title;
  final String? subtitle;
  final List<Widget> children;

  @override
  Widget build(BuildContext context) {
    return Material(
      color: Colors.white,
      clipBehavior: Clip.antiAlias,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(14),
        side: const BorderSide(color: SignTalkColors.border),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 14, 16, 6),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  title,
                  style: const TextStyle(
                    fontSize: 15,
                    fontWeight: FontWeight.w700,
                    color: SignTalkColors.primaryText,
                  ),
                ),
                if (subtitle != null) ...[
                  const SizedBox(height: 2),
                  Text(
                    subtitle!,
                    style: const TextStyle(
                      fontSize: 12.5,
                      color: SignTalkColors.secondaryText,
                    ),
                  ),
                ],
              ],
            ),
          ),
          const Divider(height: 1, color: SignTalkColors.border),
          ...children,
        ],
      ),
    );
  }
}

class _ToggleTile extends StatelessWidget {
  const _ToggleTile({
    required this.icon,
    required this.title,
    required this.subtitle,
    required this.value,
    required this.onChanged,
  });

  final IconData icon;
  final String title;
  final String subtitle;
  final bool value;
  final ValueChanged<bool>? onChanged;

  @override
  Widget build(BuildContext context) {
    return SwitchListTile(
      secondary: Icon(icon, color: SignTalkColors.primaryBlue),
      title: Text(
        title,
        style: const TextStyle(fontSize: 14.5, fontWeight: FontWeight.w600),
      ),
      subtitle: Text(
        subtitle,
        style: const TextStyle(fontSize: 12.5, color: SignTalkColors.secondaryText),
      ),
      value: value,
      activeThumbColor: SignTalkColors.primaryBlue,
      onChanged: onChanged,
    );
  }
}

class _TagChip extends StatelessWidget {
  const _TagChip({
    required this.label,
    required this.bgColor,
    required this.fgColor,
  });

  final String label;
  final Color bgColor;
  final Color fgColor;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
      decoration: BoxDecoration(
        color: bgColor,
        borderRadius: BorderRadius.circular(20),
      ),
      child: Text(
        label,
        style: TextStyle(
          fontSize: 11.5,
          fontWeight: FontWeight.w600,
          color: fgColor,
        ),
      ),
    );
  }
}
