import AVFoundation
import Cocoa
import CoreImage
import FlutterMacOS
import ImageIO

/// The Mac's webcam for reading the phone's pairing QR code. The `camera` plugin has
/// no macOS side, so the runner answers `cardkeep/webcam` itself (MacWebcamSource in
/// lib/features/sync/webcam/mac_webcam_source.dart):
///
///   open  -> "ready" | "none" | "denied" | "busy"  (asks for access the first time)
///   frame -> the next picture as JPEG bytes (nil if the camera is not running)
///   close -> stops the camera and lets go of it
///
/// Frames are only encoded when Dart asks (three or four times a second), and
/// nothing is written to disk.
final class WebcamChannel: NSObject, AVCaptureVideoDataOutputSampleBufferDelegate {
  private let channel: FlutterMethodChannel
  private let queue = DispatchQueue(label: "com.axialforge.cardkeep.webcam")
  private let context = CIContext(options: [.useSoftwareRenderer: false])
  private var session: AVCaptureSession?
  /// Waiting for the next frame; touched only on [queue].
  private var pending: FlutterResult?

  init(messenger: FlutterBinaryMessenger) {
    channel = FlutterMethodChannel(name: "cardkeep/webcam", binaryMessenger: messenger)
    super.init()
    channel.setMethodCallHandler { [weak self] call, result in
      guard let self else { return result(nil) }
      switch call.method {
      case "open": self.open(result)
      case "frame": self.frame(result)
      case "close":
        self.close()
        result(nil)
      default: result(FlutterMethodNotImplemented)
      }
    }
  }

  private func open(_ result: @escaping FlutterResult) {
    switch AVCaptureDevice.authorizationStatus(for: .video) {
    case .authorized:
      start(result)
    case .notDetermined:
      AVCaptureDevice.requestAccess(for: .video) { granted in
        DispatchQueue.main.async {
          if granted { self.start(result) } else { result("denied") }
        }
      }
    default:
      result("denied")
    }
  }

  private func start(_ result: @escaping FlutterResult) {
    close()
    guard let device = AVCaptureDevice.default(for: .video) else { return result("none") }
    queue.async {
      let session = AVCaptureSession()
      session.beginConfiguration()
      // 1280x720, as on Windows: sharp enough to read a QR across the desk, and
      // webcams usually focus and expose faster there than at their top mode.
      if session.canSetSessionPreset(.hd1280x720) {
        session.sessionPreset = .hd1280x720
      } else if session.canSetSessionPreset(.high) {
        session.sessionPreset = .high
      }
      do {
        let input = try AVCaptureDeviceInput(device: device)
        guard session.canAddInput(input) else { throw WebcamError.busy }
        session.addInput(input)
      } catch {
        session.commitConfiguration()
        DispatchQueue.main.async { result("busy") }
        return
      }
      let output = AVCaptureVideoDataOutput()
      output.alwaysDiscardsLateVideoFrames = true
      output.videoSettings = [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA]
      output.setSampleBufferDelegate(self, queue: self.queue)
      guard session.canAddOutput(output) else {
        session.commitConfiguration()
        DispatchQueue.main.async { result("busy") }
        return
      }
      session.addOutput(output)
      session.commitConfiguration()
      session.startRunning()
      let running = session.isRunning
      DispatchQueue.main.async {
        if running {
          self.session = session
          result("ready")
        } else {
          result("busy")
        }
      }
    }
  }

  private func frame(_ result: @escaping FlutterResult) {
    guard session != nil else { return result(nil) }
    queue.async {
      // One request at a time; an older one that is still waiting gets nothing.
      if let old = self.pending { DispatchQueue.main.async { old(nil) } }
      self.pending = result
    }
  }

  func close() {
    let session = self.session
    self.session = nil
    queue.async {
      if let waiting = self.pending {
        self.pending = nil
        DispatchQueue.main.async { waiting(nil) }
      }
      guard let session else { return }
      session.stopRunning()
      for input in session.inputs { session.removeInput(input) }
      for output in session.outputs { session.removeOutput(output) }
    }
  }

  /// Runs on [queue] for every camera frame; encodes one only when Dart is waiting.
  func captureOutput(
    _ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer, from connection: AVCaptureConnection
  ) {
    guard let result = pending, let pixels = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }
    pending = nil
    let space = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
    let jpeg = context.jpegRepresentation(
      of: CIImage(cvPixelBuffer: pixels), colorSpace: space,
      options: [kCGImageDestinationLossyCompressionQuality as CIImageRepresentationOption: 0.85])
    DispatchQueue.main.async { result(jpeg.map { FlutterStandardTypedData(bytes: $0) }) }
  }

  private enum WebcamError: Error { case busy }
}
