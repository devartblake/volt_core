import '../../auth/domain/user_role.dart';

/// The four kinds of record that have an owner (see docs/record_ownership.md).
enum RecordType {
  inspection('inspection'),
  maintenance('maintenance'),
  workOrder('work_order'),
  scheduleTask('schedule_task');

  const RecordType(this.wire);

  /// Value stored in `public.record_shares.record_type`.
  final String wire;

  static RecordType? fromWire(String? v) {
    for (final t in values) {
      if (t.wire == v) return t;
    }
    return null;
  }

  /// Plain-language name for messages.
  String get label => switch (this) {
        RecordType.inspection => 'inspection',
        RecordType.maintenance => 'maintenance job',
        RecordType.workOrder => 'job',
        RecordType.scheduleTask => 'task',
      };
}

/// Key used to look a record up in the share cache.
String recordKey(RecordType type, String recordId) =>
    '${type.wire}:${recordId.toLowerCase()}';

const String kViewOnlyTitle = 'View only';

/// "View only. Created by Sam. Ask them or an admin to share it with you."
String viewOnlyMessage({String? creatorName}) {
  final name = (creatorName ?? '').trim();
  final by = name.isEmpty ? 'someone else' : name;
  return 'View only. Created by $by. Ask them or an admin to share it with you.';
}

const String kShareOfflineMessage = 'Connect to the internet to share this.';
const String kNoOwnerMessage = 'No owner recorded';

/// Whether the signed-in user may change one record.
///
/// Mirrors `public.can_edit_record()` in the database, computed offline from
/// what the device knows. True when ANY of:
///   * not signed in (no [userId]); the router already refuses such a session
///   * the user is an admin
///   * the user created it ([createdBy] == [userId])
///   * it has no recorded creator (legacy record, still editable by anyone who
///     could edit it before)
///   * the record was shared with the user ([sharedWith])
///   * [assignedTo] is the user (work orders and schedule tasks only; the
///     caller passes null for the other types)
///
/// This is only the OWNERSHIP gate. Role and permission rules (apprentices
/// cannot sign off or delete, per-person overrides) stay separate and must
/// also pass.
bool canEditRecord({
  required String? userId,
  required UserRole? role,
  required String? createdBy,
  Set<String> sharedWith = const {},
  String? assignedTo,
}) {
  final me = (userId ?? '').trim().toLowerCase();
  if (me.isEmpty) return true;
  if (role == UserRole.admin) return true;
  final owner = (createdBy ?? '').trim().toLowerCase();
  if (owner.isEmpty || owner == me) return true;
  if (sharedWith.any((u) => u.toLowerCase() == me)) return true;
  final assignee = (assignedTo ?? '').trim().toLowerCase();
  return assignee.isNotEmpty && assignee == me;
}

/// True when the record has no recorded owner (legacy).
bool isLegacyUnowned(String? createdBy) => (createdBy ?? '').trim().isEmpty;

/// Whether the user may share the record or see "Share access": the creator or
/// an admin. A legacy record can only be shared by an admin.
bool canManageShares({
  required String? userId,
  required UserRole? role,
  required String? createdBy,
}) {
  final me = (userId ?? '').trim().toLowerCase();
  if (me.isEmpty) return false;
  if (role == UserRole.admin) return true;
  return (createdBy ?? '').trim().toLowerCase() == me;
}
