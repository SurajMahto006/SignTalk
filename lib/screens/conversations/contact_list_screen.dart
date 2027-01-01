import 'dart:async';

import 'package:flutter/material.dart';

import '../../app/sign_talk_scope.dart';
import '../../services/auth/auth_service.dart';
import '../../services/communication/contact_book.dart';
import '../../services/contacts/contact_item.dart';
import '../../theme/sign_talk_colors.dart';

class ContactListScreen extends StatefulWidget {
  const ContactListScreen({super.key, required this.onOpenContact});

  final ValueChanged<String> onOpenContact;

  @override
  State<ContactListScreen> createState() => _ContactListScreenState();
}

class _ContactListScreenState extends State<ContactListScreen> {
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

        if (useCloud) {
          final q = _query.trim().toLowerCase().replaceAll('@', '');
          final filtered = contactsService.savedContacts.where((c) {
            if (q.isEmpty) return true;
            return c.name.toLowerCase().contains(q) ||
                c.username.toLowerCase().contains(q);
          }).toList();

          return Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              _buildHeader(context, ownerId, cloudBound: true),
              _buildSearchField(),
              const SizedBox(height: 12),
              Expanded(
                child: filtered.isEmpty
                    ? Center(
                        child: Padding(
                          padding: const EdgeInsets.all(24),
                          child: Text(
                            q.isEmpty
                                ? 'No connected contacts yet. Send or accept a connection request in Contacts to start chatting.'
                                : 'No connected contact matches that search.',
                            textAlign: TextAlign.center,
                            style: const TextStyle(
                              color: SignTalkColors.secondaryText,
                            ),
                          ),
                        ),
                      )
                    : ListView.separated(
                        padding: const EdgeInsets.fromLTRB(16, 0, 16, 20),
                        itemCount: filtered.length,
                        separatorBuilder: (_, _) => const SizedBox(height: 10),
                        itemBuilder: (context, index) {
                          final contact = filtered[index];
                          final messages = scope.conversations.messagesFor(
                            ownerId: ownerId,
                            contactName: contact.username,
                          );
                          final preview = messages.isEmpty
                              ? contact.presenceLabel()
                              : messages.last.body;
                          final online = contact.isPresenceOnline();
                          final hasPhoto = contact.photoUrl.trim().isNotEmpty;

                          return Material(
                            color: SignTalkColors.card,
                            borderRadius: BorderRadius.circular(16),
                            child: InkWell(
                              borderRadius: BorderRadius.circular(16),
                              onTap: () => widget.onOpenContact(contact.username),
                              child: Padding(
                                padding: const EdgeInsets.all(14),
                                child: Row(
                                  children: [
                                    Stack(
                                      children: [
                                        CircleAvatar(
                                          backgroundColor:
                                              SignTalkColors.primaryBlue,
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
                                              width: 11,
                                              height: 11,
                                              decoration: BoxDecoration(
                                                color:
                                                    SignTalkColors.successGreen,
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
                                              Flexible(
                                                child: Text(
                                                  contact.name,
                                                  maxLines: 1,
                                                  overflow:
                                                      TextOverflow.ellipsis,
                                                  style: const TextStyle(
                                                    fontWeight: FontWeight.w800,
                                                    fontSize: 16,
                                                  ),
                                                ),
                                              ),
                                              const SizedBox(width: 6),
                                              Text(
                                                contact.displayHandle,
                                                style: const TextStyle(
                                                  fontSize: 12,
                                                  color: SignTalkColors
                                                      .primaryBlue,
                                                  fontWeight: FontWeight.w600,
                                                ),
                                              ),
                                            ],
                                          ),
                                          const SizedBox(height: 2),
                                          Text(
                                            preview,
                                            maxLines: 1,
                                            overflow: TextOverflow.ellipsis,
                                            style: TextStyle(
                                              color: online && messages.isEmpty
                                                  ? const Color(0xFF0D9F76)
                                                  : SignTalkColors
                                                      .secondaryText,
                                              fontSize: 13,
                                            ),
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
          );
        }

        // Local demo / offline mode preserves Demo contact flows for unit & demo tests.
        final contacts = ContactBook.matching(
          scope.contacts.contactsFor(ownerId),
          _query,
        );

        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            _buildHeader(context, ownerId, cloudBound: false),
            _buildSearchField(),
            const SizedBox(height: 12),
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
                      padding: const EdgeInsets.fromLTRB(16, 0, 16, 20),
                      itemCount: contacts.length,
                      separatorBuilder: (_, _) => const SizedBox(height: 10),
                      itemBuilder: (context, index) {
                        final name = contacts[index];
                        final messages = scope.conversations.messagesFor(
                          ownerId: ownerId,
                          contactName: name,
                        );
                        final preview = messages.isEmpty
                            ? 'No messages yet'
                            : messages.last.body;
                        return Material(
                          color: SignTalkColors.card,
                          borderRadius: BorderRadius.circular(16),
                          child: InkWell(
                            borderRadius: BorderRadius.circular(16),
                            onTap: () => widget.onOpenContact(name),
                            child: Padding(
                              padding: const EdgeInsets.all(14),
                              child: Row(
                                children: [
                                  CircleAvatar(
                                    backgroundColor: SignTalkColors.primaryBlue,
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
                                            fontWeight: FontWeight.w800,
                                            fontSize: 16,
                                          ),
                                        ),
                                        const SizedBox(height: 2),
                                        Text(
                                          preview,
                                          maxLines: 1,
                                          overflow: TextOverflow.ellipsis,
                                          style: const TextStyle(
                                            color: SignTalkColors.secondaryText,
                                            fontSize: 13,
                                          ),
                                        ),
                                      ],
                                    ),
                                  ),
                                  IconButton(
                                    tooltip: 'Rename $name',
                                    onPressed: () => unawaited(
                                      _renameContact(context, ownerId, name),
                                    ),
                                    icon: const Icon(
                                      Icons.edit_outlined,
                                      color: SignTalkColors.secondaryText,
                                    ),
                                  ),
                                  IconButton(
                                    tooltip: 'Remove $name',
                                    onPressed: () => unawaited(
                                      _removeContact(context, ownerId, name),
                                    ),
                                    icon: const Icon(
                                      Icons.close,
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
        );
      },
    );
  }

  Widget _buildHeader(
    BuildContext context,
    String ownerId, {
    required bool cloudBound,
  }) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'Chats',
                  style: TextStyle(
                    fontSize: 24,
                    height: 1.1,
                    fontWeight: FontWeight.w800,
                    letterSpacing: -0.5,
                    color: SignTalkColors.primaryText,
                  ),
                ),
                SizedBox(height: 4),
                Text(
                  'Open a chat, then tap video to call.',
                  style: TextStyle(
                    fontSize: 14,
                    color: SignTalkColors.secondaryText,
                  ),
                ),
              ],
            ),
          ),
          Material(
            color: SignTalkColors.primaryBlue,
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
                child: Icon(Icons.person_add_alt_1, color: Colors.white),
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildSearchField() {
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 0),
      child: TextField(
        onChanged: (value) => setState(() => _query = value),
        decoration: const InputDecoration(
          hintText: 'Search contacts',
          prefixIcon: Icon(Icons.search),
          isDense: true,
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
