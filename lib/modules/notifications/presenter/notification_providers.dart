import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../auth/presenter/controllers/auth_controller.dart';
import '../domain/app_notification.dart';
import '../infra/notifications_repository.dart';

/// The signed-in user's inbox. Reads from the server when the user is known,
/// then every few minutes while the app is open, and whenever [refresh] is
/// called. A failed read keeps what is already shown.
class NotificationsNotifier extends Notifier<List<AppNotification>> {
  static const Duration pollEvery = Duration(minutes: 3);

  @override
  List<AppNotification> build() {
    final userId = ref.watch(authStateProvider.select((a) => a.userId));
    if (userId == null || userId.isEmpty) return const [];
    final timer = Timer.periodic(pollEvery, (_) => refresh());
    ref.onDispose(timer.cancel);
    Future.microtask(refresh);
    return const [];
  }

  Future<void> refresh() async {
    try {
      final fresh = await ref.read(notificationsRepositoryProvider).fetchRecent();
      if (fresh == null || !ref.mounted) return;
      state = fresh;
    } catch (_) {}
  }

  Future<void> markAllRead() async {
    final unread = state.where((n) => n.isUnread).map((n) => n.id).toList();
    if (unread.isEmpty) return;
    final now = DateTime.now();
    state = [for (final n in state) n.isUnread ? n.markRead(now) : n];
    await ref.read(notificationsRepositoryProvider).markRead(unread);
  }
}

final notificationsProvider =
    NotifierProvider<NotificationsNotifier, List<AppNotification>>(
  NotificationsNotifier.new,
);

final unreadNotificationCountProvider = Provider<int>(
  (ref) => ref.watch(notificationsProvider).where((n) => n.isUnread).length,
);
