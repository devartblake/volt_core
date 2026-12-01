import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:voltcore/modules/inspections/domain/inspection_summary.dart';
import 'package:voltcore/modules/inspections/presenter/pages/inspection_cloud_search_page.dart';

class _Fake implements InspectionCloudSearch {
  final calls = <String>[];
  final downloaded = <String>[];
  Set<String> local = {};

  @override
  Future<List<InspectionSummary>> search({
    String text = '',
    DateTime? from,
    DateTime? to,
    int limit = 30,
    int offset = 0,
  }) async {
    calls.add('$text|$offset');
    return [
      InspectionSummary(
        id: 'a',
        siteCode: 'NYC-1',
        siteGrade: 'Green',
        technicianName: 'Sam',
        address: '1 Main St',
        serviceDate: DateTime(2026, 9, 3),
      ),
    ];
  }

  @override
  Future<bool> download(String id) async {
    downloaded.add(id);
    return true;
  }

  @override
  Future<Set<String>> localIds() async => local;
}

void main() {
  test('cleanSearchText strips filter-breaking characters', () {
    expect(InspectionSummary.cleanSearchText('a,b)(c%d_e*'), 'a b c d e');
    expect(InspectionSummary.cleanSearchText('  NYC  1 '), 'NYC 1');
  });

  test('fromRow ignores rows without an id', () {
    expect(InspectionSummary.fromRow({'site_code': 'x'}), isNull);
    final s = InspectionSummary.fromRow(
        {'id': 'i', 'service_date': '2026-09-03T00:00:00Z', 'created_by': ''});
    expect(s!.createdBy, isNull);
  });

  testWidgets('shows results from the cloud and marks them', (tester) async {
    final fake = _Fake();
    await tester.pumpWidget(ProviderScope(
      overrides: [inspectionCloudSearchProvider.overrideWithValue(fake)],
      child: const MaterialApp(home: InspectionCloudSearchPage()),
    ));
    await tester.pumpAndSettle();
    expect(find.text('NYC-1'), findsOneWidget);
    expect(find.byIcon(Icons.cloud_download_outlined), findsOneWidget);

    await tester.enterText(find.byType(TextField), 'nyc');
    await tester.tap(find.byTooltip('Search'));
    await tester.pumpAndSettle();
    expect(fake.calls.last, 'nyc|0');
  });
}
