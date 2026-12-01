import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:voltcore/core/services/sync/permission_denied.dart';
import 'package:voltcore/core/services/sync/sync_drainer.dart';
import 'package:voltcore/core/services/sync/sync_operation.dart';
import 'package:voltcore/core/services/sync/sync_queue.dart';
import 'package:voltcore/modules/auth/domain/usecases/login_usecase.dart';
import 'package:voltcore/modules/auth/domain/usecases/logout_usecase.dart';
import 'package:voltcore/modules/auth/domain/user_role.dart';
import 'package:voltcore/modules/auth/presenter/controllers/auth_controller.dart';
import 'package:voltcore/modules/auth/presenter/sign_off_access.dart';
import 'package:voltcore/modules/auth/state/auth_state.dart';
import 'package:voltcore/modules/inspections/domain/entities/inspection_entity.dart';
import 'package:voltcore/modules/inspections/infra/datasources/inspection_remote_datasource.dart';
import 'package:voltcore/modules/maintenance/infra/mappers/maintenance_supabase_mapper.dart';
import 'package:voltcore/modules/maintenance/infra/models/maintenance_record.dart';
import 'package:voltcore/modules/permissions/domain/record_access.dart';
import 'package:voltcore/modules/permissions/presenter/record_access_providers.dart';
import 'package:voltcore/modules/schedule/domain/entities/task_schedule_entity.dart';
import 'package:voltcore/modules/schedule/infra/mappers/schedule_supabase_mapper.dart';
import 'package:voltcore/modules/schedule/infra/models/schedule_model.dart';
import 'package:voltcore/modules/work_orders/domain/entities/work_order_entity.dart';
import 'package:voltcore/modules/work_orders/infra/mappers/work_order_supabase_mapper.dart';

class _FakeLogin extends Fake implements LoginUseCase {}

class _FakeLogout extends Fake implements LogoutUseCase {}

ProviderContainer _container(UserRole role, String userId,
    {Map<String, Set<String>> shares = const {}}) {
  final c = ProviderContainer(overrides: [
    authStateProvider.overrideWith((ref) {
      final ctl = AuthController(ref, _FakeLogin(), _FakeLogout());
      ctl.state = AuthState(
        isAuthenticated: true,
        currentRole: role,
        userId: userId,
        displayName: 'Test',
        grantedRoles: {role},
      );
      return ctl;
    }),
    recordAccessProvider.overrideWith((ref) {
      final auth = ref.watch(authStateProvider);
      return RecordAccess(
          userId: auth.userId, role: auth.currentRole, shares: shares);
    }),
  ]);
  addTearDown(c.dispose);
  return c;
}

class _MemoryStore implements SyncQueueStore {
  final Map<String, SyncOperation> ops = {};
  void add(String table, int i) {
    final op = SyncOperation(
      id: '$table-$i',
      type: SyncOpType.upsert,
      entityId: '$table/$i',
      payload: {'table': table, 'row': {'id': '$i'}},
      createdAt: DateTime(2026, 1, 1).add(Duration(seconds: i)),
    );
    ops[op.id] = op;
  }

  @override
  Future<List<SyncOperation>> all() async => ops.values.toList()
    ..sort((a, b) => a.createdAt.compareTo(b.createdAt));

  @override
  Future<void> save(SyncOperation op) async => ops[op.id] = op;

  @override
  Future<void> remove(String opId) async => ops.remove(opId);
}

void main() {
  group('canEditRecord (pure)', () {
    test('owner can edit', () {
      expect(
          canEditRecord(userId: 'a', role: UserRole.tech, createdBy: 'a'),
          isTrue);
    });
    test('another member cannot', () {
      expect(
          canEditRecord(userId: 'b', role: UserRole.tech, createdBy: 'a'),
          isFalse);
    });
    test('supervisor and dispatcher get no role privilege', () {
      for (final r in [UserRole.supervisor, UserRole.dispatcher]) {
        expect(canEditRecord(userId: 'b', role: r, createdBy: 'a'), isFalse,
            reason: r.name);
      }
    });
    test('admin always can', () {
      expect(
          canEditRecord(userId: 'b', role: UserRole.admin, createdBy: 'a'),
          isTrue);
    });
    test('legacy record (no owner) stays editable', () {
      expect(canEditRecord(userId: 'b', role: UserRole.tech, createdBy: null),
          isTrue);
      expect(canEditRecord(userId: 'b', role: UserRole.tech, createdBy: ''),
          isTrue);
    });
    test('shared user can', () {
      expect(
          canEditRecord(
              userId: 'b',
              role: UserRole.tech,
              createdBy: 'a',
              sharedWith: {'b'}),
          isTrue);
      expect(
          canEditRecord(
              userId: 'b',
              role: UserRole.tech,
              createdBy: 'a',
              sharedWith: {'c'}),
          isFalse);
    });
    test('assignee can', () {
      expect(
          canEditRecord(
              userId: 'b',
              role: UserRole.tech,
              createdBy: 'a',
              assignedTo: 'b'),
          isTrue);
    });
    test('ids compare ignoring case; no user id means not signed in', () {
      expect(canEditRecord(userId: 'AB', role: UserRole.tech, createdBy: 'ab'),
          isTrue);
      expect(canEditRecord(userId: null, role: null, createdBy: 'a'), isTrue);
    });
    test('only creator or admin can share; a legacy record only admin', () {
      expect(
          canManageShares(userId: 'a', role: UserRole.tech, createdBy: 'a'),
          isTrue);
      expect(
          canManageShares(userId: 'b', role: UserRole.tech, createdBy: 'a'),
          isFalse);
      expect(
          canManageShares(userId: 'b', role: UserRole.admin, createdBy: 'a'),
          isTrue);
      expect(
          canManageShares(userId: 'b', role: UserRole.tech, createdBy: null),
          isFalse);
      expect(
          canManageShares(userId: 'b', role: UserRole.admin, createdBy: null),
          isTrue);
    });
    test('banner wording', () {
      expect(viewOnlyMessage(creatorName: 'Sam'),
          'View only. Created by Sam. Ask them or an admin to share it with you.');
      expect(viewOnlyMessage(), contains('someone else'));
    });
  });

  group('RecordAccess provider', () {
    test('assignee rule applies to work orders and tasks only', () {
      final c = _container(UserRole.tech, 'b');
      final access = c.read(recordAccessProvider);
      expect(
          access.canEdit(RecordType.workOrder, 'w1',
              createdBy: 'a', assignedTo: 'b'),
          isTrue);
      expect(
          access.canEdit(RecordType.scheduleTask, 't1',
              createdBy: 'a', assignedTo: 'b'),
          isTrue);
      expect(
          access.canEdit(RecordType.inspection, 'i1',
              createdBy: 'a', assignedTo: 'b'),
          isFalse);
      expect(
          access.canEdit(RecordType.maintenance, 'm1',
              createdBy: 'a', assignedTo: 'b'),
          isFalse);
    });

    test('shares are per record and per type', () {
      final c = _container(UserRole.tech, 'b', shares: {
        recordKey(RecordType.inspection, 'i1'): {'b'},
      });
      final access = c.read(recordAccessProvider);
      expect(access.canEdit(RecordType.inspection, 'i1', createdBy: 'a'),
          isTrue);
      expect(access.canEdit(RecordType.inspection, 'i2', createdBy: 'a'),
          isFalse);
      expect(access.canEdit(RecordType.maintenance, 'i1', createdBy: 'a'),
          isFalse);
    });

    test('an apprentice who may edit still cannot sign off', () {
      final c = _container(UserRole.apprentice, 'a');
      expect(
          c
              .read(recordAccessProvider)
              .canEdit(RecordType.inspection, 'i1', createdBy: 'a'),
          isTrue);
      expect(c.read(canSignOffProvider), isFalse);
    });
  });

  group('createdBy in the models', () {
    test('inspection json carries created_by only when known', () {
      final withOwner = InspectionEntity.newDraft().copyWith(createdByUserId: 'u1');
      expect(InspectionRemoteDatasource.toSupabaseJson(withOwner)['created_by'],
          'u1');
      final legacy = InspectionEntity.newDraft().copyWith(createdByUserId: '');
      expect(
          InspectionRemoteDatasource.toSupabaseJson(legacy)
              .containsKey('created_by'),
          isFalse);
    });

    test('maintenance job row and restore round trip', () {
      final r = MaintenanceRecord(id: 'm1', createdByUserId: 'u1');
      expect(maintenanceJobRow(r)['created_by'], 'u1');
      final legacy = MaintenanceRecord(id: 'm2');
      expect(maintenanceJobRow(legacy).containsKey('created_by'), isFalse);
      final back = maintenanceRecordFromSupabaseRows(
        job: {'id': 'm1', 'created_by': 'u1'},
      );
      expect(back.createdByUserId, 'u1');
      expect(
          maintenanceRecordFromSupabaseRows(job: {'id': 'm2'}).createdByUserId,
          isNull);
    });

    test('work order mapper round trip, with and without', () {
      final base = WorkOrderEntity(
        id: 'w1',
        tenantId: 't',
        title: 'x',
        status: WorkOrderStatus.draft,
        priority: WorkOrderPriority.normal,
        createdAt: DateTime.utc(2026),
        updatedAt: DateTime.utc(2026),
        createdByUserId: 'u1',
      );
      final json = workOrderToSupabaseJson(base);
      expect(json['created_by'], 'u1');
      expect(workOrderFromSupabaseJson({...json}).createdByUserId, 'u1');
      expect(
          workOrderFromSupabaseJson({'id': 'w2', 'title': 'x'}).createdByUserId,
          isNull);
      expect(base.copyWith(title: 'y').createdByUserId, 'u1');
      expect(base.withOwner('u2').createdByUserId, 'u2');
      expect(base.withOwner('').createdByUserId, 'u1');
    });

    test('schedule task mapper and model round trip', () {
      final t = TaskScheduleEntity(
        id: 's1',
        scheduledAt: DateTime.utc(2026),
        scheduledDate: DateTime.utc(2026),
        createdAt: DateTime.utc(2026),
        updatedAt: DateTime.utc(2026),
        title: 'T',
        sourceType: 'manual',
        tenantId: '11111111-1111-1111-1111-111111111111',
        createdByUserId: 'u1',
      );
      expect(scheduleTaskToSupabaseJson(t)['created_by'], 'u1');
      final model = ScheduleTaskModel.fromEntity(t);
      expect(model.toJson()['created_by'], 'u1');
      expect(ScheduleTaskModel.fromJson(model.toJson()).createdByUserId, 'u1');
      final legacy = t.copyWith(); // keeps owner; build a legacy one directly
      expect(legacy.createdByUserId, 'u1');
      final json = ScheduleTaskModel.fromEntity(TaskScheduleEntity(
        id: 's2',
        scheduledAt: DateTime.utc(2026),
        scheduledDate: DateTime.utc(2026),
        createdAt: DateTime.utc(2026),
        updatedAt: DateTime.utc(2026),
        title: 'T',
        sourceType: 'manual',
      )).toJson();
      expect(json.containsKey('created_by'), isFalse);
      expect(ScheduleTaskModel.fromJson(json).createdByUserId, isNull);
    });
  });

  group('sync: refused edit (no edit access)', () {
    test('is failed at once, with a plain message, and does not block others',
        () async {
      final store = _MemoryStore()
        ..add('inspections', 1)
        ..add('parts_catalog', 2)
        ..add('work_orders', 3);
      final denied = <String>[];
      final sent = <String>[];
      final d = SyncDrainer(
        store: store,
        gap: Duration.zero,
        onPermissionDenied: (op) => denied.add(op.entityId),
        dispatch: (op) async {
          if (op.entityId == 'inspections/1') {
            throw Exception(
                'PostgrestException(message: new row violates row-level security policy, code: 42501)');
          }
          sent.add(op.id);
        },
      );
      final r = await d.run();
      expect(sent, ['parts_catalog-2', 'work_orders-3']);
      expect(r.failed, 1);
      expect(denied, ['inspections/1']);
      final op = store.ops['inspections-1']!;
      expect(op.status, SyncOpStatus.failed);
      expect(op.lastError, kNoEditAccessMessage);
      expect(isNoEditAccessFailure(op), isTrue);
      expect(kNoEditAccessMessage,
          'Not saved: you no longer have edit access to this record');

      // A second run does not retry it.
      var tried = 0;
      final d2 = SyncDrainer(
        store: store,
        gap: Duration.zero,
        dispatch: (op) async => tried++,
      );
      await d2.run();
      expect(tried, 0);
      expect(store.ops.containsKey('inspections-1'), isTrue);
    });

    test('a permission error on a non-owned table keeps the normal retry', () async {
      final store = _MemoryStore()..add('parts_catalog', 1);
      final d = SyncDrainer(
        store: store,
        gap: Duration.zero,
        dispatch: (op) async => throw Exception('42501'),
      );
      await d.run();
      final op = store.ops['parts_catalog-1']!;
      expect(op.attempts, 1);
      expect(op.status, SyncOpStatus.pending);
    });
  });
}
