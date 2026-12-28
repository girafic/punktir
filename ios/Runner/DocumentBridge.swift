import Flutter
import PhotosUI
import UIKit
import UniformTypeIdentifiers

/// Files from “Files” and from other apps, counterpart of
/// `lib/platform/documents.dart`.
///
/// They stay where they are, for example in iCloud Drive. The app only borrows
/// them, and iOS wants to know when it reads or writes one.
final class DocumentBridge: NSObject {
  private let channel: FlutterMethodChannel

  /// Where the window is that it belongs to.
  weak var scene: UIWindowScene?

  /// What another app has handed over before the interface was ready for it.
  private var waiting: [String] = []
  private var isReady = false

  /// The access belongs to the address itself, a new one for the same path does
  /// not have it.
  private var borrowed: [String: URL] = [:]

  /// Whoever waits for the open picker.
  private var answer: (([URL]) -> Void)?

  /// Where the finger was that has asked for a dialog.
  private var touched: CGPoint?
  private var task = UIBackgroundTaskIdentifier.invalid

  /// How far down the interface has to start in a window, see `WindowCorner`.
  var buttons: CGFloat = 0 {
    didSet {
      if isReady && buttons != oldValue { tellButtons() }
    }
  }

  private func tellButtons() {
    channel.invokeMethod("buttons", arguments: Double(buttons))
  }

  init(_ messenger: FlutterBinaryMessenger) {
    channel = FlutterMethodChannel(name: "punktir/documents", binaryMessenger: messenger)
    super.init()
    channel.setMethodCallHandler { [weak self] call, result in
      guard let self = self else { return result(nil) }
      self.handle(call, result)
    }
  }

  /// Someone has tapped files elsewhere.
  func receive(_ urls: [URL]) {
    let paths = urls.filter(\.isFileURL).map(borrow)
    if paths.isEmpty { return }
    if isReady {
      channel.invokeMethod("files", arguments: paths)
    } else {
      waiting += paths
    }
  }

  private func handle(_ call: FlutterMethodCall, _ result: @escaping FlutterResult) {
    let values = call.arguments as? [String: Any] ?? [:]
    let path = call.arguments as? String ?? values["path"] as? String ?? ""
    let bytes = (values["bytes"] as? FlutterStandardTypedData)?.data ?? Data()
    let name = values["name"] as? String ?? "file"
    let types = (values["types"] as? [String] ?? []).compactMap { UTType($0) }
    let isMultiple = values["multiple"] as? Bool ?? false
    touched = (values["x"] as? Double).flatMap { x in
      (values["y"] as? Double).map { CGPoint(x: x, y: $0) }
    }
    switch call.method {
    case "ready":
      isReady = true
      result(waiting)
      waiting = []
      tellButtons()
    case "pick":
      pick(types, isMultiple) { result($0.map(self.borrow)) }
    case "images":
      let sheet = UIAlertController(title: nil, message: nil, preferredStyle: .actionSheet)
      sheet.addAction(
        UIAlertAction(title: values["photos"] as? String, style: .default) { _ in
          self.pickPhotos(isMultiple) { result($0.map(self.borrow)) }
        })
      sheet.addAction(
        UIAlertAction(title: values["files"] as? String, style: .default) { _ in
          self.pick(types, isMultiple) { result($0.map(self.usable).map(self.borrow)) }
        })
      // Only narrow windows show it, a tap beside the bubble does the same.
      sheet.addAction(
        UIAlertAction(title: values["cancel"] as? String, style: .cancel) { _ in
          result([String]())
        })
      present(sheet) { result([String]()) }
    case "save":
      hand(name, bytes, result) { url, done in
        self.show(UIDocumentPickerViewController(forExporting: [url], asCopy: true)) {
          done($0.first.map(self.borrow))
        }
      }
    case "share":
      hand(name, bytes, result) { url, done in self.share(url) { done($0) } }
    case "read":
      let url = address(of: path)
      Self.coordinate(result) { failure in
        var data: Data?
        NSFileCoordinator().coordinate(readingItemAt: url, options: [], error: &failure.outer) {
          do { data = try Data(contentsOf: $0) } catch { failure.inner = error }
        }
        return data.map { FlutterStandardTypedData(bytes: $0) }
      }
    case "write":
      let url = address(of: path)
      Self.coordinate(result) { failure in
        NSFileCoordinator().coordinate(
          writingItemAt: url, options: .forReplacing, error: &failure.outer
        ) {
          do { try Self.replace($0, with: bytes) } catch { failure.inner = error }
        }
        return nil
      }
    case "permit":
      let data = try? address(of: path).bookmarkData()
      result(data.map { FlutterStandardTypedData(bytes: $0) })
    case "usePermit":
      var isStale = false
      let data = (call.arguments as? FlutterStandardTypedData)?.data ?? Data()
      let url = try? URL(resolvingBookmarkData: data, bookmarkDataIsStale: &isStale)
      result(url.map(borrow))
    case "look":
      let dark = call.arguments as? Bool
      window?.overrideUserInterfaceStyle =
        dark.map { $0 ? .dark : .light } ?? .unspecified
      result(nil)
    case "work":
      work(call.arguments as? Bool ?? false)
      result(nil)
    default:
      result(FlutterMethodNotImplemented)
    }
  }

  // MARK: Access

  private func borrow(_ url: URL) -> String {
    let path = url.path
    if borrowed[path] == nil {
      // Files in the folder of the app do not need it and answer with `false`.
      _ = url.startAccessingSecurityScopedResource()
      borrowed[path] = url
    }
    return path
  }

  private func address(of path: String) -> URL {
    borrowed[path] ?? URL(fileURLWithPath: path)
  }

  private struct Failure {
    var outer: NSError?
    var inner: Error?
  }

  /// Reading can take a while, the file may still have to come from iCloud.
  private static func coordinate(
    _ result: @escaping FlutterResult, _ body: @escaping (inout Failure) -> Any?
  ) {
    DispatchQueue.global(qos: .userInitiated).async {
      var failure = Failure()
      let value = body(&failure)
      let error = failure.inner ?? failure.outer
      DispatchQueue.main.async { result(error.map(describe) ?? value) }
    }
  }

  private static func describe(_ error: Error) -> FlutterError {
    let gone = [NSFileNoSuchFileError, NSFileReadNoSuchFileError].contains((error as NSError).code)
    return FlutterError(
      code: gone ? "gone" : "file", message: error.localizedDescription, details: nil)
  }

  /// In one step, so that never half a file remains. Not every provider allows
  /// that.
  private static func replace(_ url: URL, with data: Data) throws {
    do {
      try data.write(to: url, options: .atomic)
    } catch {
      try data.write(to: url)
    }
  }

  // MARK: Dialogs

  /// Puts the file into a folder of its own, from where iOS takes it.
  private func hand(
    _ name: String, _ bytes: Data, _ result: @escaping FlutterResult,
    _ next: (URL, @escaping (Any?) -> Void) -> Void
  ) {
    let folder = FileManager.default.temporaryDirectory
      .appendingPathComponent(UUID().uuidString, isDirectory: true)
    let url = folder.appendingPathComponent(name)
    do {
      try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
      try bytes.write(to: url)
    } catch {
      return result(Self.describe(error))
    }
    next(url) {
      try? FileManager.default.removeItem(at: folder)
      result($0)
    }
  }

  private func pick(
    _ types: [UTType], _ isMultiple: Bool, _ answer: @escaping ([URL]) -> Void
  ) {
    let picker = UIDocumentPickerViewController(
      forOpeningContentTypes: types.isEmpty ? [.data] : types)
    picker.allowsMultipleSelection = isMultiple
    show(picker, answer)
  }

  private func show(
    _ picker: UIDocumentPickerViewController, _ answer: @escaping ([URL]) -> Void
  ) {
    guard self.answer == nil, let front = front else { return answer([]) }
    self.answer = answer
    picker.delegate = self
    front.present(picker, animated: true)
    // Dragging it down does not count as cancelling for the picker.
    picker.presentationController?.delegate = self
  }

  private func finish(_ urls: [URL]) {
    let answer = self.answer
    self.answer = nil
    answer?(urls)
  }

  private func share(_ url: URL, _ done: @escaping (Bool) -> Void) {
    let sheet = UIActivityViewController(activityItems: [url], applicationActivities: nil)
    sheet.completionWithItemsHandler = { _, isDone, _, _ in done(isDone) }
    present(sheet) { done(false) }
  }

  /// On the iPad it is a bubble and needs a place: where the finger was, or
  /// without an arrow in the middle.
  private func present(_ sheet: UIViewController, orElse fail: () -> Void) {
    guard let front = front else { return fail() }
    if let bubble = sheet.popoverPresentationController {
      let bounds = front.view.bounds
      let place = touched.flatMap { bounds.contains($0) ? $0 : nil }
      bubble.sourceView = front.view
      bubble.sourceRect = CGRect(
        origin: place ?? CGPoint(x: bounds.midX, y: bounds.midY), size: .zero)
      if place == nil { bubble.permittedArrowDirections = [] }
    }
    front.present(sheet, animated: true)
  }

  /// The first one is that of the app, the keyboard has another.
  private var window: UIWindow? { scene?.windows.first }

  private var front: UIViewController? {
    var front = window?.rootViewController
    while let next = front?.presentedViewController { front = next }
    return front
  }

  /// Something still has to be written after the app has left the screen.
  private func work(_ on: Bool) {
    let app = UIApplication.shared
    if task != .invalid { app.endBackgroundTask(task) }
    task = .invalid
    if on {
      task = app.beginBackgroundTask { [weak self] in self?.work(false) }
    }
  }
}

extension DocumentBridge: UIDocumentPickerDelegate, UIAdaptivePresentationControllerDelegate {
  func documentPicker(
    _ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]
  ) {
    finish(urls)
  }

  func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) {
    finish([])
  }

  func presentationControllerDidDismiss(_ presentationController: UIPresentationController) {
    finish([])
  }
}

// MARK: Photos and dropping

/// `TabDrags` decides first whether something dropped is a tab.
extension DocumentBridge: PHPickerViewControllerDelegate, UIDropInteractionDelegate {
  private static let penpot = UTType("app.penpot.file")

  /// Images as Penpot knows them.
  private static let images: [UTType] = [.png, .jpeg, .gif, .webP, .svg]

  /// Needs no permission, the app only gets what has been chosen.
  private func pickPhotos(_ isMultiple: Bool, _ answer: @escaping ([URL]) -> Void) {
    guard self.answer == nil, let front = front else { return answer([]) }
    var wishes = PHPickerConfiguration()
    wishes.filter = .images
    wishes.selectionLimit = isMultiple ? 0 : 1
    wishes.selection = .ordered
    // JPEG instead of HEIC.
    wishes.preferredAssetRepresentationMode = .compatible
    let picker = PHPickerViewController(configuration: wishes)
    picker.delegate = self
    self.answer = answer
    front.present(picker, animated: true)
    picker.presentationController?.delegate = self
  }

  func picker(_ picker: PHPickerViewController, didFinishPicking results: [PHPickerResult]) {
    picker.dismiss(animated: true)
    collect(results.map(\.itemProvider)) { self.finish($0) }
  }

  func dropInteraction(_ interaction: UIDropInteraction, canHandle session: UIDropSession) -> Bool {
    session.items.contains { Self.typeToLoad($0.itemProvider) != nil }
  }

  func dropInteraction(
    _ interaction: UIDropInteraction, sessionDidUpdate session: UIDropSession
  ) -> UIDropProposal {
    UIDropProposal(operation: .copy)
  }

  func dropInteraction(_ interaction: UIDropInteraction, performDrop session: UIDropSession) {
    guard let view = interaction.view else { return }
    let place = session.location(in: view)
    collect(session.items.map(\.itemProvider)) { urls in
      self.channel.invokeMethod(
        "dropped",
        arguments: [
          "paths": urls.map(self.borrow), "x": Double(place.x), "y": Double(place.y),
        ])
    }
  }

  /// One of the types that something comes as, `nil` if none is of use here.
  private static func typeToLoad(_ provider: NSItemProvider) -> String? {
    let offered = provider.registeredTypeIdentifiers
    let wanted = images + [penpot].compactMap { $0 }
    func first(of types: [UTType]) -> String? {
      offered.first { name in
        UTType(name).map { type in types.contains { type.conforms(to: $0) } } ?? false
      }
    }
    return first(of: wanted) ?? first(of: [.image])
  }

  /// Files of what comes from another app, in the same order.
  private func collect(_ providers: [NSItemProvider], _ done: @escaping ([URL]) -> Void) {
    let group = DispatchGroup()
    var files = [URL?](repeating: nil, count: providers.count)
    for (index, provider) in providers.enumerated() {
      guard let type = Self.typeToLoad(provider) else { continue }
      group.enter()
      _ = provider.loadInPlaceFileRepresentation(forTypeIdentifier: type) { url, isInPlace, _ in
        // Anything else is only there until this returns.
        let file = url.flatMap { isInPlace ? $0 : Self.copy(of: $0) }
        DispatchQueue.main.async {
          files[index] = file.map(self.usable)
          group.leave()
        }
      }
    }
    group.notify(queue: .main) { done(files.compactMap { $0 }) }
  }

  private static func place(for name: String) -> URL? {
    let folder = FileManager.default.temporaryDirectory
      .appendingPathComponent(UUID().uuidString, isDirectory: true)
    try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    return folder.appendingPathComponent(name)
  }

  private static func copy(of url: URL) -> URL? {
    guard let copy = place(for: url.lastPathComponent) else { return nil }
    do { try FileManager.default.copyItem(at: url, to: copy) } catch { return nil }
    return copy
  }

  /// HEIC from the camera, for example, becomes JPEG.
  private func usable(_ url: URL) -> URL {
    guard let type = UTType(filenameExtension: url.pathExtension), type.conforms(to: .image),
      !Self.images.contains(where: { type.conforms(to: $0) })
    else { return url }
    _ = borrow(url)
    let name = url.deletingPathExtension().lastPathComponent + ".jpg"
    guard let data = UIImage(contentsOfFile: url.path)?.jpegData(compressionQuality: 0.92),
      let copy = Self.place(for: name), (try? data.write(to: copy)) != nil
    else { return url }
    return copy
  }
}
