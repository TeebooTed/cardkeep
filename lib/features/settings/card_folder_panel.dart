import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart';

import '../../app/providers.dart';
import '../../app/theme.dart';
import '../../app/widgets.dart';
import '../desktop/card_folder.dart';
import '../desktop/desktop_actions.dart';

/// Settings › Card photos (Mac, Linux): the folder CardKeep reads card photos
/// from, what it last did, and the buttons to change, re-check or stop it.
class CardFolderPanel extends ConsumerWidget {
  const CardFolderPanel({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    if (!ref.watch(canReadCardsProvider)) {
      return Panel(
        child: Text(
          'This computer has no card reader, so card photos wait in the Review queue to be typed in. '
          'On Linux, install Tesseract (sudo apt install tesseract-ocr) and open CardKeep again.',
          style: AppText.secondary,
        ),
      );
    }
    final s = ref.watch(cardFolderProvider);
    final c = ref.read(cardFolderProvider.notifier);
    final status = switch (s.phase) {
      CardFolderPhase.none =>
        'Choose the folder your card photos go into. CardKeep reads every card in it, and new ones as they '
            'arrive: clear cards save to Contacts, the rest wait in Review. Each photo is read once, on this '
            'computer.',
      CardFolderPhase.missing => '${s.path} cannot be opened. Plug in its drive, or choose the folder again.',
      CardFolderPhase.reading || CardFolderPhase.ready =>
        s.summary ??
            (s.lastChecked == null
                ? 'Watching for new photos.'
                : 'Watching for new photos. Checked ${DateFormat('MMM d, h:mm a').format(s.lastChecked!)}.'),
    };
    return Panel(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (s.path != null) ...[
            Row(
              children: [
                Icon(Icons.folder_outlined, color: Tokens.brassText),
                const SizedBox(width: 10),
                Expanded(child: Text(s.path!, style: AppText.bodyStrong, overflow: TextOverflow.ellipsis)),
              ],
            ),
            const SizedBox(height: 6),
          ],
          Text(status, style: AppText.secondary),
          if (s.phase == CardFolderPhase.reading) ...[
            const SizedBox(height: 10),
            LinearProgressIndicator(value: s.found == 0 ? null : s.read / s.found),
          ],
          const SizedBox(height: 12),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              FilledButton.icon(
                onPressed: s.phase == CardFolderPhase.reading ? null : () => chooseCardFolder(ref),
                icon: const Icon(Icons.drive_folder_upload_outlined),
                label: Text(s.path == null ? 'Choose folder' : 'Change folder'),
              ),
              if (s.path != null) ...[
                OutlinedButton(
                  onPressed: s.phase == CardFolderPhase.ready || s.phase == CardFolderPhase.missing
                      ? () => s.phase == CardFolderPhase.missing ? c.start() : c.check()
                      : null,
                  child: const Text('Check now'),
                ),
                TextButton(
                  onPressed: () async {
                    final ok = await confirm(
                      context,
                      title: 'Stop reading this folder?',
                      message:
                          'CardKeep stops reading new photos from ${s.name}. The cards already read stay, and '
                          'nothing in the folder is changed.',
                      action: 'Stop',
                    );
                    if (ok) await c.forget();
                  },
                  child: const Text('Stop'),
                ),
              ],
            ],
          ),
        ],
      ),
    );
  }
}
