import Cocoa
import FlutterMacOS
import WidgetKit

@main
class AppDelegate: FlutterAppDelegate {
  private var published = false
  private var pending: String?
  private var matrix: FlutterMethodChannel?

  func connectMatrix(_ messenger: FlutterBinaryMessenger) {
    let channel = FlutterMethodChannel(name: "recordmytime/matrixWidget", binaryMessenger: messenger)
    matrix = channel
    channel.setMethodCallHandler { [weak self] call, result in
      switch call.method {
      case "consume":
        let action = self?.pending
        self?.pending = nil
        result(action)
      case "refresh":
        guard let text = call.arguments as? String else {
          result(FlutterError(code: "matrix", message: "Missing snapshot", details: nil))
          return
        }
        MatrixCache.request(Data(text.utf8)) { data, changed in
          guard data != nil else {
            result(FlutterError(code: "matrix", message: "Snapshot not saved", details: nil))
            return
          }
          if changed || self?.published != true {
            self?.published = true
            if #available(macOS 11.0, *) {
              WidgetCenter.shared.reloadTimelines(ofKind: MatrixStore.kind)
            }
          }
          result(nil)
        }
      default: result(FlutterMethodNotImplemented)
      }
    }
  }

  override func application(_ application: NSApplication, open urls: [URL]) {
    guard let action = urls.compactMap(MatrixStore.action).last else {
      super.application(application, open: urls)
      return
    }
    pending = action
    mainFlutterWindow?.makeKeyAndOrderFront(nil)
    application.activate(ignoringOtherApps: true)
    matrix?.invokeMethod("available", arguments: nil)
  }

  override func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
    return true
  }

  override func applicationSupportsSecureRestorableState(_ app: NSApplication) -> Bool {
    return true
  }
}
