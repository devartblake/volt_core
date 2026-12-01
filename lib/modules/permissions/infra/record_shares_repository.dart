import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../../../core/services/connectivity/connectivity_service.dart';
import '../../../core/services/settings/app_preferences_service.dart';
import '../../../core/services/sync/sync_context.dart';
import '../domain/record_access.dart';

/// One person a record has been shared with.
class RecordShare {
  const RecordShare(this.type, this.recordId, this.userId);

  final RecordType type;
  final String recordId;
  final String userId;

  String get key => recordKey(type, recordId);

  String encode() => '${type.wire}|${recordId.toLowerCase()}|$userId';

  static RecordShare? decode(Object? raw) {
    if (raw is! String) return null;
    final parts = raw.split('|');
    if (parts.length != 3) return null;
    final type = RecordType.fromWire(parts[0]);
    if (type == null || parts[1].isEmpty || parts[2].isEmpty) return null;
    return RecordShare(type, parts[1], parts[2]);
  }

  @override
  bool operator ==(Object other) =>
      other is RecordShare &&
      other.type == type &&
      other.recordId.toLowerCase() == recordId.toLowerCase() &&
      other.userId == userId;

  @override
  int get hashCode => Object.hash(type, recordId.toLowerCase(), userId);
}

/// Thrown by write calls when the device is offline.
class SharesOfflineException implements Exception {
  const SharesOfflineException();

  @override
  String toString() => kShareOfflineMessage;
}

/// Reads and writes `public.record_shares` and the owner call.
abstract class RecordSharesRepository {
  /// Every share in the company, or null when it cannot be read (offline, not
  /// signed in, migration not run). Never throws.
  Future<List<RecordShare>?> fetchAll();

  /// User id -> display name for the company's members, or null when it cannot
  /// be read. Never throws.
  Future<Map<String, String>?> memberNames();

  /// Online only. A person already shared with counts as success.
  Future<void> add(RecordType type, String recordId, String userId);

  /// Online only.
  Future<void> remove(RecordType type, String recordId, String userId);

  /// Admin only, online only: give a record with no owner an owner.
  Future<void> setOwner(RecordType type, String recordId, String userId);
}

class SupabaseRecordSharesRepository implements RecordSharesRepository {
  const SupabaseRecordSharesRepository();

  static const String table = 'record_shares';

  SupabaseClient get _client => Supabase.instance.client;

  Future<String> _tenantOnline() async {
    if (!await ConnectivityService.instance.isOnline()) {
      throw const SharesOfflineException();
    }
    final tenantId = SyncContext.tenantId;
    if (tenantId == null || tenantId.isEmpty) {
      throw StateError('No active tenant is configured.');
    }
    return tenantId;
  }

  @override
  Future<List<RecordShare>?> fetchAll() async {
    try {
      final tenantId = SyncContext.tenantId;
      if (tenantId == null || SyncContext.userId == null) return null;
      final rows = await _client
          .from(table)
          .select('record_type,record_id,user_id')
          .eq('tenant_id', tenantId)
          .timeout(const Duration(seconds: 10));
      final out = <RecordShare>[];
      for (final r in rows) {
        final m = Map<String, dynamic>.from(r as Map);
        final type = RecordType.fromWire(m['record_type']?.toString());
        final id = m['record_id']?.toString() ?? '';
        final user = m['user_id']?.toString() ?? '';
        if (type != null && id.isNotEmpty && user.isNotEmpty) {
          out.add(RecordShare(type, id, user));
        }
      }
      return out;
    } catch (_) {
      return null;
    }
  }

  @override
  Future<Map<String, String>?> memberNames() async {
    try {
      final rows = await _client
          .rpc('company_member_names')
          .timeout(const Duration(seconds: 10));
      final out = <String, String>{};
      for (final r in rows as List) {
        final m = Map<String, dynamic>.from(r as Map);
        final id = m['user_id']?.toString() ?? '';
        final name = (m['display_name']?.toString() ?? '').trim();
        if (id.isNotEmpty) out[id] = name;
      }
      return out;
    } catch (_) {
      return null;
    }
  }

  @override
  Future<void> add(RecordType type, String recordId, String userId) async {
    final tenantId = await _tenantOnline();
    try {
      await _client.from(table).insert({
        'tenant_id': tenantId,
        'record_type': type.wire,
        'record_id': recordId,
        'user_id': userId,
      });
    } on PostgrestException catch (e) {
      if (e.code != '23505') rethrow; // already shared
    }
  }

  @override
  Future<void> remove(RecordType type, String recordId, String userId) async {
    await _tenantOnline();
    await _client
        .from(table)
        .delete()
        .eq('record_type', type.wire)
        .eq('record_id', recordId)
        .eq('user_id', userId);
  }

  @override
  Future<void> setOwner(RecordType type, String recordId, String userId) async {
    await _tenantOnline();
    await _client.rpc('set_record_owner', params: {
      'p_type': type.wire,
      'p_record_id': recordId,
      'p_user': userId,
    });
  }
}

final recordSharesRepositoryProvider = Provider<RecordSharesRepository>(
  (ref) => const SupabaseRecordSharesRepository(),
);

/// Where the share list is cached for offline use. An interface so tests can
/// supply an in-memory fake.
abstract class RecordSharesCache {
  List<RecordShare> load(String scope);
  Future<void> save(String scope, List<RecordShare> shares);
}

class HiveRecordSharesCache implements RecordSharesCache {
  const HiveRecordSharesCache();

  @override
  List<RecordShare> load(String scope) {
    final raw = AppPreferencesService.instance.recordSharesCache(scope);
    if (raw is! List) return const [];
    return [
      for (final r in raw)
        if (RecordShare.decode(r) case final s?) s,
    ];
  }

  @override
  Future<void> save(String scope, List<RecordShare> shares) =>
      AppPreferencesService.instance.setRecordSharesCache(
        scope,
        [for (final s in shares) s.encode()],
      );
}

final recordSharesCacheProvider = Provider<RecordSharesCache>(
  (ref) => const HiveRecordSharesCache(),
);
