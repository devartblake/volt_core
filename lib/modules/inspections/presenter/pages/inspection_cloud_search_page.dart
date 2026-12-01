import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../../../core/constants/route_paths.dart';
import '../../domain/entities/inspection_entity.dart';
import '../../domain/inspection_summary.dart';
import '../../infra/datasources/inspection_local_datasource.dart';
import '../../infra/datasources/inspection_remote_datasource.dart';
import '../controllers/inspection_list_controller.dart';

/// Looks inspections up in the cloud on demand, so a device does not have to
/// hold every inspection ever done. Results are summaries; the full inspection
/// is downloaded (and kept on the device) only when one is opened.
abstract class InspectionCloudSearch {
  Future<List<InspectionSummary>> search({
    String text,
    DateTime? from,
    DateTime? to,
    int limit,
    int offset,
  });

  /// Downloads one inspection and stores it on this device. Returns false when
  /// it could not be found.
  Future<bool> download(String id);

  /// Ids already on this device.
  Future<Set<String>> localIds();
}

class SupabaseInspectionCloudSearch implements InspectionCloudSearch {
  SupabaseInspectionCloudSearch(this._remote, this._local);

  final InspectionRemoteDatasource _remote;
  final InspectionLocalDatasource _local;

  @override
  Future<List<InspectionSummary>> search({
    String text = '',
    DateTime? from,
    DateTime? to,
    int limit = 30,
    int offset = 0,
  }) =>
      _remote.searchSummaries(
        text: text,
        from: from,
        to: to,
        limit: limit,
        offset: offset,
      );

  @override
  Future<bool> download(String id) async {
    final InspectionEntity? e = await _remote.fetchInspectionById(id);
    if (e == null) return false;
    // Straight into local storage: it is already in the cloud, so nothing is
    // queued for upload.
    await _local.saveInspection(e);
    return true;
  }

  @override
  Future<Set<String>> localIds() async =>
      (await _local.getAllInspections()).map((e) => e.id).toSet();
}

final inspectionCloudSearchProvider = Provider<InspectionCloudSearch>(
  (ref) => SupabaseInspectionCloudSearch(
    ref.read(inspectionRemoteDatasourceProvider),
    ref.read(inspectionLocalDatasourceProvider),
  ),
);

class InspectionCloudSearchPage extends ConsumerStatefulWidget {
  const InspectionCloudSearchPage({super.key});

  @override
  ConsumerState<InspectionCloudSearchPage> createState() =>
      _InspectionCloudSearchPageState();
}

class _InspectionCloudSearchPageState
    extends ConsumerState<InspectionCloudSearchPage> {
  static const int _page = 30;

  final _text = TextEditingController();
  DateTimeRange? _range;
  final List<InspectionSummary> _rows = [];
  Set<String> _onDevice = {};
  bool _loading = false;
  bool _more = false;
  bool _searched = false;
  String? _error;
  String? _opening;

  @override
  void initState() {
    super.initState();
    Future.microtask(() => _run(reset: true));
  }

  @override
  void dispose() {
    _text.dispose();
    super.dispose();
  }

  Future<void> _run({required bool reset}) async {
    if (_loading) return;
    setState(() {
      _loading = true;
      _error = null;
      if (reset) {
        _rows.clear();
        _more = false;
      }
    });
    try {
      final svc = ref.read(inspectionCloudSearchProvider);
      final got = await svc.search(
        text: _text.text,
        from: _range?.start,
        // The picked end day is inclusive.
        to: _range?.end.add(const Duration(days: 1)),
        limit: _page,
        offset: _rows.length,
      );
      final local = await svc.localIds();
      if (!mounted) return;
      setState(() {
        _rows.addAll(got);
        _onDevice = local;
        _more = got.length == _page;
        _searched = true;
      });
    } catch (_) {
      if (!mounted) return;
      setState(() => _error =
          'Could not search the cloud. Check your connection and try again.');
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  Future<void> _pickRange() async {
    final now = DateTime.now();
    final picked = await showDateRangePicker(
      context: context,
      firstDate: DateTime(now.year - 10),
      lastDate: now.add(const Duration(days: 1)),
      initialDateRange: _range,
    );
    if (picked == null || !mounted) return;
    setState(() => _range = picked);
    await _run(reset: true);
  }

  Future<void> _open(InspectionSummary s) async {
    if (_opening != null) return;
    setState(() => _opening = s.id);
    try {
      if (!_onDevice.contains(s.id)) {
        final ok = await ref.read(inspectionCloudSearchProvider).download(s.id);
        if (!ok) throw StateError('not found');
        _onDevice = {..._onDevice, s.id};
        await ref
            .read(inspectionListControllerProvider.notifier)
            .loadInspections();
      }
      if (!mounted) return;
      context.push(RoutePaths.inspectionDetail.replaceFirst(':id', s.id));
    } catch (_) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
        content: Text('Could not download that inspection. Try again online.'),
      ));
    } finally {
      if (mounted) setState(() => _opening = null);
    }
  }

  static String _date(DateTime d) {
    String two(int v) => v.toString().padLeft(2, '0');
    return '${d.year}-${two(d.month)}-${two(d.day)}';
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('Find inspections')),
      body: Column(
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 12, 16, 4),
            child: TextField(
              controller: _text,
              textInputAction: TextInputAction.search,
              decoration: InputDecoration(
                hintText: 'Site, technician or address',
                prefixIcon: const Icon(Icons.search),
                suffixIcon: IconButton(
                  tooltip: 'Search',
                  icon: const Icon(Icons.arrow_forward),
                  onPressed: () => _run(reset: true),
                ),
              ),
              onSubmitted: (_) => _run(reset: true),
            ),
          ),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16),
            child: Row(
              children: [
                ActionChip(
                  avatar: const Icon(Icons.date_range, size: 18),
                  label: Text(_range == null
                      ? 'Any date'
                      : '${_date(_range!.start)} to ${_date(_range!.end)}'),
                  onPressed: _pickRange,
                ),
                if (_range != null)
                  TextButton(
                    onPressed: () {
                      setState(() => _range = null);
                      _run(reset: true);
                    },
                    child: const Text('Clear dates'),
                  ),
              ],
            ),
          ),
          const Divider(height: 8),
          Expanded(child: _results()),
        ],
      ),
    );
  }

  Widget _results() {
    if (_rows.isEmpty) {
      if (_loading) return const Center(child: CircularProgressIndicator());
      if (_error != null) return Center(child: Text(_error!));
      return Center(
        child: Text(_searched ? 'No inspections found' : 'Searching...'),
      );
    }
    return ListView.builder(
      itemCount: _rows.length + 1,
      itemBuilder: (_, i) {
        if (i == _rows.length) {
          if (_error != null) {
            return Padding(
                padding: const EdgeInsets.all(16), child: Text(_error!));
          }
          if (_loading) {
            return const Padding(
              padding: EdgeInsets.all(16),
              child: Center(child: CircularProgressIndicator()),
            );
          }
          return _more
              ? TextButton(
                  onPressed: () => _run(reset: false),
                  child: const Text('Load more'),
                )
              : const SizedBox(height: 24);
        }
        final s = _rows[i];
        final here = _onDevice.contains(s.id);
        return ListTile(
          title: Text(s.siteCode.isEmpty ? 'No site code' : s.siteCode),
          subtitle: Text([
            _date(s.serviceDate),
            if (s.technicianName.isNotEmpty) s.technicianName,
            if (s.address.isNotEmpty) s.address,
          ].join(' · ')),
          trailing: _opening == s.id
              ? const SizedBox(
                  width: 20,
                  height: 20,
                  child: CircularProgressIndicator(strokeWidth: 2))
              : Icon(here ? Icons.phone_android : Icons.cloud_download_outlined,
                  semanticLabel: here ? 'On this device' : 'In the cloud'),
          onTap: () => _open(s),
        );
      },
    );
  }
}
