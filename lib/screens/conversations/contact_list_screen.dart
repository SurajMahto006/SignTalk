import 'dart:async';

import 'package:flutter/material.dart';

import '../../app/sign_talk_scope.dart';
import '../../services/auth/auth_service.dart';
import '../../services/communication/contact_book.dart';
import '../../services/contacts/contact_item.dart';
import '../../theme/sign_talk_colors.dart';

class ContactListScreen extends StatefulWidget {
  const ContactListScreen({
    super.key,
    required this.onOpenContact,
    this.selectedContactId,
  });

  final ValueChanged<String> onOpenContact;
  final String? selectedContactId;

  @override
  State<ContactListScreen> createState() => _ContactListScreenState();
}

class _ContactListScreenState extends State<ContactListScreen> {
  static const _brandBlue = Color(0xFF087BEA);
  String _query = '';

  @override
  Widget build(BuildContext context) {
    final scope = SignTalkScope.of(context);
    final contactsService = scope.contactsService;
    final listenables = <Listenable>[
      scope.contacts,
      scope.conversations,
      ?contactsService,
    ];

    return ListenableBuilder(
      listenable: Listenable.merge(listenables),
      builder: (context, _) {
        final ownerId =
            scope.authService.currentUser?.userId ?? AuthService.demoUserId;
        final useCloud = contactsService != null && contactsService.isCloudBound;
        final selectedClean =
            widget.selectedContactId?.replaceAll('@', '').toLowerCase().trim();

        if (useCloud) {
          final q = _query.trim().toLowerCase().replaceAll('@', '');
          final filtered = contactsService.savedContacts.where((c) {
            if (q.isEmpty) return true;
            return c.name.toLowerCase().contains(q) ||
                c.username.toLowerCase().contains(q);
          }).toList();

          return DecoratedBox(
            decoration: const BoxDecoration(color: Colors.white),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                _buildHeader(context, ownerId, cloudBound: true),
                _buildSearchField(),
                const SizedBox(height: 8),
                const Divider(height: 1, color: SignTalkColors.border),
                Expanded(
                  child: filtered.isEmpty
                      ? Center(
                          child: Padding(
                            padding: const EdgeInsets.all(24),
                            child: Text(
                              q.isEmpty
                                  ? 'No connected contacts yet.\nUse Contacts to connect by @username.'
                                  : 'No conversations matching "$q".',
                              textAlign: TextAlign.center,
                              style: const TextStyle(
                                color: SignTalkColors.secondaryText,
                                height: 1.4,
                              ),
                            ),
                          ),
                        )
                      : ListView.separated(
                          padding: const EdgeInsets.symmetric(vertical: 4),
                          itemCount: filtered.length,
                          separatorBuilder: (_, _) => const Divider(
                            height: 1,
                            indent: 72,
                            color: SignTalkColors.dividerLight,
                          ),
                          itemBuilder: (context, index) {
                            final contact = filtered[index];
                            final messages = scope.conversations.messagesFor(
                              ownerId: ownerId,
                              contactName: contact.username,
                            );
                            final lastMsg =
                                messages.isEmpty ? null : messages.last;
                            final preview = lastMsg == null
                                ? contact.presenceLabel()
                                : (lastMsg.deletedForEveryone
                                      ? 'This message was deleted'
                                      : lastMsg.body);
                            final unreadCount = scope.conversations
                                .unreadCountFor(
                                  ownerId: ownerId,
                                  contactName: contact.username,
                                );
                            final timeText = lastMsg == null
                                ? ''
                                : _shortTime(lastMsg.createdAt.toLocal());
                            final online = contact.isPresenceOnline();
                            final hasPhoto =
                                contact.photoUrl.trim().isNotEmpty;
                            final isSelected = selectedClean != null &&
                                selectedClean ==
                                    contact.username.toLowerCase().trim();

                            return Material(
                              color: isSelected
                                  ? const Color(0xFFEAF3FF)
                                  : Colors.white,
                              child: InkWell(
                                onTap: () =>
                                    widget.onOpenContact(contact.username),
                                child: Padding(
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 14,
                                    vertical: 11,
                                  ),
                                  child: Row(
                                    children: [
                                      Stack(
                                        children: [
                                          CircleAvatar(
                                            radius: 23,
                                            backgroundColor: _brandBlue,
                                            foregroundImage: hasPhoto
                                                ? NetworkImage(contact.photoUrl)
                                                : null,
                                            child: Text(
                                              contact.name.trim().isEmpty
                                                  ? '?'
                                                  : contact.name
                                                      .trim()[0]
                                                      .toUpperCase(),
                                              style: const TextStyle(
                                                color: Colors.white,
                                                fontWeight: FontWeight.w700,
                                              ),
                                            ),
                                          ),
                                          if (online)
                                            Positioned(
                                              right: 0,
                                              bottom: 0,
                                              child: Container(
                                                width: 12,
                                                height: 12,
                                                decoration: BoxDecoration(
                                                  color: const Color(0xFF16A34A),
                                                  shape: BoxShape.circle,
                                                  border: Border.all(
                                                    color: Colors.white,
                                                    width: 2,
                                                  ),
                                                ),
                                              ),
                                            ),
                                        ],
                                      ),
                                      const SizedBox(width: 12),
                                      Expanded(
                                        child: Column(
                                          crossAxisAlignment:
                                              CrossAxisAlignment.start,
                                          children: [
                                            Row(
                                              children: [
                                                Expanded(
                                                  child: Text(
                                                    contact.name,
                                                    maxLines: 1,
                                                    overflow:
                                                        TextOverflow.ellipsis,
                                                    style: const TextStyle(
                                                      fontWeight:
                                                          FontWeight.w700,
                                                      fontSize: 15.5,
                                                      color: SignTalkColors
                                                          .primaryText,
                                                    ),
                                                  ),
                                                ),
                                                if (timeText.isNotEmpty)
                                                  Text(
                                                    timeText,
                                                    style: const TextStyle(
                                                      fontSize: 11.5,
                                                      color: SignTalkColors
                                                          .secondaryText,
                                                    ),
                                                  ),
                                              ],
                                            ),
                                            const SizedBox(height: 3),
                                            Row(
                                              children: [
                                                Expanded(
                                                  child: Text(
                                                    preview,
                                                    maxLines: 1,
                                                    overflow:
                                                        TextOverflow.ellipsis,
                                                    style: TextStyle(
                                                      color: online &&
                                                              messages.isEmpty
                                                          ? const Color(
                                                              0xFF16A34A,
                                                            )
                                                          : (unreadCount > 0
                                                                ? SignTalkColors
                                                                      .primaryText
                                                                : SignTalkColors
                                                                      .secondaryText),
                                                      fontWeight:
                                                          unreadCount > 0
                                                          ? FontWeight.w600
                                                          : FontWeight.w400,
                                                      fontSize: 13.5,
                                                    ),
                                                  ),
                                                ),
                                                if (unreadCount > 0) ...[
                                                  const SizedBox(width: 8),
                                                  Container(
                                                    padding:
                                                        const EdgeInsets.symmetric(
                                                          horizontal: 7,
                                                          vertical: 2,
                                                        ),
                                                    decoration: BoxDecoration(
                                                      color: _brandBlue,
                                                      borderRadius:
                                                          BorderRadius.circular(
                                                            10,
                                                          ),
                                                    ),
                                                    child: Text(
                                                      unreadCount > 99
                                                          ? '99+'
                                                          : '$unreadCount',
                                                      style: const TextStyle(
                                                        color: Colors.white,
                                                        fontSize: 11,
                                                        fontWeight:
                                                            FontWeight.w700,
                                                      ),
                                                    ),
                                                  ),
                                                ],
                                              ],
                                            ),
                                          ],
                                        ),
                                      ),
                                    ],
                                  ),
                                ),
                              ),
                            );
                          },
                        ),
                ),
              ],
            ),
          );
        }

        // Local demo / offline mode preserves Demo contact flows for unit & demo tests.
        final contacts = ContactBook.matching(
          scope.contacts.contactsFor(ownerId),
          _query,
        );

        return DecoratedBox(
          decoration: const BoxDecoration(color: Colors.white),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              _buildHeader(context, ownerId, cloudBound: false),
              _buildSearchField(),
              const SizedBox(height: 8),
              const Divider(height: 1, color: SignTalkColors.border),
              Expanded(
                child: contacts.isEmpty
                    ? Center(
                        child: Text(
                          _query.trim().isEmpty
                              ? 'No contacts yet. Add someone to start a chat.'
                              : 'No contact matches that search.',
                          textAlign: TextAlign.center,
                          style: const TextStyle(
                            color: SignTalkColors.secondaryText,
                          ),
                        ),
                      )
                    : ListView.separated(
                        padding: const EdgeInsets.symmetric(vertical: 4),
                        itemCount: contacts.length,
                        separatorBuilder: (_, _) => const Divider(
                          height: 1,
                          indent: 72,
                          color: SignTalkColors.dividerLight,
                        ),
                        itemBuilder: (context, index) {
                          final name = contacts[index];
                          final messages = scope.conversations.messagesFor(
                            ownerId: ownerId,
                            contactName: name,
                          );
                          final lastMsg =
                              messages.isEmpty ? null : messages.last;
                          final preview = lastMsg == null
                              ? 'No messages yet'
                              : (lastMsg.deletedForEveryone
                                    ? 'This message was deleted'
                                    : lastMsg.body);
                          final unreadCount = scope.conversations
                              .unreadCountFor(
                                ownerId: ownerId,
                                contactName: name,
                              );
                          final isSelected = selectedClean != null &&
                              selectedClean == name.toLowerCase().trim();

                          return Material(
                            color: isSelected
                                ? const Color(0xFFEAF3FF)
                                : Colors.white,
                            child: InkWell(
                              onTap: () => widget.onOpenContact(name),
                              child: Padding(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 14,
                                  vertical: 11,
                                ),
                                child: Row(
                                  children: [
                                    CircleAvatar(
                                      radius: 22,
                                      backgroundColor: _brandBlue,
                                      child: Text(
                                        name.trim().isEmpty
                                            ? '?'
                                            : name.trim()[0].toUpperCase(),
                                        style: const TextStyle(
                                          color: Colors.white,
                                          fontWeight: FontWeight.w700,
                                        ),
                                      ),
                                    ),
                                    const SizedBox(width: 12),
                                    Expanded(
                                      child: Column(
                                        crossAxisAlignment:
                                            CrossAxisAlignment.start,
                                        children: [
                                          Text(
                                            name,
                                            maxLines: 1,
                                            overflow: TextOverflow.ellipsis,
                                            style: const TextStyle(
                                              fontWeight: FontWeight.w700,
                                              fontSize: 15.5,
                                              color: SignTalkColors.primaryText,
                                            ),
                                          ),
                                          const SizedBox(height: 2),
                                          Row(
                                            children: [
                                              Expanded(
                                                child: Text(
                                                  preview,
                                                  maxLines: 1,
                                                  overflow:
                                                      TextOverflow.ellipsis,
                                                  style: TextStyle(
                                                    color: unreadCount > 0
                                                        ? SignTalkColors
                                                              .primaryText
                                                        : SignTalkColors
                                                              .secondaryText,
                                                    fontWeight: unreadCount > 0
                                                        ? FontWeight.w600
                                                        : FontWeight.w400,
                                                    fontSize: 13.5,
                                                  ),
                                                ),
                                              ),
                                              if (unreadCount > 0) ...[
                                                const SizedBox(width: 6),
                                                Container(
                                                  padding:
                                                      const EdgeInsets.symmetric(
                                                        horizontal: 7,
                                                        vertical: 2,
                                                      ),
                                                  decoration: BoxDecoration(
                                                    color: _brandBlue,
                                                    borderRadius:
                                                        BorderRadius.circular(
                                                          10,
                                                        ),
                                                  ),
                                                  child: Text(
                                                    unreadCount > 99
                                                        ? '99+'
                                                        : '$unreadCount',
                                                    style: const TextStyle(
                                                      color: Colors.white,
                                                      fontSize: 11,
                                                      fontWeight:
                                                          FontWeight.w700,
                                                    ),
                                                  ),
                                                ),
                                              ],
                                            ],
                                          ),
                                        ],
                                      ),
                                    ),
                                    IconButton(
                                      tooltip: 'Rename $name',
                                      constraints: const BoxConstraints(
                                        minWidth: 44,
                                        minHeight: 44,
                                      ),
                                      onPressed: () => unawaited(
                                        _renameContact(context, ownerId, name),
                                      ),
                                      icon: const Icon(
                                        Icons.edit_outlined,
                                        size: 19,
                                        color: SignTalkColors.secondaryText,
                                      ),
                                    ),
                                    IconButton(
                                      tooltip: 'Remove $name',
                                      constraints: const BoxConstraints(
                                        minWidth: 44,
                                        minHeight: 44,
                                      ),
                                      onPressed: () => unawaited(
                                        _removeContact(context, ownerId, name),
                                      ),
                                      icon: const Icon(
                                        Icons.close,
                                        size: 19,
                                        color: SignTalkColors.secondaryText,
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                            ),
                          );
                        },
                      ),
              ),
            ],
          ),
        );
      },
    );
  }

  String _shortTime(DateTime time) {
    final now = DateTime.now();
    if (!DateUtils.isSameDay(time, now)) {
      return '${time.day}/${time.month}';
    }
    final hour = time.hour > 12
        ? time.hour - 12
        : (time.hour == 0 ? 12 : time.hour);
    final minute = time.minute.toString().padLeft(2, '0');
    final suffix = time.hour >= 12 ? 'PM' : 'AM';
    return '$hour:$minute $suffix';
  }

  Widget _buildHeader(
    BuildContext context,
    String ownerId, {
    required bool cloudBound,
  }) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 12, 12, 4),
      child: Row(
        children: [
          const Expanded(
            child: Text(
              'Chats',
              style: TextStyle(
                fontSize: 22,
                fontWeight: FontWeight.w800,
                letterSpacing: -0.4,
                color: SignTalkColors.primaryText,
              ),
            ),
          ),
          Semantics(
            button: true,
            label: cloudBound ? 'Connect by username' : 'Add a person',
            child: Material(
              color: const Color(0xFFEAF3FF),
              shape: const CircleBorder(),
              child: InkWell(
                onTap: () => unawaited(
                  cloudBound
                      ? _sendRequestDialog(context)
                      : _addContact(context, ownerId),
                ),
                customBorder: const CircleBorder(),
                child: const SizedBox(
                  width: 48,
                  height: 48,
                  child: Icon(
                    Icons.person_add_alt_1_outlined,
                    color: _brandBlue,
                    size: 21,
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildSearchField() {
    return Padding(
      padding: const EdgeInsets.fromLTRB(14, 8, 14, 0),
      child: TextField(
        onChanged: (value) => setState(() => _query = value),
        decoration: InputDecoration(
          hintText: 'Search chats',
          hintStyle: const TextStyle(
            fontSize: 14,
            color: SignTalkColors.secondaryText,
          ),
          prefixIcon: const Icon(
            Icons.search,
            size: 20,
            color: SignTalkColors.secondaryText,
          ),
          filled: true,
          fillColor: const Color(0xFFF5F6F8),
          isDense: true,
          contentPadding: const EdgeInsets.symmetric(
            horizontal: 12,
            vertical: 10,
          ),
          border: OutlineInputBorder(
            borderRadius: BorderRadius.circular(12),
            borderSide: BorderSide.none,
          ),
        ),
      ),
    );
  }

  Future<void> _sendRequestDialog(BuildContext context) async {
    final controller = TextEditingController();
    final handle = await showDialog<String>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Connect by username'),
        content: TextField(
          controller: controller,
          autofocus: true,
          decoration: const InputDecoration(
            hintText: '@username',
            helperText: 'Sends a connection request to that user.',
          ),
          onSubmitted: (value) => Navigator.pop(context, value),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, controller.text),
            child: const Text('Send Request'),
          ),
        ],
      ),
    );
    controller.dispose();
    if (handle == null || !context.mounted) return;
    final clean = handle.trim().replaceAll('@', '').toLowerCase();
    if (clean.isEmpty) return;
    final contactsService = SignTalkScope.contactsOf(context);
    final err = await contactsService.sendRequest(
      ContactItem(
        id: clean,
        username: clean,
        name: clean,
        role: 'SignTalk Member',
        addedAt: DateTime.now(),
      ),
    );
    if (!context.mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(err ?? 'Connection request sent to @$clean!'),
        behavior: SnackBarBehavior.floating,
      ),
    );
  }

  Future<void> _addContact(BuildContext context, String ownerId) async {
    final controller = TextEditingController();
    final name = await showDialog<String>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Add a person'),
        content: TextField(
          controller: controller,
          autofocus: true,
          decoration: const InputDecoration(
            hintText: 'Their SignTalk username',
            helperText: 'Use the same username they sign in with.',
          ),
          onSubmitted: (value) => Navigator.pop(context, value),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, controller.text),
            child: const Text('Add'),
          ),
        ],
      ),
    );
    controller.dispose();
    if (name == null || !context.mounted) return;
    final error = await SignTalkScope.of(context).contacts.add(
      ownerId: ownerId,
      name: name,
    );
    if (!context.mounted) return;
    if (error != null) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(error), behavior: SnackBarBehavior.floating),
      );
    }
  }

  Future<void> _removeContact(
    BuildContext context,
    String ownerId,
    String name,
  ) async {
    final remove = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Remove contact?'),
        content: Text(
          '$name will leave your list. The saved chat on this phone is deleted too.',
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
            child: const Text('Remove'),
          ),
        ],
      ),
    );
    if (remove != true || !context.mounted) return;
    final scope = SignTalkScope.of(context);
    await scope.contacts.remove(ownerId: ownerId, name: name);
    await scope.conversations.clearContact(ownerId: ownerId, contactName: name);
  }

  Future<void> _renameContact(
    BuildContext context,
    String ownerId,
    String fromName,
  ) async {
    final controller = TextEditingController(text: fromName);
    final next = await showDialog<String>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Rename contact'),
        content: TextField(
          controller: controller,
          autofocus: true,
          textCapitalization: TextCapitalization.words,
          onSubmitted: (value) => Navigator.pop(context, value),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, controller.text),
            child: const Text('Save'),
          ),
        ],
      ),
    );
    controller.dispose();
    if (next == null || !context.mounted) return;
    final scope = SignTalkScope.of(context);
    final error = await scope.contacts.rename(
      ownerId: ownerId,
      fromName: fromName,
      toName: next,
    );
    if (!context.mounted) return;
    if (error != null) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(error), behavior: SnackBarBehavior.floating),
      );
      return;
    }
    final saved = next.trim().replaceAll(RegExp(r'\s+'), ' ');
    await scope.conversations.renameContact(
      ownerId: ownerId,
      fromName: fromName,
      toName: saved,
    );
    await scope.activityLogs.renameContact(
      ownerId: ownerId,
      fromName: fromName,
      toName: saved,
    );
  }
}
