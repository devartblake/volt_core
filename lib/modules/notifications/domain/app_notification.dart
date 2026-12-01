/// One message in the signed-in user's inbox (`public.user_notifications`).
class AppNotification {
  const AppNotification({
    required this.id,
    required this.title,
    required this.body,
    required this.createdAt,
    this.kind = '',
    this.recordType,
    this.recordId,
    this.readAt,
  });

  final String id;
  final String kind;
  final String title;
  final String body;
  final String? recordType;
  final String? recordId;
  final DateTime createdAt;
  final DateTime? readAt;

  bool get isUnread => readAt == null;

  AppNotification markRead(DateTime when) => AppNotification(
        id: id,
        kind: kind,
        title: title,
        body: body,
        recordType: recordType,
        recordId: recordId,
        createdAt: createdAt,
        readAt: readAt ?? when,
      );

  static AppNotification? fromRow(Map<String, dynamic> m) {
    final id = m['id']?.toString() ?? '';
    if (id.isEmpty) return null;
    final created = DateTime.tryParse(m['created_at']?.toString() ?? '');
    return AppNotification(
      id: id,
      kind: m['kind']?.toString() ?? '',
      title: m['title']?.toString() ?? '',
      body: m['body']?.toString() ?? '',
      recordType: m['record_type']?.toString(),
      recordId: m['record_id']?.toString(),
      createdAt: (created ?? DateTime.now()).toLocal(),
      readAt: DateTime.tryParse(m['read_at']?.toString() ?? '')?.toLocal(),
    );
  }
}
