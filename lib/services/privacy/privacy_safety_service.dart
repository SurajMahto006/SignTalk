import 'dart:async';
import 'dart:convert';
import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../auth/auth_user.dart';
import '../cloud/cloud_database.dart';
import '../communication/conversation_store.dart';
import '../contacts/contacts_service.dart';
import '../logs/activity_log_service.dart';

class PrivacySettings {
  const PrivacySettings({
    this.shareOnlineStatus = true,
    this.shareLastSeen = true,
    this.profileSearchable = true,
    this.contactsOnlyCalls = true,
    this.allowContactRequests = true,
    this.readReceiptsEnabled = false,
    this.externalAiEnabled = false,
    this.shareDiagnostics = false,
    this.notifyIncomingCalls = true,
    this.notifyRequests = true,
    this.captionScale = 'medium',
    this.highContrastCaptions = true,
    this.aiConsentAccepted = false,
    this.aiConsentUpdatedAt,
  });

  final bool shareOnlineStatus;
  final bool shareLastSeen;
  final bool profileSearchable;
  final bool contactsOnlyCalls;
  final bool allowContactRequests;
  final bool readReceiptsEnabled;
  final bool externalAiEnabled;
  final bool shareDiagnostics;
  final bool notifyIncomingCalls;
  final bool notifyRequests;
  final String captionScale;
  final bool highContrastCaptions;
  final bool aiConsentAccepted;
  final DateTime? aiConsentUpdatedAt;

  PrivacySettings copyWith({
    bool? shareOnlineStatus,
    bool? shareLastSeen,
    bool? profileSearchable,
    bool? contactsOnlyCalls,
    bool? allowContactRequests,
    bool? readReceiptsEnabled,
    bool? externalAiEnabled,
    bool? shareDiagnostics,
    bool? notifyIncomingCalls,
    bool? notifyRequests,
    String? captionScale,
    bool? highContrastCaptions,
    bool? aiConsentAccepted,
    DateTime? aiConsentUpdatedAt,
  }) {
    return PrivacySettings(
      shareOnlineStatus: shareOnlineStatus ?? this.shareOnlineStatus,
      shareLastSeen: shareLastSeen ?? this.shareLastSeen,
      profileSearchable: profileSearchable ?? this.profileSearchable,
      contactsOnlyCalls: contactsOnlyCalls ?? this.contactsOnlyCalls,
      allowContactRequests: allowContactRequests ?? this.allowContactRequests,
      readReceiptsEnabled: readReceiptsEnabled ?? this.readReceiptsEnabled,
      externalAiEnabled: externalAiEnabled ?? this.externalAiEnabled,
      shareDiagnostics: shareDiagnostics ?? this.shareDiagnostics,
      notifyIncomingCalls: notifyIncomingCalls ?? this.notifyIncomingCalls,
      notifyRequests: notifyRequests ?? this.notifyRequests,
      captionScale: captionScale ?? this.captionScale,
      highContrastCaptions: highContrastCaptions ?? this.highContrastCaptions,
      aiConsentAccepted: aiConsentAccepted ?? this.aiConsentAccepted,
      aiConsentUpdatedAt: aiConsentUpdatedAt ?? this.aiConsentUpdatedAt,
    );
  }

  Map<String, dynamic> toJson() => {
    'shareOnlineStatus': shareOnlineStatus,
    'shareLastSeen': shareLastSeen,
    'profileSearchable': profileSearchable,
    'contactsOnlyCalls': contactsOnlyCalls,
    'allowContactRequests': allowContactRequests,
    'readReceiptsEnabled': readReceiptsEnabled,
    'externalAiEnabled': externalAiEnabled,
    'shareDiagnostics': shareDiagnostics,
    'notifyIncomingCalls': notifyIncomingCalls,
    'notifyRequests': notifyRequests,
    'captionScale': captionScale,
    'highContrastCaptions': highContrastCaptions,
    'aiConsentAccepted': aiConsentAccepted,
    if (aiConsentUpdatedAt != null)
      'aiConsentUpdatedAt': aiConsentUpdatedAt!.toIso8601String(),
  };

  factory PrivacySettings.fromMap(Map<String, dynamic> json) {
    final scaleRaw = (json['captionScale']?.toString() ?? 'medium').toLowerCase();
    final scale = (scaleRaw == 'small' || scaleRaw == 'large') ? scaleRaw : 'medium';
    return PrivacySettings(
      shareOnlineStatus: json['shareOnlineStatus'] as bool? ?? true,
      shareLastSeen: json['shareLastSeen'] as bool? ?? true,
      profileSearchable: json['profileSearchable'] as bool? ?? true,
      contactsOnlyCalls: json['contactsOnlyCalls'] as bool? ?? true,
      allowContactRequests: json['allowContactRequests'] as bool? ?? true,
      readReceiptsEnabled: json['readReceiptsEnabled'] as bool? ?? false,
      externalAiEnabled: json['externalAiEnabled'] as bool? ?? false,
      shareDiagnostics: json['shareDiagnostics'] as bool? ?? false,
      notifyIncomingCalls: json['notifyIncomingCalls'] as bool? ?? true,
      notifyRequests: json['notifyRequests'] as bool? ?? true,
      captionScale: scale,
      highContrastCaptions: json['highContrastCaptions'] as bool? ?? true,
      aiConsentAccepted: json['aiConsentAccepted'] as bool? ?? false,
      aiConsentUpdatedAt: _parseDate(json['aiConsentUpdatedAt']),
    );
  }

  static DateTime? _parseDate(dynamic v) {
    if (v == null) return null;
    if (v is DateTime) return v;
    if (v is String) return DateTime.tryParse(v);
    try {
      final dt = (v as dynamic).toDate();
      if (dt is DateTime) return dt;
    } catch (_) {}
    return null;
  }
}

class BlockedUserEntry {
  const BlockedUserEntry({
    required this.ownerId,
    required this.blockedUserId,
    required this.blockedUid,
    required this.blockedName,
    required this.createdAt,
    this.reason = '',
  });

  final String ownerId;
  final String blockedUserId;
  final String blockedUid;
  final String blockedName;
  final DateTime createdAt;
  final String reason;

  Map<String, dynamic> toJson() => {
    'ownerId': ownerId,
    'blockedUserId': blockedUserId,
    'blockedUid': blockedUid,
    'blockedName': blockedName,
    'createdAt': createdAt.toIso8601String(),
    'reason': reason,
  };

  factory BlockedUserEntry.fromMap(Map<String, dynamic> json) {
    return BlockedUserEntry(
      ownerId: (json['ownerId']?.toString() ?? 'demo').toLowerCase(),
      blockedUserId: (json['blockedUserId']?.toString() ?? '').toLowerCase(),
      blockedUid: json['blockedUid']?.toString() ?? '',
      blockedName: json['blockedName']?.toString() ?? '',
      createdAt:
          PrivacySettings._parseDate(json['clientCreatedAt'] ?? json['createdAt']) ??
          DateTime.now(),
      reason: json['reason']?.toString() ?? '',
    );
  }
}

class SafetyReportEntry {
  const SafetyReportEntry({
    required this.reportId,
    required this.ownerId,
    required this.category,
    required this.targetType,
    required this.targetUserId,
    required this.description,
    required this.createdAt,
    this.targetUid = '',
    this.targetMessageId = '',
    this.targetCallId = '',
    this.evidenceSnippet = '',
    this.status = 'submitted',
  });

  final String reportId;
  final String ownerId;
  final String category;
  final String targetType;
  final String targetUserId;
  final String targetUid;
  final String targetMessageId;
  final String targetCallId;
  final String description;
  final String evidenceSnippet;
  final String status;
  final DateTime createdAt;

  Map<String, dynamic> toJson() => {
    'reportId': reportId,
    'ownerId': ownerId,
    'category': category,
    'targetType': targetType,
    'targetUserId': targetUserId,
    if (targetUid.isNotEmpty) 'targetUid': targetUid,
    if (targetMessageId.isNotEmpty) 'targetMessageId': targetMessageId,
    if (targetCallId.isNotEmpty) 'targetCallId': targetCallId,
    'description': description,
    if (evidenceSnippet.isNotEmpty) 'evidenceSnippet': evidenceSnippet,
    'status': status,
    'createdAt': createdAt.toIso8601String(),
  };

  factory SafetyReportEntry.fromMap(Map<String, dynamic> json) {
    return SafetyReportEntry(
      reportId: json['reportId']?.toString() ?? '',
      ownerId: (json['ownerId']?.toString() ?? json['reporterUserId']?.toString() ?? 'demo')
          .toLowerCase(),
      category: json['category']?.toString() ?? 'other',
      targetType: json['targetType']?.toString() ?? 'user',
      targetUserId: (json['targetUserId']?.toString() ?? '').toLowerCase(),
      targetUid: json['targetUid']?.toString() ?? '',
      targetMessageId: json['targetMessageId']?.toString() ?? '',
      targetCallId: json['targetCallId']?.toString() ?? '',
      description: json['description']?.toString() ?? '',
      evidenceSnippet: json['evidenceSnippet']?.toString() ?? '',
      status: json['status']?.toString() ?? 'submitted',
      createdAt:
          PrivacySettings._parseDate(json['clientCreatedAt'] ?? json['createdAt']) ??
          DateTime.now(),
    );
  }
}

class FeedbackSubmission {
  const FeedbackSubmission({
    required this.reportId,
    required this.ownerId,
    required this.kind,
    required this.title,
    required this.description,
    required this.createdAt,
    this.includeDiagnostics = false,
  });

  final String reportId;
  final String ownerId;
  final String kind;
  final String title;
  final String description;
  final bool includeDiagnostics;
  final DateTime createdAt;

  Map<String, dynamic> toJson() => {
    'reportId': reportId,
    'ownerId': ownerId,
    'kind': kind,
    'title': title,
    'description': description,
    'includeDiagnostics': includeDiagnostics,
    'createdAt': createdAt.toIso8601String(),
  };

  factory FeedbackSubmission.fromMap(Map<String, dynamic> json) {
    return FeedbackSubmission(
      reportId: json['reportId']?.toString() ?? '',
      ownerId: (json['ownerId']?.toString() ?? json['reporterUserId']?.toString() ?? 'demo')
          .toLowerCase(),
      kind: json['kind']?.toString() ?? 'feedback',
      title: json['title']?.toString() ?? '',
      description: json['description']?.toString() ?? '',
      includeDiagnostics: json['includeDiagnostics'] as bool? ?? false,
      createdAt:
          PrivacySettings._parseDate(json['clientCreatedAt'] ?? json['createdAt']) ??
          DateTime.now(),
    );
  }
}

/// Manages per-account privacy settings, block list, safety reports, feedback & data exports.
class PrivacySafetyService extends ChangeNotifier {
  static const _settingsKey = 'st_privacy_settings_v1';
  static const _blocksKey = 'st_blocked_users_v1';
  static const _reportsKey = 'st_safety_reports_v1';
  static const _feedbackKey = 'st_feedback_reports_v1';
  static final _rand = Random.secure();

  SharedPreferences? _prefs;
  bool isLoaded = false;

  final Map<String, PrivacySettings> _settingsByOwner = {};
  final List<BlockedUserEntry> _blocks = [];
  final List<SafetyReportEntry> _reports = [];
  final List<FeedbackSubmission> _feedback = [];

  StreamSubscription<List<Map<String, dynamic>>>? _blocksSub;
  StreamSubscription<List<Map<String, dynamic>>>? _reportsSub;
  String? _boundOwnerId;

  static String _normOwner(String ownerId) {
    final clean = ownerId.trim().toLowerCase().replaceAll('@', '');
    return clean.isEmpty ? 'demo' : clean;
  }

  static String generateReportId(String prefix) {
    final hex = List<String>.generate(
      8,
      (_) => _rand.nextInt(256).toRadixString(16).padLeft(2, '0'),
    ).join();
    return '$prefix-$hex';
  }

  PrivacySettings settingsFor(String ownerId) {
    return _settingsByOwner[_normOwner(ownerId)] ?? const PrivacySettings();
  }

  List<BlockedUserEntry> blockedFor(String ownerId) {
    final key = _normOwner(ownerId);
    return List.unmodifiable(_blocks.where((b) => b.ownerId == key));
  }

  Set<String> blockedHandlesFor(String ownerId) {
    final key = _normOwner(ownerId);
    return {
      for (final b in _blocks)
        if (b.ownerId == key && b.blockedUserId.isNotEmpty) b.blockedUserId,
    };
  }

  bool isBlocked({required String ownerId, required String targetIdentifier}) {
    final key = _normOwner(ownerId);
    final clean = targetIdentifier.trim().toLowerCase().replaceAll('@', '');
    if (clean.isEmpty) return false;
    return _blocks.any(
      (b) =>
          b.ownerId == key &&
          (b.blockedUserId == clean || b.blockedUid == targetIdentifier.trim()),
    );
  }

  List<SafetyReportEntry> reportsFor(String ownerId) {
    final key = _normOwner(ownerId);
    return List.unmodifiable(_reports.where((r) => r.ownerId == key));
  }

  List<FeedbackSubmission> feedbackFor(String ownerId) {
    final key = _normOwner(ownerId);
    return List.unmodifiable(_feedback.where((f) => f.ownerId == key));
  }

  Future<void> load() async {
    try {
      _prefs ??= await SharedPreferences.getInstance();
      final rawSettings = _prefs!.getString(_settingsKey);
      _settingsByOwner.clear();
      if (rawSettings != null && rawSettings.isNotEmpty) {
        final decoded = jsonDecode(rawSettings);
        if (decoded is Map) {
          for (final entry in decoded.entries) {
            if (entry.value is Map) {
              _settingsByOwner[entry.key.toString()] = PrivacySettings.fromMap(
                Map<String, dynamic>.from(entry.value as Map),
              );
            }
          }
        }
      }
      _blocks
        ..clear()
        ..addAll(
          (_prefs!.getStringList(_blocksKey) ?? const [])
              .map((s) => BlockedUserEntry.fromMap(jsonDecode(s) as Map<String, dynamic>)),
        );
      _reports
        ..clear()
        ..addAll(
          (_prefs!.getStringList(_reportsKey) ?? const [])
              .map((s) => SafetyReportEntry.fromMap(jsonDecode(s) as Map<String, dynamic>)),
        );
      _feedback
        ..clear()
        ..addAll(
          (_prefs!.getStringList(_feedbackKey) ?? const [])
              .map((s) => FeedbackSubmission.fromMap(jsonDecode(s) as Map<String, dynamic>)),
        );
    } catch (e) {
      if (kDebugMode) debugPrint('[PrivacySafetyService] Load error: $e');
    }
    isLoaded = true;
    notifyListeners();
  }

  void bindCloudUser(AuthUser user) {
    final key = _normOwner(user.userId);
    if (key == 'demo' || key == 'demo_user' || !CloudDatabase.instance.ready) {
      return;
    }
    final uid = CloudDatabase.instance.currentAuthUid ?? '';
    if (uid.isEmpty || _boundOwnerId == key) return;
    unbind();
    _boundOwnerId = key;

    unawaited(_hydratePrivacySettings(key, user));
    _blocksSub = CloudDatabase.instance.watchBlockedUsers(uid).listen((docs) {
      _blocks.removeWhere((b) => b.ownerId == key);
      for (final d in docs) {
        _blocks.add(
          BlockedUserEntry.fromMap({...d, 'ownerId': key}),
        );
      }
      unawaited(_persistAll());
      notifyListeners();
    });
    _reportsSub = CloudDatabase.instance.watchMySafetyReports(uid).listen((docs) {
      _reports.removeWhere((r) => r.ownerId == key);
      for (final d in docs) {
        _reports.add(SafetyReportEntry.fromMap({...d, 'ownerId': key}));
      }
      _reports.sort((a, b) => b.createdAt.compareTo(a.createdAt));
      unawaited(_persistAll());
      notifyListeners();
    });
  }

  void unbind() {
    _boundOwnerId = null;
    unawaited(_blocksSub?.cancel());
    _blocksSub = null;
    unawaited(_reportsSub?.cancel());
    _reportsSub = null;
  }

  Future<void> _hydratePrivacySettings(String ownerKey, AuthUser user) async {
    final remote = await CloudDatabase.instance.fetchUserPrivacySettings();
    if (remote == null) {
      await CloudDatabase.instance.saveUserPrivacySettings(
        userId: user.userId,
        name: user.name,
        role: user.role,
        settings: settingsFor(ownerKey).toJson(),
      );
      return;
    }
    _settingsByOwner[ownerKey] = PrivacySettings.fromMap(remote);
    await _persistAll();
    notifyListeners();
  }

  Future<void> updateSettings({
    required String ownerId,
    required PrivacySettings next,
    AuthUser? cloudUser,
  }) async {
    final key = _normOwner(ownerId);
    _settingsByOwner[key] = next;
    await _persistAll();
    notifyListeners();
    if (cloudUser != null &&
        key != 'demo' &&
        key != 'demo_user' &&
        CloudDatabase.instance.ready) {
      await CloudDatabase.instance.saveUserPrivacySettings(
        userId: cloudUser.userId,
        name: cloudUser.name,
        role: cloudUser.role,
        settings: next.toJson(),
      );
    }
  }

  Future<String?> blockUser({
    required String ownerId,
    required String targetUserId,
    String targetName = '',
    String targetUid = '',
    String reason = '',
  }) async {
    final key = _normOwner(ownerId);
    final cleanTarget = targetUserId.trim().toLowerCase().replaceAll('@', '');
    if (cleanTarget.isEmpty) return 'Invalid user handle.';
    if (cleanTarget == key) return 'You cannot block yourself.';

    final existingIdx = _blocks.indexWhere(
      (b) => b.ownerId == key && b.blockedUserId == cleanTarget,
    );
    final entry = BlockedUserEntry(
      ownerId: key,
      blockedUserId: cleanTarget,
      blockedUid: targetUid,
      blockedName: targetName.trim().isEmpty ? cleanTarget : targetName.trim(),
      createdAt: DateTime.now(),
      reason: reason.trim(),
    );
    if (existingIdx >= 0) {
      _blocks[existingIdx] = entry;
    } else {
      _blocks.insert(0, entry);
    }
    await _persistAll();
    notifyListeners();

    if (key != 'demo' && key != 'demo_user' && CloudDatabase.instance.ready) {
      final err = await CloudDatabase.instance.blockCloudUser(
        blockerUserId: key,
        targetUserId: cleanTarget,
        targetUid: targetUid,
        targetName: entry.blockedName,
        reason: entry.reason,
      );
      if (err != null) return err;
    }
    return null;
  }

  Future<void> unblockUser({
    required String ownerId,
    required String targetUserId,
    String targetUid = '',
  }) async {
    final key = _normOwner(ownerId);
    final cleanTarget = targetUserId.trim().toLowerCase().replaceAll('@', '');
    _blocks.removeWhere(
      (b) => b.ownerId == key && b.blockedUserId == cleanTarget,
    );
    await _persistAll();
    notifyListeners();

    if (key != 'demo' && key != 'demo_user' && CloudDatabase.instance.ready) {
      await CloudDatabase.instance.unblockCloudUser(
        targetUserId: cleanTarget,
        targetUid: targetUid,
      );
    }
  }

  Future<({bool ok, String reportId, String? error})> submitSafetyReport({
    required String ownerId,
    required String category,
    required String targetType,
    required String targetUserId,
    required String description,
    String targetUid = '',
    String targetMessageId = '',
    String targetCallId = '',
    String evidenceSnippet = '',
  }) async {
    final key = _normOwner(ownerId);
    final cleanDesc = description.trim();
    if (cleanDesc.length > 1000) {
      return (ok: false, reportId: '', error: 'Keep report details under 1000 characters.');
    }
    final reportId = generateReportId('rep');
    final cleanSnippet = evidenceSnippet.trim();
    final boundedSnippet =
        cleanSnippet.length > 280 ? cleanSnippet.substring(0, 280) : cleanSnippet;

    final entry = SafetyReportEntry(
      reportId: reportId,
      ownerId: key,
      category: category,
      targetType: targetType,
      targetUserId: targetUserId.trim().toLowerCase().replaceAll('@', ''),
      targetUid: targetUid.trim(),
      targetMessageId: targetMessageId.trim(),
      targetCallId: targetCallId.trim(),
      description: cleanDesc,
      evidenceSnippet: boundedSnippet,
      status: 'submitted',
      createdAt: DateTime.now(),
    );
    _reports.insert(0, entry);
    await _persistAll();
    notifyListeners();

    if (key != 'demo' && key != 'demo_user' && CloudDatabase.instance.ready) {
      final err = await CloudDatabase.instance.submitSafetyReport(entry.toJson());
      if (err != null) {
        return (ok: true, reportId: reportId, error: 'Saved locally; cloud sync failed: $err');
      }
    }
    return (ok: true, reportId: reportId, error: null);
  }

  Future<({bool ok, String reportId, String? error})> submitFeedback({
    required String ownerId,
    required String kind,
    required String title,
    required String description,
    bool includeDiagnostics = false,
    String diagnosticsSummary = '',
  }) async {
    final key = _normOwner(ownerId);
    final reportId = generateReportId('fb');
    final entry = FeedbackSubmission(
      reportId: reportId,
      ownerId: key,
      kind: kind == 'bug' ? 'bug' : 'feedback',
      title: title.trim().length > 120 ? title.trim().substring(0, 120) : title.trim(),
      description: description.trim().length > 1500
          ? description.trim().substring(0, 1500)
          : description.trim(),
      includeDiagnostics: includeDiagnostics,
      createdAt: DateTime.now(),
    );
    _feedback.insert(0, entry);
    await _persistAll();
    notifyListeners();

    if (key != 'demo' && key != 'demo_user' && CloudDatabase.instance.ready) {
      final err = await CloudDatabase.instance.submitFeedbackReport(
        reportId: reportId,
        reporterUserId: key,
        kind: entry.kind,
        title: entry.title,
        description: entry.description,
        includeDiagnostics: includeDiagnostics,
        diagnosticsSummary: includeDiagnostics ? diagnosticsSummary : '',
      );
      if (err != null) {
        return (ok: true, reportId: reportId, error: 'Saved locally; cloud upload failed.');
      }
    }
    return (ok: true, reportId: reportId, error: null);
  }

  /// Generates a sanitized personal data export JSON for the verified signed-in owner only.
  String buildPersonalDataExportJson({
    required AuthUser user,
    required ContactsService? contactsService,
    required ConversationStore conversations,
    required ActivityLogService activityLogs,
  }) {
    final ownerId = _normOwner(user.userId);
    final settings = settingsFor(ownerId);
    final contacts = contactsService != null && contactsService.isCloudBound
        ? [for (final c in contactsService.savedContacts) jsonDecode(c.toJson())]
        : <dynamic>[];
    final threadKeys = conversations.contactNamesFor(ownerId);
    final chats = <String, dynamic>{
      for (final name in threadKeys)
        name: [
          for (final m in conversations.messagesFor(ownerId: ownerId, contactName: name))
            m.toJson(),
        ],
    };
    final calls = [
      for (final e in activityLogs.entriesFor(ownerId)) e.toJson(),
    ];
    final payload = {
      'exportedAt': DateTime.now().toUtc().toIso8601String(),
      'application': 'SignTalk Web v1.0.0+1',
      'notice':
          'Includes profile, settings, locally cached/synced messages owned by this account, call history, blocked list, and submitted reports.',
      'account': {
        'userId': user.userId,
        'name': user.name,
        'role': user.role,
        'email': user.email,
      },
      'privacySettings': settings.toJson(),
      'contacts': contacts,
      'conversations': chats,
      'callAndActivityHistory': calls,
      'blockedUsers': [for (final b in blockedFor(ownerId)) b.toJson()],
      'safetyReports': [for (final r in reportsFor(ownerId)) r.toJson()],
      'feedbackSubmissions': [for (final f in feedbackFor(ownerId)) f.toJson()],
    };
    return const JsonEncoder.withIndent('  ').convert(payload);
  }

  Future<void> clearOwnerLocal(String ownerId) async {
    final key = _normOwner(ownerId);
    _settingsByOwner.remove(key);
    _blocks.removeWhere((b) => b.ownerId == key);
    _reports.removeWhere((r) => r.ownerId == key);
    _feedback.removeWhere((f) => f.ownerId == key);
    await _persistAll();
    notifyListeners();
  }

  Future<void> _persistAll() async {
    try {
      _prefs ??= await SharedPreferences.getInstance();
      final encodedSettings = {
        for (final entry in _settingsByOwner.entries)
          entry.key: entry.value.toJson(),
      };
      await _prefs!.setString(_settingsKey, jsonEncode(encodedSettings));
      await _prefs!.setStringList(
        _blocksKey,
        _blocks.map((b) => jsonEncode(b.toJson())).toList(),
      );
      await _prefs!.setStringList(
        _reportsKey,
        _reports.map((r) => jsonEncode(r.toJson())).toList(),
      );
      await _prefs!.setStringList(
        _feedbackKey,
        _feedback.map((f) => jsonEncode(f.toJson())).toList(),
      );
    } catch (e) {
      if (kDebugMode) debugPrint('[PrivacySafetyService] Persist error: $e');
    }
  }

  @override
  void dispose() {
    unbind();
    super.dispose();
  }
}
