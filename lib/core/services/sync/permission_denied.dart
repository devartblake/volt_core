import 'sync_operation.dart';

/// Shown in the sync centre when the server refuses an edit because the user
/// no longer has edit access to that record (see docs/record_ownership.md).
const String kNoEditAccessMessage =
    'Not saved: you no longer have edit access to this record';

/// Tables whose rows have an owner. A refused write to one of these is a
/// permission decision, not a glitch, so retrying cannot help.
const Set<String> kOwnedRecordTables = {
  'inspections',
  'maintenance_jobs',
  'maintenance_records',
  'maintenance_parts_used',
  'maintenance_attachments',
  'nameplate_data',
  'test_intervals',
  'job_material_lines',
  'work_orders',
  'schedule_tasks',
};

/// True when [error] is the database refusing the write for lack of permission
/// (Postgres 42501 / row-level security).
bool isPermissionDeniedError(Object error) {
  final text = error.toString().toLowerCase();
  return text.contains('42501') ||
      text.contains('row-level security') ||
      text.contains('row level security');
}

/// True when [op] changes a row of an owned-record table.
bool isOwnedRecordWrite(SyncOperation op) {
  if (op.type != SyncOpType.upsert &&
      op.type != SyncOpType.insert &&
      op.type != SyncOpType.delete) {
    return false;
  }
  final t = op.payload['table'];
  return t is String && kOwnedRecordTables.contains(t);
}

/// True for a failed op that was refused for lack of edit access.
bool isNoEditAccessFailure(SyncOperation op) =>
    op.status == SyncOpStatus.failed && op.lastError == kNoEditAccessMessage;
