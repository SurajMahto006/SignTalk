import 'package:flutter/material.dart';

import '../../app/sign_talk_scope.dart';
import '../../services/auth/auth_service.dart';
import '../../services/logs/activity_log_service.dart';
import '../../theme/sign_talk_colors.dart';
import '../settings/trust_center_pages.dart';

enum _LogFilter { all, incoming, outgoing, missed, declined, completed }

class LogsScreen extends StatefulWidget {
  const LogsScreen({
    super.key,
    required this.onOpenConversation,
    this.onCallBack,
  });

  final ValueChanged<String> onOpenConversation;
  final void Function(String contactName, {bool audioOnly})? onCallBack;

  @override
  State<LogsScreen> createState() => _LogsScreenState();
}

class _LogsScreenState extends State<LogsScreen> {
  final _searchController = TextEditingController();
  _LogFilter _filter = _LogFilter.all;
  String _query = '';

  @override
  void dispose() {
    _searchController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final logs = SignTalkScope.of(context).activityLogs;
    final ownerId =
        SignTalkScope.authOf(context).currentUser?.userId ??
        AuthService.demoUserId;

    return ListenableBuilder(
      listenable: logs,
      builder: (context, _) {
        final ownerEntries = logs.entriesFor(ownerId);
        final filtered = _applyFilters(ownerEntries);
        final callEntries = ownerEntries
            .where((e) => e.type == ActivityLogType.call)
            .toList();

        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 10, 16, 0),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        const Text(
                          'Calls & Activity',
                          style: TextStyle(
                            fontSize: 22,
                            height: 1.1,
                            fontWeight: FontWeight.w800,
                            letterSpacing: -0.4,
                            color: SignTalkColors.primaryText,
                          ),
                        ),
                        const SizedBox(height: 4),
                        Text(
                          ownerEntries.isEmpty
                              ? 'Your conversations and calls in one place.'
                              : '${callEntries.length} ${callEntries.length == 1 ? 'call' : 'calls'} • ${ownerEntries.length} total',
                          style: const TextStyle(
                            fontSize: 13.5,
                            color: SignTalkColors.secondaryText,
                          ),
                        ),
                      ],
                    ),
                  ),
                  _DeleteButton(
                    enabled: ownerEntries.isNotEmpty,
                    onPressed: () => _confirmClear(context, logs, ownerId),
                  ),
                ],
              ),
            ),
            if (ownerEntries.isNotEmpty) ...[
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 12, 16, 6),
                child: TextField(
                  controller: _searchController,
                  onChanged: (v) => setState(() => _query = v.trim().toLowerCase()),
                  decoration: InputDecoration(
                    hintText: 'Search contacts or calls',
                    prefixIcon: const Icon(Icons.search, size: 20),
                    suffixIcon: _query.isNotEmpty
                        ? IconButton(
                            tooltip: 'Clear search',
                            onPressed: () {
                              _searchController.clear();
                              setState(() => _query = '');
                            },
                            icon: const Icon(Icons.close, size: 18),
                          )
                        : null,
                    filled: true,
                    fillColor: Colors.white,
                    isDense: true,
                    contentPadding: const EdgeInsets.symmetric(
                      horizontal: 12,
                      vertical: 10,
                    ),
                    border: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(12),
                      borderSide: const BorderSide(color: SignTalkColors.border),
                    ),
                    enabledBorder: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(12),
                      borderSide: const BorderSide(color: SignTalkColors.border),
                    ),
                  ),
                ),
              ),
              SingleChildScrollView(
                scrollDirection: Axis.horizontal,
                padding: const EdgeInsets.fromLTRB(16, 4, 16, 8),
                child: Row(
                  children: [
                    for (final item in [
                      (_LogFilter.all, 'All', ownerEntries.length),
                      (
                        _LogFilter.incoming,
                        'Incoming',
                        callEntries.where((e) => !e.outgoing).length,
                      ),
                      (
                        _LogFilter.outgoing,
                        'Outgoing',
                        callEntries.where((e) => e.outgoing).length,
                      ),
                      (
                        _LogFilter.missed,
                        'Missed',
                        callEntries.where((e) => e.statusKey == 'missed').length,
                      ),
                      (
                        _LogFilter.declined,
                        'Declined',
                        callEntries.where((e) => e.statusKey == 'declined').length,
                      ),
                      (
                        _LogFilter.completed,
                        'Completed',
                        callEntries
                            .where((e) => e.statusKey == 'completed')
                            .length,
                      ),
                    ])
                      Padding(
                        padding: const EdgeInsets.only(right: 8),
                        child: ChoiceChip(
                          label: Text('${item.$2} (${item.$3})'),
                          selected: _filter == item.$1,
                          onSelected: (_) => setState(() => _filter = item.$1),
                        ),
                      ),
                  ],
                ),
              ),
            ],
            Expanded(
              child: ownerEntries.isEmpty
                  ? const _EmptyLogs()
                  : filtered.isEmpty
                  ? const Center(
                      child: Padding(
                        padding: EdgeInsets.all(24),
                        child: Text(
                          'No matching calls or activity found.',
                          style: TextStyle(color: SignTalkColors.secondaryText),
                        ),
                      ),
                    )
                  : ListView.separated(
                      padding: const EdgeInsets.fromLTRB(16, 4, 16, 20),
                      itemCount: filtered.length,
                      separatorBuilder: (_, _) => const SizedBox(height: 10),
                      itemBuilder: (context, index) {
                        final entry = filtered[index];
                        return _ActivityEntryCard(
                          entry: entry,
                          onOpenChat: () =>
                              widget.onOpenConversation(entry.contactName),
                          onCallBack: widget.onCallBack == null
                              ? null
                              : () => widget.onCallBack!(
                                  entry.contactName,
                                  audioOnly: entry.audioOnly,
                                ),
                        );
                      },
                    ),
            ),
          ],
        );
      },
    );
  }

  List<ActivityLogEntry> _applyFilters(List<ActivityLogEntry> items) {
    return items.where((e) {
      if (_query.isNotEmpty &&
          !e.contactName.toLowerCase().contains(_query) &&
          !e.title.toLowerCase().contains(_query)) {
        return false;
      }
      if (_filter == _LogFilter.all) return true;
      if (e.type != ActivityLogType.call) return false;
      return switch (_filter) {
        _LogFilter.incoming => !e.outgoing,
        _LogFilter.outgoing => e.outgoing,
        _LogFilter.missed => e.statusKey == 'missed',
        _LogFilter.declined => e.statusKey == 'declined',
        _LogFilter.completed => e.statusKey == 'completed',
        _LogFilter.all => true,
      };
    }).toList();
  }

  Future<void> _confirmClear(
    BuildContext context,
    ActivityLogService logs,
    String ownerId,
  ) async {
    if (logs.entriesFor(ownerId).isEmpty) return;
    final clear = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Delete activity history?'),
        content: const Text(
          'This will permanently remove saved chat and call history for this account on this device.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            style: FilledButton.styleFrom(
              backgroundColor: SignTalkColors.callRed,
            ),
            onPressed: () => Navigator.pop(context, true),
            child: const Text('Delete'),
          ),
        ],
      ),
    );
    if (clear != true || !context.mounted) return;
    try {
      await logs.clearOwner(ownerId);
    } catch (_) {
      if (context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('Could not delete activity history.'),
            behavior: SnackBarBehavior.floating,
          ),
        );
      }
    }
  }
}

class _ActivityEntryCard extends StatelessWidget {
  const _ActivityEntryCard({
    required this.entry,
    required this.onOpenChat,
    required this.onCallBack,
  });

  final ActivityLogEntry entry;
  final VoidCallback onOpenChat;
  final VoidCallback? onCallBack;

  @override
  Widget build(BuildContext context) {
    final isCall = entry.type == ActivityLogType.call;
    final isMissedOrFailed =
        isCall &&
        (entry.statusKey == 'missed' ||
            entry.statusKey == 'declined' ||
            entry.statusKey == 'failed' ||
            entry.statusKey == 'unavailable');
    final accent = isMissedOrFailed
        ? SignTalkColors.callRed
        : (isCall ? const Color(0xFF087BEA) : SignTalkColors.speechPurple);

    final IconData leadingIcon;
    if (!isCall) {
      leadingIcon = Icons.chat_bubble_outline_rounded;
    } else if (entry.statusKey == 'missed') {
      leadingIcon = entry.outgoing
          ? Icons.call_made_rounded
          : Icons.call_missed_rounded;
    } else {
      leadingIcon = entry.outgoing
          ? Icons.call_made_rounded
          : Icons.call_received_rounded;
    }

    return Material(
      color: Colors.white,
      borderRadius: BorderRadius.circular(14),
      child: InkWell(
        onTap: onOpenChat,
        borderRadius: BorderRadius.circular(14),
        child: Container(
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(14),
            border: Border.all(color: SignTalkColors.border),
          ),
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
          child: Row(
            children: [
              Container(
                width: 42,
                height: 42,
                decoration: BoxDecoration(
                  color: accent.withValues(alpha: 0.1),
                  borderRadius: BorderRadius.circular(12),
                ),
                child: Icon(leadingIcon, color: accent, size: 20),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      entry.contactName,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        fontSize: 15,
                        fontWeight: FontWeight.w700,
                        color: SignTalkColors.primaryText,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      entry.title,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 13,
                        fontWeight: FontWeight.w500,
                        color: isMissedOrFailed
                            ? SignTalkColors.callRed
                            : SignTalkColors.secondaryText,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      _formatWhen(entry.createdAt),
                      style: const TextStyle(
                        fontSize: 11.5,
                        color: SignTalkColors.secondaryText,
                      ),
                    ),
                  ],
                ),
              ),
              if (isCall)
                IconButton(
                  tooltip: 'Report call',
                  onPressed: () => showSafetyReportDialog(
                    context,
                    targetType: 'call',
                    targetUserId: entry.contactName,
                    targetCallId: entry.callId ?? '',
                  ),
                  constraints: const BoxConstraints(minWidth: 48, minHeight: 48),
                  icon: const Icon(
                    Icons.flag_outlined,
                    color: SignTalkColors.secondaryText,
                    size: 20,
                  ),
                ),
              if (onCallBack != null)
                IconButton(
                  tooltip: entry.audioOnly ? 'Audio call back' : 'Video call back',
                  onPressed: onCallBack,
                  constraints: const BoxConstraints(minWidth: 48, minHeight: 48),
                  icon: Icon(
                    entry.audioOnly
                        ? Icons.call_outlined
                        : Icons.videocam_outlined,
                    color: const Color(0xFF087BEA),
                    size: 22,
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }

  String _formatWhen(DateTime dt) {
    final now = DateTime.now();
    final local = dt.toLocal();
    final h = local.hour.toString().padLeft(2, '0');
    final m = local.minute.toString().padLeft(2, '0');
    final sameDay =
        now.year == local.year &&
        now.month == local.month &&
        now.day == local.day;
    if (sameDay) return 'Today, $h:$m';
    return '${local.day}/${local.month}/${local.year} $h:$m';
  }
}

class _DeleteButton extends StatelessWidget {
  const _DeleteButton({required this.enabled, required this.onPressed});

  final bool enabled;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) {
    return Material(
      color: enabled
          ? Colors.white
          : SignTalkColors.border.withValues(alpha: 0.45),
      shape: const CircleBorder(
        side: BorderSide(color: SignTalkColors.border),
      ),
      child: IconButton(
        tooltip: 'Delete activity history',
        onPressed: enabled ? onPressed : null,
        constraints: const BoxConstraints.tightFor(width: 48, height: 48),
        icon: Icon(
          Icons.delete_outline,
          color: enabled ? SignTalkColors.callRed : SignTalkColors.chevron,
        ),
      ),
    );
  }
}

class _EmptyLogs extends StatelessWidget {
  const _EmptyLogs();

  @override
  Widget build(BuildContext context) {
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Container(
              width: 56,
              height: 56,
              decoration: BoxDecoration(
                color: SignTalkColors.blueTint,
                borderRadius: BorderRadius.circular(16),
              ),
              child: const Icon(
                Icons.history_rounded,
                size: 28,
                color: SignTalkColors.primaryBlue,
              ),
            ),
            const SizedBox(height: 16),
            const Text(
              'Your activity will appear here',
              textAlign: TextAlign.center,
              style: TextStyle(
                fontSize: 18,
                fontWeight: FontWeight.w700,
                color: SignTalkColors.primaryText,
              ),
            ),
            const SizedBox(height: 6),
            const Text(
              'Calls and chats you start will show up in this timeline.',
              textAlign: TextAlign.center,
              style: TextStyle(
                fontSize: 14,
                color: SignTalkColors.secondaryText,
              ),
            ),
          ],
        ),
      ),
    );
  }
}
