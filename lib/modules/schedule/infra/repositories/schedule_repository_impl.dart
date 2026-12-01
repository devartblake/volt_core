import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:hive/hive.dart';

import '../../../../core/services/notifications/notification_service.dart';
import '../../../../core/services/sync/sync_context.dart';
import '../../../../core/services/sync/sync_service.dart';
import '../../domain/entities/task_schedule_entity.dart';
import '../../external/datasources/schedule_remote_datasource.dart'
    show scheduleRemoteDatasourceProvider;
import '../datasources/schedule_remote_datasource.dart';
import '../datasources/scheduled_tasks_box.dart';
import '../mappers/schedule_supabase_mapper.dart';
import '../models/schedule_task.dart';
import 'schedule_repository.dart';

class ScheduleRepositoryImpl implements ScheduleRepository {
  /// Only set when a box is injected (tests). Otherwise resolved per use: a
  /// box captured at construction is dead after HiveService.reset closes and
  /// reopens everything, and this repository outlives that.
  final Box<ScheduledTask>? _injectedBox;

  Box<ScheduledTask> get _box => _injectedBox ?? ScheduledTasksBox.box;

  /// Optional cloud source. When provided, [loadSchedule] merges server rows
  /// into the local box so tasks created on another device show up here.
  final ScheduleRemoteDatasource? _remote;

  /// Session-local tombstones for tasks deleted on this device.
  ///
  /// A Supabase list request can already be in flight when a task is deleted.
  /// Without this guard, that stale response sees the local row missing and
  /// hydrates it straight back into Hive. Keep the tombstone until an explicit
  /// save recreates the same id, so every schedule projection remains deleted
  /// even when a pre-delete GET completes after the DELETE.
  final Set<String> _deletedTaskIds = <String>{};

  static const Duration _remoteTimeout = Duration(seconds: 8);
  static const Duration _remoteBackoff = Duration(seconds: 60);

  /// Earliest time to try the cloud again after a failed pull. Without this,
  /// an offline device waited on every dashboard load for the request to fail.
  DateTime? _remoteRetryAt;

  ScheduleRepositoryImpl({
    Box<ScheduledTask>? box,
    ScheduleRemoteDatasource? remote,
  }) : _injectedBox = box,
       _remote = remote;

  // ---------------------------
  // Mapping
  // ---------------------------

  TaskScheduleEntity _toEntity(ScheduledTask m) {
    return TaskScheduleEntity(
      id: m.id,
      tenantId: m.tenantId,
      title: m.title,
      scheduledDate: m.scheduledDate,
      scheduledAt: m.scheduledAt,
      status: m.status,
      sourceType: m.sourceType,
      sourceId: m.sourceId,
      assignedToUserId: m.assignedToUserId,
      siteCode: m.siteCode,
      siteGrade: m.siteGrade,
      address: m.address,
      description: m.description,
      inspectionId: m.inspectionId,
      notes: m.notes,
      createdAt: m.createdAt,
      updatedAt: m.updatedAt,
      createdByUserId: m.createdByUserId,
    );
  }

  ScheduledTask _toModel(TaskScheduleEntity e) {
    return ScheduledTask(
      id: e.id,
      tenantId: e.tenantId,
      title: e.title,
      scheduledAt: e.scheduledAt,
      scheduledDate: e.scheduledDate,
      status: e.status,
      sourceType: e.sourceType,
      sourceId: e.sourceId,
      assignedToUserId: e.assignedToUserId,
      siteCode: e.siteCode,
      siteGrade: e.siteGrade,
      address: e.address,
      description: e.description,
      inspectionId: e.inspectionId,
      notes: e.notes,
      createdAt: e.createdAt,
      updatedAt: e.updatedAt,
      createdByUserId: e.createdByUserId,
    );
  }

  // ---------------------------
  // Repository
  // ---------------------------

  /// Queue a cloud upsert for [task]. Offline-first: the local save has already
  /// happened, so this only records intent — [SyncService] pushes it to Supabase
  /// when connectivity allows and never blocks the caller.
  Future<void> _queueUpsert(TaskScheduleEntity task, {bool isNew = true}) {
    if (!hasValidScheduleTaskTenant(task)) {
      if (kDebugMode) {
        debugPrint(
          '[Schedule] Skipped cloud sync: no valid tenant is available for '
          'task ${task.id}.',
        );
      }
      return Future.value();
    }

    return SyncService.instance.enqueueUpsert(
      table: kScheduleTasksTable,
      id: task.id,
      payload: scheduleTaskToSupabaseJson(
        task,
        defaultAssigneeToCurrentUser: isNew,
      ),
    );
  }

  /// Pull server-side tasks into the local box so work scheduled on another
  /// device appears here. Best-effort: any failure leaves local data untouched.
  ///
  /// Local wins on conflict — a row still waiting in the sync queue must not be
  /// overwritten by the older server copy it is about to replace. Locally
  /// deleted ids also win so an in-flight pre-delete response cannot resurrect
  /// the task after its Hive row has been removed.
  Future<void> _hydrateFromRemote({DateTime? from, DateTime? to}) async {
    final remote = _remote;
    if (remote == null) return;

    final retryAt = _remoteRetryAt;
    if (retryAt != null && DateTime.now().isBefore(retryAt)) return;

    try {
      final remoteTasks =
          await remote.list(from: from, to: to).timeout(_remoteTimeout);
      _remoteRetryAt = null;
      final denied = await SyncService.instance.noEditAccessKeys();
      for (final task in remoteTasks) {
        if (_deletedTaskIds.contains(task.id)) continue;

        final local = _box.get(task.id);
        if (local == null ||
            task.updatedAt.isAfter(local.updatedAt) ||
            denied.contains('$kScheduleTasksTable/${task.id}')) {
          // Also when the server refused our edit (no edit access): take the
          // server's version so no phantom edit is left behind.
          await _box.put(task.id, _toModel(task));
        } else if ((local.createdByUserId ?? '').isEmpty &&
            (task.createdByUserId ?? '').isNotEmpty) {
          // An admin gave a legacy task an owner (the row's updated_at does not
          // move); take the owner without touching the local edit.
          await _box.put(
            task.id,
            local.copyWith(createdByUserId: task.createdByUserId),
          );
        }
      }
    } catch (e) {
      _remoteRetryAt = DateTime.now().add(_remoteBackoff);
      if (kDebugMode) {
        debugPrint('[Schedule] remote hydrate failed (using local only): $e');
      }
    }
  }

  @override
  Future<List<TaskScheduleEntity>> loadSchedule({
    required DateTime? from,
    required DateTime? to,
  }) async {
    await _hydrateFromRemote(from: from, to: to);

    final items = _box.values.where((m) {
      if (_deletedTaskIds.contains(m.id)) return false;
      if (from != null && m.scheduledAt.isBefore(from)) return false;
      if (to != null && m.scheduledAt.isAfter(to)) return false;
      return true;
    }).toList()..sort((a, b) => a.scheduledAt.compareTo(b.scheduledAt));

    return items.map(_toEntity).toList(growable: false);
  }

  @override
  Future<TaskScheduleEntity> saveTask(TaskScheduleEntity task) async {
    // An explicit save is the only operation that may intentionally recreate a
    // previously deleted id during this repository session.
    _deletedTaskIds.remove(task.id);

    final isNew = _box.get(task.id) == null;
    // A brand-new task is owned by whoever creates it; an edit never changes
    // the owner (the database enforces the same).
    final updated = task.copyWith(
      updatedAt: DateTime.now(),
      createdByUserId: (isNew && (task.createdByUserId ?? '').isEmpty)
          ? SyncContext.userId
          : task.createdByUserId,
    );
    await _box.put(updated.id, _toModel(updated));
    await _queueUpsert(updated, isNew: isNew);

    // Keep the local reminder in sync with the task's state.
    final isActive =
        updated.status == 'scheduled' || updated.status == 'overdue';
    if (isActive) {
      await NotificationService.instance.scheduleTaskReminder(
        taskId: updated.id,
        title: 'Upcoming: ${updated.title}',
        body: updated.address.isNotEmpty
            ? '${updated.sourceType} at ${updated.address}'
            : 'Scheduled ${updated.sourceType}',
        scheduledAt: updated.scheduledAt,
      );
    } else {
      // completed / cancelled → drop the reminder
      await NotificationService.instance.cancelTaskReminder(updated.id);
    }

    return updated;
  }

  @override
  Future<void> deleteTask(String id) async {
    // Tombstone before the first await. A remote list that resolves while the
    // delete is running must never be allowed to put this row back into Hive.
    _deletedTaskIds.add(id);
    await _box.delete(id);
    await SyncService.instance.enqueueDelete(
      table: kScheduleTasksTable,
      id: id,
    );
    await NotificationService.instance.cancelTaskReminder(id);
  }

  @override
  Future<TaskScheduleEntity?> getById(String id) async {
    if (_deletedTaskIds.contains(id)) return null;
    final m = _box.get(id);
    if (m == null) return null;
    return _toEntity(m);
  }

  @override
  Future<TaskScheduleEntity> create(TaskScheduleEntity task) => saveTask(task);

  @override
  Future<TaskScheduleEntity> update(TaskScheduleEntity task) => saveTask(task);

  @override
  Future<TaskScheduleEntity> upsert(TaskScheduleEntity task) => saveTask(task);
}

/// Provider used by your controller/use-cases.
///
/// Wired to the Supabase datasource so schedule changes reach the cloud and
/// remote tasks are pulled in on load.
final scheduleRepositoryProvider = Provider<ScheduleRepository>((ref) {
  return ScheduleRepositoryImpl(
    remote: ref.watch(scheduleRemoteDatasourceProvider),
  );
});
