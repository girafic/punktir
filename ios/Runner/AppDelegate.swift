import Flutter
import Security
import UIKit

@main
@objc class AppDelegate: FlutterAppDelegate, FlutterImplicitEngineDelegate {
  override func application(
    _ application: UIApplication,
    didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?
  ) -> Bool {
    return super.application(application, didFinishLaunchingWithOptions: launchOptions)
  }

  func didInitializeImplicitFlutterEngine(_ engineBridge: FlutterImplicitEngineBridge) {
    GeneratedPluginRegistrant.register(with: engineBridge.pluginRegistry)
    let messenger = engineBridge.applicationRegistrar.messenger()
    ImageClipboard.attach(to: messenger)
    Keychain.attach(to: messenger)
    InstalledFonts.attach(to: messenger)
    if let registrar = engineBridge.pluginRegistry.registrar(forPlugin: "PluginPage") {
      PluginPageFactory.register(with: registrar)
    }
    EditorWindows.shared.attach(to: messenger)
  }

  override func buildMenu(with builder: UIMenuBuilder) {
    super.buildMenu(with: builder)
    if builder.system == .main { EditorWindows.shared.build(builder) }
  }

  /// Only if no window has taken the entry.
  @objc func runMenuEntry(_ sender: UICommand) {
    EditorWindows.shared.run(sender.propertyList as? String ?? "")
  }
}

/// Counterpart of `KeychainLoginStore` in `lib/platform/server_access.dart`:
/// one text that only this app on this device can read.
enum Keychain {
  private static let item: [String: Any] = [
    kSecClass as String: kSecClassGenericPassword,
    kSecAttrService as String: "penpot-server",
    kSecAttrAccount as String: "logins",
  ]

  static func attach(to messenger: FlutterBinaryMessenger) {
    let channel = FlutterMethodChannel(name: "punktir/keychain", binaryMessenger: messenger)
    channel.setMethodCallHandler { call, result in
      switch call.method {
      case "read":
        var found: CFTypeRef?
        let query = item.merging([kSecReturnData as String: true]) { $1 }
        let status = SecItemCopyMatching(query as CFDictionary, &found)
        let text = (found as? Data).flatMap { String(data: $0, encoding: .utf8) }
        if let failure = failure(status) { result(failure) } else { result(text) }
      case "write":
        result(failure(write(call.arguments as? String)))
      default:
        result(FlutterMethodNotImplemented)
      }
    }
  }

  /// Nothing there is no failure.
  private static func failure(_ status: OSStatus) -> FlutterError? {
    if status == errSecSuccess || status == errSecItemNotFound { return nil }
    let reason = SecCopyErrorMessageString(status, nil) as String?
    return FlutterError(code: "keychain", message: reason ?? "\(status)", details: nil)
  }

  private static func write(_ text: String?) -> OSStatus {
    guard let text = text else { return SecItemDelete(item as CFDictionary) }
    let values: [String: Any] = [
      kSecValueData as String: Data(text.utf8),
      // Not in a backup that ends up on another device. A session can also be
      // extended while the iPad is locked.
      kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly,
    ]
    let status = SecItemUpdate(item as CFDictionary, values as CFDictionary)
    if status != errSecItemNotFound { return status }
    return SecItemAdd(item.merging(values) { $1 } as CFDictionary, nil)
  }
}

/// Counterpart of `lib/platform/image_clipboard.dart`: images in the clipboard.
enum ImageClipboard {
  static func attach(to messenger: FlutterBinaryMessenger) {
    let channel = FlutterMethodChannel(name: "punktir/clipboard", binaryMessenger: messenger)
    channel.setMethodCallHandler { call, result in
      switch call.method {
      case "write":
        let values = call.arguments as? [String: Any]
        let png = (values?["png"] as? FlutterStandardTypedData)?.data
        if let png = png {
          UIPasteboard.general.setData(png, forPasteboardType: "public.png")
        }
        result(png != nil)
      case "read":
        result(read().map { FlutterStandardTypedData(bytes: $0) })
      case "writeText":
        let values = call.arguments as? [String: Any]
        result(write(values?["text"] as? String, html: values?["html"] as? String))
      case "readText":
        result(readText())
      default:
        result(FlutterMethodNotImplemented)
      }
    }
  }

  private static func write(_ text: String?, html: String?) -> Bool {
    guard let text = text, let html = html else { return false }
    UIPasteboard.general.setItems([
      ["public.utf8-plain-text": text, "public.html": Data(html.utf8)]
    ])
    return true
  }

  private static func readText() -> [String: Any] {
    let board = UIPasteboard.general
    // This does not ask for permission, reading it does.
    if !board.hasStrings { return [:] }
    var found: [String: Any] = [:]
    if let text = board.string { found["text"] = text }
    if let html = board.data(forPasteboardType: "public.html") {
      found["html"] = FlutterStandardTypedData(bytes: html)
    }
    return found
  }

  private static func read() -> Data? {
    let board = UIPasteboard.general
    // This does not ask for permission, reading it does.
    if !board.hasImages { return nil }
    return board.data(forPasteboardType: "public.png")
      ?? board.data(forPasteboardType: "public.jpeg") ?? board.image?.pngData()
  }
}
