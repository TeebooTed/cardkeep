import Cocoa
import FlutterMacOS

/// Keeps the card photo folder open across launches. The sandbox lets CardKeep
/// into a folder the user chose only until it quits; a security-scoped bookmark
/// made while that access lasts lets the next launch back in without asking
/// again (CardFolderAccess in lib/features/desktop/card_folder.dart). Answers
/// `cardkeep/folder`:
///
///   remember {path}   -> bookmark (base64), made while access is granted
///   open {bookmark}   -> {path, stale}; access then lasts until CardKeep quits
///   forget {path}     -> lets go of the folder
final class FolderAccessChannel {
  private let channel: FlutterMethodChannel
  private var open: [String: URL] = [:]

  init(messenger: FlutterBinaryMessenger) {
    channel = FlutterMethodChannel(name: "cardkeep/folder", binaryMessenger: messenger)
    channel.setMethodCallHandler { [weak self] call, result in
      guard let self else { return result(nil) }
      let args = call.arguments as? [String: Any] ?? [:]
      switch call.method {
      case "remember":
        guard let path = args["path"] as? String else { return result(nil) }
        do {
          let data = try URL(fileURLWithPath: path, isDirectory: true).bookmarkData(
            options: [.withSecurityScope], includingResourceValuesForKeys: nil, relativeTo: nil)
          result(data.base64EncodedString())
        } catch {
          result(FlutterError(code: "bookmark", message: error.localizedDescription, details: nil))
        }
      case "open":
        guard let text = args["bookmark"] as? String, let data = Data(base64Encoded: text) else {
          return result(nil)
        }
        var stale = false
        do {
          let url = try URL(
            resolvingBookmarkData: data, options: [.withSecurityScope], relativeTo: nil,
            bookmarkDataIsStale: &stale)
          if self.open[url.path] == nil {
            guard url.startAccessingSecurityScopedResource() else {
              return result(FlutterError(code: "denied", message: "macOS refused the folder", details: nil))
            }
            self.open[url.path] = url
          }
          result(["path": url.path, "stale": stale])
        } catch {
          result(FlutterError(code: "bookmark", message: error.localizedDescription, details: nil))
        }
      case "forget":
        if let path = args["path"] as? String, let url = self.open.removeValue(forKey: path) {
          url.stopAccessingSecurityScopedResource()
        }
        result(nil)
      default:
        result(FlutterMethodNotImplemented)
      }
    }
  }
}
