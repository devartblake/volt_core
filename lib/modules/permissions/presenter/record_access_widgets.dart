import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../domain/record_access.dart';
import '../infra/record_shares_repository.dart';
import 'record_access_providers.dart';

/// "View only. Created by Sam. Ask them or an admin to share it with you."
class ViewOnlyBanner extends ConsumerWidget {
  const ViewOnlyBanner({super.key, required this.createdBy});

  final String? createdBy;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final names = ref.watch(recordMemberNamesProvider).value ?? const {};
    final scheme = Theme.of(context).colorScheme;
    return Container(
      key: const ValueKey('view-only-banner'),
      width: double.infinity,
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: scheme.surfaceContainerHighest.withValues(alpha: 0.6),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: scheme.outlineVariant),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(Icons.lock_outline, size: 18, color: scheme.onSurfaceVariant),
          const SizedBox(width: 12),
          Expanded(
            child: Text(
              viewOnlyMessage(creatorName: nameFor(names, createdBy)),
              style: Theme.of(context).textTheme.bodyMedium,
            ),
          ),
        ],
      ),
    );
  }
}

/// A subtle "View only" marker for list rows.
class ViewOnlyChip extends StatelessWidget {
  const ViewOnlyChip({super.key});

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Icon(Icons.lock_outline, size: 14, color: scheme.onSurfaceVariant),
        const SizedBox(width: 4),
        Flexible(
          child: Text(
            kViewOnlyTitle,
            overflow: TextOverflow.ellipsis,
            style: Theme.of(context)
                .textTheme
                .labelSmall
                ?.copyWith(color: scheme.onSurfaceVariant),
          ),
        ),
      ],
    );
  }
}

/// Shown on a record page:
///   * not allowed to edit: the "View only" banner;
///   * creator or admin: a "Share access" row (who it is shared with);
///   * admin on a record with no owner: "No owner recorded" + "Set owner".
/// [onOwnerSet] receives the new owner's id so the page can update its local
/// copy after the server accepted it.
class RecordAccessPanel extends ConsumerWidget {
  const RecordAccessPanel({
    super.key,
    required this.type,
    required this.recordId,
    required this.createdBy,
    this.assignedTo,
    this.onOwnerSet,
  });

  final RecordType type;
  final String recordId;
  final String? createdBy;
  final String? assignedTo;
  final void Function(String userId)? onOwnerSet;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final access = ref.watch(recordAccessProvider);
    if (!access.canEdit(type, recordId,
        createdBy: createdBy, assignedTo: assignedTo)) {
      return Padding(
        padding: const EdgeInsets.only(bottom: 12),
        child: ViewOnlyBanner(createdBy: createdBy),
      );
    }
    final legacy = isLegacyUnowned(createdBy);
    if (legacy && access.isAdmin) {
      return _Row(
        icon: Icons.person_off_outlined,
        text: kNoOwnerMessage,
        action: 'Set owner',
        onTap: () => showSetOwnerSheet(
          context,
          type: type,
          recordId: recordId,
          onOwnerSet: onOwnerSet,
        ),
      );
    }
    if (access.canShare(createdBy: createdBy) && !legacy) {
      final n = access.sharedWith(type, recordId).length;
      return _Row(
        icon: Icons.group_outlined,
        text: n == 0
            ? 'Not shared'
            : 'Shared with $n ${n == 1 ? 'person' : 'people'}',
        action: 'Share access',
        onTap: () => showShareAccessSheet(
          context,
          type: type,
          recordId: recordId,
          createdBy: createdBy,
        ),
      );
    }
    return const SizedBox.shrink();
  }
}

class _Row extends StatelessWidget {
  const _Row({
    required this.icon,
    required this.text,
    required this.action,
    required this.onTap,
  });

  final IconData icon;
  final String text;
  final String action;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.only(bottom: 12),
      child: Row(
        children: [
          Icon(icon, size: 18, color: scheme.onSurfaceVariant),
          const SizedBox(width: 8),
          Expanded(
            child: Text(text, style: Theme.of(context).textTheme.bodyMedium),
          ),
          TextButton(onPressed: onTap, child: Text(action)),
        ],
      ),
    );
  }
}

Future<void> showShareAccessSheet(
  BuildContext context, {
  required RecordType type,
  required String recordId,
  required String? createdBy,
}) =>
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      builder: (_) => ShareAccessSheet(
        type: type,
        recordId: recordId,
        createdBy: createdBy,
      ),
    );

Future<void> showSetOwnerSheet(
  BuildContext context, {
  required RecordType type,
  required String recordId,
  void Function(String userId)? onOwnerSet,
}) =>
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      builder: (_) => SetOwnerSheet(
        type: type,
        recordId: recordId,
        onOwnerSet: onOwnerSet,
      ),
    );

String _label(Map<String, String> names, String id) {
  final n = names[id] ?? '';
  return n.isEmpty ? 'Team member' : n;
}

/// Add or remove the people a record is shared with. Online only.
class ShareAccessSheet extends ConsumerStatefulWidget {
  const ShareAccessSheet({
    super.key,
    required this.type,
    required this.recordId,
    required this.createdBy,
  });

  final RecordType type;
  final String recordId;
  final String? createdBy;

  @override
  ConsumerState<ShareAccessSheet> createState() => _ShareAccessSheetState();
}

class _ShareAccessSheetState extends ConsumerState<ShareAccessSheet> {
  String? _busy;
  String? _error;

  Future<void> _run(String userId, Future<void> Function() action) async {
    setState(() {
      _busy = userId;
      _error = null;
    });
    try {
      await action();
    } on SharesOfflineException {
      _error = kShareOfflineMessage;
    } catch (_) {
      _error = 'Could not change sharing. Check your connection and try again.';
    }
    if (mounted) setState(() => _busy = null);
  }

  @override
  Widget build(BuildContext context) {
    final names = ref.watch(recordMemberNamesProvider).value ?? const {};
    final me = ref.watch(recordAccessProvider).userId;
    final shared = ref.watch(recordSharesProvider)[
            recordKey(widget.type, widget.recordId)] ??
        const <String>{};
    final owner = widget.createdBy;
    final candidates = [
      for (final id in names.keys)
        if (id != me && id != owner && !shared.contains(id)) id,
    ]..sort((a, b) => _label(names, a).compareTo(_label(names, b)));
    final sharedIds = shared.toList()
      ..sort((a, b) => _label(names, a).compareTo(_label(names, b)));
    final theme = Theme.of(context);
    final notifier = ref.read(recordSharesProvider.notifier);

    return Padding(
      padding: EdgeInsets.only(bottom: MediaQuery.viewInsetsOf(context).bottom),
      child: ListView(
        shrinkWrap: true,
        padding: const EdgeInsets.fromLTRB(16, 16, 16, 24),
        children: [
          Text('Share access', style: theme.textTheme.titleLarge),
          const SizedBox(height: 4),
          Text(
            'People you add can edit this ${widget.type.label}. Everyone '
            'in the company can already view it.',
            style: theme.textTheme.bodyMedium,
          ),
          if (_error != null) ...[
            const SizedBox(height: 8),
            Text(_error!,
                key: const ValueKey('share-error'),
                style: TextStyle(color: theme.colorScheme.error)),
          ],
          const SizedBox(height: 16),
          Text('Shared with', style: theme.textTheme.titleSmall),
          if (sharedIds.isEmpty)
            const Padding(
              padding: EdgeInsets.symmetric(vertical: 8),
              child: Text('Nobody yet.'),
            ),
          for (final id in sharedIds)
            ListTile(
              key: ValueKey('shared-$id'),
              contentPadding: EdgeInsets.zero,
              title: Text(_label(names, id),
                  maxLines: 2, overflow: TextOverflow.ellipsis),
              trailing: IconButton(
                tooltip: 'Remove access',
                icon: const Icon(Icons.close),
                onPressed: _busy != null
                    ? null
                    : () => _run(
                        id,
                        () => notifier.unshare(
                            widget.type, widget.recordId, id)),
              ),
            ),
          const SizedBox(height: 16),
          Text('Add people', style: theme.textTheme.titleSmall),
          if (candidates.isEmpty)
            const Padding(
              padding: EdgeInsets.symmetric(vertical: 8),
              child: Text('No one else to add.'),
            ),
          for (final id in candidates)
            ListTile(
              key: ValueKey('add-$id'),
              contentPadding: EdgeInsets.zero,
              title: Text(_label(names, id),
                  maxLines: 2, overflow: TextOverflow.ellipsis),
              trailing: TextButton(
                onPressed: _busy != null
                    ? null
                    : () => _run(
                        id,
                        () => notifier.share(
                            widget.type, widget.recordId, id)),
                child: const Text('Add'),
              ),
            ),
        ],
      ),
    );
  }
}

/// Admin: choose the owner of a record that has none.
class SetOwnerSheet extends ConsumerStatefulWidget {
  const SetOwnerSheet({
    super.key,
    required this.type,
    required this.recordId,
    this.onOwnerSet,
  });

  final RecordType type;
  final String recordId;
  final void Function(String userId)? onOwnerSet;

  @override
  ConsumerState<SetOwnerSheet> createState() => _SetOwnerSheetState();
}

class _SetOwnerSheetState extends ConsumerState<SetOwnerSheet> {
  bool _busy = false;
  String? _error;

  Future<void> _pick(String userId) async {
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await ref
          .read(recordSharesRepositoryProvider)
          .setOwner(widget.type, widget.recordId, userId);
      widget.onOwnerSet?.call(userId);
      if (mounted) Navigator.of(context).pop();
      return;
    } on SharesOfflineException {
      _error = 'Connect to the internet to set the owner.';
    } catch (_) {
      _error = 'Could not set the owner. Check your connection and try again.';
    }
    if (mounted) setState(() => _busy = false);
  }

  @override
  Widget build(BuildContext context) {
    final names = ref.watch(recordMemberNamesProvider).value ?? const {};
    final ids = names.keys.toList()
      ..sort((a, b) => _label(names, a).compareTo(_label(names, b)));
    final theme = Theme.of(context);
    return ListView(
      shrinkWrap: true,
      padding: const EdgeInsets.fromLTRB(16, 16, 16, 24),
      children: [
        Text('Set owner', style: theme.textTheme.titleLarge),
        const SizedBox(height: 4),
        Text(
          'This ${widget.type.label} has no owner recorded. The owner keeps '
          'full access; everyone else can view it.',
          style: theme.textTheme.bodyMedium,
        ),
        if (_error != null) ...[
          const SizedBox(height: 8),
          Text(_error!, style: TextStyle(color: theme.colorScheme.error)),
        ],
        const SizedBox(height: 8),
        for (final id in ids)
          ListTile(
            key: ValueKey('owner-$id'),
            contentPadding: EdgeInsets.zero,
            title: Text(_label(names, id),
                maxLines: 2, overflow: TextOverflow.ellipsis),
            onTap: _busy ? null : () => _pick(id),
          ),
      ],
    );
  }
}

/// Makes everything under it non-interactive (no typing, tapping or focus)
/// when [readOnly]. Scrolling still works because it is handled above this
/// widget. Used to open a record the user may not change as "view only".
class ReadOnlyScope extends StatelessWidget {
  const ReadOnlyScope({super.key, required this.readOnly, required this.child});

  final bool readOnly;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    if (!readOnly) return child;
    return IgnorePointer(
      key: const ValueKey('read-only-scope'),
      child: ExcludeFocus(child: child),
    );
  }
}
