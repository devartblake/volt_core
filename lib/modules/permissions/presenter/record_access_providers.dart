import 'package:flutter/foundation.dart' show debugPrint;
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/services/sync/sync_context.dart';
import '../../auth/domain/user_role.dart';
import '../../auth/presenter/controllers/auth_controller.dart';
import '../../inventory/presenter/movement_providers.dart';
import '../domain/record_access.dart';
import '../infra/record_shares_repository.dart';

/// Who each record is shared with: record key -> user ids.
///
/// Starts from the on-device cache (so it works offline), then asks the server
/// once the user is known, and again whenever [refresh] is called (on opening a
/// record, after sharing). A failed refresh keeps what is cached.
class RecordSharesNotifier extends Notifier<Map<String, Set<String>>> {
  String? _scope;

  @override
  Map<String, Set<String>> build() {
    final userId = ref.watch(authStateProvider.select((a) => a.userId));
    if (userId == null || userId.isEmpty) {
      _scope = null;
      return const {};
    }
    _scope = '${SyncContext.tenantId ?? 'none'}:$userId';
    final cached = ref.read(recordSharesCacheProvider).load(_scope!);
    Future.microtask(refresh);
    return _group(cached);
  }

  static Map<String, Set<String>> _group(Iterable<RecordShare> shares) {
    final out = <String, Set<String>>{};
    for (final s in shares) {
      out.putIfAbsent(s.key, () => <String>{}).add(s.userId);
    }
    return out;
  }

  /// Re-reads every share from the server. Offline or failing, it leaves the
  /// current value alone.
  Future<void> refresh() async {
    final scope = _scope;
    if (scope == null) return;
    try {
      final fresh = await ref.read(recordSharesRepositoryProvider).fetchAll();
      if (fresh == null || !ref.mounted || _scope != scope) return;
      state = _group(fresh);
      await ref.read(recordSharesCacheProvider).save(scope, fresh);
    } catch (e) {
      debugPrint('record shares refresh failed: ${e.runtimeType}');
    }
  }

  /// Share [recordId] with [userId] (online only; throws when offline) and
  /// update the local view straight away.
  Future<void> share(RecordType type, String recordId, String userId) async {
    await ref.read(recordSharesRepositoryProvider).add(type, recordId, userId);
    final key = recordKey(type, recordId);
    state = {
      ...state,
      key: {...(state[key] ?? const <String>{}), userId},
    };
    await _persist();
  }

  Future<void> unshare(RecordType type, String recordId, String userId) async {
    await ref
        .read(recordSharesRepositoryProvider)
        .remove(type, recordId, userId);
    final key = recordKey(type, recordId);
    final next = {...(state[key] ?? const <String>{})}..remove(userId);
    state = {...state, key: next};
    await _persist();
  }

  Future<void> _persist() async {
    final scope = _scope;
    if (scope == null) return;
    final list = <RecordShare>[];
    state.forEach((key, users) {
      final i = key.indexOf(':');
      final type = RecordType.fromWire(key.substring(0, i));
      if (type == null) return;
      for (final u in users) {
        list.add(RecordShare(type, key.substring(i + 1), u));
      }
    });
    await ref.read(recordSharesCacheProvider).save(scope, list);
  }
}

final recordSharesProvider =
    NotifierProvider<RecordSharesNotifier, Map<String, Set<String>>>(
  RecordSharesNotifier.new,
);

/// What the signed-in user may do with records, judged offline.
class RecordAccess {
  const RecordAccess({
    required this.userId,
    required this.role,
    this.shares = const {},
  });

  final String? userId;
  final UserRole? role;
  final Map<String, Set<String>> shares;

  bool get isAdmin => role == UserRole.admin;

  Set<String> sharedWith(RecordType type, String recordId) =>
      shares[recordKey(type, recordId)] ?? const <String>{};

  /// Ownership gate only; role and permission rules (apprentice sign-off,
  /// overrides) are separate and must also pass.
  bool canEdit(
    RecordType type,
    String recordId, {
    required String? createdBy,
    String? assignedTo,
  }) =>
      canEditRecord(
        userId: userId,
        role: role,
        createdBy: createdBy,
        sharedWith: sharedWith(type, recordId),
        assignedTo: (type == RecordType.workOrder ||
                type == RecordType.scheduleTask)
            ? assignedTo
            : null,
      );

  /// Whether the user may change who does a schedule task and when it is
  /// done: anyone who can edit it, plus every supervisor (the creator is told).
  /// Mirrors `public.can_reschedule_task()`.
  bool canReschedule(
    String taskId, {
    required String? createdBy,
    String? assignedTo,
  }) =>
      role == UserRole.supervisor ||
      canEdit(
        RecordType.scheduleTask,
        taskId,
        createdBy: createdBy,
        assignedTo: assignedTo,
      );

  bool canShare({required String? createdBy}) =>
      canManageShares(userId: userId, role: role, createdBy: createdBy);
}

final recordAccessProvider = Provider<RecordAccess>((ref) {
  final auth = ref.watch(authStateProvider);
  final shares = ref.watch(recordSharesProvider);
  return RecordAccess(
    userId: auth.userId,
    role: auth.currentRole,
    shares: shares,
  );
});

/// User id -> display name for the company. Prefers the narrow
/// `company_member_names()` call (works for every role); falls back to the
/// member list (names only for admins). Empty when neither can be read.
final recordMemberNamesProvider =
    FutureProvider.autoDispose<Map<String, String>>((ref) async {
  final narrow = await ref.read(recordSharesRepositoryProvider).memberNames();
  if (narrow != null && narrow.isNotEmpty) return narrow;
  try {
    return await ref.watch(memberNamesProvider.future);
  } catch (_) {
    return const {};
  }
});

/// "Sam" for a user id, or a gentle fallback.
String nameFor(Map<String, String> names, String? userId) {
  final id = (userId ?? '').trim();
  if (id.isEmpty) return '';
  return names[id] ?? '';
}
