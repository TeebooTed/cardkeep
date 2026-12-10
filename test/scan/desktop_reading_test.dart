import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:card_organizer/core/images/image_store.dart';
import 'package:card_organizer/core/qr/dart_qr_reader.dart';
import 'package:card_organizer/parser/tesseract_ocr.dart';
import 'package:card_organizer/scan/quality.dart';
import 'package:card_organizer/scan/scan_pipeline.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;

/// The desktop reads card photos with no phone: the real pipeline (OpenCV finds
/// and straightens the card, Tesseract reads it, the QR is decoded, the parser
/// fills in the contact) on photos of cards lying on a desk at an angle.
/// test/fixtures/desktop_cards/truth.json says what each card says.
///
/// Needs Tesseract with English data; skipped where it is not installed
/// (`sudo apt install tesseract-ocr`). CI installs it.
void main() {
  final tesseract = TesseractOcrAdapter.find(appDir: Directory.current.path);
  if (tesseract == null) {
    test('desktop card reading', () {}, skip: 'Tesseract is not installed (sudo apt install tesseract-ocr)');
    return;
  }
  final truth = (jsonDecode(File('test/fixtures/desktop_cards/truth.json').readAsStringSync()) as Map)
      .cast<String, Map<String, dynamic>>();
  late Directory root;
  late ScanPipeline pipeline;

  setUp(() async {
    root = await Directory.systemTemp.createTemp('ck_desktop_read');
    pipeline = ScanPipeline(store: ImageStore(root), ocr: tesseract, qr: DartQrReader(), region: 'US');
  });

  tearDown(() async {
    try {
      await root.delete(recursive: true);
    } catch (_) {}
  });

  String digits(String? s) => (s ?? '').replaceAll(RegExp(r'\D'), '');

  for (final MapEntry(key: name, value: want) in truth.entries) {
    test('reads $name', () async {
      final photo = File('test/fixtures/desktop_cards/$name.jpg').readAsBytesSync();
      // As the desktop imports it: looking for every card in the photo.
      final sides = await pipeline.process(Uint8List.fromList(photo), pile: true, fromFile: true);
      expect(sides, hasLength(1), reason: 'one card in the photo, so one entry');
      final side = sides.single;
      final card = side.parsed;
      expect(card, isNotNull);
      final lines = side.ocr?.lines.map((l) => l.text).join(' | ');
      expect(card!.name?.value, '${want['first']} ${want['last']}', reason: lines);
      expect(card.emails.map((e) => e.value.toLowerCase()), contains(want['email']), reason: lines);
      expect(
        card.phones.map((p) => digits(p.value)),
        contains(digits(want['phone'] as String)),
        reason: lines,
      );
      expect(card.company?.value, want['company'], reason: lines);
      expect(card.title?.value, want['title'], reason: lines);
      if (want['qr'] == 'vcard') {
        expect(side.qrContact, isNotNull, reason: 'the vCard QR is read');
        // Where the code sits, so the logo cut-out leaves it alone: bottom right of
        // the straightened card (the code covers x 68-96%, y 40-90% of the card).
        final (l, t, w, h) = side.qrBoxes.single;
        final card = img.decodeJpg(File(ImageStore(root).rectified(side.hash).path).readAsBytesSync())!;
        expect(l / card.width, inInclusiveRange(0.6, 0.72));
        expect((l + w) / card.width, inInclusiveRange(0.92, 1.0));
        expect(t / card.height, inInclusiveRange(0.32, 0.44));
        expect((t + h) / card.height, inInclusiveRange(0.86, 1.0));
      }
      // A clear card saves itself. The one exception is safe: when the reader got a
      // letter of the name wrong and the email put it right, the card waits for a look.
      if (card.name!.needsReview) {
        expect(isCleanCard(side), isFalse, reason: 'a corrected name is never saved unseen');
      } else {
        expect(isCleanCard(side), isTrue, reason: 'a clear card saves itself: ${side.check} ${side.issues}');
      }
    }, timeout: const Timeout(Duration(minutes: 2)));
  }

  test('a photo of three cards on a desk becomes three entries, each read on its own', () async {
    final want = ((jsonDecode(File('test/fixtures/desktop_cards/pile/truth.json').readAsStringSync()) as Map)['three_cards'] as List)
        .cast<Map<String, dynamic>>();
    final photo = File('test/fixtures/desktop_cards/pile/three_cards.jpg').readAsBytesSync();
    final sides = await pipeline.process(Uint8List.fromList(photo), pile: true, fromFile: true);
    expect(sides, hasLength(3), reason: 'three cards found');
    final read = {for (final s in sides) s.parsed?.name?.value: s};
    for (final w in want) {
      final side = read['${w['first']} ${w['last']}'];
      expect(side, isNotNull, reason: 'found ${read.keys}');
      final card = side!.parsed!;
      expect(card.emails.map((e) => e.value.toLowerCase()), contains(w['email']));
      expect(card.company?.value, w['company']);
      expect(side.issues, isNot(contains(QualityIssue.tooSmall)), reason: 'a 12 MP photo has pixels to spare');
    }
  }, timeout: const Timeout(Duration(minutes: 2)));

  test('a low-resolution photo is read but waits in Review instead of saving itself', () async {
    final photo = img.decodeJpg(File('test/fixtures/desktop_cards/dana_light.jpg').readAsBytesSync())!;
    final small = img.encodeJpg(img.copyResize(photo, width: 1200), quality: 85);
    final side = (await pipeline.process(small, fromFile: true)).single;
    expect(side.issues, contains(QualityIssue.tooSmall), reason: 'the card is under 1400 px in the photo itself');
    expect(isCleanCard(side), isFalse);
  }, timeout: const Timeout(Duration(minutes: 2)));
}
