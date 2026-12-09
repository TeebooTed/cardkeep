
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'webcam_source.dart';

/// [WebcamSource] on the Mac and Linux. The `camera` plugin has no macOS or Linux
/// side, so each runner owns a small camera of its own and answers on the
/// `cardkeep/webcam` channel: AVFoundation on the Mac (macos/Runner/WebcamChannel.swift),
/// V4L2 on Linux (linux/runner/webcam_channel.cc):
///
///  * `open`  → "ready", "none", "denied" or "busy" (asks for camera access the first time)
///  * `frame` → the newest picture as JPEG bytes, or null before the first one arrives
///  * `close` → stops the camera
///
/// The preview is the last still, so it moves at the scanner's pace (three or four
/// pictures a second): enough to aim the phone at the camera.
class NativeWebcamSource implements WebcamSource {
  static const channel = MethodChannel('cardkeep/webcam');

  final MethodChannel _channel;
  final ValueNotifier<Uint8List?> _last = ValueNotifier(null);
  bool _open = false;
  bool _taking = false;
  String? _detail;

  /// The longest wait for one picture.
  static const frameTimeout = Duration(seconds: 2);

  NativeWebcamSource({MethodChannel? channel}) : _channel = channel ?? NativeWebcamSource.channel;

  @override
  String? get detail => _detail;

  @override
  Future<WebcamOpen> open() async {
    _detail = null;
    try {
      final answer = await _channel.invokeMethod<String>('open');
      final result = switch (answer) {
        'ready' => WebcamOpen.ready,
        'none' => WebcamOpen.none,
        'denied' => WebcamOpen.denied,
        _ => WebcamOpen.busy,
      };
      _open = result == WebcamOpen.ready;
      return result;
    } on PlatformException catch (e) {
      _detail = e.message ?? e.code;
      return WebcamOpen.busy;
    } on MissingPluginException {
      // A build without the native camera: same as a Mac with no camera.
      return WebcamOpen.none;
    }
  }

  @override
  Future<Uint8List?> captureFrame() async {
    if (!_open || _taking) return null;
    _taking = true;
    try {
      // A camera that stops sending frames must not stall the scanner.
      final bytes = await _channel.invokeMethod<Uint8List>('frame').timeout(frameTimeout, onTimeout: () => null);
      if (bytes != null && bytes.isNotEmpty && _open) _last.value = bytes;
      return bytes == null || bytes.isEmpty ? null : bytes;
    } catch (_) {
      return null;
    } finally {
      _taking = false;
    }
  }

  @override
  Widget buildPreview(BuildContext context) => ValueListenableBuilder<Uint8List?>(
    valueListenable: _last,
    builder: (_, bytes, _) => bytes == null
        ? const SizedBox.shrink()
        : Image.memory(bytes, fit: BoxFit.cover, gaplessPlayback: true, excludeFromSemantics: true),
  );

  @override
  Future<void> close() async {
    final wasOpen = _open;
    _open = false;
    _last.value = null;
    if (!wasOpen) return;
    try {
      await _channel.invokeMethod<void>('close');
    } catch (_) {}
  }
}
