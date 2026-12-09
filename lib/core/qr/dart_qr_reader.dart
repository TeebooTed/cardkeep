import 'dart:io';
import 'dart:isolate';

import 'package:image/image.dart' as img;

import '../../scan/scan_pipeline.dart';
import 'qr_decoder.dart';

/// Reads a QR code on a card photo on the desktop, where ML Kit is not
/// available, with the same pure-Dart decoder the webcam pairing uses. It runs in
/// a background isolate and finds one code per card side (cards carry one).
class DartQrReader extends QrReader {
  @override
  Future<List<String>> read(String imagePath) async => [for (final (t, _) in await readWithBoxes(imagePath)) t];

  /// With where the code sits, so the card's logo cut-out leaves it alone.
  @override
  Future<List<(String, QrBox?)>> readWithBoxes(String imagePath) async {
    final bytes = await File(imagePath).readAsBytes();
    final hit = await Isolate.run(() {
      final image = img.decodeImage(bytes);
      return image == null ? null : QrDecoder.decodeWithBox(image);
    });
    return hit == null ? const [] : [(hit.text, hit.box)];
  }
}
