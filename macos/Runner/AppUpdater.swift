import Cocoa
import FlutterMacOS
import Sparkle

/// Counterpart of `lib/platform/mac_updater.dart`: Sparkle loads, checks and
/// installs a new version. It only does so when the app tells it to, and the app
/// shows how far it is. There is one for all windows.
///
/// Where it looks and which key it trusts is in Info.plist. Without a key it is
/// off.
final class AppUpdater: NSObject {
  static let shared = AppUpdater()

  /// The names are those of `UpdateStep` in Dart.
  private enum Step: String {
    case none, loading, ready, restarting, failed
  }

  private lazy var updater = SPUUpdater(
    hostBundle: Bundle.main, applicationBundle: Bundle.main, userDriver: self, delegate: nil)

  /// `nil` until someone has asked.
  private var isAble: Bool?
  private var step = Step.none
  private var version: String?
  private var progress: Double?
  private var problem: String?

  /// Nobody learns about a problem.
  private var isQuiet = false
  private var expected: UInt64 = 0
  private var received: UInt64 = 0

  private var stop: (() -> Void)?
  /// Sparkle waits for this answer, and installs when the app ends if there is
  /// none.
  private var answer: ((SPUUserUpdateChoice) -> Void)?
  /// Asks the app to quit once more.
  private var retry: (() -> Void)?

  func channel(to messenger: FlutterBinaryMessenger) -> FlutterMethodChannel {
    let channel = FlutterMethodChannel(name: "punktir/update", binaryMessenger: messenger)
    channel.setMethodCallHandler { [weak self] call, result in
      let values = call.arguments as? [String: Any]
      switch call.method {
      case "start":
        result(self?.start())
      case "fetch":
        self?.fetch(
          values?["version"] as? String, isQuiet: values?["isQuiet"] as? Bool ?? false)
        result(nil)
      case "cancel":
        self?.cancel()
        result(nil)
      case "restart":
        self?.restart()
        result(nil)
      case "forget":
        if self?.step == .failed { self?.show(.none) }
        result(nil)
      default:
        result(FlutterMethodNotImplemented)
      }
    }
    return channel
  }

  private func start() -> [String: Any]? {
    if isAble == nil {
      isAble = false
      let key = Bundle.main.object(forInfoDictionaryKey: "SUPublicEDKey") as? String
      if let key = key, !key.isEmpty {
        do {
          updater.userAgentString = "Punktir"
          try updater.start()
          isAble = true
        } catch {
          NSLog("Update: %@", error.localizedDescription)
        }
      }
    }
    return isAble == true ? state : nil
  }

  private var state: [String: Any] {
    var values: [String: Any] = ["step": step.rawValue]
    values["version"] = version
    values["progress"] = progress
    values["problem"] = problem
    return values
  }

  private func show(_ step: Step, progress: Double? = nil, problem: String? = nil) {
    // In steps of a hundredth, that is as much as anyone sees.
    let rounded = progress.map { ($0 * 100).rounded(.down) / 100 }
    if step == self.step && rounded == self.progress && problem == self.problem { return }
    self.step = step
    self.progress = rounded
    self.problem = problem
    for window in EditorWindows.shared.list {
      window.updates?.invokeMethod("state", arguments: state)
    }
  }

  private func fetch(_ version: String?, isQuiet: Bool) {
    guard isAble == true, step == .none || step == .failed, updater.canCheckForUpdates else {
      return
    }
    self.version = version
    self.isQuiet = isQuiet
    expected = 0
    received = 0
    show(.loading)
    updater.checkForUpdates()
  }

  private func cancel() {
    guard step == .loading else { return }
    let stop = self.stop
    self.stop = nil
    show(.none)
    stop?()
  }

  private func restart() {
    guard step == .ready else { return }
    show(.restarting)
    if let answer = answer {
      self.answer = nil
      answer(.install)
    } else {
      retry?()
    }
  }

  /// A window did not agree to close. Sparkle goes on waiting for the end of the
  /// app.
  func stay() {
    if step == .restarting { show(.ready) }
  }

  private func fail(_ error: Error) {
    NSLog("Update: %@", "\(error)")
    if step != .loading && step != .restarting && step != .ready { return }
    show(isQuiet ? .none : .failed, problem: isQuiet ? nil : error.localizedDescription)
  }
}

/// What Sparkle would show in windows of its own.
extension AppUpdater: SPUUserDriver {
  func show(
    _ request: SPUUpdatePermissionRequest, reply: @escaping (SUUpdatePermissionResponse) -> Void
  ) {
    // The app looks for updates itself.
    reply(SUUpdatePermissionResponse(automaticUpdateChecks: false, sendSystemProfile: false))
  }

  func showUserInitiatedUpdateCheck(cancellation: @escaping () -> Void) {
    stop = cancellation
  }

  func showUpdateFound(
    with item: SUAppcastItem, state: SPUUserUpdateState,
    reply: @escaping (SPUUserUpdateChoice) -> Void
  ) {
    stop = nil
    version = item.displayVersionString
    if step != .loading {
      reply(.dismiss)
    } else if state.stage == .installing {
      // From an earlier start. “Install” would quit the app right away.
      answer = reply
      show(.ready)
    } else {
      reply(.install)
    }
  }

  func showUpdateReleaseNotes(with downloadData: SPUDownloadData) {}
  func showUpdateReleaseNotesFailedToDownloadWithError(_ error: Error) {}

  func showUpdateNotFoundWithError(_ error: Error, acknowledgement: @escaping () -> Void) {
    fail(error)
    acknowledgement()
  }

  func showUpdaterError(_ error: Error, acknowledgement: @escaping () -> Void) {
    fail(error)
    acknowledgement()
  }

  func showDownloadInitiated(cancellation: @escaping () -> Void) {
    stop = cancellation
  }

  func showDownloadDidReceiveExpectedContentLength(_ expectedContentLength: UInt64) {
    expected = expectedContentLength
    received = 0
  }

  func showDownloadDidReceiveData(ofLength length: UInt64) {
    received += length
    if step == .loading && expected > 0 {
      show(.loading, progress: min(1, Double(received) / Double(expected)))
    }
  }

  func showDownloadDidStartExtractingUpdate() {
    // It can no longer be stopped, and it only takes a moment.
    stop = nil
  }

  func showExtractionReceivedProgress(_ progress: Double) {}

  func showReady(toInstallAndRelaunch reply: @escaping (SPUUserUpdateChoice) -> Void) {
    // Canceled while it was unpacking.
    if step != .loading { return reply(.skip) }
    answer = reply
    show(.ready)
  }

  func showInstallingUpdate(
    withApplicationTerminated applicationTerminated: Bool,
    retryTerminatingApplication: @escaping () -> Void
  ) {
    retry = retryTerminatingApplication
  }

  func showUpdateInstalledAndRelaunched(_ relaunched: Bool, acknowledgement: @escaping () -> Void) {
    acknowledgement()
  }

  func dismissUpdateInstallation() {
    stop = nil
    answer = nil
    retry = nil
    if step == .loading || step == .ready || step == .restarting { show(.none) }
  }
}
