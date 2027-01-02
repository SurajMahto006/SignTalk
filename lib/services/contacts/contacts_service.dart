import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../auth/auth_user.dart';
import '../cloud/cloud_database.dart';
import 'contact_item.dart';

/// Manages real-time contacts, username search, and mutual connection requests.
class ContactsService extends ChangeNotifier {
  ContactsService({SharedPreferences? prefs}) {
    _prefs = prefs;
  }

  static const _storageKeyContacts = 'st_contacts_list_v2';
  static const _storageKeyRequests = 'st_contacts_requests_v2';

  SharedPreferences? _prefs;
  final List<ContactItem> _contacts = [];
  final List<ContactRequest> _requests = [];
  final Map<String, Map<String, dynamic>> _liveProfiles = {};
  final Map<String, ({bool online, DateTime? lastSeen})> _wsPresence = {};

  final Map<String, Map<String, dynamic>> _incomingDocs = {};
  final Map<String, Map<String, dynamic>> _outgoingDocs = {};
  final Map<String, StreamSubscription<Map<String, dynamic>?>> _profileSubs = {};
  final Set<String> _knownIncomingIds = {};
  bool _initialIncomingLoaded = false;

  StreamSubscription<List<Map<String, dynamic>>>? _incomingSub;
  StreamSubscription<List<Map<String, dynamic>>>? _outgoingSub;
  AuthUser? _boundUser;
  void Function(ContactRequest request)? _onIncomingNotification;
  Set<String> _blockedHandles = const {};
  bool isSyncing = false;

  void updateBlockedHandles(Set<String> blocked) {
    final next = {for (final b in blocked) b.trim().toLowerCase().replaceAll('@', '')};
    if (next.length == _blockedHandles.length && next.containsAll(_blockedHandles)) {
      return;
    }
    _blockedHandles = next;
    if (isCloudBound) {
      _rebuildFromCloudDocs();
    } else {
      notifyListeners();
    }
  }

  bool get isCloudBound => _boundUser != null && CloudDatabase.instance.ready;

  List<ContactItem> get savedContacts => List.unmodifiable(
    _contacts.where((c) => !_blockedHandles.contains(c.username.toLowerCase())),
  );

  List<ContactRequest> get incomingRequests => List.unmodifiable(
        _requests.where(
          (r) =>
              r.isIncoming &&
              r.status == ContactRequestStatus.pending &&
              !_blockedHandles.contains(r.user.username.toLowerCase()),
        ),
      );

  List<ContactRequest> get outgoingRequests => List.unmodifiable(
        _requests.where(
          (r) =>
              !r.isIncoming &&
              r.status == ContactRequestStatus.pending &&
              !_blockedHandles.contains(r.user.username.toLowerCase()),
        ),
      );

  int get pendingIncomingCount => incomingRequests.length;

  Future<void> load() async {
    if (isCloudBound) return;
    try {
      _prefs ??= await SharedPreferences.getInstance();
      final rawContacts = _prefs!.getStringList(_storageKeyContacts);
      final rawRequests = _prefs!.getStringList(_storageKeyRequests);

      if (rawContacts != null) {
        _contacts
          ..clear()
          ..addAll(rawContacts.map((item) => ContactItem.fromJson(item)));
      }
      if (rawRequests != null) {
        _requests
          ..clear()
          ..addAll(rawRequests.map((item) => ContactRequest.fromJson(item)));
      }
    } catch (e) {
      if (kDebugMode) {
        debugPrint('[ContactsService] Failed to load from prefs: $e');
      }
    }
    notifyListeners();
  }

  /// Binds real-time Firestore listeners for an authenticated user.
  void bindUser(
    AuthUser user, {
    void Function(ContactRequest request)? onIncomingNotification,
  }) {
    final cleanedHandle = user.userId.trim().toLowerCase();
    final isDemo = cleanedHandle == 'demo' || cleanedHandle == 'demo_user';
    if (isDemo || !CloudDatabase.instance.ready) {
      return;
    }
    final uid = CloudDatabase.instance.currentAuthUid;
    if (uid == null || uid.isEmpty) return;
    if (_boundUser?.userId.toLowerCase() == cleanedHandle &&
        _incomingSub != null) {
      _onIncomingNotification = onIncomingNotification;
      return;
    }

    unbind(notify: false);
    _boundUser = user;
    _onIncomingNotification = onIncomingNotification;
    _initialIncomingLoaded = false;
    isSyncing = true;
    notifyListeners();

    _incomingSub = CloudDatabase.instance.watchIncomingRequests(uid).listen(
      (docs) {
        final next = <String, Map<String, dynamic>>{};
        for (final doc in docs) {
          final id = (doc['id'] as String? ?? '').trim();
          if (id.isNotEmpty) next[id] = doc;
        }

        if (_initialIncomingLoaded) {
          for (final entry in next.entries) {
            final status =
                (entry.value['status'] as String? ?? '').toLowerCase();
            if (status == 'pending' && !_knownIncomingIds.contains(entry.key)) {
              final req = _mapIncomingDoc(entry.key, entry.value);
              if (req != null) {
                _onIncomingNotification?.call(req);
              }
            }
          }
        }
        _knownIncomingIds
          ..clear()
          ..addAll(next.keys);
        _initialIncomingLoaded = true;

        _incomingDocs
          ..clear()
          ..addAll(next);
        isSyncing = false;
        _rebuildFromCloudDocs();
      },
      onError: (Object error) {
        isSyncing = false;
        if (kDebugMode) {
          debugPrint('[ContactsService] Incoming listener error: $error');
        }
        notifyListeners();
      },
    );

    _outgoingSub = CloudDatabase.instance.watchOutgoingRequests(uid).listen(
      (docs) {
        final next = <String, Map<String, dynamic>>{};
        for (final doc in docs) {
          final id = (doc['id'] as String? ?? '').trim();
          if (id.isNotEmpty) next[id] = doc;
        }
        _outgoingDocs
          ..clear()
          ..addAll(next);
        isSyncing = false;
        _rebuildFromCloudDocs();
      },
      onError: (Object error) {
        isSyncing = false;
        if (kDebugMode) {
          debugPrint('[ContactsService] Outgoing listener error: $error');
        }
        notifyListeners();
      },
    );
  }

  void unbind({bool notify = true}) {
    unawaited(_incomingSub?.cancel());
    unawaited(_outgoingSub?.cancel());
    _incomingSub = null;
    _outgoingSub = null;
    for (final sub in _profileSubs.values) {
      unawaited(sub.cancel());
    }
    _profileSubs.clear();
    _incomingDocs.clear();
    _outgoingDocs.clear();
    _liveProfiles.clear();
    _wsPresence.clear();
    _knownIncomingIds.clear();
    _initialIncomingLoaded = false;
    _boundUser = null;
    _onIncomingNotification = null;
    _contacts.clear();
    _requests.clear();
    isSyncing = false;
    if (notify) notifyListeners();
  }

  void applyLivePresence({
    required String userId,
    required bool online,
    DateTime? lastSeen,
  }) {
    final clean = userId.replaceAll('@', '').trim().toLowerCase();
    if (clean.isEmpty) return;
    _wsPresence[clean] = (online: online, lastSeen: lastSeen ?? DateTime.now());
    _refreshContactPresence();
  }

  ContactRequest? _mapIncomingDoc(String id, Map<String, dynamic> data) {
    final fromHandle =
        (data['fromUserId'] as String? ?? '').trim().toLowerCase();
    if (fromHandle.isEmpty) return null;
    final fromName = (data['fromName'] as String? ?? fromHandle).trim();
    final fromRole = (data['fromRole'] as String? ?? 'SignTalk Member').trim();
    final fromUid = (data['fromAuthUid'] as String? ?? '').trim();
    final fromPhoto = (data['fromPhotoUrl'] as String? ?? '').trim();
    final status = _parseStatus(data['status'] as String?);
    final createdAt = _parseDate(data['createdAt']) ?? DateTime.now();
    return ContactRequest(
      id: id,
      user: _mergeProfileData(
        ContactItem(
          id: id,
          username: fromHandle,
          name: fromName,
          role: fromRole,
          authUid: fromUid,
          photoUrl: fromPhoto,
          addedAt: createdAt,
        ),
      ),
      isIncoming: true,
      status: status,
      createdAt: createdAt,
    );
  }

  ContactRequest? _mapOutgoingDoc(String id, Map<String, dynamic> data) {
    final toHandle = (data['toUserId'] as String? ?? '').trim().toLowerCase();
    if (toHandle.isEmpty) return null;
    final toName = (data['toName'] as String? ?? toHandle).trim();
    final toRole = (data['toRole'] as String? ?? 'SignTalk Member').trim();
    final toUid = (data['toAuthUid'] as String? ?? '').trim();
    final toPhoto = (data['toPhotoUrl'] as String? ?? '').trim();
    final status = _parseStatus(data['status'] as String?);
    final createdAt = _parseDate(data['createdAt']) ?? DateTime.now();
    return ContactRequest(
      id: id,
      user: _mergeProfileData(
        ContactItem(
          id: id,
          username: toHandle,
          name: toName,
          role: toRole,
          authUid: toUid,
          photoUrl: toPhoto,
          addedAt: createdAt,
        ),
      ),
      isIncoming: false,
      status: status,
      createdAt: createdAt,
    );
  }

  ContactRequestStatus _parseStatus(String? raw) {
    return switch ((raw ?? '').toLowerCase()) {
      'accepted' => ContactRequestStatus.accepted,
      'declined' || 'rejected' => ContactRequestStatus.declined,
      _ => ContactRequestStatus.pending,
    };
  }

  DateTime? _parseDate(dynamic raw) {
    if (raw == null) return null;
    if (raw is DateTime) return raw;
    if (raw is String) return DateTime.tryParse(raw);
    try {
      final dynamic ts = raw;
      return (ts.toDate() as DateTime).toLocal();
    } catch (_) {
      return null;
    }
  }

  void _rebuildFromCloudDocs() {
    final nextContacts = <String, ContactItem>{};
    final nextRequests = <ContactRequest>[];

    for (final entry in _incomingDocs.entries) {
      final req = _mapIncomingDoc(entry.key, entry.value);
      if (req == null) continue;
      if (req.status == ContactRequestStatus.accepted) {
        final acceptedAt =
            _parseDate(entry.value['updatedAt']) ?? req.createdAt;
        nextContacts[req.user.username] = req.user.copyWith(addedAt: acceptedAt);
      } else if (req.status == ContactRequestStatus.pending) {
        nextRequests.add(req);
      }
    }

    for (final entry in _outgoingDocs.entries) {
      final req = _mapOutgoingDoc(entry.key, entry.value);
      if (req == null) continue;
      if (req.status == ContactRequestStatus.accepted) {
        final acceptedAt =
            _parseDate(entry.value['updatedAt']) ?? req.createdAt;
        nextContacts[req.user.username] = req.user.copyWith(addedAt: acceptedAt);
      } else if (req.status == ContactRequestStatus.pending) {
        nextRequests.add(req);
      }
    }

    final sortedContacts = nextContacts.values.toList()
      ..sort((a, b) => b.addedAt.compareTo(a.addedAt));
    nextRequests.sort((a, b) => b.createdAt.compareTo(a.createdAt));

    _contacts
      ..clear()
      ..addAll(sortedContacts);
    _requests
      ..clear()
      ..addAll(nextRequests);

    _syncProfileWatchers();
    _refreshContactPresence();
  }

  void _syncProfileWatchers() {
    final neededHandles = <String>{
      for (final c in _contacts) c.username.toLowerCase(),
    };
    for (final stale in _profileSubs.keys.toList()) {
      if (!neededHandles.contains(stale)) {
        unawaited(_profileSubs.remove(stale)?.cancel());
        _liveProfiles.remove(stale);
      }
    }
    for (final handle in neededHandles) {
      if (_profileSubs.containsKey(handle)) continue;
      _profileSubs[handle] =
          CloudDatabase.instance.watchPublicProfile(handle).listen((data) {
        if (data == null) {
          _liveProfiles.remove(handle);
        } else {
          _liveProfiles[handle] = data;
        }
        _refreshContactPresence();
      });
    }
  }

  void _refreshContactPresence() {
    for (var i = 0; i < _contacts.length; i++) {
      _contacts[i] = _mergeProfileData(_contacts[i]);
    }
    notifyListeners();
  }

  ContactItem _mergeProfileData(ContactItem base) {
    final handle = base.username.toLowerCase();
    final doc = _liveProfiles[handle];
    final ws = _wsPresence[handle];

    var name = base.name;
    var role = base.role;
    var photoUrl = base.photoUrl;
    var authUid = base.authUid;
    var online = base.isOnline;
    DateTime? lastSeen = base.lastSeen;
    DateTime? heartbeatAt = base.heartbeatAt;

    if (doc != null) {
      final docName = (doc['name'] as String? ?? '').trim();
      if (docName.isNotEmpty) name = docName;
      final docRole = (doc['role'] as String? ?? '').trim();
      if (docRole.isNotEmpty) role = docRole;
      final docPhoto = (doc['photoUrl'] as String? ?? '').trim();
      if (docPhoto.isNotEmpty) photoUrl = docPhoto;
      final docUid = (doc['authUid'] as String? ?? '').trim();
      if (docUid.isNotEmpty) authUid = docUid;
      final shareOnline = doc['shareOnline'] != false;
      final shareLastSeen = doc['shareLastSeen'] != false;
      online = shareOnline && doc['online'] == true;
      lastSeen = shareLastSeen ? (_parseDate(doc['lastSeen']) ?? lastSeen) : null;
      heartbeatAt = shareOnline ? (_parseDate(doc['heartbeatAt']) ?? heartbeatAt) : null;
    }

    if (ws != null) {
      final shareOnline = doc == null || doc['shareOnline'] != false;
      final shareLastSeen = doc == null || doc['shareLastSeen'] != false;
      if (ws.online && shareOnline) {
        online = true;
        heartbeatAt = DateTime.now();
        lastSeen = DateTime.now();
      } else if (!ws.online) {
        online = false;
        if (shareLastSeen &&
            ws.lastSeen != null &&
            (heartbeatAt == null || !heartbeatAt.isAfter(ws.lastSeen!))) {
          lastSeen = ws.lastSeen;
        } else if (!shareLastSeen) {
          lastSeen = null;
        }
      }
    }

    return base.copyWith(
      name: name,
      role: role,
      photoUrl: photoUrl,
      authUid: authUid,
      isOnline: online,
      lastSeen: lastSeen,
      heartbeatAt: heartbeatAt,
    );
  }

  Future<void> _persistLocal() async {
    if (isCloudBound) return;
    try {
      _prefs ??= await SharedPreferences.getInstance();
      await _prefs!.setStringList(
        _storageKeyContacts,
        _contacts.map((c) => c.toJson()).toList(),
      );
      await _prefs!.setStringList(
        _storageKeyRequests,
        _requests.map((r) => jsonEncode(r.toMap())).toList(),
      );
    } catch (e) {
      if (kDebugMode) {
        debugPrint('[ContactsService] Failed to persist contacts: $e');
      }
    }
    notifyListeners();
  }

  ContactItem? contactByIdentifier(String identifier) {
    final clean = identifier.replaceAll('@', '').toLowerCase().trim();
    if (clean.isEmpty) return null;
    for (final c in _contacts) {
      if (c.username.toLowerCase().trim() == clean ||
          c.name.toLowerCase().trim() == clean) {
        return c;
      }
    }
    return null;
  }

  bool isContact(String usernameOrName) =>
      contactByIdentifier(usernameOrName) != null;

  bool isRequestPending(String username) {
    final clean = username.replaceAll('@', '').toLowerCase().trim();
    return _requests.any(
      (r) =>
          r.status == ContactRequestStatus.pending &&
          r.user.username.toLowerCase().trim() == clean,
    );
  }

  /// Searches local cached contacts when offline (no fake/generated users).
  List<ContactItem> searchUsers(String query) {
    final q = query.trim().toLowerCase().replaceAll('@', '');
    if (q.isEmpty) return List.unmodifiable(_contacts);
    return _contacts.where((user) {
      return user.username.toLowerCase().contains(q) ||
          user.name.toLowerCase().contains(q);
    }).toList();
  }

  /// Searches real registered users in Cloud Firestore by exact or prefix username.
  Future<List<ContactItem>> searchUsersOnline(String query) async {
    final clean = query.trim().toLowerCase().replaceAll('@', '');
    if (clean.isEmpty) return const [];
    if (!CloudDatabase.instance.ready) return const [];
    final rows = await CloudDatabase.instance.searchPublicProfiles(
      clean,
      excludeUserId: _boundUser?.userId,
    );
    return [
      for (final row in rows)
        if (!_blockedHandles.contains(
          (row['username'] as String? ?? '').trim().toLowerCase(),
        ))
          ContactItem(
          id: 'user_${row['username']}',
          username: (row['username'] as String? ?? '').trim().toLowerCase(),
          name: (row['name'] as String? ?? row['username'] ?? 'User').trim(),
          role: (row['role'] as String? ?? 'SignTalk Member').trim(),
          authUid: (row['authUid'] as String? ?? '').trim(),
          photoUrl: (row['photoUrl'] as String? ?? '').trim(),
          isOnline: row['online'] == true,
          lastSeen: _parseDate(row['lastSeen']),
          heartbeatAt: _parseDate(row['heartbeatAt']),
          addedAt: DateTime.now(),
        ),
    ].where((c) => c.username.isNotEmpty).toList();
  }

  /// Sends a real connection request via Cloud Firestore. Returns error message or null.
  Future<String?> sendRequest(ContactItem targetUser) async {
    final cleanHandle = targetUser.username.replaceAll('@', '').trim().toLowerCase();
    if (cleanHandle.isEmpty) return 'Enter a valid username.';
    if (_boundUser != null &&
        _boundUser!.userId.trim().toLowerCase() == cleanHandle) {
      return 'You cannot send a request to yourself.';
    }
    if (isContact(cleanHandle)) {
      return 'Already connected with @$cleanHandle.';
    }
    if (isRequestPending(cleanHandle)) {
      return 'Connection request with @$cleanHandle is already pending.';
    }

    if (isCloudBound && _boundUser != null) {
      return CloudDatabase.instance.sendContactRequest(
        fromUser: _boundUser!,
        toUsername: cleanHandle,
      );
    }

    final request = ContactRequest(
      id: 'req_${DateTime.now().millisecondsSinceEpoch}',
      user: targetUser.copyWith(username: cleanHandle),
      isIncoming: false,
      status: ContactRequestStatus.pending,
      createdAt: DateTime.now(),
    );
    _requests.insert(0, request);
    await _persistLocal();
    return null;
  }

  /// Recipient accepts a pending incoming request.
  Future<String?> acceptRequest(String requestId) async {
    final index = _requests.indexWhere((r) => r.id == requestId);
    if (index == -1) return 'Request not found.';
    final req = _requests[index];
    if (!req.isIncoming) {
      return 'Only the recipient can accept this request.';
    }

    if (isCloudBound) {
      return CloudDatabase.instance.acceptContactRequest(requestId);
    }

    final contact = req.user.copyWith(addedAt: DateTime.now());
    if (!isContact(contact.username)) {
      _contacts.insert(0, contact);
    }
    _requests.removeAt(index);
    await _persistLocal();
    return null;
  }

  /// Recipient declines an incoming request.
  Future<void> declineRequest(String requestId) async {
    if (isCloudBound) {
      await CloudDatabase.instance.declineContactRequest(requestId);
      return;
    }
    _requests.removeWhere((r) => r.id == requestId);
    await _persistLocal();
  }

  /// Sender cancels an outgoing pending request.
  Future<void> cancelOutgoingRequest(String requestId) async {
    if (isCloudBound) {
      await CloudDatabase.instance.cancelContactRequest(requestId);
      return;
    }
    _requests.removeWhere((r) => r.id == requestId);
    await _persistLocal();
  }

  /// Disconnects/removes a saved contact.
  Future<void> removeContact(String contactId) async {
    ContactItem? target;
    for (final c in _contacts) {
      if (c.id == contactId || c.username == contactId) {
        target = c;
        break;
      }
    }
    if (isCloudBound && target != null && _boundUser != null) {
      final pairId =
          CloudDatabase.pairIdFor(_boundUser!.userId, target.username);
      await CloudDatabase.instance.cancelContactRequest(pairId);
      return;
    }
    _contacts.removeWhere((c) => c.id == contactId || c.username == contactId);
    await _persistLocal();
  }

  @override
  void dispose() {
    unbind(notify: false);
    super.dispose();
  }
}
