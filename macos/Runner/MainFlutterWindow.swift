import Cocoa
import FlutterMacOS
import window_manager

class MainFlutterWindow: NSWindow {
  /// The webcam for reading the phone's pairing code (WebcamChannel.swift).
  private var webcam: WebcamChannel?
  /// Card reading with Vision (OcrChannel.swift).
  private var ocr: OcrChannel?
  /// The card photo folder across launches (FolderAccessChannel.swift).
  private var folders: FolderAccessChannel?

  override func awakeFromNib() {
    let flutterViewController = FlutterViewController()
    let windowFrame = self.frame
    self.contentViewController = flutterViewController
    self.setFrame(windowFrame, display: true)

    RegisterGeneratedPlugins(registry: flutterViewController)
    webcam = WebcamChannel(messenger: flutterViewController.engine.binaryMessenger)
    ocr = OcrChannel(messenger: flutterViewController.engine.binaryMessenger)
    folders = FolderAccessChannel(messenger: flutterViewController.engine.binaryMessenger)

    super.awakeFromNib()
  }

  // Keeps the window hidden until DesktopWindow.init has put it back where it was
  // last time (window_manager's waitUntilReadyToShow), so it does not jump on launch.
  override public func order(_ place: NSWindow.OrderingMode, relativeTo otherWin: Int) {
    super.order(place, relativeTo: otherWin)
    hiddenWindowAtLaunch()
  }
}
