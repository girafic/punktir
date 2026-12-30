import Cocoa
import FlutterMacOS

@main
class AppDelegate: FlutterAppDelegate {
  private var isQuitting = false

  override func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
    return true
  }

  override func applicationSupportsSecureRestorableState(_ app: NSApplication) -> Bool {
    return true
  }

  /// Asks every window about unsaved changes. Flutter itself only asks the
  /// window that was opened last.
  override func applicationShouldTerminate(_ sender: NSApplication)
    -> NSApplication.TerminateReply
  {
    if isQuitting { return .terminateNow }
    EditorWindows.shared.mayQuit { [weak self] may in
      guard may else { return AppUpdater.shared.stay() }
      self?.isQuitting = true
      NSApp.terminate(nil)
    }
    // It comes back here once all have agreed.
    return .terminateCancel
  }

  /// Double click in the Finder, “Open with” and dropping on the icon in the
  /// Dock.
  override func application(_ application: NSApplication, open urls: [URL]) {
    EditorWindows.shared.receive(urls)
  }
}
