import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../domain/app_release.dart';
import '../infra/app_updater.dart';

/// Settings row: shows whether a newer build exists and installs it.
/// Android only (the row is hidden elsewhere).
class AppUpdateTile extends ConsumerStatefulWidget {
  const AppUpdateTile({super.key});

  @override
  ConsumerState<AppUpdateTile> createState() => _AppUpdateTileState();
}

class _AppUpdateTileState extends ConsumerState<AppUpdateTile> {
  double? _progress; // non-null while downloading
  String? _message;
  bool _checking = false;

  Future<void> _check() async {
    setState(() {
      _checking = true;
      _message = null;
    });
    ref.invalidate(availableUpdatesProvider);
    final offers = await ref.read(availableUpdatesProvider.future);
    if (!mounted) return;
    setState(() {
      _checking = false;
      if (offers.isEmpty) _message = 'You have the latest version.';
    });
  }

  Future<void> _install(List<AppRelease> offers) async {
    setState(() {
      _progress = 0;
      _message = null;
    });
    final updater = ref.read(appUpdaterProvider);
    try {
      final file = await updater.download(
        offers,
        onProgress: (p) {
          if (mounted) setState(() => _progress = p);
        },
      );
      final started = await updater.install(file);
      if (!mounted) return;
      setState(() => _message = started
          ? null
          : 'Allow "Install unknown apps" for VoltCore in Android settings, '
              'then tap Install again.');
    } on UpdateException catch (e) {
      if (mounted) setState(() => _message = e.message);
    } catch (_) {
      if (mounted) {
        setState(() => _message = 'The update could not be installed.');
      }
    } finally {
      if (mounted) setState(() => _progress = null);
    }
  }

  @override
  Widget build(BuildContext context) {
    if (!Platform.isAndroid) return const SizedBox.shrink();
    final offers = ref.watch(availableUpdatesProvider).value ?? const [];
    final best = offers.isEmpty ? null : offers.first;
    final busy = _progress != null;

    return ListTile(
      leading: Icon(
        best == null ? Icons.system_update_alt : Icons.system_update,
        color: best == null ? null : Theme.of(context).colorScheme.primary,
      ),
      title: Text(best == null
          ? 'App updates'
          : 'Update available: ${best.label}'),
      subtitle: busy
          ? LinearProgressIndicator(value: _progress == 0 ? null : _progress)
          : Text(_message ??
              (best == null
                  ? 'Check for a newer version of VoltCore.'
                  : (best.notes.trim().isEmpty
                      ? 'Your data stays on this device.'
                      : best.notes.trim()))),
      isThreeLine: !busy && best != null && best.notes.trim().isNotEmpty,
      trailing: busy
          ? null
          : best == null
              ? TextButton(
                  onPressed: _checking ? null : _check,
                  child: Text(_checking ? 'Checking...' : 'Check'),
                )
              : FilledButton(
                  onPressed: () => _install(offers),
                  child: const Text('Install'),
                ),
    );
  }
}

/// App-bar icon shown only while a newer build is available.
class AppUpdateBadge extends ConsumerWidget {
  const AppUpdateBadge({super.key, required this.onTap});

  final VoidCallback onTap;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final offers = ref.watch(availableUpdatesProvider).value ?? const [];
    if (offers.isEmpty) return const SizedBox.shrink();
    return IconButton(
      tooltip: 'Update available: ${offers.first.label}',
      icon: const Badge(smallSize: 8, child: Icon(Icons.system_update)),
      onPressed: onTap,
    );
  }
}
