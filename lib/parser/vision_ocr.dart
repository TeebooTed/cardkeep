import 'package:flutter/services.dart';

import 'ocr.dart';

/// On-device card reading on the Mac with Apple's Vision framework (part of
/// macOS, nothing to install, nothing leaves the Mac). The runner answers
/// `cardkeep/ocr` (macos/Runner/OcrChannel.swift):
///
///  * `recognize` {path} → a list of lines, each {text, left, top, width, height,
///    confidence}, in image pixels from the top left, confidence 0..1.
class VisionOcrAdapter implements OcrAdapter {
  static const channel = MethodChannel('cardkeep/ocr');

  final MethodChannel _channel;
  VisionOcrAdapter({MethodChannel? channel}) : _channel = channel ?? VisionOcrAdapter.channel;

  @override
  Future<OcrPage> recognize(String imagePath) async {
    final raw = await _channel.invokeListMethod<Object?>('recognize', {'path': imagePath}) ?? const [];
    final lines = <OcrLine>[];
    for (final item in raw) {
      if (item is! Map) continue;
      final text = '${item['text'] ?? ''}'.trim();
      if (text.isEmpty) continue;
      double n(String k) => (item[k] as num?)?.toDouble() ?? 0;
      lines.add(
        OcrLine(
          text,
          left: n('left'),
          top: n('top'),
          width: n('width'),
          height: n('height'),
          confidence: (item['confidence'] as num?)?.toDouble(),
        ),
      );
    }
    // Vision lists lines top to bottom already; keep that order.
    return OcrPage(lines);
  }
}
