/// The few columns shown in the cloud search results. The complete inspection
/// is downloaded only when one is opened.
class InspectionSummary {
  const InspectionSummary({
    required this.id,
    required this.siteCode,
    required this.siteGrade,
    required this.technicianName,
    required this.address,
    required this.serviceDate,
    this.createdBy,
  });

  final String id;
  final String siteCode;
  final String siteGrade;
  final String technicianName;
  final String address;
  final DateTime serviceDate;
  final String? createdBy;

  static InspectionSummary? fromRow(Map<String, dynamic> m) {
    final id = m['id']?.toString() ?? '';
    if (id.isEmpty) return null;
    final date = DateTime.tryParse(m['service_date']?.toString() ?? '') ??
        DateTime.tryParse(m['created_at']?.toString() ?? '');
    final by = m['created_by']?.toString() ?? '';
    return InspectionSummary(
      id: id,
      siteCode: m['site_code']?.toString() ?? '',
      siteGrade: m['site_grade']?.toString() ?? '',
      technicianName: m['technician_name']?.toString() ?? '',
      address: m['address']?.toString() ?? '',
      serviceDate: (date ?? DateTime.now()).toLocal(),
      createdBy: by.isEmpty ? null : by,
    );
  }

  /// Search text made safe for a PostgREST `or(...)` filter: the characters
  /// that separate or wrap filter terms are removed, and wildcards escaped.
  static String cleanSearchText(String raw) => raw
      .replaceAll(RegExp(r'[,()*%_\\"]'), ' ')
      .replaceAll(RegExp(r'\s+'), ' ')
      .trim();
}
