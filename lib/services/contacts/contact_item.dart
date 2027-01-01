import 'dart:convert';

/// Represents a contact in SignTalk with their profile, identity, and real-time presence.
class ContactItem {
  const ContactItem({
    required this.id,
    required this.username,
    required this.name,
    required this.role,
    this.authUid = '',
    this.photoUrl = '',
    this.isOnline = false,
    this.lastSeen,
    this.heartbeatAt,
    this.bio = '',
    required this.addedAt,
  });

  final String id;
  final String username;
  final String name;
  final String role;
  final String authUid;
  final String photoUrl;
  final bool isOnline;
  final DateTime? lastSeen;
  final DateTime? heartbeatAt;
  final String bio;
  final DateTime addedAt;

  String get displayHandle => username.startsWith('@') ? username : '@$username';

  /// True only if real-time presence is online and not stale beyond 60 seconds.
  bool isPresenceOnline({DateTime? now}) {
    if (!isOnline) return false;
    final hb = heartbeatAt ?? lastSeen;
    if (hb == null) return true;
    final current = now ?? DateTime.now();
    final age = current.difference(hb);
    // Guard against minor clock skew on client vs server timestamps.
    return age.inSeconds <= 65;
  }

  /// WhatsApp-style status string derived strictly from real presence & timestamps.
  String presenceLabel({DateTime? now}) {
    final current = now ?? DateTime.now();
    if (isPresenceOnline(now: current)) {
      return 'Active now';
    }
    return formatLastSeen(lastSeen ?? heartbeatAt, now: current);
  }

  static String formatLastSeen(DateTime? timestamp, {DateTime? now}) {
    if (timestamp == null) return 'Offline';
    final current = now ?? DateTime.now();
    final diff = current.difference(timestamp);
    if (diff.isNegative || diff.inSeconds < 60) {
      return 'Last seen just now';
    }
    if (diff.inMinutes < 60) {
      final mins = diff.inMinutes;
      return mins == 1 ? 'Last seen 1 minute ago' : 'Last seen $mins minutes ago';
    }
    if (diff.inHours < 24) {
      final hrs = diff.inHours;
      return hrs == 1 ? 'Last seen 1 hour ago' : 'Last seen $hrs hours ago';
    }
    if (diff.inDays == 1) {
      return 'Last seen yesterday';
    }
    if (diff.inDays < 7) {
      return 'Last seen ${diff.inDays} days ago';
    }
    const months = [
      'Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun',
      'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec',
    ];
    return 'Last seen ${timestamp.day} ${months[timestamp.month - 1]}';
  }

  Map<String, dynamic> toMap() => {
        'id': id,
        'username': username,
        'name': name,
        'role': role,
        'authUid': authUid,
        'photoUrl': photoUrl,
        'isOnline': isOnline,
        if (lastSeen != null) 'lastSeen': lastSeen!.toIso8601String(),
        if (heartbeatAt != null) 'heartbeatAt': heartbeatAt!.toIso8601String(),
        'bio': bio,
        'addedAt': addedAt.toIso8601String(),
      };

  factory ContactItem.fromMap(Map<String, dynamic> map) {
    return ContactItem(
      id: map['id'] as String? ?? '',
      username: map['username'] as String? ?? '',
      name: map['name'] as String? ?? 'User',
      role: map['role'] as String? ?? 'ISL Communicator',
      authUid: map['authUid'] as String? ?? '',
      photoUrl: map['photoUrl'] as String? ?? '',
      isOnline: map['isOnline'] as bool? ?? false,
      lastSeen: _parseTimestamp(map['lastSeen']),
      heartbeatAt: _parseTimestamp(map['heartbeatAt']),
      bio: map['bio'] as String? ?? '',
      addedAt: _parseTimestamp(map['addedAt']) ?? DateTime.now(),
    );
  }

  static DateTime? _parseTimestamp(dynamic raw) {
    if (raw == null) return null;
    if (raw is DateTime) return raw;
    if (raw is String) return DateTime.tryParse(raw);
    try {
      // Handles Firestore Timestamp dynamically without importing cloud_firestore in model.
      final dynamic ts = raw;
      return (ts.toDate() as DateTime).toLocal();
    } catch (_) {
      return null;
    }
  }

  String toJson() => jsonEncode(toMap());

  factory ContactItem.fromJson(String source) =>
      ContactItem.fromMap(jsonDecode(source) as Map<String, dynamic>);

  ContactItem copyWith({
    String? id,
    String? username,
    String? name,
    String? role,
    String? authUid,
    String? photoUrl,
    bool? isOnline,
    DateTime? lastSeen,
    DateTime? heartbeatAt,
    String? bio,
    DateTime? addedAt,
  }) {
    return ContactItem(
      id: id ?? this.id,
      username: username ?? this.username,
      name: name ?? this.name,
      role: role ?? this.role,
      authUid: authUid ?? this.authUid,
      photoUrl: photoUrl ?? this.photoUrl,
      isOnline: isOnline ?? this.isOnline,
      lastSeen: lastSeen ?? this.lastSeen,
      heartbeatAt: heartbeatAt ?? this.heartbeatAt,
      bio: bio ?? this.bio,
      addedAt: addedAt ?? this.addedAt,
    );
  }
}

enum ContactRequestStatus { pending, accepted, declined }

/// Represents a mutual connection request between two SignTalk accounts.
class ContactRequest {
  const ContactRequest({
    required this.id,
    required this.user,
    required this.isIncoming,
    this.status = ContactRequestStatus.pending,
    required this.createdAt,
  });

  final String id;
  final ContactItem user;
  final bool isIncoming;
  final ContactRequestStatus status;
  final DateTime createdAt;

  Map<String, dynamic> toMap() => {
        'id': id,
        'user': user.toMap(),
        'isIncoming': isIncoming,
        'status': status.name,
        'createdAt': createdAt.toIso8601String(),
      };

  String toJson() => jsonEncode(toMap());

  factory ContactRequest.fromJson(String source) =>
      ContactRequest.fromMap(jsonDecode(source) as Map<String, dynamic>);

  factory ContactRequest.fromMap(Map<String, dynamic> map) {
    final rawStatus = map['status'] as String?;
    return ContactRequest(
      id: map['id'] as String? ?? '',
      user: ContactItem.fromMap(map['user'] as Map<String, dynamic>? ?? {}),
      isIncoming: map['isIncoming'] as bool? ?? true,
      status: ContactRequestStatus.values.firstWhere(
        (e) => e.name == rawStatus || (rawStatus == 'rejected' && e.name == 'declined'),
        orElse: () => ContactRequestStatus.pending,
      ),
      createdAt: ContactItem._parseTimestamp(map['createdAt']) ?? DateTime.now(),
    );
  }

  ContactRequest copyWith({
    String? id,
    ContactItem? user,
    bool? isIncoming,
    ContactRequestStatus? status,
    DateTime? createdAt,
  }) {
    return ContactRequest(
      id: id ?? this.id,
      user: user ?? this.user,
      isIncoming: isIncoming ?? this.isIncoming,
      status: status ?? this.status,
      createdAt: createdAt ?? this.createdAt,
    );
  }
}
