import 'package:flutter_test/flutter_test.dart';
import 'package:voltcore/modules/auth/domain/user_role.dart';
import 'package:voltcore/modules/notifications/domain/app_notification.dart';
import 'package:voltcore/modules/permissions/domain/record_access.dart';
import 'package:voltcore/modules/permissions/presenter/record_access_providers.dart';

void main() {
  group('RecordAccess.canReschedule', () {
    RecordAccess access(UserRole role) =>
        RecordAccess(userId: 'me', role: role);

    test('a supervisor may reschedule a task someone else created', () {
      expect(
        access(UserRole.supervisor).canReschedule('t1', createdBy: 'other'),
        isTrue,
      );
    });

    test('a supervisor still cannot edit it (only reschedule)', () {
      expect(
        access(UserRole.supervisor)
            .canEdit(RecordType.scheduleTask, 't1', createdBy: 'other'),
        isFalse,
      );
    });

    test('dispatcher and technician keep the old rule', () {
      for (final r in [UserRole.dispatcher, UserRole.tech]) {
        expect(access(r).canReschedule('t1', createdBy: 'other'), isFalse);
        expect(access(r).canReschedule('t1', createdBy: 'me'), isTrue);
        expect(
          access(r).canReschedule('t1', createdBy: 'other', assignedTo: 'me'),
          isTrue,
        );
      }
    });
  });

  group('AppNotification', () {
    test('parses a row and tracks unread', () {
      final n = AppNotification.fromRow({
        'id': 'n1',
        'kind': 'task_rescheduled',
        'title': 'Your task was changed',
        'body': 'Sam moved it',
        'record_type': 'schedule_task',
        'record_id': 't1',
        'created_at': '2026-12-01T10:00:00Z',
        'read_at': null,
      })!;
      expect(n.isUnread, isTrue);
      expect(n.markRead(DateTime(2026, 12, 2)).isUnread, isFalse);
    });

    test('a row without an id is ignored', () {
      expect(AppNotification.fromRow({'title': 'x'}), isNull);
    });
  });
}
