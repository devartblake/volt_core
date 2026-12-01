import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../domain/app_notification.dart';
import 'notification_providers.dart';

/// App-bar bell with an unread badge. Opens the inbox.
class NotificationBell extends ConsumerWidget {
  const NotificationBell({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final unread = ref.watch(unreadNotificationCountProvider);
    return IconButton(
      tooltip: unread == 0 ? 'Notifications' : '$unread unread notifications',
      icon: Badge(
        isLabelVisible: unread > 0,
        label: Text(unread > 9 ? '9+' : '$unread'),
        child: const Icon(Icons.notifications_outlined),
      ),
      onPressed: () => showNotificationInbox(context, ref),
    );
  }
}

Future<void> showNotificationInbox(BuildContext context, WidgetRef ref) async {
  await ref.read(notificationsProvider.notifier).refresh();
  if (!context.mounted) return;
  await showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    showDragHandle: true,
    builder: (_) => const _InboxSheet(),
  );
  // Opening the inbox counts as reading it.
  await ref.read(notificationsProvider.notifier).markAllRead();
}

class _InboxSheet extends ConsumerWidget {
  const _InboxSheet();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final items = ref.watch(notificationsProvider);
    return SafeArea(
      child: ConstrainedBox(
        constraints: BoxConstraints(
          maxHeight: MediaQuery.of(context).size.height * 0.7,
        ),
        child: items.isEmpty
            ? const Padding(
                padding: EdgeInsets.all(32),
                child: Center(child: Text('No notifications')),
              )
            : ListView.separated(
                shrinkWrap: true,
                itemCount: items.length,
                separatorBuilder: (_, _) => const Divider(height: 1),
                itemBuilder: (_, i) => _InboxTile(items[i]),
              ),
      ),
    );
  }
}

class _InboxTile extends StatelessWidget {
  const _InboxTile(this.n);

  final AppNotification n;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return ListTile(
      leading: Icon(
        n.isUnread ? Icons.circle : Icons.circle_outlined,
        size: 12,
        color: n.isUnread ? theme.colorScheme.primary : theme.disabledColor,
      ),
      title: Text(n.title),
      subtitle: Text('${n.body}\n${_when(n.createdAt)}'),
      isThreeLine: true,
    );
  }

  static String _when(DateTime t) {
    String two(int v) => v.toString().padLeft(2, '0');
    return '${t.year}-${two(t.month)}-${two(t.day)} ${two(t.hour)}:${two(t.minute)}';
  }
}
