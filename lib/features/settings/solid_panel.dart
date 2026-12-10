import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:intl/intl.dart';

import '../../app/theme.dart';
import '../../app/widgets.dart';
import '../solid/solid_pod.dart';

/// Settings › Solid pod (desktop apps): connect a pod, choose the address book,
/// and see how syncing goes. Optional: nothing reaches a pod until connected.
class SolidPanel extends ConsumerStatefulWidget {
  const SolidPanel({super.key});

  /// Providers to offer with one click.
  static const providers = ['solidcommunity.net', 'login.inrupt.com', 'solidweb.org', 'teamid.live'];

  @override
  ConsumerState<SolidPanel> createState() => _SolidPanelState();
}

class _SolidPanelState extends ConsumerState<SolidPanel> {
  final _input = TextEditingController();

  @override
  void dispose() {
    _input.dispose();
    super.dispose();
  }

  void _connect([String? value]) {
    final v = (value ?? _input.text).trim();
    if (v.isEmpty) return;
    ref.read(solidProvider.notifier).connect(v);
  }

  /// Asks for the address of an address book CardKeep didn't find, then syncs with it.
  Future<void> _openOther(BuildContext context) async {
    final address = await showDialog<String>(context: context, builder: (_) => const AddressBookAddressDialog());
    if (address == null || address.trim().isEmpty || !mounted) return;
    await ref.read(solidProvider.notifier).openBook(address);
  }

  @override
  Widget build(BuildContext context) {
    final s = ref.watch(solidProvider);
    final c = ref.read(solidProvider.notifier);
    final problem = s.problem == null
        ? null
        : Padding(
            padding: const EdgeInsets.only(top: 10),
            child: Text(s.problem!, style: AppText.secondary.copyWith(color: Tokens.amberFg)),
          );

    return Panel(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: switch (s.phase) {
          SolidPhase.off => [
            Text(
              'Keep your contacts in your own Solid pod as well, and sync this computer with others through it. '
              'They are stored as a private address book that SolidOS and other Solid apps can open; edits made '
              'there come back here. Card photos stay on this computer.',
              style: AppText.secondary,
            ),
            const SizedBox(height: 12),
            TextField(
              controller: _input,
              decoration: const InputDecoration(
                labelText: 'Your WebID or pod provider',
                hintText: 'https://you.solidcommunity.net/profile/card#me',
              ),
              onSubmitted: _connect,
            ),
            const SizedBox(height: 8),
            Wrap(
              spacing: 6,
              runSpacing: 6,
              children: [
                for (final p in SolidPanel.providers) ActionChip(label: Text(p), onPressed: () => _connect(p)),
              ],
            ),
            const SizedBox(height: 12),
            FilledButton.icon(onPressed: _connect, icon: const Icon(Icons.login), label: const Text('Connect')),
            ?problem,
          ],
          SolidPhase.signingIn => [
            const LinearProgressIndicator(),
            const SizedBox(height: 12),
            Text(
              'Finish signing in in your browser. Your pod provider asks whether CardKeep may use your pod; '
              'CardKeep never sees your password.',
              style: AppText.secondary,
            ),
            const SizedBox(height: 8),
            TextButton(onPressed: c.cancelSignIn, child: const Text('Cancel')),
          ],
          SolidPhase.choosing => [
            Text('Signed in as ${s.webId}', style: AppText.bodyStrong),
            const SizedBox(height: 8),
            Text(
              s.books.isEmpty
                  ? 'CardKeep found no address book in your pod. It can make a private one and copy your contacts '
                        'into it, or sync with one that is somewhere else.'
                  : 'Sync with an address book already in your pod (its contacts come into CardKeep too), or make a new one.',
              style: AppText.secondary,
            ),
            const SizedBox(height: 8),
            for (final b in s.books)
              ListTile(
                contentPadding: EdgeInsets.zero,
                leading: const Icon(Icons.contacts_outlined),
                title: Text(b.title),
                subtitle: Text(b.folder, overflow: TextOverflow.ellipsis),
                trailing: OutlinedButton(onPressed: () => c.useBook(b), child: const Text('Use this')),
              ),
            const SizedBox(height: 8),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                FilledButton.icon(
                  onPressed: s.progress == null ? c.createBook : null,
                  icon: const Icon(Icons.create_new_folder_outlined),
                  label: const Text('Make a new private address book'),
                ),
                OutlinedButton(
                  onPressed: s.progress == null ? () => _openOther(context) : null,
                  child: const Text('Use another address book…'),
                ),
                TextButton(onPressed: c.disconnect, child: const Text('Cancel')),
              ],
            ),
            if (s.progress != null) ...[const SizedBox(height: 8), Text(s.progress!, style: AppText.secondary)],
            ?problem,
          ],
          SolidPhase.ready || SolidPhase.syncing => [
            Row(
              children: [
                Icon(Icons.cloud_done_outlined, color: Tokens.brassText),
                const SizedBox(width: 10),
                Expanded(child: Text(s.book?.title ?? 'Address book', style: AppText.bodyStrong)),
              ],
            ),
            const SizedBox(height: 4),
            Text('${s.book?.folder ?? ''}\nSigned in as ${s.webId}', style: AppText.secondary),
            const SizedBox(height: 8),
            if (s.phase == SolidPhase.syncing) ...[
              const LinearProgressIndicator(),
              const SizedBox(height: 6),
              Text(s.progress ?? 'Syncing…', style: AppText.secondary),
            ] else
              Text(_lastLine(s), style: AppText.secondary),
            if ((s.last?.conflicts ?? 0) > 0)
              TextButton(
                onPressed: () => context.push('/sync/conflicts'),
                child: Text(
                  'Choose for ${s.last!.conflicts} field${s.last!.conflicts == 1 ? '' : 's'} changed on both sides',
                ),
              ),
            const SizedBox(height: 8),
            Row(
              children: [
                Text('Sync automatically', style: AppText.body),
                const SizedBox(width: 12),
                DropdownButton<int>(
                  value: s.autoMinutes,
                  items: const [
                    DropdownMenuItem(value: 0, child: Text('Off')),
                    DropdownMenuItem(value: 5, child: Text('Every 5 minutes')),
                    DropdownMenuItem(value: 10, child: Text('Every 10 minutes')),
                    DropdownMenuItem(value: 30, child: Text('Every 30 minutes')),
                    DropdownMenuItem(value: 60, child: Text('Every hour')),
                  ],
                  onChanged: (v) => c.setAutoMinutes(v ?? 10),
                ),
              ],
            ),
            const SizedBox(height: 8),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                FilledButton.icon(
                  onPressed: s.phase == SolidPhase.syncing ? null : c.sync,
                  icon: const Icon(Icons.sync),
                  label: const Text('Sync now'),
                ),
                TextButton(
                  onPressed: () async {
                    final ok = await confirm(
                      context,
                      title: 'Disconnect the pod?',
                      message:
                          'CardKeep stops syncing with your pod and forgets the login on this computer. Your contacts '
                          'stay here and in the pod.',
                      action: 'Disconnect',
                    );
                    if (ok) await c.disconnect();
                  },
                  child: const Text('Disconnect'),
                ),
              ],
            ),
            ?problem,
          ],
        },
      ),
    );
  }

  static String _lastLine(SolidState s) {
    final l = s.last;
    if (l == null) return 'Not synced yet.';
    final when = DateFormat('MMM d, h:mm a').format(l.at);
    final what = [
      if (l.fromPod > 0) '${l.fromPod} change${l.fromPod == 1 ? '' : 's'} from the pod',
      if (l.toPod > 0) '${l.toPod} document${l.toPod == 1 ? '' : 's'} written',
    ];
    return 'Synced $when${what.isEmpty ? ', nothing new' : ': ${what.join(', ')}'}.';
  }
}

/// "Use another address book": the address of one CardKeep didn't find by itself.
class AddressBookAddressDialog extends StatefulWidget {
  const AddressBookAddressDialog({super.key});

  @override
  State<AddressBookAddressDialog> createState() => _AddressBookAddressDialogState();
}

class _AddressBookAddressDialogState extends State<AddressBookAddressDialog> {
  final _address = TextEditingController();

  @override
  void dispose() {
    _address.dispose();
    super.dispose();
  }

  void _done() => Navigator.of(context).pop(_address.text.trim());

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: const Text('Use another address book'),
    content: SizedBox(
      width: 440,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            'Paste the address of the address book\'s folder or its index.ttl. In SolidOS, open the address book '
            'and copy the address from the browser.',
            style: AppText.secondary,
          ),
          const SizedBox(height: 12),
          TextField(
            controller: _address,
            autofocus: true,
            keyboardType: TextInputType.url,
            decoration: const InputDecoration(
              labelText: 'Address book',
              hintText: 'https://you.solidcommunity.net/contacts/',
            ),
            onSubmitted: (_) => _done(),
          ),
        ],
      ),
    ),
    actions: [
      TextButton(onPressed: () => Navigator.of(context).pop(), child: const Text('Cancel')),
      ListenableBuilder(
        listenable: _address,
        builder: (context, _) =>
            FilledButton(onPressed: _address.text.trim().isEmpty ? null : _done, child: const Text('Use this')),
      ),
    ],
  );
}
