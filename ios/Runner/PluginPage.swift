import Flutter
import UIKit
import WebKit

/// Page in the window of a plugin, counterpart of
/// `lib/ui/plugin_web_view.dart`. The one for the Mac is
/// `macos/Runner/PluginWebView.swift`.
///
/// It runs in a separate process of WebKit and cannot reach anything in the app
/// except the channel for messages.
final class PluginPageFactory: NSObject, FlutterPlatformViewFactory {
  static let viewType = "punktir/plugin_page"

  static func register(with registrar: FlutterPluginRegistrar) {
    registrar.register(
      PluginPageFactory(messenger: registrar.messenger()), withId: viewType)
  }

  private let messenger: FlutterBinaryMessenger

  private init(messenger: FlutterBinaryMessenger) {
    self.messenger = messenger
  }

  func createArgsCodec() -> FlutterMessageCodec & NSObjectProtocol {
    FlutterStandardMessageCodec.sharedInstance()
  }

  func create(
    withFrame frame: CGRect, viewIdentifier id: Int64, arguments: Any?
  ) -> FlutterPlatformView {
    PluginPage(
      messenger: messenger, id: id, frame: frame, options: arguments as? [String: Any] ?? [:])
  }
}

final class PluginPage: NSObject, FlutterPlatformView {
  private let channel: FlutterMethodChannel
  private let page: WKWebView
  private let allowsDownloads: Bool
  private let cancel: String
  private var isLoading = true

  /// Where a download goes until the app has it.
  private var downloads: [ObjectIdentifier: URL] = [:]

  init(
    messenger: FlutterBinaryMessenger, id: Int64, frame: CGRect, options: [String: Any]
  ) {
    channel = FlutterMethodChannel(
      name: "\(PluginPageFactory.viewType)/\(id)", binaryMessenger: messenger)
    allowsDownloads = options["downloads"] as? Bool ?? false
    cancel = options["cancel"] as? String ?? "Cancel"
    page = WKWebView(frame: frame, configuration: WKWebViewConfiguration())
    super.init()

    #if DEBUG
      if #available(iOS 16.4, *) { page.isInspectable = true }
    #endif
    // Otherwise the reference back would be strong, and the page would stay
    // forever.
    page.configuration.userContentController.add(WeakHandler(self), name: "plugin")
    page.navigationDelegate = self
    page.uiDelegate = self
    // The page of the plugin scrolls inside, and the color of the window is
    // there before it.
    page.isOpaque = false
    page.backgroundColor = .clear
    page.scrollView.backgroundColor = .clear
    page.scrollView.bounces = false
    page.scrollView.contentInsetAdjustmentBehavior = .never

    channel.setMethodCallHandler { [weak self] call, result in
      switch call.method {
      // The names belong to functions in `assets/plugins/window.html`.
      case "receive", "tint":
        if let text = call.arguments as? String { self?.run(call.method, with: text) }
      case "keyboard":
        self?.page.endEditing(true)
      default: break
      }
      result(nil)
    }
    if let html = options["html"] as? String {
      let base = (options["base"] as? String).flatMap(URL.init(string:))
      page.loadHTMLString(html, baseURL: base)
    }
  }

  deinit {
    channel.setMethodCallHandler(nil)
    page.stopLoading()
  }

  func view() -> UIView { page }

  /// `text` is JSON and therefore valid JavaScript too.
  private func run(_ function: String, with text: String) {
    page.evaluateJavaScript("\(function)(\(text)); undefined", completionHandler: nil)
  }
}

extension PluginPage: WKScriptMessageHandler {
  func userContentController(
    _ controller: WKUserContentController, didReceive message: WKScriptMessage
  ) {
    // The page of the plugin itself is in a frame and only talks to the shell
    // around it.
    guard message.frameInfo.isMainFrame, let text = message.body as? String else { return }
    channel.invokeMethod("message", arguments: text)
  }
}

// MARK: - Where the page may go

extension PluginPage: WKNavigationDelegate {
  func webView(
    _ webView: WKWebView, decidePolicyFor action: WKNavigationAction,
    decisionHandler: @escaping (WKNavigationActionPolicy) -> Void
  ) {
    if action.shouldPerformDownload {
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
    decisionHandler(response.canShowMIMEType ? .allow : allowsDownloads ? .download : .cancel)
  }

  private func openOutside(_ url: URL?) {
    guard let url = url, ["http", "https"].contains(url.scheme ?? "") else { return }
    channel.invokeMethod("open", arguments: url.absoluteString)
  }

  /// iPadOS ends the process of a page when it needs the memory. Nothing of it
  /// is left then.
  func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
    channel.invokeMethod("gone", arguments: nil)
  }
}

// MARK: - Questions of the page

extension PluginPage: WKUIDelegate {
  func webView(
    _ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration,
    for action: WKNavigationAction, windowFeatures: WKWindowFeatures
  ) -> WKWebView? {
    openOutside(action.request.url)
    return nil
  }

  func webView(
    _ webView: WKWebView, runJavaScriptAlertPanelWithMessage message: String,
    initiatedByFrame frame: WKFrameInfo, completionHandler: @escaping () -> Void
  ) {
    ask(message, canCancel: false) { _ in completionHandler() }
  }

  func webView(
    _ webView: WKWebView, runJavaScriptConfirmPanelWithMessage message: String,
    initiatedByFrame frame: WKFrameInfo, completionHandler: @escaping (Bool) -> Void
  ) {
    ask(message) { completionHandler($0 != nil) }
  }

  func webView(
    _ webView: WKWebView, runJavaScriptTextInputPanelWithPrompt prompt: String,
    defaultText: String?, initiatedByFrame frame: WKFrameInfo,
    completionHandler: @escaping (String?) -> Void
  ) {
    ask(prompt, text: defaultText ?? "", then: completionHandler)
  }

  /// Answers with what someone has typed, without a field with nothing, and with
  /// `nil` if they do not want to.
  private func ask(
    _ message: String, text: String? = nil, canCancel: Bool = true,
    then: @escaping (String?) -> Void
  ) {
    var front = page.window?.rootViewController
    while let next = front?.presentedViewController { front = next }
    // WebKit wants an answer in any case.
    guard let front = front, !front.isBeingDismissed else { return then(nil) }
    let alert = UIAlertController(title: nil, message: message, preferredStyle: .alert)
    if let text = text { alert.addTextField { $0.text = text } }
    if canCancel {
      alert.addAction(UIAlertAction(title: cancel, style: .cancel) { _ in then(nil) })
    }
    alert.addAction(
      UIAlertAction(title: "OK", style: .default) { [weak alert] _ in
        then(alert?.textFields?.first?.text ?? "")
      })
    front.present(alert, animated: true)
  }
}

// MARK: - Downloads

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
    let folder = FileManager.default.temporaryDirectory
      .appendingPathComponent(UUID().uuidString, isDirectory: true)
    try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    let file = folder.appendingPathComponent(suggestedFilename)
    downloads[ObjectIdentifier(download)] = file
    completionHandler(file)
  }

  /// The app asks where to put it, as with everything that it exports.
  func downloadDidFinish(_ download: WKDownload) {
    guard let file = downloads.removeValue(forKey: ObjectIdentifier(download)) else { return }
    if let data = try? Data(contentsOf: file) {
      channel.invokeMethod(
        "download",
        arguments: [
          "name": file.lastPathComponent, "bytes": FlutterStandardTypedData(bytes: data),
        ])
    }
    try? FileManager.default.removeItem(at: file.deletingLastPathComponent())
  }

  func download(_ download: WKDownload, didFailWithError error: Error, resumeData: Data?) {
    guard let file = downloads.removeValue(forKey: ObjectIdentifier(download)) else { return }
    try? FileManager.default.removeItem(at: file.deletingLastPathComponent())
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
