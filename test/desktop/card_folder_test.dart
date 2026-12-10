import 'dart:convert';
import 'dart:io';

import 'package:card_organizer/app/providers.dart';
import 'package:card_organizer/core/db/database.dart';
import 'package:card_organizer/core/images/image_store.dart';
import 'package:card_organizer/core/qr/dart_qr_reader.dart';
import 'package:card_organizer/features/desktop/card_folder.dart';
import 'package:card_organizer/parser/tesseract_ocr.dart';
import 'package:card_organizer/scan/scan_pipeline.dart';
import 'package:card_organizer/scan/scan_worker.dart';
import 'package:drift/drift.dart' show driftRuntimeOptions;
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

/// The desktop works without a phone: point it at a folder of card photos and
/// the cards become contacts. These run the real worker, pipeline, OpenCV and
/// Tesseract on photos of cards (test/fixtures/desktop_cards), so they are plain
/// `test()`s on real time. Skipped where Tesseract is not installed.
void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
  final tesseract = TesseractOcrAdapter.find(appDir: Directory.current.path);
  if (tesseract == null) {
    test('card photo folder', () {}, skip: 'Tesseract is not installed (sudo apt install tesseract-ocr)');
    return;
  }
  const fixtures = 'test/fixtures/desktop_cards';
  const photos = ['dana_light', 'marcus_dark', 'priya_qr', 'elena_serif'];

  late Directory tmp, folder;
  late AppDatabase db;
  late ProviderContainer c;

  ProviderContainer container() => ProviderContainer(
    overrides: [
      databaseProvider.overrideWithValue(db),
      imageStoreProvider.overrideWith((ref) async => ImageStore(Directory(p.join(tmp.path, 'cards')))),
      scanPipelineProvider.overrideWith(
        (ref) async => ScanPipeline(
          store: await ref.watch(imageStoreProvider.future),
          ocr: tesseract,
          qr: DartQrReader(),
          region: 'US',
        ),
      ),
    ],
  );

  /// Puts a fixture photo in the folder, dated a minute ago so it is settled.
  File put(String name, {String? as}) {
    final f = File(p.join(folder.path, '${as ?? name}.jpg'))..writeAsBytesSync(File('$fixtures/$name.jpg').readAsBytesSync());
    f.setLastModifiedSync(DateTime.now().subtract(const Duration(minutes: 1)));
    return f;
  }

  /// Waits until the folder is idle again (or [timeout]).
  Future<CardFolderState> idle(ProviderContainer c, {Duration timeout = const Duration(minutes: 2)}) async {
    final end = DateTime.now().add(timeout);
    while (DateTime.now().isBefore(end)) {
      await Future<void>.delayed(const Duration(milliseconds: 100));
      final s = c.read(cardFolderProvider);
      if (s.phase != CardFolderPhase.reading && c.read(scanWorkerStateProbe) == 0) return s;
    }
    fail('the folder was still reading after $timeout');
  }

  Future<List<String>> names() async => [
    for (final r in await db.customSelect("SELECT display_name FROM people WHERE deleted_at IS NULL ORDER BY display_name").get())
      r.read<String>('display_name'),
  ];

  setUp(() async {
    tmp = await Directory.systemTemp.createTemp('ck_card_folder');
    folder = await Directory(p.join(tmp.path, 'Card photos')).create();
    db = AppDatabase(NativeDatabase.memory());
    c = container();
    CardFolderController.debounce = const Duration(milliseconds: 200);
  });

  tearDown(() async {
    c.dispose();
    await db.close();
    try {
      await tmp.delete(recursive: true);
    } catch (_) {}
  });

  test('choosing a folder reads every card in it into Contacts, with no phone', () async {
    for (final n in photos) {
      put(n);
    }
    File(p.join(folder.path, 'notes.txt')).writeAsStringSync('not a photo');
    c.listen(cardFolderProvider, (_, _) {});
    await c.read(cardFolderProvider.notifier).choose(folder.path);
    final s = await idle(c);

    expect(s.phase, CardFolderPhase.ready);
    expect(s.found, 4, reason: 'four photos; the text file is not one');
    expect(s.read, 4);
    expect(s.added, 4, reason: 'every card reaches CardKeep: ${s.summary}');
    expect(s.failed, 0);
    // Clear cards save themselves; a card whose name the reader got a letter wrong
    // (and the email put right) waits in Review instead. Readers differ by version.
    expect(s.saved, greaterThanOrEqualTo(3), reason: s.summary);
    final saved = await names();
    expect(saved, hasLength(s.saved));
    expect(saved.toSet().difference({'Dana Reyes', 'Elena Vasquez', 'Marcus Chen', 'Priya Shah'}), isEmpty);
    final waiting = await db.customSelect('SELECT COUNT(*) AS n FROM cards WHERE person_id IS NULL').getSingle();
    expect(waiting.read<int>('n'), 4 - s.saved);
  }, timeout: const Timeout(Duration(minutes: 4)));

  test('a photo of several cards adds each card', () async {
    File(p.join(folder.path, 'expo table.jpg'))
      ..writeAsBytesSync(File('$fixtures/pile/three_cards.jpg').readAsBytesSync())
      ..setLastModifiedSync(DateTime.now().subtract(const Duration(minutes: 1)));
    c.listen(cardFolderProvider, (_, _) {});
    await c.read(cardFolderProvider.notifier).choose(folder.path);
    final s = await idle(c);
    expect(s.found, 1, reason: 'one photo');
    expect(s.added, 3, reason: 'three cards in it: ${s.summary}');
    final waiting = await db.customSelect('SELECT COUNT(*) AS n FROM cards WHERE person_id IS NULL').getSingle();
    expect((await names()).length + waiting.read<int>('n'), 3);
    // Clear cards save themselves; one the checks are unsure of waits in Review.
    expect(s.saved, greaterThanOrEqualTo(2), reason: s.summary);
    expect((await names()).toSet().difference({'Dana Reyes', 'Marcus Chen', 'Elena Vasquez'}), isEmpty);
  }, timeout: const Timeout(Duration(minutes: 3)));

  test('each photo is read once; a copy of a card already in CardKeep is not added again', () async {
    put('dana_light');
    c.listen(cardFolderProvider, (_, _) {});
    await c.read(cardFolderProvider.notifier).choose(folder.path);
    await idle(c);
    expect(await names(), ['Dana Reyes']);

    final before = c.read(cardFolderProvider).summary;
    await c.read(cardFolderProvider.notifier).check();
    var s = await idle(c);
    expect(s.summary, before, reason: 'nothing new on a second look: the last reading still shows');
    expect(await names(), ['Dana Reyes']);

    put('dana_light', as: 'IMG_2041 copy');
    await c.read(cardFolderProvider.notifier).check();
    s = await idle(c);
    expect(s.found, 1);
    expect(s.already, 1, reason: 'the same card in another file: ${s.summary}');
    expect(s.summary, '1 card photo read: 1 already in CardKeep');
    expect(await names(), ['Dana Reyes']);
  }, timeout: const Timeout(Duration(minutes: 4)));

  test('new photos dropped into the folder are read by themselves, once they have settled', () async {
    c.listen(cardFolderProvider, (_, _) {});
    await c.read(cardFolderProvider.notifier).choose(folder.path);
    await idle(c);
    expect(await names(), isEmpty);

    // A photo arriving now (as a sync tool writes it) is fresh: left alone until it settles.
    File(p.join(folder.path, 'marcus.jpg')).writeAsBytesSync(File('$fixtures/marcus_dark.jpg').readAsBytesSync());
    final end = DateTime.now().add(const Duration(seconds: 30));
    while (DateTime.now().isBefore(end) && (await names()).isEmpty) {
      await Future<void>.delayed(const Duration(milliseconds: 250));
    }
    await idle(c);
    expect(await names(), ['Marcus Chen']);
  }, timeout: const Timeout(Duration(minutes: 2)));

  test('the folder is remembered: the next launch reads only what is new', () async {
    put('dana_light');
    c.listen(cardFolderProvider, (_, _) {});
    await c.read(cardFolderProvider.notifier).choose(folder.path);
    await idle(c);
    c.dispose();

    // CardKeep closed; a photo arrived meanwhile.
    put('priya_qr');
    c = container();
    c.listen(cardFolderProvider, (_, _) {});
    await c.read(cardFolderProvider.notifier).start();
    final s = await idle(c);
    expect(s.path, folder.path);
    expect(s.found, 1, reason: 'Dana was read last time');
    expect(await names(), ['Dana Reyes', 'Priya Shah']);
    final saved = jsonDecode((await c.read(settingsRepoProvider).cardFolder())!) as Map;
    expect(saved['path'], folder.path);
  }, timeout: const Timeout(Duration(minutes: 4)));

  test('a folder that is gone says so; Stop forgets the folder but keeps the cards', () async {
    put('marcus_dark');
    c.listen(cardFolderProvider, (_, _) {});
    await c.read(cardFolderProvider.notifier).choose(folder.path);
    await idle(c);

    await folder.rename(p.join(tmp.path, 'moved'));
    await c.read(cardFolderProvider.notifier).check();
    expect(c.read(cardFolderProvider).phase, CardFolderPhase.missing);

    await c.read(cardFolderProvider.notifier).forget();
    expect(c.read(cardFolderProvider).phase, CardFolderPhase.none);
    expect(await c.read(settingsRepoProvider).cardFolder(), isNull);
    expect(await names(), ['Marcus Chen'], reason: 'the cards already read stay');
  }, timeout: const Timeout(Duration(minutes: 2)));
}

/// How many captures the worker still has, for [idle].
final scanWorkerStateProbe = Provider<int>((ref) => ref.watch(scanWorkerProvider).reading);
