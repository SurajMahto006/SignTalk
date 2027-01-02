import 'package:flutter/material.dart';

import '../../app/sign_talk_scope.dart';
import '../../services/auth/auth_service.dart';
import '../../services/auth/auth_user.dart';
import '../../services/permissions/device_permission_status.dart';
import '../../services/privacy/policy_content.dart';
import '../../theme/sign_talk_colors.dart';
import '../../widgets/notice_sheet.dart';
import '../../widgets/sign_talk_logo.dart';
import 'trust_center_pages.dart';

class SettingsScreen extends StatefulWidget {
  const SettingsScreen({super.key, required this.permissionStatus});

  final DevicePermissionStatus permissionStatus;

  @override
  State<SettingsScreen> createState() => _SettingsScreenState();
}

class _SettingsScreenState extends State<SettingsScreen> {
  final _searchController = TextEditingController();
  String _query = '';

  @override
  void dispose() {
    _searchController.dispose();
    super.dispose();
  }

  bool _matches(String keywords) {
    final q = _query.trim().toLowerCase();
    if (q.isEmpty) return true;
    return keywords.toLowerCase().contains(q);
  }

  @override
  Widget build(BuildContext context) {
    final prefs = SignTalkScope.preferencesOf(context);
    final auth = SignTalkScope.authOf(context);
    final privacy = SignTalkScope.privacyOf(context);
    final user = auth.currentUser;

    return ListenableBuilder(
      listenable: Listenable.merge([
        prefs,
        widget.permissionStatus,
        auth,
        privacy,
      ]),
      builder: (context, _) {
        final ownerId = user?.userId ?? AuthService.demoUserId;
        final pSettings = privacy.settingsFor(ownerId);
        final blockedCount = privacy.blockedFor(ownerId).length;

        final accountPrefsRows = <Widget>[
          if (_matches('profile account management name role unique user id email'))
            _ChevronRow(
              icon: Icons.manage_accounts_outlined,
              label: 'Profile and account management',
              subtitle: '@${user?.userId ?? 'demo_user'} • ${user?.role ?? 'ISL Communicator'}',
              onTap: () => Navigator.of(context).push(
                MaterialPageRoute<void>(builder: (_) => const YourDataScreen()),
              ),
            ),
          if (_matches('privacy online status last seen searchable contacts only calls blocked requests read receipts ai'))
            _ChevronRow(
              icon: Icons.privacy_tip_outlined,
              label: 'Privacy',
              subtitle: blockedCount > 0
                  ? '$blockedCount blocked • ${pSettings.contactsOnlyCalls ? 'Contacts-only calls' : 'Anyone can call'}'
                  : (pSettings.contactsOnlyCalls
                        ? 'Contacts-only calls • Manage visibility'
                        : 'Manage online visibility, requests & blocks'),
              onTap: () => Navigator.of(context).push(
                MaterialPageRoute<void>(
                  builder: (_) => const PrivacyControlsScreen(),
                ),
              ),
            ),
          if (_matches('security encryption session wss https tls e2ee password'))
            _ChevronRow(
              icon: Icons.verified_user_outlined,
              label: 'Security',
              subtitle: 'Auth verification, HTTPS/WSS transport & limitations',
              onTap: () => Navigator.of(context).push(
                MaterialPageRoute<void>(
                  builder: (_) => const PolicyViewerScreen(
                    document: SignTalkPolicies.securityAndEncryption,
                  ),
                ),
              ),
            ),
          if (_matches('notifications incoming calls connection requests alerts')) ...[
            _SwitchRow(
              icon: Icons.notifications_active_outlined,
              label: 'Incoming Call Alerts',
              subtitle: 'Show root-level visual & audio ring for incoming calls',
              value: pSettings.notifyIncomingCalls,
              onChanged: (v) => privacy.updateSettings(
                ownerId: ownerId,
                next: pSettings.copyWith(notifyIncomingCalls: v),
                cloudUser: user,
              ),
            ),
            _SwitchRow(
              icon: Icons.person_add_outlined,
              label: 'Connection Request Alerts',
              subtitle: 'Notify when someone sends a connection request',
              value: pSettings.notifyRequests,
              onChanged: (v) => privacy.updateSettings(
                ownerId: ownerId,
                next: pSettings.copyWith(notifyRequests: v),
                cloudUser: user,
              ),
            ),
          ],
          if (_matches('accessibility text size captions high contrast haptic statement')) ...[
            _ChevronRow(
              icon: Icons.format_size,
              label: 'Text Size',
              subtitle: 'Adjust text size for better readability',
              value: prefs.textSize,
              onTap: () async {
                final next = switch (prefs.textSize) {
                  'Small' => 'Medium',
                  'Medium' => 'Large',
                  _ => 'Small',
                };
                await prefs.setTextSize(next);
                prefs.triggerHapticIfEnabled();
              },
            ),
            _SwitchRow(
              icon: Icons.closed_caption_outlined,
              label: 'Captions',
              subtitle: 'Show live captions in conversations and calls',
              value: prefs.captionsEnabled,
              onChanged: (v) => prefs.setCaptionsEnabled(v),
            ),
            _SwitchRow(
              icon: Icons.contrast_outlined,
              label: 'High-Contrast Captions',
              subtitle: 'Use high-contrast caption backing for legibility',
              value: pSettings.highContrastCaptions,
              onChanged: (v) => privacy.updateSettings(
                ownerId: ownerId,
                next: pSettings.copyWith(highContrastCaptions: v),
                cloudUser: user,
              ),
            ),
            _SwitchRow(
              icon: Icons.vibration,
              label: 'Haptic Feedback',
              subtitle: 'Get vibration feedback for actions',
              value: prefs.hapticEnabled,
              onChanged: (v) => prefs.setHapticEnabled(v),
            ),
          ],
          if (_matches('audio video preferences spoken output auto speak isl captions tts speech language camera microphone permissions')) ...[
            _SwitchRow(
              icon: Icons.volume_up_outlined,
              label: 'Spoken Output',
              subtitle: 'Read out STT & chat messages using text to speech',
              value: prefs.spokenOutputEnabled,
              onChanged: (v) => prefs.setSpokenOutputEnabled(v),
            ),
            _SwitchRow(
              icon: Icons.record_voice_over,
              label: 'Auto Speak ISL Captions',
              subtitle: 'Automatically speak finalized incoming sign captions',
              value: prefs.autoSpeakIslEnabled,
              onChanged: (v) => prefs.setAutoSpeakIslEnabled(v),
            ),
            _ChevronRow(
              icon: Icons.record_voice_over_outlined,
              label: 'Speech Language',
              subtitle: 'Language for speech to text',
              value: prefs.speechLanguageLabel,
              onTap: () => _pickSpeechLanguage(context, prefs),
            ),
            _StatusRow(
              icon: Icons.photo_camera_outlined,
              label: 'Camera Access',
              subtitle: 'Used for video calls and browser ISL detection',
              status: widget.permissionStatus.cameraStatusLabel(),
              statusColor: _permissionColor(widget.permissionStatus.cameraGranted),
              onTap: () => _showInfo(
                context,
                'Camera permission',
                widget.permissionStatus.cameraDetail ??
                    'Camera access is requested when starting calls or Sign to Text.',
              ),
            ),
            _StatusRow(
              icon: Icons.mic_none_outlined,
              label: 'Microphone Access',
              subtitle: 'Uses browser AEC/NS/AGC echo cancellation on calls',
              status: widget.permissionStatus.microphoneStatusLabel(),
              statusColor: _permissionColor(
                widget.permissionStatus.microphoneGranted,
              ),
              onTap: () => _showInfo(
                context,
                'Microphone permission',
                widget.permissionStatus.microphoneDetail ??
                    'Microphone access is requested when calling or starting speech dictation.',
              ),
            ),
          ],
        ];

        final trustRows = <Widget>[
          if (_matches('privacy policy data collected india dpdpa rights'))
            _PolicyRow(document: SignTalkPolicies.privacyPolicy),
          if (_matches('terms of service acceptable use beta'))
            _PolicyRow(document: SignTalkPolicies.termsOfService),
          if (_matches('community guidelines conduct harassment safety'))
            _PolicyRow(document: SignTalkPolicies.communityGuidelines),
          if (_matches('security and encryption e2ee transport https wss'))
            _PolicyRow(document: SignTalkPolicies.securityAndEncryption),
          if (_matches('ai and sign language transparency model include mediapipe gemini'))
            _PolicyRow(document: SignTalkPolicies.aiAndSignTransparency),
          if (_matches('data retention policy delete expiry'))
            _PolicyRow(document: SignTalkPolicies.dataRetentionPolicy),
          if (_matches('cookie and local storage policy browser indexeddb'))
            _PolicyRow(document: SignTalkPolicies.cookieAndLocalStoragePolicy),
          if (_matches('your data export download delete account clear cache history'))
            _ChevronRow(
              icon: Icons.folder_shared_outlined,
              label: 'Your Data',
              subtitle: 'Export JSON, edit profile, clear cache or delete account',
              onTap: () => Navigator.of(context).push(
                MaterialPageRoute<void>(builder: (_) => const YourDataScreen()),
              ),
            ),
          if (_matches('safety and reporting block unblock report abuse'))
            _ChevronRow(
              icon: Icons.shield_outlined,
              label: 'Safety and Reporting',
              subtitle: 'Report users, messages or calls & manage blocks',
              onTap: () => Navigator.of(context).push(
                MaterialPageRoute<void>(
                  builder: (_) => const SafetyAndReportingScreen(),
                ),
              ),
            ),
        ];

        final supportRows = <Widget>[
          if (_matches('help center faq frequently asked questions'))
            _ChevronRow(
              icon: Icons.help_outline_rounded,
              label: 'Help Center & Frequently Asked Questions',
              subtitle: 'Usage guides, privacy answers & troubleshooting',
              onTap: () => Navigator.of(context).push(
                MaterialPageRoute<void>(
                  builder: (_) => const HelpAndFeedbackScreen(),
                ),
              ),
            ),
          if (_matches('send feedback suggestion'))
            _ChevronRow(
              icon: Icons.rate_review_outlined,
              label: 'Send Feedback',
              subtitle: 'Share suggestions with the project developers',
              onTap: () => Navigator.of(context).push(
                MaterialPageRoute<void>(
                  builder: (_) => const HelpAndFeedbackScreen(),
                ),
              ),
            ),
          if (_matches('report a bug issue crash'))
            _ChevronRow(
              icon: Icons.bug_report_outlined,
              label: 'Report a Bug',
              subtitle: 'Submit a bug report with optional sanitized telemetry',
              onTap: () => Navigator.of(context).push(
                MaterialPageRoute<void>(
                  builder: (_) => const HelpAndFeedbackScreen(initialBugMode: true),
                ),
              ),
            ),
          if (_matches('about signtalk mission team communication without barriers'))
            _ChevronRow(
              icon: Icons.info_outline,
              label: 'About SignTalk',
              subtitle: 'Mission, verified architecture & policy directory',
              onTap: () => Navigator.of(context).push(
                MaterialPageRoute<void>(
                  builder: (_) => const AboutSignTalkScreen(),
                ),
              ),
            ),
          if (_matches('accessibility statement wcag'))
            _PolicyRow(document: SignTalkPolicies.accessibilityStatement),
          if (_matches('open-source licenses packages attributions'))
            _ChevronRow(
              icon: Icons.article_outlined,
              label: 'Open-source Licenses',
              subtitle: 'Third-party Dart, Flutter & JS software notices',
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
          if (_matches('model and dataset acknowledgements include openhands mediapipe'))
            _PolicyRow(document: SignTalkPolicies.modelAcknowledgements),
          if (_matches('application version release 1.0.0'))
            _ChevronRow(
              icon: Icons.tag_outlined,
              label: 'Application Version',
              subtitle: 'Current verified SignTalk Web release',
              value: 'v${SignTalkPolicies.appVersion}',
              onTap: () => Navigator.of(context).push(
                MaterialPageRoute<void>(
                  builder: (_) => const AboutSignTalkScreen(),
                ),
              ),
            ),
        ];

        final nothingMatched = accountPrefsRows.isEmpty &&
            trustRows.isEmpty &&
            supportRows.isEmpty;

        return SafeArea(
          child: Align(
            alignment: Alignment.topCenter,
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 920),
              child: ListView(
                padding: const EdgeInsets.fromLTRB(16, 12, 16, 28),
                children: [
                  Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      const Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              'Settings',
                              style: TextStyle(
                                fontSize: 24,
                                height: 1.1,
                                fontWeight: FontWeight.w800,
                                letterSpacing: -0.5,
                                color: SignTalkColors.primaryText,
                              ),
                            ),
                            SizedBox(height: 3),
                            Text(
                              'Privacy, safety, accessibility and transparency controls',
                              style: TextStyle(
                                fontSize: 13.5,
                                color: SignTalkColors.secondaryText,
                              ),
                            ),
                          ],
                        ),
                      ),
                      NoticeBellButton(
                        showBadge: SignTalkScope.of(context)
                            .notices
                            .collect(
                              permissions: widget.permissionStatus,
                              preferences: prefs,
                              logs: SignTalkScope.of(context)
                                  .activityLogs
                                  .entries,
                            )
                            .isNotEmpty,
                      ),
                    ],
                  ),
                  if (prefs.loadError != null) ...[
                    const SizedBox(height: 8),
                    Text(
                      prefs.loadError!,
                      textAlign: TextAlign.center,
                      style: const TextStyle(
                        fontSize: 12,
                        color: SignTalkColors.callRed,
                      ),
                    ),
                  ],
                  const SizedBox(height: 12),
                  TextField(
                    controller: _searchController,
                    onChanged: (v) => setState(() => _query = v),
                    decoration: InputDecoration(
                      hintText: 'Search settings, privacy, or policies…',
                      prefixIcon: const Icon(Icons.search, size: 20),
                      suffixIcon: _query.isEmpty
                          ? null
                          : IconButton(
                              tooltip: 'Clear search',
                              icon: const Icon(Icons.close, size: 18),
                              onPressed: () {
                                _searchController.clear();
                                setState(() => _query = '');
                              },
                            ),
                      filled: true,
                      fillColor: Colors.white,
                      isDense: true,
                      contentPadding: const EdgeInsets.symmetric(
                        horizontal: 12,
                        vertical: 11,
                      ),
                      border: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(12),
                        borderSide: const BorderSide(
                          color: SignTalkColors.border,
                        ),
                      ),
                      enabledBorder: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(12),
                        borderSide: const BorderSide(
                          color: SignTalkColors.border,
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(height: 14),
                  if (_query.trim().isEmpty) ...[
                    _ProfileCard(
                      user: user,
                      onTap: () => Navigator.of(context).push(
                        MaterialPageRoute<void>(
                          builder: (_) => const YourDataScreen(),
                        ),
                      ),
                    ),
                    const SizedBox(height: 14),
                  ],
                  if (nothingMatched)
                    Container(
                      padding: const EdgeInsets.all(24),
                      decoration: BoxDecoration(
                        color: Colors.white,
                        borderRadius: BorderRadius.circular(16),
                        border: Border.all(color: SignTalkColors.border),
                      ),
                      child: const Text(
                        'No settings or policy pages match your search.',
                        textAlign: TextAlign.center,
                        style: TextStyle(color: SignTalkColors.secondaryText),
                      ),
                    ),
                  if (accountPrefsRows.isNotEmpty) ...[
                    _SettingsGroup(
                      title: 'Account and preferences',
                      subtitle: 'Profile, privacy, security, notifications & accessibility',
                      icon: Icons.tune_rounded,
                      children: accountPrefsRows,
                    ),
                    const SizedBox(height: 14),
                  ],
                  if (trustRows.isNotEmpty) ...[
                    _SettingsGroup(
                      title: 'Trust and transparency',
                      subtitle: 'Policies, AI disclosure, data controls & safety',
                      icon: Icons.verified_user_outlined,
                      children: trustRows,
                    ),
                    const SizedBox(height: 14),
                  ],
                  if (supportRows.isNotEmpty) ...[
                    _SettingsGroup(
                      title: 'Support and information',
                      subtitle: 'Help, feedback, licenses & application info',
                      icon: Icons.support_agent_outlined,
                      children: supportRows,
                    ),
                    const SizedBox(height: 14),
                  ],
                  if (_query.trim().isEmpty)
                    _SettingsGroup(
                      title: 'Session & Account Actions',
                      subtitle: 'Sign out or remove your account',
                      icon: Icons.logout_rounded,
                      children: [
                        _ChevronRow(
                          icon: Icons.delete_forever_outlined,
                          label: 'Delete Account & Data',
                          subtitle: 'Manage data export & account deletion',
                          onTap: () => Navigator.of(context).push(
                            MaterialPageRoute<void>(
                              builder: (_) => const YourDataScreen(),
                            ),
                          ),
                        ),
                        _LogoutRow(onTap: () => _confirmLogout(context)),
                      ],
                    ),
                ],
              ),
            ),
          ),
        );
      },
    );
  }

  Color _permissionColor(bool? granted) {
    return switch (granted) {
      true => SignTalkColors.successGreen,
      false => SignTalkColors.callRed,
      null => SignTalkColors.secondaryText,
    };
  }

  Future<void> _pickSpeechLanguage(BuildContext context, prefs) async {
    final picked = await showDialog<String>(
      context: context,
      builder: (context) => SimpleDialog(
        title: const Text('Speech language'),
        children: [
          SimpleDialogOption(
            onPressed: () => Navigator.pop(context, 'en_US|English (US)'),
            child: const Text('English (US)'),
          ),
          SimpleDialogOption(
            onPressed: () => Navigator.pop(context, 'en_IN|English (India)'),
            child: const Text('English (India)'),
          ),
          SimpleDialogOption(
            onPressed: () => Navigator.pop(context, 'hi_IN|Hindi (India)'),
            child: const Text('Hindi (India)'),
          ),
          SimpleDialogOption(
            onPressed: () => Navigator.pop(context, 'mr_IN|Marathi (India)'),
            child: const Text('Marathi (India)'),
          ),
        ],
      ),
    );
    if (picked == null || !context.mounted) return;
    final parts = picked.split('|');
    await prefs.setSpeechLanguage(label: parts[1], locale: parts[0]);
    if (!context.mounted) return;
    SignTalkScope.of(context).speechRecognition.setLocale(parts[0]);
  }

  void _showInfo(BuildContext context, String title, String body) {
    showDialog<void>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(title),
        content: Text(body),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('OK'),
          ),
        ],
      ),
    );
  }

  Future<void> _confirmLogout(BuildContext context) async {
    final shouldLogout = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Log Out'),
        content: const Text(
          'Are you sure you want to log out of SignTalk? You will need to sign back in to resume conversations.',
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
            child: const Text('Log Out'),
          ),
        ],
      ),
    );

    if (shouldLogout == true && context.mounted) {
      await SignTalkScope.authOf(context).logout();
    }
  }

  static String _getInitials(String name) {
    final parts = name.trim().split(RegExp(r'\s+'));
    if (parts.length >= 2) {
      return '${parts[0][0]}${parts[1][0]}'.toUpperCase();
    } else if (parts.isNotEmpty && parts[0].isNotEmpty) {
      return parts[0].substring(0, parts[0].length >= 2 ? 2 : 1).toUpperCase();
    }
    return 'ST';
  }
}

class _PolicyRow extends StatelessWidget {
  const _PolicyRow({required this.document});

  final PolicyDocument document;

  @override
  Widget build(BuildContext context) {
    final icon = switch (document.id) {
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
    return _ChevronRow(
      icon: icon,
      label: document.title,
      subtitle: document.subtitle,
      onTap: () => Navigator.of(context).push(
        MaterialPageRoute<void>(
          builder: (_) => PolicyViewerScreen(document: document),
        ),
      ),
    );
  }
}

class _ProfileCard extends StatelessWidget {
  const _ProfileCard({required this.user, required this.onTap});

  final AuthUser? user;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final current = user;
    final displayName = current?.name ?? 'Demo User';
    final userHandle = current != null ? '@${current.userId}' : '@demo_user';
    final role = current?.role ?? 'ISL Communicator';
    final initials = _SettingsScreenState._getInitials(displayName);

    return DecoratedBox(
      decoration: BoxDecoration(
        color: SignTalkColors.card,
        borderRadius: BorderRadius.circular(18),
        border: Border.all(color: SignTalkColors.border),
      ),
      child: Material(
        color: Colors.transparent,
        child: InkWell(
          onTap: onTap,
          borderRadius: BorderRadius.circular(18),
          child: Padding(
            padding: const EdgeInsets.all(14),
            child: Row(
              children: [
                Container(
                  width: 52,
                  height: 52,
                  decoration: const BoxDecoration(
                    color: SignTalkColors.primaryBlue,
                    shape: BoxShape.circle,
                  ),
                  alignment: Alignment.center,
                  child: Text(
                    initials,
                    style: const TextStyle(
                      color: Colors.white,
                      fontWeight: FontWeight.w700,
                      fontSize: 18,
                    ),
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        displayName,
                        style: const TextStyle(
                          fontSize: 17,
                          fontWeight: FontWeight.w800,
                          color: SignTalkColors.primaryText,
                        ),
                      ),
                      const SizedBox(height: 2),
                      Text(
                        userHandle,
                        style: const TextStyle(
                          fontSize: 12,
                          fontWeight: FontWeight.w500,
                          color: SignTalkColors.secondaryText,
                        ),
                      ),
                      const SizedBox(height: 5),
                      DecoratedBox(
                        decoration: BoxDecoration(
                          color: SignTalkColors.tintBlue,
                          borderRadius: BorderRadius.circular(999),
                        ),
                        child: Padding(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 8,
                            vertical: 4,
                          ),
                          child: Text(
                            role,
                            style: const TextStyle(
                              fontSize: 11,
                              fontWeight: FontWeight.w600,
                              color: SignTalkColors.primaryBlue,
                            ),
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
                const Icon(
                  Icons.chevron_right,
                  color: Color(0xFFA1A1A6),
                  size: 20,
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _SettingsGroup extends StatelessWidget {
  const _SettingsGroup({
    required this.title,
    required this.subtitle,
    required this.icon,
    required this.children,
  });

  final String title;
  final String subtitle;
  final IconData icon;
  final List<Widget> children;

  @override
  Widget build(BuildContext context) {
    return DecoratedBox(
      decoration: BoxDecoration(
        color: SignTalkColors.card,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: SignTalkColors.border),
      ),
      child: Column(
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(14, 14, 14, 10),
            child: Row(
              children: [
                _SettingIcon(icon: icon, tint: SignTalkColors.tintBlue),
                const SizedBox(width: 10),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        title,
                        style: const TextStyle(
                          fontSize: 15,
                          fontWeight: FontWeight.w800,
                          color: SignTalkColors.primaryText,
                        ),
                      ),
                      const SizedBox(height: 1),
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
              ],
            ),
          ),
          ...children,
        ],
      ),
    );
  }
}

class _SwitchRow extends StatelessWidget {
  const _SwitchRow({
    required this.icon,
    required this.label,
    required this.subtitle,
    required this.value,
    required this.onChanged,
  });

  final IconData icon;
  final String label;
  final String subtitle;
  final bool value;
  final ValueChanged<bool> onChanged;

  @override
  Widget build(BuildContext context) {
    return _SettingsRowShell(
      child: Row(
        children: [
          _SettingIcon(icon: icon, tint: const Color(0xFFF3F6FA)),
          const SizedBox(width: 11),
          Expanded(
            child: _SettingText(label: label, subtitle: subtitle),
          ),
          Switch(
            value: value,
            activeThumbColor: SignTalkColors.primaryBlue,
            onChanged: onChanged,
          ),
        ],
      ),
    );
  }
}

class _ChevronRow extends StatelessWidget {
  const _ChevronRow({
    required this.icon,
    required this.label,
    required this.subtitle,
    this.value,
    this.onTap,
  });

  final IconData icon;
  final String label;
  final String subtitle;
  final String? value;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    return _SettingsRowShell(
      onTap: onTap,
      child: ConstrainedBox(
        constraints: const BoxConstraints(minHeight: 40),
        child: Row(
          children: [
            _SettingIcon(icon: icon, tint: const Color(0xFFF3F6FA)),
            const SizedBox(width: 11),
            Expanded(
              child: _SettingText(label: label, subtitle: subtitle),
            ),
            if (value != null)
              ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 110),
                child: Padding(
                  padding: const EdgeInsets.only(right: 6),
                  child: Text(
                    value!,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      fontSize: 12.5,
                      fontWeight: FontWeight.w500,
                      color: SignTalkColors.secondaryText,
                    ),
                  ),
                ),
              ),
            if (onTap != null)
              const Icon(
                Icons.chevron_right,
                size: 18,
                color: Color(0xFFA1A1A6),
              ),
          ],
        ),
      ),
    );
  }
}

class _StatusRow extends StatelessWidget {
  const _StatusRow({
    required this.icon,
    required this.label,
    required this.subtitle,
    required this.status,
    required this.statusColor,
    required this.onTap,
  });

  final IconData icon;
  final String label;
  final String subtitle;
  final String status;
  final Color statusColor;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return _SettingsRowShell(
      onTap: onTap,
      child: Row(
        children: [
          _SettingIcon(icon: icon, tint: const Color(0xFFF3F6FA)),
          const SizedBox(width: 11),
          Expanded(
            child: _SettingText(label: label, subtitle: subtitle),
          ),
          DecoratedBox(
            decoration: BoxDecoration(
              color: statusColor.withValues(alpha: 0.10),
              borderRadius: BorderRadius.circular(999),
            ),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
              child: Text(
                status,
                style: TextStyle(
                  fontSize: 11.5,
                  fontWeight: FontWeight.w700,
                  color: statusColor,
                ),
              ),
            ),
          ),
          const SizedBox(width: 6),
          const Icon(Icons.chevron_right, size: 16, color: Color(0xFFA1A1A6)),
        ],
      ),
    );
  }
}

class _LogoutRow extends StatelessWidget {
  const _LogoutRow({required this.onTap});

  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return _SettingsRowShell(
      onTap: onTap,
      child: ConstrainedBox(
        constraints: const BoxConstraints(minHeight: 40),
        child: const Row(
          children: [
            Icon(Icons.logout_rounded, size: 20, color: SignTalkColors.callRed),
            SizedBox(width: 12),
            Expanded(
              child: Text(
                'Log Out of SignTalk',
                style: TextStyle(
                  fontSize: 14,
                  fontWeight: FontWeight.w600,
                  color: SignTalkColors.callRed,
                ),
              ),
            ),
            Icon(Icons.chevron_right, size: 16, color: SignTalkColors.callRed),
          ],
        ),
      ),
    );
  }
}

class _SettingsRowShell extends StatelessWidget {
  const _SettingsRowShell({required this.child, this.onTap});

  final Widget child;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final content = Padding(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
      child: child,
    );
    return DecoratedBox(
      decoration: const BoxDecoration(
        border: Border(top: BorderSide(color: SignTalkColors.dividerLight)),
      ),
      child: onTap == null
          ? content
          : Material(
              color: Colors.transparent,
              child: InkWell(onTap: onTap, child: content),
            ),
    );
  }
}

class _SettingText extends StatelessWidget {
  const _SettingText({required this.label, this.subtitle});

  final String label;
  final String? subtitle;

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          label,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: const TextStyle(
            fontSize: 14,
            fontWeight: FontWeight.w700,
            color: SignTalkColors.primaryText,
          ),
        ),
        if (subtitle != null) ...[
          const SizedBox(height: 2),
          Text(
            subtitle!,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: const TextStyle(
              fontSize: 12,
              color: SignTalkColors.secondaryText,
            ),
          ),
        ],
      ],
    );
  }
}

class _SettingIcon extends StatelessWidget {
  const _SettingIcon({required this.icon, required this.tint});

  final IconData icon;
  final Color tint;

  @override
  Widget build(BuildContext context) {
    return Container(
      width: 36,
      height: 36,
      decoration: BoxDecoration(
        color: tint,
        borderRadius: BorderRadius.circular(11),
      ),
      alignment: Alignment.center,
      child: Icon(icon, size: 19, color: SignTalkColors.primaryBlue),
    );
  }
}
