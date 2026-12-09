import 'dart:ffi';
import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:ffi/ffi.dart';
import 'package:image/image.dart' as img;
import 'package:path/path.dart' as p;

import 'ocr.dart';

/// On-device card reading on Linux (and anywhere libtesseract is found), so the
/// desktop app reads card photos without a phone. It calls Tesseract's C API
/// (stable from 4.0 on) through FFI in a background isolate: the window never
/// waits on it, and nothing leaves the computer.
///
/// The Linux release carries libtesseract and English data beside the app
/// (lib/, data/tessdata/); a build from source uses the system's Tesseract
/// (`sudo apt install tesseract-ocr`).
class TesseractOcrAdapter implements OcrAdapter {
  /// libtesseract to open (a path, or a name the loader searches for).
  final String library;

  /// The folder holding `<language>.traineddata`.
  final String dataPath;

  final String language;

  const TesseractOcrAdapter({required this.library, required this.dataPath, this.language = 'eng'});

  /// Library names, newest first; the C API is the same in 4 and 5.
  static const libraryNames = ['libtesseract.so.5', 'libtesseract.so.4', 'libtesseract.so'];

  /// Where the language data may be: beside the app first, then the usual system places.
  static List<String> dataFolders({String? appDir, Map<String, String>? env}) {
    final e = env ?? Platform.environment;
    return [
      if (appDir != null) p.join(appDir, 'data', 'tessdata'),
      if (e['TESSDATA_PREFIX'] case final prefix? when prefix.isNotEmpty) ...[prefix, p.join(prefix, 'tessdata')],
      '/usr/share/tesseract-ocr/5/tessdata',
      '/usr/share/tesseract-ocr/4.00/tessdata',
      '/usr/share/tessdata',
      '/usr/local/share/tessdata',
    ];
  }

  /// The reader for this computer, or null when Tesseract or its English data
  /// is not there (the photos then wait in Review to be typed in, as before).
  static TesseractOcrAdapter? find({String? appDir, Map<String, String>? env, String language = 'eng'}) {
    final dir = appDir ?? p.dirname(Platform.resolvedExecutable);
    String? data;
    for (final d in dataFolders(appDir: dir, env: env)) {
      if (File(p.join(d, '$language.traineddata')).existsSync()) {
        data = d;
        break;
      }
    }
    if (data == null) return null;
    for (final name in libraryNames) {
      // The copy beside the app wins over the system's.
      for (final candidate in [p.join(dir, 'lib', name), name]) {
        if (candidate.contains('/') && !File(candidate).existsSync()) continue;
        try {
          DynamicLibrary.open(candidate);
          return TesseractOcrAdapter(library: candidate, dataPath: data, language: language);
        } on ArgumentError {
          // not on this system: try the next name
        }
      }
    }
    return null;
  }

  @override
  Future<OcrPage> recognize(String imagePath) {
    final lib = library, data = dataPath, lang = language;
    return Isolate.run(() => readLines(File(imagePath).readAsBytesSync(), library: lib, dataPath: data, language: lang));
  }

  /// Text lines below this size are read on a doubled copy: Tesseract wants
  /// capital letters at least about 20 px tall, and small card print can be less.
  static const minSide = 1200;

  /// Reads the text lines of an encoded picture. Runs on any isolate.
  static OcrPage readLines(Uint8List encoded, {required String library, required String dataPath, String language = 'eng'}) {
    final decoded = img.decodeImage(encoded);
    if (decoded == null) return const OcrPage([]);
    var image = decoded.numChannels == 3 && decoded.bitsPerChannel == 8 ? decoded : decoded.convert(numChannels: 3);
    var scale = 1.0;
    final longest = image.width > image.height ? image.width : image.height;
    if (longest < minSide) {
      scale = 2.0;
      image = img.copyResize(image, width: image.width * 2, height: image.height * 2, interpolation: img.Interpolation.cubic);
    }
    final rgb = image.getBytes(order: img.ChannelOrder.rgb);
    final api = _Tesseract(DynamicLibrary.open(library));
    final handle = api.create();
    final pixels = malloc<Uint8>(rgb.length);
    final path = dataPath.toNativeUtf8();
    final lang = language.toNativeUtf8();
    try {
      if (api.init3(handle, path, lang) != 0) {
        throw StateError('Tesseract could not load "$language" from $dataPath');
      }
      // Cards scatter short lines across the card: sparse-text mode finds them
      // all, where page mode drops lines it cannot fit into blocks.
      api.setPageSegMode(handle, _psmSparseText);
      pixels.asTypedList(rgb.length).setAll(0, rgb);
      api.setImage(handle, pixels, image.width, image.height, 3, image.width * 3);
      api.setSourceResolution(handle, 300);
      if (api.recognize(handle, nullptr) != 0) return const OcrPage([]);
      final it = api.getIterator(handle);
      if (it == nullptr) return const OcrPage([]);
      final lines = <OcrLine>[];
      final box = malloc<Int32>(4);
      try {
        final page = api.resultPageIterator(it);
        do {
          final textPtr = api.getUtf8Text(it, _rilTextline);
          if (textPtr == nullptr) continue;
          final text = textPtr.toDartString().trim();
          api.deleteText(textPtr);
          if (text.isEmpty) continue;
          if (api.boundingBox(page, _rilTextline, box, box + 1, box + 2, box + 3) == 0) continue;
          final conf = api.confidence(it, _rilTextline);
          lines.add(
            OcrLine(
              text,
              left: box[0] / scale,
              top: box[1] / scale,
              width: (box[2] - box[0]) / scale,
              height: (box[3] - box[1]) / scale,
              confidence: (conf / 100).clamp(0.0, 1.0),
            ),
          );
        } while (api.next(it, _rilTextline) != 0);
      } finally {
        malloc.free(box);
        api.deleteIterator(it);
      }
      return OcrPage(_inReadingOrder(lines));
    } finally {
      api.end(handle);
      api.delete(handle);
      malloc.free(pixels);
      malloc.free(path);
      malloc.free(lang);
    }
  }

  /// Sparse mode returns lines block by block; the parser reads top to bottom.
  static List<OcrLine> _inReadingOrder(List<OcrLine> lines) => [...lines]
    ..sort((a, b) {
      final ay = a.top + a.height / 2, by = b.top + b.height / 2;
      final sameRow = (ay - by).abs() < (a.height < b.height ? a.height : b.height) / 2;
      return sameRow ? a.left.compareTo(b.left) : ay.compareTo(by);
    });

  static const _psmSparseText = 11;
  static const _rilTextline = 2;
}

/// The few Tesseract C functions the reader needs (tesseract/capi.h).
class _Tesseract {
  _Tesseract(DynamicLibrary l)
    : create = l.lookupFunction<Pointer<Void> Function(), Pointer<Void> Function()>('TessBaseAPICreate'),
      delete = l.lookupFunction<Void Function(Pointer<Void>), void Function(Pointer<Void>)>('TessBaseAPIDelete'),
      end = l.lookupFunction<Void Function(Pointer<Void>), void Function(Pointer<Void>)>('TessBaseAPIEnd'),
      init3 = l.lookupFunction<
        Int32 Function(Pointer<Void>, Pointer<Utf8>, Pointer<Utf8>),
        int Function(Pointer<Void>, Pointer<Utf8>, Pointer<Utf8>)
      >('TessBaseAPIInit3'),
      setPageSegMode = l
          .lookupFunction<Void Function(Pointer<Void>, Int32), void Function(Pointer<Void>, int)>('TessBaseAPISetPageSegMode'),
      setImage = l.lookupFunction<
        Void Function(Pointer<Void>, Pointer<Uint8>, Int32, Int32, Int32, Int32),
        void Function(Pointer<Void>, Pointer<Uint8>, int, int, int, int)
      >('TessBaseAPISetImage'),
      setSourceResolution = l.lookupFunction<Void Function(Pointer<Void>, Int32), void Function(Pointer<Void>, int)>(
        'TessBaseAPISetSourceResolution',
      ),
      recognize = l.lookupFunction<Int32 Function(Pointer<Void>, Pointer<Void>), int Function(Pointer<Void>, Pointer<Void>)>(
        'TessBaseAPIRecognize',
      ),
      getIterator = l.lookupFunction<Pointer<Void> Function(Pointer<Void>), Pointer<Void> Function(Pointer<Void>)>(
        'TessBaseAPIGetIterator',
      ),
      resultPageIterator = l.lookupFunction<Pointer<Void> Function(Pointer<Void>), Pointer<Void> Function(Pointer<Void>)>(
        'TessResultIteratorGetPageIterator',
      ),
      getUtf8Text = l.lookupFunction<Pointer<Utf8> Function(Pointer<Void>, Int32), Pointer<Utf8> Function(Pointer<Void>, int)>(
        'TessResultIteratorGetUTF8Text',
      ),
      confidence = l.lookupFunction<Float Function(Pointer<Void>, Int32), double Function(Pointer<Void>, int)>(
        'TessResultIteratorConfidence',
      ),
      boundingBox = l.lookupFunction<
        Int32 Function(Pointer<Void>, Int32, Pointer<Int32>, Pointer<Int32>, Pointer<Int32>, Pointer<Int32>),
        int Function(Pointer<Void>, int, Pointer<Int32>, Pointer<Int32>, Pointer<Int32>, Pointer<Int32>)
      >('TessPageIteratorBoundingBox'),
      next = l.lookupFunction<Int32 Function(Pointer<Void>, Int32), int Function(Pointer<Void>, int)>('TessResultIteratorNext'),
      deleteIterator = l.lookupFunction<Void Function(Pointer<Void>), void Function(Pointer<Void>)>(
        'TessResultIteratorDelete',
      ),
      deleteText = l.lookupFunction<Void Function(Pointer<Utf8>), void Function(Pointer<Utf8>)>('TessDeleteText');

  final Pointer<Void> Function() create;
  final void Function(Pointer<Void>) delete, end, deleteIterator;
  final int Function(Pointer<Void>, Pointer<Utf8>, Pointer<Utf8>) init3;
  final void Function(Pointer<Void>, int) setPageSegMode, setSourceResolution;
  final void Function(Pointer<Void>, Pointer<Uint8>, int, int, int, int) setImage;
  final int Function(Pointer<Void>, Pointer<Void>) recognize;
  final Pointer<Void> Function(Pointer<Void>) getIterator, resultPageIterator;
  final Pointer<Utf8> Function(Pointer<Void>, int) getUtf8Text;
  final double Function(Pointer<Void>, int) confidence;
  final int Function(Pointer<Void>, int, Pointer<Int32>, Pointer<Int32>, Pointer<Int32>, Pointer<Int32>) boundingBox;
  final int Function(Pointer<Void>, int) next;
  final void Function(Pointer<Utf8>) deleteText;
}
