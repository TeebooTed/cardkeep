import Cocoa
import FlutterMacOS
import ImageIO
import Vision

/// Reads the text on a card photo with Apple's Vision framework, on the Mac, so
/// the desktop app needs no phone to read cards (VisionOcrAdapter in
/// lib/parser/vision_ocr.dart). Answers `cardkeep/ocr`:
///
///   recognize {path} -> [{text, left, top, width, height, confidence}]
///
/// Boxes are image pixels from the top left; confidence is 0..1. The work runs
/// off the main thread, and nothing leaves the Mac.
final class OcrChannel {
  private let channel: FlutterMethodChannel
  private let queue = DispatchQueue(label: "com.axialforge.cardkeep.ocr", qos: .userInitiated)

  init(messenger: FlutterBinaryMessenger) {
    channel = FlutterMethodChannel(name: "cardkeep/ocr", binaryMessenger: messenger)
    channel.setMethodCallHandler { [weak self] call, result in
      guard let self else { return result(nil) }
      guard call.method == "recognize" else { return result(FlutterMethodNotImplemented) }
      guard let args = call.arguments as? [String: Any], let path = args["path"] as? String else {
        return result(FlutterError(code: "args", message: "recognize needs a path", details: nil))
      }
      self.queue.async {
        let reply = Self.recognize(path: path)
        DispatchQueue.main.async { result(reply) }
      }
    }
  }

  private static func recognize(path: String) -> Any {
    let url = URL(fileURLWithPath: path) as CFURL
    guard let source = CGImageSourceCreateWithURL(url, nil),
      let image = CGImageSourceCreateImageAtIndex(source, 0, nil)
    else {
      return FlutterError(code: "image", message: "Could not open \(path)", details: nil)
    }
    let width = Double(image.width), height = Double(image.height)
    let request = VNRecognizeTextRequest()
    request.recognitionLevel = .accurate
    // Language correction "fixes" e-mail addresses, web addresses and names,
    // which are most of a card; the card parser does its own checking.
    request.usesLanguageCorrection = false
    // Small print on a card is still text worth having.
    request.minimumTextHeight = 0.015
    let handler = VNImageRequestHandler(cgImage: image, options: [:])
    do {
      try handler.perform([request])
    } catch {
      return FlutterError(code: "vision", message: error.localizedDescription, details: nil)
    }
    let observations = (request.results ?? []).sorted {
      // Top to bottom (Vision's y grows upwards), then left to right.
      let a = $0.boundingBox, b = $1.boundingBox
      if abs(a.midY - b.midY) > min(a.height, b.height) / 2 { return a.midY > b.midY }
      return a.minX < b.minX
    }
    var lines: [[String: Any]] = []
    for o in observations {
      guard let best = o.topCandidates(1).first else { continue }
      let box = o.boundingBox
      lines.append([
        "text": best.string,
        "left": box.minX * width,
        "top": (1 - box.maxY) * height,
        "width": box.width * width,
        "height": box.height * height,
        "confidence": Double(best.confidence),
      ])
    }
    return lines
  }
}
