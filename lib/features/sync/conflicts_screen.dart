import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../app/providers.dart';
import '../../app/theme.dart';
import '../../app/widgets.dart';
import '../../core/platform/platform_info.dart';
import 'conflict_view.dart';
import 'sync_providers.dart';

/// The open conflicts, named and grouped. Re-reads whenever one is resolved or a
/// sync adds more.
final conflictGroupsProvider = FutureProvider.autoDispose<List<ConflictGroup>>((ref) async {
  ref.watch(openConflictsProvider);
  final engine = await ref.watch(syncEngineProvider.future);
  return describeConflicts(ref.read(databaseProvider), await engine.conflicts());
});

/// Fields changed on both devices (S16.6): pick a side per field, or one side
/// for all. Nothing is lost until you choose: each device keeps its own value
/// meanwhile.
class ConflictsScreen extends ConsumerWidget {
  const ConflictsScreen({super.key});

  /// "this phone", "this Mac", "this PC".
  static String get here => PlatformInfo.isPhone ? 'this phone' : 'this ${PlatformInfo.computerName}';

  /// Where [peerIds]' values came from: the pod, the paired computer or phone.
  static String there(Iterable<String> peerIds) {
    final pod = peerIds.where((p) => p.startsWith('solid:')).length;
    if (pod > 0 && pod == peerIds.length) return 'your pod';
    if (pod > 0) return 'the other side';
    return PlatformInfo.isPhone ? 'your PC' : 'your phone';
  }

  static String _cap(String s) => s.isEmpty ? s : s[0].toUpperCase() + s.substring(1);

  Future<void> _resolve(BuildContext context, WidgetRef ref, ConflictItem item, {required bool mine}) async {
    final engine = await ref.read(syncEngineProvider.future);
    if (mine) {
      await engine.resolveMine(item.conflict.id);
    } else {
      await engine.resolveTheirs(item.conflict.id);
    }
    ref.invalidate(conflictGroupsProvider);
  }

  Future<void> _all(BuildContext context, WidgetRef ref, List<ConflictGroup> groups, {required bool mine}) async {
    final n = groups.fold<int>(0, (a, g) => a + g.items.length);
    final other = there([for (final g in groups) for (final i in g.items) i.conflict.peerId]);
    final ok = await confirm(
      context,
      title: mine ? 'Keep $here\'s values?' : 'Use $other\'s values?',
      message: mine
          ? 'For all $n fields, the values on $here stay and replace $other\'s at the next sync.'
          : 'For all $n fields, $here takes $other\'s values.',
      action: mine ? 'Keep $here\'s' : 'Use $other\'s',
    );
    if (!ok) return;
    final engine = await ref.read(syncEngineProvider.future);
    for (final g in groups) {
      for (final i in g.items) {
        if (mine) {
          await engine.resolveMine(i.conflict.id);
        } else {
          await engine.resolveTheirs(i.conflict.id);
        }
      }
    }
    ref.invalidate(conflictGroupsProvider);
    if (context.mounted) showMessage(context, 'Done. The choices reach $other at the next sync.');
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final groups = ref.watch(conflictGroupsProvider);
    return Scaffold(
      appBar: AppBar(title: const Text('Changed on both devices')),
      body: groups.when(
        loading: () => const Center(child: CircularProgressIndicator()),
        error: (e, _) => Center(
          child: Padding(padding: const EdgeInsets.all(24), child: Text('$e')),
        ),
        data: (list) {
          if (list.isEmpty) {
            return EmptyState(
              icon: Icons.check_circle_outline,
              title: 'Nothing to choose',
              message: 'Every change from ${there(const [])} fits with $here.',
            );
          }
          final n = list.fold<int>(0, (a, g) => a + g.items.length);
          final other = there([for (final g in list) for (final i in g.items) i.conflict.peerId]);
          return ListView(
            padding: const EdgeInsets.only(bottom: 32),
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(20, 8, 20, 4),
                child: Text(
                  '$n field${n == 1 ? '' : 's'} changed on $here and in $other at about the same time. Until you '
                  'choose, each side keeps its own value. Nothing is lost.',
                  style: AppText.secondary,
                ),
              ),
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 4, 16, 4),
                child: Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: [
                    OutlinedButton(
                      onPressed: () => _all(context, ref, list, mine: true),
                      child: Text('Keep all $here\'s'),
                    ),
                    OutlinedButton(
                      onPressed: () => _all(context, ref, list, mine: false),
                      child: Text('Use all $other\'s'),
                    ),
                  ],
                ),
              ),
              for (final g in list)
                Panel(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(g.title, style: AppText.heading),
                      Text(g.subtitle, style: AppText.secondary),
                      for (final item in g.items) ...[
                        const Divider(height: 24),
                        Text(item.fieldLabel, style: AppText.bodyStrong),
                        const SizedBox(height: 6),
                        _Choice(
                          who: _cap('on $here'),
                          value: item.mine,
                          action: 'Keep this',
                          onTap: () => _resolve(context, ref, item, mine: true),
                        ),
                        const SizedBox(height: 8),
                        _Choice(
                          who: _cap('in ${there([item.conflict.peerId])}'),
                          value: item.theirs,
                          action: 'Use this',
                          onTap: () => _resolve(context, ref, item, mine: false),
                        ),
                      ],
                    ],
                  ),
                ),
            ],
          );
        },
      ),
    );
  }
}

class _Choice extends StatelessWidget {
  final String who;
  final String value;
  final String action;
  final VoidCallback onTap;
  const _Choice({required this.who, required this.value, required this.action, required this.onTap});

  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      Text(who, style: AppText.overline),
      const SizedBox(height: 2),
      Text(value, style: AppText.body),
      Align(
        alignment: Alignment.centerLeft,
        child: TextButton(onPressed: onTap, child: Text(action)),
      ),
    ],
  );
}
