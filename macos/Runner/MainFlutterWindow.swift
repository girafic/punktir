import Cocoa
import FlutterMacOS
import ScreenCaptureKit

/// A window with an engine of its own. The first one comes from
/// `MainMenu.xib`, all others from `EditorWindows`.
class MainFlutterWindow: NSWindow, NSWindowDelegate {
  let bridge = DesktopBridge()

  override func awakeFromNib() {
    fill(with: FlutterViewController())
    // At the first start large enough for both sidebars, afterwards as it was
    // last.
    if !self.setFrameUsingName("Punktir") {
      let area = (self.screen ?? NSScreen.main)?.visibleFrame
        ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
      let size = NSSize(width: min(1600, area.width * 0.9), height: min(1000, area.height * 0.9))
      self.setFrame(
        NSRect(
          x: area.midX - size.width / 2, y: area.midY - size.height / 2,
          width: size.width, height: size.height),
        display: true)
    }
    self.setFrameAutosaveName("Punktir")
    super.awakeFromNib()
  }

  func fill(with controller: FlutterViewController) {
    self.contentViewController = controller
    self.minSize = NSSize(width: 720, height: 480)
    self.titlebarAppearsTransparent = true
    // Tabs are in the window itself.
    self.tabbingMode = .disallowed
    self.delegate = self

    RegisterGeneratedPlugins(registry: controller)
    bridge.attach(to: controller, window: self)
    ImageClipboard.attach(to: controller.engine.binaryMessenger)
    PluginWebViewFactory.register(with: controller.registrar(forPlugin: "PluginWebView"))
    EditorWindows.shared.add(self)
  }

  /// The red button asks about unsaved changes first, and the window still has
  /// to be open for that. The last window quits the app.
  func windowShouldClose(_ sender: NSWindow) -> Bool {
    if EditorWindows.shared.count < 2 {
      NSApp.terminate(nil)
    } else {
      bridge.mayClose { [weak self] may in
        if may { self?.finish() }
      }
    }
    return false
  }

  /// Like the red button, but never quits the app.
  func closeIfSpare() {
    if EditorWindows.shared.count > 1 { _ = windowShouldClose(self) }
  }

  /// Closes without asking and ends the engine.
  func finish() {
    let controller = contentViewController as? FlutterViewController
    EditorWindows.shared.remove(self)
    close()
    EditorWindows.shared.settle()
    // It can still be in the middle of answering.
    DispatchQueue.main.async { controller?.engine.shutDownEngine() }
  }

  func windowDidBecomeKey(_ notification: Notification) {
    EditorWindows.shared.focus(self)
  }

  /// Also from the Dock.
  @objc func comeForward(_ sender: Any?) {
    if isMiniaturized { deminiaturize(nil) }
    makeKeyAndOrderFront(nil)
  }

  func windowDidEnterFullScreen(_ notification: Notification) {
    bridge.report(isFull: true)
  }

  func windowDidExitFullScreen(_ notification: Notification) {
    bridge.report(isFull: false)
  }
}

/// All windows of the app. Each has an engine and a memory of its own, they only
/// know about each other through here.
final class EditorWindows {
  static let shared = EditorWindows()

  /// The one that someone worked in last comes last.
  private var windows: [MainFlutterWindow] = []

  var count: Int { windows.count }

  /// In the order in which they were opened, and the one in front.
  var list: [MainFlutterWindow] { windows.sorted { $0.windowNumber < $1.windowNumber } }
  var front: MainFlutterWindow? { windows.last }

  func add(_ window: MainFlutterWindow) {
    windows.append(window)
    onChange()
  }

  func remove(_ window: MainFlutterWindow) {
    windows.removeAll { $0 === window }
    onChange()
  }

  /// The menus of every window name the others too.
  private func onChange() {
    WindowList.shared.refresh()
    tell()
  }

  func tell() {
    for window in windows {
      let others: [[String: Any]] = list.filter { $0 !== window }
        .map { ["id": $0.windowNumber, "title": $0.title] }
      window.bridge.report(others: others)
    }
  }

  // MARK: Tabs on their way to another window

  /// Where a dragged tab would land.
  private var landing: (window: MainFlutterWindow, x: CGFloat)?

  /// Height of the bar with the tabs in the app, `TabStrip.height`, and a bit
  /// more. The title bar above it counts too.
  private static let band: CGFloat = 52

  /// The tab [title] from [window] is at the pointer. `nil` if it is back in its
  /// bar.
  func drag(_ title: String?, from window: MainFlutterWindow) {
    let pointer = NSEvent.mouseLocation
    let top = NSWindow.windowNumber(at: pointer, belowWindowWithWindowNumber: 0)
    guard let title = title else {
      TabGhost.shared.hide()
      return land(nil)
    }
    // Above its own window, the app draws it.
    if top == window.windowNumber {
      TabGhost.shared.hide()
    } else {
      TabGhost.shared.show(title, at: pointer, like: window)
    }
    land(place(at: pointer, in: top, except: window))
  }

  /// Ends dragging. Whether there is a window for the tab below.
  func drop() -> Bool {
    TabGhost.shared.hide()
    let landing = self.landing
    land(nil)
    self.landing = landing
    return landing != nil
  }

  /// Hands over the tab in the folder [tab], to the window with the number [id]
  /// or to the one it has been dropped on.
  func give(_ tab: String, to id: Int?, _ answer: @escaping (Bool) -> Void) {
    let landing = self.landing
    self.landing = nil
    let target: MainFlutterWindow? =
      id == nil ? landing?.window : windows.first(where: { $0.windowNumber == id })
    guard let window = target, windows.contains(where: { $0 === window }) else {
      return answer(false)
    }
    window.bridge.take(tab, at: id == nil ? landing?.x : nil) { has in
      if has { window.comeForward(nil) }
      answer(has)
    }
  }

  private func place(at pointer: NSPoint, in number: Int, except window: MainFlutterWindow)
    -> (window: MainFlutterWindow, x: CGFloat)?
  {
    guard number != window.windowNumber,
      let other = windows.first(where: { $0.windowNumber == number }),
      let content = other.contentView
    else { return nil }
    let place = content.convert(other.convertPoint(fromScreen: pointer), from: nil)
    let down = content.isFlipped ? place.y : content.bounds.height - place.y
    return down < Self.band ? (other, place.x) : nil
  }

  private func land(_ next: (window: MainFlutterWindow, x: CGFloat)?) {
    if let old = landing?.window, old !== next?.window { old.bridge.report(tabOver: nil) }
    if let next = next { next.window.bridge.report(tabOver: next.x) }
    landing = next
  }

  func focus(_ window: MainFlutterWindow) {
    guard windows.contains(where: { $0 === window }) else { return }
    windows.removeAll { $0 === window }
    windows.append(window)
    WindowList.shared.refresh()
    // The menu bar belongs to the window in front.
    for other in windows { other.bridge.report(isKey: other === window) }
  }

  /// While another app is in front, no window gets the keyboard when one is
  /// closed. The menu bar has to follow anyway.
  func settle() {
    if NSApp.isActive { return }
    let next = NSApp.orderedWindows.lazy.compactMap { $0 as? MainFlutterWindow }
      .first { window in self.windows.contains { $0 === window } }
    if let next = next { focus(next) }
  }

  func receive(_ urls: [URL]) { windows.last?.bridge.receive(urls) }

  /// Opens a window, with the tab from the folder [tab] if given.
  func open(tab: String?, atPointer: Bool) {
    let project = FlutterDartProject()
    project.dartEntrypointArguments = tab.map { ["--tab=\($0)"] } ?? []
    let last = windows.last
    let size = last?.frame.size ?? NSSize(width: 1440, height: 900)
    let window = MainFlutterWindow(
      contentRect: NSRect(origin: .zero, size: size),
      styleMask: [.titled, .closable, .miniaturizable, .resizable],
      backing: .buffered, defer: false)
    // Otherwise it would be released twice.
    window.isReleasedWhenClosed = false
    window.fill(with: FlutterViewController(project: project))
    window.setFrame(NSRect(origin: .zero, size: size), display: false)
    if atPointer {
      let pointer = NSEvent.mouseLocation
      window.setFrameTopLeftPoint(NSPoint(x: pointer.x - 120, y: pointer.y + 40))
    } else if let last = last {
      // A bit further down to the right, as usual on the Mac.
      let corner = NSPoint(x: last.frame.minX, y: last.frame.maxY)
      window.setFrameTopLeftPoint(NSPoint(x: corner.x + 24, y: corner.y - 24))
    }
    if let area = (window.screen ?? NSScreen.main)?.visibleFrame {
      window.setFrame(window.constrainFrameRect(window.frame, to: window.screen), display: false)
      if !area.intersects(window.frame) { window.center() }
    }
    window.makeKeyAndOrderFront(nil)
  }

  /// Brings the window to the front that has [place] open.
  func show(_ place: String, except window: NSWindow?) -> Bool {
    guard
      let other = windows.last(where: { $0 !== window && $0.bridge.places.contains(place) })
    else { return false }
    other.comeForward(nil)
    other.bridge.show(place)
    return true
  }

  /// Asks one window after the other, first the one in front. One “Cancel” is
  /// enough.
  func mayQuit(_ answer: @escaping (Bool) -> Void) {
    ask(Array(windows.reversed()), answer)
  }

  private func ask(_ rest: [MainFlutterWindow], _ answer: @escaping (Bool) -> Void) {
    guard let window = rest.first else { return answer(true) }
    if rest.count < windows.count && window.isDocumentEdited {
      window.comeForward(nil)
    }
    window.bridge.mayClose { [weak self] may in
      guard may, let self = self else { return answer(false) }
      self.ask(Array(rest.dropFirst()), answer)
    }
  }
}

/// Counterpart of `lib/platform/desktop_window.dart`: passes files on to the
/// app and gives the window title and color.
final class DesktopBridge {
  private var channel: FlutterMethodChannel?
  private var isReady = false

  /// What is open in the tabs of the window.
  private(set) var places: Set<String> = []
  /// Files that the app was started with before it listens.
  private var waiting: [[String: Any]] = []

  func attach(to controller: FlutterViewController, window: NSWindow) {
    let channel = FlutterMethodChannel(
      name: "punktir/desktop", binaryMessenger: controller.engine.binaryMessenger)
    channel.setMethodCallHandler { [weak self, weak window] call, result in
      switch call.method {
      case "ready":
        self?.isReady = true
        result(self?.waiting ?? [])
        self?.waiting = []
        EditorWindows.shared.tell()
      case "window":
        if let window = window, let values = call.arguments as? [String: Any] {
          Self.apply(values, to: window)
          if let places = values["places"] as? String {
            self?.places = Set(places.split(separator: "\n").map(String.init))
          }
        }
        result(nil)
      case "newWindow":
        let values = call.arguments as? [String: Any]
        EditorWindows.shared.open(
          tab: values?["tab"] as? String, atPointer: values?["atPointer"] as? Bool ?? false)
        result(true)
      case "showElsewhere":
        result(
          (call.arguments as? String).map { EditorWindows.shared.show($0, except: window) }
            ?? false)
      case "dragTab":
        if let window = window as? MainFlutterWindow {
          EditorWindows.shared.drag(call.arguments as? String, from: window)
        }
        result(nil)
      case "dropTab":
        result(EditorWindows.shared.drop())
      case "giveTab":
        let values = call.arguments as? [String: Any]
        guard let tab = values?["tab"] as? String else { return result(false) }
        EditorWindows.shared.give(tab, to: values?["to"] as? Int) { result($0) }
      case "leave":
        result(nil)
        if EditorWindows.shared.count > 1 { (window as? MainFlutterWindow)?.finish() }
      case "closeSpare":
        result(nil)
        (window as? MainFlutterWindow)?.closeIfSpare()
      case "fullscreen":
        if let window = window, let on = call.arguments as? Bool,
          window.styleMask.contains(.fullScreen) != on
        {
          window.toggleFullScreen(nil)
        }
        result(nil)
      case "permit":
        result((call.arguments as? String).flatMap(Self.permit))
      case "usePermit":
        result((call.arguments as? FlutterStandardTypedData).flatMap { Self.use($0.data) })
      case "menuTitles":
        MenuTitles.shared.use(call.arguments as? [String: String] ?? [:])
        result(nil)
      case "stage":
        result((window as? MainFlutterWindow)?.takeStage())
      case "film":
        guard #available(macOS 15.0, *), let window = window, let path = call.arguments as? String
        else { return result("not possible here") }
        WindowFilm.shared.start(window, path: path) { result($0) }
      case "filmEnd":
        guard #available(macOS 15.0, *) else { return result("not possible here") }
        WindowFilm.shared.end { result($0) }
      case "forgetFiles":
        NSDocumentController.shared.clearRecentDocuments(nil)
        result(nil)
      default:
        result(FlutterMethodNotImplemented)
      }
    }
    self.channel = channel

    let target = DropView(frame: controller.view.bounds)
    target.bridge = self
    target.autoresizingMask = [.width, .height]
    target.registerForDraggedTypes([.fileURL])
    controller.view.addSubview(target)
  }

  func report(isFull: Bool) {
    channel?.invokeMethod("fullscreen", arguments: isFull)
  }

  func report(isKey: Bool) {
    if isReady { channel?.invokeMethod("key", arguments: isKey) }
  }

  func report(others: [[String: Any]]) {
    if isReady { channel?.invokeMethod("others", arguments: others) }
  }

  /// A tab from another window is above the bar at [x].
  func report(tabOver x: CGFloat?) {
    if isReady { channel?.invokeMethod("tabOver", arguments: x.map { Double($0) }) }
  }

  /// Gives the tab in the folder [tab] to the app in this window.
  func take(_ tab: String, at x: CGFloat?, _ answer: @escaping (Bool) -> Void) {
    guard isReady, let channel = channel else { return answer(false) }
    var values: [String: Any] = ["tab": tab]
    if let x = x { values["x"] = Double(x) }
    channel.invokeMethod("takeTab", arguments: values) { reply in
      answer(reply as? Bool ?? false)
    }
  }

  func show(_ place: String) {
    channel?.invokeMethod("show", arguments: place)
  }

  /// Asks about unsaved changes. A window that is still starting has none.
  func mayClose(_ answer: @escaping (Bool) -> Void) {
    guard isReady, let channel = channel else { return answer(true) }
    channel.invokeMethod("mayClose", arguments: nil) { reply in
      // After an error in the app, the window has to be able to go anyway.
      answer(reply as? Bool ?? true)
    }
  }

  func receive(_ urls: [URL], at point: NSPoint? = nil) {
    let paths = urls.filter { $0.isFileURL }.map { $0.path }
    if paths.isEmpty { return }
    var files: [String: Any] = ["paths": paths]
    if let point = point {
      files["x"] = Double(point.x)
      files["y"] = Double(point.y)
    }
    if isReady {
      channel?.invokeMethod("files", arguments: files)
    } else {
      waiting.append(files)
    }
  }

  /// Bookmark with which the app may read and write the file after a restart
  /// too. Afterwards the file is also in the menu of the icon in the Dock.
  private static func permit(for path: String) -> FlutterStandardTypedData? {
    let url = URL(fileURLWithPath: path)
    NSDocumentController.shared.noteNewRecentDocumentURL(url)
    let data = try? url.bookmarkData(
      options: .withSecurityScope, includingResourceValuesForKeys: nil, relativeTo: nil)
    return data.map { FlutterStandardTypedData(bytes: $0) }
  }

  /// The access stays until the app quits: “Save” still needs it.
  private static func use(_ permit: Data) -> String? {
    var isStale = false
    let url = try? URL(
      resolvingBookmarkData: permit, options: .withSecurityScope, relativeTo: nil,
      bookmarkDataIsStale: &isStale)
    _ = url?.startAccessingSecurityScopedResource()
    return url?.path
  }

  private static func apply(_ values: [String: Any], to window: NSWindow) {
    if let title = values["title"] as? String, title != window.title {
      window.title = title
      WindowList.shared.refresh()
      EditorWindows.shared.tell()
    }
    if let edited = values["edited"] as? Bool { window.isDocumentEdited = edited }
    if let dark = values["dark"] as? Bool {
      window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
    }
    if let color = values["background"] as? NSNumber {
      let argb = color.int64Value
      window.backgroundColor = NSColor(
        srgbRed: CGFloat((argb >> 16) & 0xFF) / 255, green: CGFloat((argb >> 8) & 0xFF) / 255,
        blue: CGFloat(argb & 0xFF) / 255, alpha: 1)
    }
  }
}

/// Gives the entries of the menu bar that Flutter gets from `MainMenu.xib` the
/// names in the language of the app. Flutter rebuilds the menus with every
/// change, so this also applies to all that are added later.
private final class MenuTitles {
  static let shared = MenuTitles()

  private var titles: [String: String] = [:]
  private var observer: NSObjectProtocol?

  func use(_ titles: [String: String]) {
    self.titles = titles
    if let menu = NSApp.mainMenu { rename(in: menu) }
    if observer != nil { return }
    observer = NotificationCenter.default.addObserver(
      forName: NSMenu.didAddItemNotification, object: nil, queue: nil
    ) { [weak self] note in
      guard let menu = note.object as? NSMenu,
        let index = note.userInfo?["NSMenuItemIndex"] as? Int,
        index >= 0, index < menu.numberOfItems,
        let item = menu.item(at: index)
      else { return }
      self?.rename(item)
    }
  }

  private func rename(in menu: NSMenu) {
    for item in menu.items {
      rename(item)
      if let inner = item.submenu { rename(in: inner) }
    }
  }

  private func rename(_ item: NSMenuItem) {
    if item.action == WindowList.neighbor { WindowList.shared.refresh() }
    // With the Option key pressed, macOS shows related things under the same
    // command.
    guard !item.isAlternate, let action = item.action, let title = titles[NSStringFromSelector(action)],
      item.title != title
    else { return }
    item.title = title
  }
}

/// All open windows at the end of the menu “Window”. The app in a window only
/// knows about its own tabs.
private final class WindowList {
  static let shared = WindowList()

  /// The entry that tells which of the menus it is.
  static let neighbor = #selector(NSApplication.arrangeInFront(_:))
  private static let tag = 7301

  private var isWaiting = false

  /// Several changes in a row lead to one new list.
  func refresh() {
    if isWaiting { return }
    isWaiting = true
    DispatchQueue.main.async { [weak self] in
      self?.isWaiting = false
      self?.build()
    }
  }

  private func build() {
    let menus = NSApp.mainMenu?.items.compactMap { $0.submenu } ?? []
    guard let menu = menus.first(where: { $0.items.contains { $0.action == Self.neighbor } })
    else { return }
    for item in menu.items where item.tag == Self.tag { menu.removeItem(item) }
    let windows = EditorWindows.shared.list
    if windows.count < 2 { return }
    let line = NSMenuItem.separator()
    line.tag = Self.tag
    menu.addItem(line)
    for window in windows {
      let item = NSMenuItem(
        title: window.title, action: #selector(MainFlutterWindow.comeForward(_:)),
        keyEquivalent: "")
      item.target = window
      item.tag = Self.tag
      item.state = window === EditorWindows.shared.front ? .on : .off
      menu.addItem(item)
    }
  }
}

/// The tab at the pointer while it is outside of its window. Flutter only draws
/// in its own.
private final class TabGhost {
  static let shared = TabGhost()

  private let label = NSTextField(labelWithString: "")
  private lazy var panel: NSPanel = {
    let size = NSSize(width: 200, height: 32)
    let panel = NSPanel(
      contentRect: NSRect(origin: .zero, size: size),
      styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
    panel.level = .popUpMenu
    // The window below it is what counts.
    panel.ignoresMouseEvents = true
    panel.isOpaque = false
    panel.backgroundColor = .clear
    panel.hasShadow = true
    let box = NSBox(frame: NSRect(origin: .zero, size: size))
    box.boxType = .custom
    box.titlePosition = .noTitle
    box.cornerRadius = 8
    box.borderWidth = 1
    box.borderColor = .separatorColor
    box.fillColor = .windowBackgroundColor
    box.contentViewMargins = .zero
    label.font = .systemFont(ofSize: 12)
    label.lineBreakMode = .byTruncatingTail
    label.frame = NSRect(x: 12, y: 8, width: size.width - 24, height: 16)
    box.contentView?.addSubview(label)
    panel.contentView = box
    return panel
  }()

  func show(_ title: String, at pointer: NSPoint, like window: NSWindow) {
    label.stringValue = title
    panel.appearance = window.appearance
    panel.setFrameOrigin(NSPoint(x: pointer.x - 24, y: pointer.y - 16))
    if !panel.isVisible { panel.orderFront(nil) }
  }

  func hide() {
    if panel.isVisible { panel.orderOut(nil) }
  }
}

/// Invisible area above the app on which files can be dropped. Like every empty
/// view, it passes clicks on to the app below.
private final class DropView: NSView {
  weak var bridge: DesktopBridge?

  override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation { .copy }

  override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
    let urls =
      sender.draggingPasteboard.readObjects(
        forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []
    if urls.isEmpty { return false }
    let place = convert(sender.draggingLocation, from: nil)
    // Flutter counts from the top.
    bridge?.receive(urls, at: NSPoint(x: place.x, y: bounds.height - place.y))
    return true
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
        result(write((values?["png"] as? FlutterStandardTypedData)?.data))
      case "read":
        result(read().map { FlutterStandardTypedData(bytes: $0) })
      default:
        result(FlutterMethodNotImplemented)
      }
    }
  }

  private static func write(_ png: Data?) -> Bool {
    guard let png = png else { return false }
    let board = NSPasteboard.general
    board.clearContents()
    return board.setData(png, forType: .png)
  }

  private static func read() -> Data? {
    let board = NSPasteboard.general
    // Files copied in the Finder only bring their icon along.
    if board.availableType(from: [.fileURL]) != nil { return nil }
    if let png = board.data(forType: .png) { return png }
    return board.data(forType: .tiff)
      .flatMap { NSBitmapImageRep(data: $0) }?
      .representation(using: .png, properties: [:])
  }
}

extension MainFlutterWindow {
  /// Only the content, 16:9, in front of everything else and out of reach for
  /// the real mouse.
  func takeStage() -> String {
    setFrameAutosaveName("")
    let size = NSSize(width: 1600, height: 900)
    let fitting = NSScreen.screens.filter {
      $0.visibleFrame.width >= size.width && $0.visibleFrame.height >= size.height
    }
    let best = fitting.max {
      ($0.backingScaleFactor, $0.maximumFramesPerSecond) < ($1.backingScaleFactor, $1.maximumFramesPerSecond)
    }
    let area = (best ?? screen ?? NSScreen.main)?.visibleFrame ?? .zero
    styleMask = [.borderless]
    hasShadow = false
    setFrame(
      NSRect(
        x: area.midX - size.width / 2, y: area.midY - size.height / 2,
        width: size.width, height: size.height),
      display: true)
    level = .floating
    ignoresMouseEvents = true
    orderFrontRegardless()
    let all = NSScreen.screens.map {
      "\($0.localizedName) \($0.frame) \($0.backingScaleFactor)x \($0.maximumFramesPerSecond) Hz"
    }
    var length = 0
    sysctlbyname("machdep.cpu.brand_string", nil, &length, nil, 0)
    var name = [CChar](repeating: 0, count: max(1, length))
    sysctlbyname("machdep.cpu.brand_string", &name, &length, nil, 0)
    return "on \(best?.localizedName ?? "?") \(frame) of \(all), \(String(cString: name)), "
      + "\(ProcessInfo.processInfo.physicalMemory >> 30) GB, "
      + "\(ProcessInfo.processInfo.operatingSystemVersionString)"
  }
}

/// Films one window of this app, macOS allows that without asking.
@available(macOS 15.0, *)
final class WindowFilm: NSObject, SCRecordingOutputDelegate, SCStreamDelegate {
  static let shared = WindowFilm()

  private var stream: SCStream?
  private var output: SCRecordingOutput?
  private var target = URL(fileURLWithPath: "/")
  private let draft = FileManager.default.temporaryDirectory.appendingPathComponent("tour.mp4")
  private var onStart: ((String) -> Void)?
  private var onEnd: ((String) -> Void)?

  func start(_ window: NSWindow, path: String, done: @escaping (String) -> Void) {
    target = URL(fileURLWithPath: path)
    try? FileManager.default.removeItem(at: draft)
    let number = CGWindowID(window.windowNumber)
    let scale = window.backingScaleFactor
    let size = window.frame.size
    onStart = done
    SCShareableContent.getCurrentProcessShareableContent { content, error in
      DispatchQueue.main.async {
        guard let mine = content?.windows.first(where: { $0.windowID == number }) else {
          return self.started("no window: \(String(describing: error))")
        }
        let setup = SCStreamConfiguration()
        setup.width = Int(size.width * scale)
        setup.height = Int(size.height * scale)
        setup.minimumFrameInterval = CMTime(value: 1, timescale: 60)
        setup.queueDepth = 8
        setup.showsCursor = false
        setup.ignoreShadowsSingleWindow = true
        setup.colorSpaceName = CGColorSpace.sRGB
        let stream = SCStream(
          filter: SCContentFilter(desktopIndependentWindow: mine), configuration: setup,
          delegate: self)
        let settings = SCRecordingOutputConfiguration()
        settings.outputURL = self.draft
        settings.outputFileType = .mp4
        settings.videoCodecType = .hevc
        let output = SCRecordingOutput(configuration: settings, delegate: self)
        do { try stream.addRecordingOutput(output) } catch {
          return self.started("no output: \(error)")
        }
        self.stream = stream
        self.output = output
        stream.startCapture { error in
          if let error = error { self.started("not started: \(error)") }
        }
      }
    }
  }

  func end(done: @escaping (String) -> Void) {
    guard let stream = stream else { return done("not running") }
    onEnd = done
    stream.stopCapture { error in
      if let error = error { self.ended("not stopped: \(error)") }
    }
  }

  private func started(_ text: String) {
    DispatchQueue.main.async {
      self.onStart?(text)
      self.onStart = nil
    }
  }

  private func ended(_ text: String) {
    DispatchQueue.main.async {
      self.onEnd?(text)
      self.onEnd = nil
    }
  }

  func recordingOutputDidStartRecording(_ recordingOutput: SCRecordingOutput) { started("runs") }

  func recordingOutput(_ recordingOutput: SCRecordingOutput, didFailWithError error: any Error) {
    started("failed: \(error)")
    ended("failed: \(error)")
  }

  func recordingOutputDidFinishRecording(_ recordingOutput: SCRecordingOutput) {
    do {
      try? FileManager.default.removeItem(at: target)
      try FileManager.default.copyItem(at: draft, to: target)
      try? FileManager.default.removeItem(at: draft)
      ended("is at \(target.path)")
    } catch { ended("not copied: \(error)") }
  }

  func stream(_ stream: SCStream, didStopWithError error: any Error) {
    ended("stopped: \(error)")
  }
}
