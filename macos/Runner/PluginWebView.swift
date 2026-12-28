import Cocoa
import FlutterMacOS
import WebKit

/// Page in the window of a plugin, counterpart of
/// `lib/ui/plugin_web_view.dart`.
///
/// It runs in a separate process of WebKit and cannot reach anything in the app
/// except the channel for messages.
final class PluginWebViewFactory: NSObject, FlutterPlatformViewFactory {
  static let viewType = "punktir/plugin_page"

  static func register(with registrar: FlutterPluginRegistrar) {
    registrar.register(
      PluginWebViewFactory(messenger: registrar.messenger), withId: viewType)
  }

  private let messenger: FlutterBinaryMessenger

  private init(messenger: FlutterBinaryMessenger) {
    self.messenger = messenger
  }

  func createArgsCodec() -> (FlutterMessageCodec & NSObjectProtocol)? {
    FlutterStandardMessageCodec.sharedInstance()
  }

  func create(withViewIdentifier id: Int64, arguments: Any?) -> NSView {
    PluginPage(
      messenger: messenger, id: id, options: arguments as? [String: Any] ?? [:])
  }
}

final class PluginPage: NSView, WKNavigationDelegate, WKUIDelegate, WKScriptMessageHandler {
  private let channel: FlutterMethodChannel
  private let page: WKWebView
  private let allowsDownloads: Bool
  private let cancel: String
  private var isLoading = true
  private var clicks: Any?

  init(messenger: FlutterBinaryMessenger, id: Int64, options: [String: Any]) {
    channel = FlutterMethodChannel(
      name: "\(PluginWebViewFactory.viewType)/\(id)", binaryMessenger: messenger)
    allowsDownloads = options["downloads"] as? Bool ?? false
    cancel = options["cancel"] as? String ?? "Cancel"

    let configuration = WKWebViewConfiguration()
    #if DEBUG
      configuration.preferences.setValue(true, forKey: "developerExtrasEnabled")
    #endif
    page = WKWebView(frame: .zero, configuration: configuration)
    super.init(frame: .zero)

    // Otherwise the reference back would be strong, and the page would stay
    // forever.
    configuration.userContentController.add(WeakHandler(self), name: "plugin")
    page.navigationDelegate = self
    page.uiDelegate = self
    page.autoresizingMask = [.width, .height]
    page.frame = bounds
    addSubview(page)

    channel.setMethodCallHandler { [weak self] call, result in
      // The names belong to functions in `assets/plugins/window.html`.
      if ["receive", "tint"].contains(call.method), let text = call.arguments as? String {
        self?.run(call.method, with: text)
      }
      result(nil)
    }
    if let html = options["html"] as? String {
      let base = (options["base"] as? String).flatMap(URL.init(string:))
      page.loadHTMLString(html, baseURL: base)
    }
  }

  required init?(coder: NSCoder) {
    fatalError("Only created by Flutter")
  }

  deinit {
    if let clicks = clicks { NSEvent.removeMonitor(clicks) }
    channel.setMethodCallHandler(nil)
    page.stopLoading()
  }

  /// `text` is JSON and therefore valid JavaScript too.
  private func run(_ function: String, with text: String) {
    page.evaluateJavaScript("\(function)(\(text)); undefined", completionHandler: nil)
  }

  func userContentController(
    _ controller: WKUserContentController, didReceive message: WKScriptMessage
  ) {
    // The page of the plugin itself is in a frame and only talks to the shell
    // around it.
    guard message.frameInfo.isMainFrame, let text = message.body as? String else { return }
    channel.invokeMethod("message", arguments: text)
  }

  // MARK: - Keyboard

  // Flutter does not take it back when someone clicks beside the page or it
  // disappears. The shortcuts would continue to go to the page then.

  override func viewDidMoveToWindow() {
    super.viewDidMoveToWindow()
    guard window != nil, clicks == nil else { return }
    clicks = NSEvent.addLocalMonitorForEvents(
      matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown]
    ) { [weak self] event in
      if let self = self, event.window === self.window,
        !self.bounds.contains(self.convert(event.locationInWindow, from: nil))
      {
        self.returnKeyboard()
      }
      return event
    }
  }

  override func viewWillMove(toWindow newWindow: NSWindow?) {
    if newWindow == nil { returnKeyboard() }
    super.viewWillMove(toWindow: newWindow)
  }

  private func returnKeyboard() {
    guard let window = window, let holder = window.firstResponder as? NSView,
      holder.isDescendant(of: self)
    else { return }
    // The class is not public.
    var view = superview
    while let next = view, next.className != "FlutterView" { view = next.superview }
    window.makeFirstResponder(view)
  }

  // MARK: - Where the page may go

  func webView(
    _ webView: WKWebView, decidePolicyFor action: WKNavigationAction,
    decisionHandler: @escaping (WKNavigationActionPolicy) -> Void
  ) {
    if #available(macOS 11.3, *), action.shouldPerformDownload {
      decisionHandler(allowsDownloads ? .download : .cancel)
      return
    }
    // Only the frame may go elsewhere, the shell stays.
    guard action.targetFrame?.isMainFrame ?? false else {
      decisionHandler(.allow)
      return
    }
    if isLoading {
      isLoading = false
      decisionHandler(.allow)
    } else {
      openOutside(action.request.url)
      decisionHandler(.cancel)
    }
  }

  func webView(
    _ webView: WKWebView, decidePolicyFor response: WKNavigationResponse,
    decisionHandler: @escaping (WKNavigationResponsePolicy) -> Void
  ) {
    if response.canShowMIMEType {
      decisionHandler(.allow)
    } else if #available(macOS 11.3, *), allowsDownloads {
      decisionHandler(.download)
    } else {
      decisionHandler(.cancel)
    }
  }

  func webView(
    _ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration,
    for action: WKNavigationAction, windowFeatures: WKWindowFeatures
  ) -> WKWebView? {
    openOutside(action.request.url)
    return nil
  }

  private func openOutside(_ url: URL?) {
    guard let url = url, ["http", "https", "mailto"].contains(url.scheme ?? "") else { return }
    channel.invokeMethod("open", arguments: url.absoluteString)
  }

  // MARK: - Questions of the page

  func webView(
    _ webView: WKWebView, runJavaScriptAlertPanelWithMessage message: String,
    initiatedByFrame frame: WKFrameInfo, completionHandler: @escaping () -> Void
  ) {
    ask(message, buttons: ["OK"]) { _ in completionHandler() }
  }

  func webView(
    _ webView: WKWebView, runJavaScriptConfirmPanelWithMessage message: String,
    initiatedByFrame frame: WKFrameInfo, completionHandler: @escaping (Bool) -> Void
  ) {
    ask(message, buttons: ["OK", cancel]) { completionHandler($0) }
  }

  func webView(
    _ webView: WKWebView, runJavaScriptTextInputPanelWithPrompt prompt: String,
    defaultText: String?, initiatedByFrame frame: WKFrameInfo,
    completionHandler: @escaping (String?) -> Void
  ) {
    let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 260, height: 24))
    field.stringValue = defaultText ?? ""
    ask(prompt, buttons: ["OK", cancel], accessory: field) {
      completionHandler($0 ? field.stringValue : nil)
    }
  }

  private func ask(
    _ message: String, buttons: [String], accessory: NSView? = nil,
    then: @escaping (Bool) -> Void
  ) {
    guard let window = window else { return then(false) }
    let alert = NSAlert()
    alert.messageText = message
    alert.accessoryView = accessory
    buttons.forEach { alert.addButton(withTitle: $0) }
    alert.beginSheetModal(for: window) { then($0 == .alertFirstButtonReturn) }
  }

  func webView(
    _ webView: WKWebView, runOpenPanelWith parameters: WKOpenPanelParameters,
    initiatedByFrame frame: WKFrameInfo, completionHandler: @escaping ([URL]?) -> Void
  ) {
    guard let window = window else { return completionHandler(nil) }
    let panel = NSOpenPanel()
    panel.allowsMultipleSelection = parameters.allowsMultipleSelection
    panel.canChooseDirectories = parameters.allowsDirectories
    panel.beginSheetModal(for: window) {
      completionHandler($0 == .OK ? panel.urls : nil)
    }
  }
}

@available(macOS 11.3, *)
extension PluginPage: WKDownloadDelegate {
  func webView(
    _ webView: WKWebView, navigationAction: WKNavigationAction, didBecome download: WKDownload
  ) {
    download.delegate = self
  }

  func webView(
    _ webView: WKWebView, navigationResponse: WKNavigationResponse,
    didBecome download: WKDownload
  ) {
    download.delegate = self
  }

  func download(
    _ download: WKDownload, decideDestinationUsing response: URLResponse,
    suggestedFilename: String, completionHandler: @escaping (URL?) -> Void
  ) {
    guard let window = window else { return completionHandler(nil) }
    let panel = NSSavePanel()
    panel.nameFieldStringValue = suggestedFilename
    panel.beginSheetModal(for: window) { answer in
      guard answer == .OK, let url = panel.url else { return completionHandler(nil) }
      // Replacing is confirmed already, but WebKit wants a free place.
      try? FileManager.default.removeItem(at: url)
      completionHandler(url)
    }
  }
}

/// Passes messages on without holding on to the receiver.
private final class WeakHandler: NSObject, WKScriptMessageHandler {
  private weak var target: WKScriptMessageHandler?

  init(_ target: WKScriptMessageHandler) {
    self.target = target
  }

  func userContentController(
    _ controller: WKUserContentController, didReceive message: WKScriptMessage
  ) {
    target?.userContentController(controller, didReceive: message)
  }
}
