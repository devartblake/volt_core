import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../../../core/services/sync/sync_context.dart';
import '../domain/app_notification.dart';

abstract class NotificationsRepository {
  /// The newest messages for the signed-in user, or null when they cannot be
  /// read (offline, not signed in, migration not run). Never throws.
  Future<List<AppNotification>?> fetchRecent();

  /// Marks messages read. Failures are ignored; the next refresh corrects it.
  Future<void> markRead(Iterable<String> ids);
}

class SupabaseNotificationsRepository implements NotificationsRepository {
  const SupabaseNotificationsRepository();

  static const String table = 'user_notifications';

  SupabaseClient get _client => Supabase.instance.client;

  @override
  Future<List<AppNotification>?> fetchRecent() async {
    try {
      final userId = SyncContext.userId;
      if (userId == null || userId.isEmpty) return null;
      final rows = await _client
          .from(table)
          .select('id,kind,title,body,record_type,record_id,created_at,read_at')
          .eq('user_id', userId)
          .order('created_at', ascending: false)
          .limit(50)
          .timeout(const Duration(seconds: 10));
      final out = <AppNotification>[];
      for (final r in rows) {
        final n = AppNotification.fromRow(Map<String, dynamic>.from(r as Map));
        if (n != null) out.add(n);
      }
      return out;
    } catch (_) {
      return null;
    }
  }

  @override
  Future<void> markRead(Iterable<String> ids) async {
    final list = ids.toList();
    if (list.isEmpty) return;
    try {
      await _client
          .from(table)
          .update({'read_at': DateTime.now().toUtc().toIso8601String()})
          .inFilter('id', list)
          .timeout(const Duration(seconds: 10));
    } catch (_) {}
  }
}

final notificationsRepositoryProvider = Provider<NotificationsRepository>(
  (ref) => const SupabaseNotificationsRepository(),
);
