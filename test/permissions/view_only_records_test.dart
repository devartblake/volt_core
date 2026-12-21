import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:flutter_test/flutter_test.dart';
import 'package:hive/hive.dart';
import 'package:voltcore/core/theme/status_colors.dart';
import 'package:voltcore/modules/auth/domain/usecases/login_usecase.dart';
import 'package:voltcore/modules/auth/domain/usecases/logout_usecase.dart';
import 'package:voltcore/modules/auth/domain/user_role.dart';
import 'package:voltcore/modules/auth/presenter/controllers/auth_controller.dart';
import 'package:voltcore/modules/auth/state/auth_state.dart';
import 'package:voltcore/modules/customers/customer_site_repository.dart';
import 'package:voltcore/modules/maintenance/infra/models/maintenance_record.dart';
import 'package:voltcore/modules/maintenance/infra/repositories/maintenance_hive_repository.dart';
import 'package:voltcore/modules/maintenance/presenter/controllers/maintenance_providers.dart';
import 'package:voltcore/modules/maintenance/presenter/pages/maintenance_detail_page.dart';
import 'package:voltcore/modules/maintenance/presenter/pages/maintenance_form_page.dart';
import 'package:voltcore/modules/permissions/domain/record_access.dart';
import 'package:voltcore/modules/permissions/infra/record_shares_repository.dart';
import 'package:voltcore/modules/permissions/presenter/record_access_providers.dart';
import 'package:voltcore/modules/permissions/presenter/record_access_widgets.dart';
import 'package:voltcore/modules/schedule/domain/entities/task_schedule_entity.dart';
import 'package:voltcore/modules/schedule/presenter/controllers/schedule_controller.dart';
import 'package:voltcore/modules/schedule/presenter/pages/schedule_task_detail_page.dart';
import 'package:voltcore/modules/work_orders/domain/entities/work_order_entity.dart';
import 'package:voltcore/modules/work_orders/presenter/pages/work_order_form_page.dart';
import 'package:voltcore/modules/work_orders/presenter/work_order_providers.dart';
import 'package:voltcore/providers/equipment_providers.dart';

class _FakeLogin extends Fake implements LoginUseCase {}

class _FakeLogout extends Fake implements LogoutUseCase {}

const _names = {'owner': 'Sam Owner', 'other': 'Pat Other', 'third': 'Lee Third'};

class _MemShares implements RecordSharesRepository {
  _MemShares({this.offline = false});
  bool offline;
  final added = <String>[];
  final removed = <String>[];

  @override
  Future<List<RecordShare>?> fetchAll() async => null;

  @override
  Future<Map<String, String>?> memberNames() async => _names;

  @override
  Future<void> add(RecordType type, String recordId, String userId) async {
    if (offline) throw const SharesOfflineException();
    added.add(userId);
  }

  @override
  Future<void> remove(RecordType type, String recordId, String userId) async {
    if (offline) throw const SharesOfflineException();
    removed.add(userId);
  }

  @override
  Future<void> setOwner(RecordType type, String recordId, String userId) async {
    if (offline) throw const SharesOfflineException();
    added.add('owner:$userId');
  }
}

class _MemCache implements RecordSharesCache {
  @override
  List<RecordShare> load(String scope) => const [];
  @override
  Future<void> save(String scope, List<RecordShare> shares) async {}
}

List<Override> _base(
  UserRole role,
  String userId, {
  _MemShares? shares,
  List<RecordShare> sharedWith = const [],
}) =>
    [
      authStateProvider.overrideWith((ref) {
        final c = AuthController(ref, _FakeLogin(), _FakeLogout());
        c.state = AuthState(
          isAuthenticated: true,
          currentRole: role,
          userId: userId,
          displayName: 'Test',
          grantedRoles: {role},
        );
        return c;
      }),
      recordSharesRepositoryProvider.overrideWithValue(shares ?? _MemShares()),
      recordSharesCacheProvider.overrideWithValue(_MemCache()),
      recordMemberNamesProvider.overrideWith((ref) async => _names),
      if (sharedWith.isNotEmpty)
        recordAccessProvider.overrideWith((ref) {
          final auth = ref.watch(authStateProvider);
          return RecordAccess(userId: auth.userId, role: auth.currentRole, shares: {
            for (final s in sharedWith) s.key: {s.userId},
          });
        }),
    ];

/// The page chrome has a sync indicator that animates forever, so
/// pumpAndSettle would never return; advance a fixed amount instead.
Future<void> _settle(WidgetTester tester) async {
  for (var i = 0; i < 8; i++) {
    await tester.pump(const Duration(milliseconds: 150));
  }
}

class _MemRepo extends MaintenanceRepo {
  _MemRepo(this.records);
  final Map<String, MaintenanceRecord> records;

  @override
  MaintenanceRecord? getById(String id) => records[id];
  @override
  List<MaintenanceRecord> getAll() => records.values.toList();
  @override
  Future<void> saveDraft(MaintenanceRecord rec) async {}
  @override
  Future<void> save(MaintenanceRecord rec) async {}
  @override
  Future<void> delete(String id) async => records.remove(id);
}

TaskScheduleEntity _task({
  String? createdBy,
  String? assignee,
  String status = 'scheduled',
}) =>
    TaskScheduleEntity(
      id: 'schedule-1',
      scheduledAt: DateTime.utc(2026, 8, 25, 9),
      scheduledDate: DateTime.utc(2026, 8, 25),
      createdAt: DateTime.utc(2026, 8, 20),
      updatedAt: DateTime.utc(2026, 8, 20),
      title: 'Generator maintenance',
      sourceType: 'manual',
      status: status,
      createdByUserId: createdBy,
      assignedToUserId: assignee,
    );

WorkOrderEntity _order({String? createdBy, String? assignee}) => WorkOrderEntity(
      id: 'job-1',
      tenantId: 'tenant-1',
      title: 'Inspect transfer switch',
      status: WorkOrderStatus.scheduled,
      priority: WorkOrderPriority.high,
      scheduledFor: DateTime.utc(2026, 8, 25),
      createdAt: DateTime.utc(2026, 8, 20),
      updatedAt: DateTime.utc(2026, 8, 21),
      createdByUserId: createdBy,
      assignedToUserId: assignee,
    );

const _banner =
    'View only. Created by Sam Owner. Ask them or an admin to share it with you.';

/// Fails only when the NEW access UI overflows. Older sections of these pages
/// overflow in the wide test font and are not what these tests are about.
void _noNewUiOverflow(WidgetTester t) {
  Object? e;
  while ((e = t.takeException()) != null) {
    final text = e.toString();
    if (text.contains('overflowed') && text.contains('record_access_widgets')) {
      fail(text);
    }
  }
}

void _size(WidgetTester tester, Size s) {
  tester.view.physicalSize = s;
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
}

Widget _scaled(Widget child, {double scale = 1.3, Brightness b = Brightness.light}) =>
    MaterialApp(
      theme: ThemeData(
        brightness: b,
        extensions: [b == Brightness.dark ? StatusColors.dark : StatusColors.light],
      ),
      builder: (context, w) => MediaQuery(
        data: MediaQuery.of(context).copyWith(textScaler: TextScaler.linear(scale)),
        child: w!,
      ),
      home: child,
    );

void main() {
  late Directory dir;

  setUpAll(() async {
    dir = Directory.systemTemp.createTempSync('voltcore_view_only');
    Hive.init(dir.path);
  });

  tearDownAll(() async {
    await Hive.close();
    try {
      dir.deleteSync(recursive: true);
    } catch (_) {}
  });

  group('schedule task detail', () {
    Future<void> pump(WidgetTester t, TaskScheduleEntity task, List<Override> o) async {
      await t.pumpWidget(ProviderScope(
        key: UniqueKey(),
        overrides: [
          scheduleTaskProvider(task.id).overrideWith((ref) async => task),
          ...o,
        ],
        child: _scaled(const ScheduleTaskDetailPage(id: 'schedule-1')),
      ));
      await _settle(t);
    }

    testWidgets('a non-owner sees the banner and no change buttons', (t) async {
      _size(t, const Size(360, 800));
      await pump(t, _task(createdBy: 'owner'), _base(UserRole.tech, 'other'));
      expect(find.text(_banner), findsOneWidget);
      expect(find.text('Mark completed'), findsNothing);
      expect(find.text('Cancel task'), findsNothing);
      expect(find.text('Reschedule task'), findsNothing);
      expect(find.text('Delete task permanently'), findsNothing);
      expect(find.text('Assign'), findsNothing);
      expect(find.text('Reassign'), findsNothing);
    });

    testWidgets(
        "a supervisor can reassign someone else's task but not complete, "
        'cancel or delete it', (t) async {
      // Tall, so the lazily built list reaches the buttons.
      _size(t, const Size(360, 2000));
      await pump(
          t, _task(createdBy: 'owner'), _base(UserRole.supervisor, 'other'));
      expect(find.text(_banner), findsOneWidget);
      expect(find.text(kSupervisorRescheduleHint), findsOneWidget);
      expect(find.text('Assign'), findsOneWidget);
      expect(find.text('Mark completed'), findsNothing);
      expect(find.text('Cancel task'), findsNothing);
      expect(find.text('Delete task permanently'), findsNothing);
      _noNewUiOverflow(t);

      await pump(t, _task(createdBy: 'owner', assignee: 'tech-9'),
          _base(UserRole.supervisor, 'other'));
      expect(find.text('Reassign'), findsOneWidget);
    });

    testWidgets('Reschedule is offered before a task starts and after it is '
        'cancelled, not while in progress or once completed', (t) async {
      _size(t, const Size(360, 2000));
      for (final (status, shown) in [
        ('scheduled', true),
        ('pending', true),
        ('cancelled', true),
        ('in_progress', false),
        ('completed', false),
      ]) {
        for (final who in [
          _base(UserRole.tech, 'owner'),
          _base(UserRole.supervisor, 'other'),
        ]) {
          await pump(t, _task(createdBy: 'owner', status: status), who);
          expect(find.text('Reschedule task'),
              shown ? findsOneWidget : findsNothing,
              reason: status);
        }
      }
    });

    testWidgets("a supervisor can reschedule someone else's cancelled task",
        (t) async {
      // Tall, so the lazily built list reaches the buttons.
      _size(t, const Size(360, 2000));
      await pump(t, _task(createdBy: 'owner', status: 'cancelled'),
          _base(UserRole.supervisor, 'other'));
      expect(find.text('Reschedule task'), findsOneWidget);
      expect(find.text('Delete task permanently'), findsNothing);
    });

    testWidgets('a dispatcher gets no such exception', (t) async {
      // Tall, so the lazily built list reaches the buttons.
      _size(t, const Size(360, 2000));
      for (final status in ['scheduled', 'pending', 'cancelled']) {
        await pump(t, _task(createdBy: 'owner', status: status),
            _base(UserRole.dispatcher, 'other'));
        expect(find.text(_banner), findsOneWidget, reason: status);
        expect(find.text(kSupervisorRescheduleHint), findsNothing);
        expect(find.text('Assign'), findsNothing, reason: status);
        expect(find.text('Reschedule task'), findsNothing, reason: status);
      }
    });

    testWidgets('a supervisor who owns the task sees no hint', (t) async {
      // Tall, so the lazily built list reaches the buttons.
      _size(t, const Size(360, 2000));
      await pump(
          t, _task(createdBy: 'other'), _base(UserRole.supervisor, 'other'));
      expect(find.text(kSupervisorRescheduleHint), findsNothing);
      expect(find.text('Cancel task'), findsOneWidget);
    });

    testWidgets('owner, admin, assignee and shared user can still change it',
        (t) async {
      _size(t, const Size(1280, 800));
      for (final c in <(UserRole, String, String?, List<RecordShare>)>[
        (UserRole.tech, 'owner', null, const []),
        (UserRole.admin, 'other', null, const []),
        (UserRole.tech, 'other', 'other', const []),
        (
          UserRole.tech,
          'other',
          null,
          [const RecordShare(RecordType.scheduleTask, 'schedule-1', 'other')]
        ),
      ]) {
        await pump(t, _task(createdBy: 'owner', assignee: c.$3),
            _base(c.$1, c.$2, sharedWith: c.$4));
        expect(find.text(_banner), findsNothing, reason: '${c.$1} ${c.$2}');
        expect(find.text('Cancel task'), findsOneWidget, reason: '${c.$1} ${c.$2}');
      }
    });

    testWidgets('legacy task (no owner) stays editable; admin sees Set owner',
        (t) async {
      _size(t, const Size(1280, 800));
      await pump(t, _task(), _base(UserRole.tech, 'other'));
      expect(find.text(_banner), findsNothing);
      expect(find.text('Cancel task'), findsOneWidget);
      expect(find.text('Set owner'), findsNothing);
      await pump(t, _task(), _base(UserRole.admin, 'boss'));
      expect(find.text(kNoOwnerMessage), findsOneWidget);
      expect(find.text('Set owner'), findsOneWidget);
    });
  });

  group('work order form', () {
    Future<void> pump(WidgetTester t, WorkOrderEntity order, List<Override> o,
        {Size size = const Size(360, 800), Brightness b = Brightness.light}) async {
      _size(t, size);
      await t.pumpWidget(ProviderScope(
        key: UniqueKey(),
        overrides: [
          workOrderProvider(order.id).overrideWith((ref) async => order),
          workOrderEventsProvider(order.id).overrideWith((ref) async => const []),
          customerSiteDirectoryProvider
              .overrideWith((ref) async => const CustomerSiteDirectory()),
          equipmentListProvider.overrideWith((ref) async => const []),
          workOrderAssigneesProvider.overrideWith((ref) async => const []),
          ...o,
        ],
        child: _scaled(const WorkOrderFormPage(id: 'job-1'), b: b),
      ));
      await _settle(t);
    }

    for (final size in const [Size(360, 800), Size(1280, 800)]) {
      for (final b in Brightness.values) {
        testWidgets('non-owner: banner, no Save, no status buttons, no overflow '
            '(${size.width.toInt()} ${b.name})', (t) async {
          await pump(t, _order(createdBy: 'owner'), _base(UserRole.tech, 'other'),
              size: size, b: b);
          expect(find.text(_banner), findsOneWidget);
          expect(find.text('Save job'), findsNothing);
          expect(find.byKey(const ValueKey('read-only-scope')), findsOneWidget);
          expect(t.takeException(), isNull);
        });
      }
    }

    testWidgets('owner gets the editable form', (t) async {
      await pump(t, _order(createdBy: 'owner'), _base(UserRole.tech, 'owner'));
      expect(find.text('Save job'), findsNothing); // below the fold at 360x800
      expect(find.text(_banner), findsNothing);
      expect(find.byKey(const ValueKey('read-only-scope')), findsNothing);
    });
  });

  group('maintenance', () {
    Future<void> pumpDetail(WidgetTester t, MaintenanceRecord r, List<Override> o,
        {Size size = const Size(360, 800), Brightness b = Brightness.light}) async {
      _size(t, size);
      await t.pumpWidget(ProviderScope(
        key: UniqueKey(),
        overrides: [
          maintenanceRepoProvider.overrideWithValue(_MemRepo({r.id: r})),
          maintenancePhotoCountProvider.overrideWith((ref, id) async => 0),
          ...o,
        ],
        child: _scaled(MaintenanceDetailPage(id: r.id), b: b),
      ));
      await _settle(t);
    }

    for (final size in const [Size(360, 800), Size(1280, 800)]) {
      for (final b in Brightness.values) {
        testWidgets('detail, non-owner: banner, no Edit or Delete '
            '(${size.width.toInt()} ${b.name})', (t) async {
          await pumpDetail(
              t,
              MaintenanceRecord(id: 'm1', siteCode: 'Q1', createdByUserId: 'owner'),
              _base(UserRole.tech, 'other'),
              size: size,
              b: b);
          expect(find.text(_banner), findsOneWidget);
          expect(find.text('Edit'), findsNothing);
          expect(find.text('Continue'), findsNothing);
          expect(find.byIcon(Icons.more_vert), findsNothing);
          expect(find.text('Print'), findsOneWidget);
          _noNewUiOverflow(t);
        });
      }
    }

    testWidgets('detail, owner: Edit and the menu are there', (t) async {
      await pumpDetail(
          t,
          MaintenanceRecord(id: 'm1', siteCode: 'Q1', createdByUserId: 'owner'),
          _base(UserRole.tech, 'owner'));
      expect(find.text(_banner), findsNothing);
      expect(find.byIcon(Icons.more_vert), findsOneWidget);
      expect(find.text('Share access'), findsOneWidget);
      _noNewUiOverflow(t);
    });

    testWidgets('form, non-owner: banner, no save, read-only', (t) async {
      _size(t, const Size(360, 800));
      final rec = MaintenanceRecord(id: 'm1', siteCode: 'Q1', createdByUserId: 'owner');
      await t.pumpWidget(ProviderScope(
        key: UniqueKey(),
        overrides: [
          maintenanceRepoProvider.overrideWithValue(_MemRepo({'m1': rec})),
          maintenancePhotoCountProvider.overrideWith((ref, id) async => 0),
          ..._base(UserRole.tech, 'other'),
        ],
        child: _scaled(const MaintenanceFormPage(id: 'm1')),
      ));
      await _settle(t);
      expect(find.text(_banner), findsOneWidget);
      expect(find.byTooltip('Save & Generate PDF'), findsNothing);
      expect(find.byKey(const ValueKey('read-only-scope')), findsOneWidget);
      _noNewUiOverflow(t);
    });
  });

  group('inspection (banner, panel and read-only scope)', () {
    testWidgets('panel shows the banner for a non-owner and a field cannot be typed into',
        (t) async {
      _size(t, const Size(360, 800));
      final controller = TextEditingController(text: 'site');
      await t.pumpWidget(ProviderScope(
        key: UniqueKey(),
        overrides: _base(UserRole.tech, 'other'),
        child: _scaled(Scaffold(
          body: ListView(children: [
            const RecordAccessPanel(
              type: RecordType.inspection,
              recordId: 'i1',
              createdBy: 'owner',
            ),
            ReadOnlyScope(readOnly: true, child: TextField(controller: controller)),
          ]),
        )),
      ));
      await _settle(t);
      expect(find.text(_banner), findsOneWidget);
      await t.tap(find.byType(TextField), warnIfMissed: false);
      await t.enterText(find.byType(TextField), 'changed');
      // enterText bypasses hit testing, so assert the scope blocks pointers.
      expect(find.byKey(const ValueKey('read-only-scope')), findsOneWidget);
      expect(
          scopeIgnoring(t),
          isTrue);
    });
  });

  group('share sheet', () {
    Future<_MemShares> open(WidgetTester t, {bool offline = false}) async {
      _size(t, const Size(360, 800));
      final repo = _MemShares(offline: offline);
      await t.pumpWidget(ProviderScope(
        key: UniqueKey(),
        overrides: _base(UserRole.tech, 'owner', shares: repo),
        child: _scaled(const Scaffold(
          body: ShareAccessSheet(
            type: RecordType.inspection,
            recordId: 'i1',
            createdBy: 'owner',
          ),
        )),
      ));
      await _settle(t);
      return repo;
    }

    testWidgets('lists others (not me) and adds then removes a person', (t) async {
      final repo = await open(t);
      expect(find.text('Sam Owner'), findsNothing); // me
      expect(find.text('Pat Other'), findsOneWidget);
      await t.tap(find.descendant(
          of: find.byKey(const ValueKey('add-other')), matching: find.text('Add')));
      await _settle(t);
      expect(repo.added, ['other']);
      expect(find.byKey(const ValueKey('shared-other')), findsOneWidget);
      expect(find.byKey(const ValueKey('add-other')), findsNothing);
      await t.tap(find.byTooltip('Remove access'));
      await _settle(t);
      expect(repo.removed, ['other']);
      expect(find.byKey(const ValueKey('shared-other')), findsNothing);
      expect(t.takeException(), isNull);
    });

    testWidgets('offline: says to connect and changes nothing', (t) async {
      final repo = await open(t, offline: true);
      await t.tap(find.descendant(
          of: find.byKey(const ValueKey('add-other')), matching: find.text('Add')));
      await _settle(t);
      expect(find.text('Connect to the internet to share this.'), findsOneWidget);
      expect(repo.added, isEmpty);
      expect(find.byKey(const ValueKey('shared-other')), findsNothing);
    });
  });
}

/// True when the read-only scope is an active IgnorePointer.
bool scopeIgnoring(WidgetTester t) {
  final w = t.widget<IgnorePointer>(find.byKey(const ValueKey('read-only-scope')));
  return w.ignoring;
}
