import Flutter
import UIKit

/// All windows of the app. Each has an engine of its own, and they do not share
/// any memory. Counterpart of `lib/platform/desktop_window.dart` on the iPad.
final class EditorWindows {
  static let shared = EditorWindows()

  /// Opens a window with the tab from the folder `tab`, also in `Info.plist`.
  static let activity = "de.girafic.punktir.window"

  /// The one that someone worked in last comes last.
  private var windows: [EditorWindow] = []
  private var lastId = 0

  /// Tabs on their way to a new window, with whoever wants to know when they
  /// are there.
  private var arriving: [String: FlutterResult] = [:]

  /// The tab that someone drags, or has dragged last: a new window at the edge
  /// of the screen only appears after that.
  var dragged: DraggedTab?

  /// The engine comes first, its scene follows with `connect`.
  func attach(to messenger: FlutterBinaryMessenger) {
    lastId += 1
    windows.append(EditorWindow(id: lastId, messenger: messenger))
  }

  func connect(_ scene: UIWindowScene, _ options: UIScene.ConnectionOptions) -> EditorWindow? {
    guard let window = windows.last(where: { !$0.isConnected }) else { return nil }
    let activity = options.userActivities.first { $0.activityType == Self.activity }
    let tab = activity?.userInfo?["tab"] as? String
    let token = activity?.userInfo?["drag"] as? String
    let dragged = self.dragged.flatMap { $0.token == token ? $0 : nil }
    window.connect(scene, tab: tab, expectsTab: dragged != nil)
    if let tab = tab { arrived(tab, true) }
    tell()
    if let dragged = dragged {
      self.dragged = nil
      dragged.send(to: window) { if !$0 { window.beginEmpty() } }
      // The other window may be gone and never answer.
      DispatchQueue.main.asyncAfter(deadline: .now() + 30) { [weak window] in
        window?.beginEmpty()
      }
    }
    return window
  }

  func remove(_ window: EditorWindow) {
    windows.removeAll { $0 === window }
    tell()
    UIMenuSystem.main.setNeedsRebuild()
  }

  /// Someone works in `window` now, the menu bar follows.
  func focus(_ window: EditorWindow) {
    guard windows.last !== window, windows.contains(where: { $0 === window }) else { return }
    windows.removeAll { $0 === window }
    windows.append(window)
    UIMenuSystem.main.setNeedsRebuild()
  }

  /// Every window names the others in its menus.
  func tell() {
    let known = windows.filter(\.isConnected).sorted { $0.id < $1.id }
    for window in known {
      window.report(
        "others",
        known.filter { $0 !== window }.map { ["id": $0.id, "title": $0.title] as [String: Any] })
    }
  }

  /// `window` has written the file `name` in the folder that all of them share.
  func wrote(_ name: String, by window: EditorWindow) {
    for other in windows where other !== window { other.report("wrote", name) }
  }

  func open(tab: String?, from window: EditorWindow, _ result: @escaping FlutterResult) {
    let app = UIApplication.shared
    guard app.supportsMultipleScenes else { return result(false) }
    let activity = NSUserActivity(activityType: Self.activity)
    let options = UIScene.ActivationRequestOptions()
    options.requestingScene = window.scene
    if let tab = tab {
      activity.userInfo = ["tab": tab]
      arriving[tab] = result
    } else {
      result(true)
    }
    app.requestSceneSessionActivation(nil, userActivity: activity, options: options) { _ in
      DispatchQueue.main.async { if let tab = tab { self.arrived(tab, false) } }
    }
  }

  private func arrived(_ tab: String, _ isThere: Bool) {
    arriving.removeValue(forKey: tab)?(isThere)
  }

  /// Hands over the tab in the folder `tab` to the window `id`, for the place `x`
  /// on its bar.
  func give(_ tab: String, to id: Int?, x: Double?, _ result: @escaping FlutterResult) {
    guard let other = windows.first(where: { $0.id == id && $0.isConnected }) else {
      return result(false)
    }
    let isNew = other.expectsTab
    other.take(tab, x: x) { isThere in
      if isThere && !isNew { other.comeForward() }
      result(isThere)
    }
  }

  /// Brings the window to the front that has `place` open.
  func show(_ place: String, except window: EditorWindow) -> Bool {
    guard let other = windows.last(where: { $0 !== window && $0.places.contains(place) }) else {
      return false
    }
    other.comeForward()
    other.report("show", place)
    return true
  }

  // MARK: Menu bar

  func changed(_ window: EditorWindow) {
    if window === windows.last { UIMenuSystem.main.setNeedsRebuild() }
  }

  /// Fills the menu bar with the menus of the window in front. What iPadOS has
  /// there is for documents of plain text.
  func build(_ builder: UIMenuBuilder) {
    guard let menus = windows.last?.menus, !menus.isEmpty else { return }
    for own in [UIMenu.Identifier.file, .edit, .format, .view] { builder.remove(menu: own) }
    // These stay with iPadOS.
    let command = UIKeyModifierFlags.command.rawValue
    var used = Set(["h", "q", "m", ","].map { "\(command) \($0)" })
    var last = UIMenu.Identifier.application
    for (index, menu) in menus.enumerated() {
      let children = Self.blocks(menu["items"], &used)
      switch menu["kind"] as? String {
      case "app":
        let inline = UIMenu(title: "", options: .displayInline, children: children)
        builder.insertChild(inline, atStartOfMenu: .application)
      case "window" where builder.menu(for: .window) != nil:
        let inline = UIMenu(title: "", options: .displayInline, children: children)
        builder.insertChild(inline, atEndOfMenu: .window)
        last = .window
      case "help" where builder.menu(for: .help) != nil:
        // iPadOS always has one of its own, with a search.
        builder.replaceChildren(ofMenu: .help) { _ in children }
      default:
        let id = UIMenu.Identifier("\(Self.activity).menu.\(index)")
        let own = UIMenu(
          title: menu["label"] as? String ?? "", identifier: id, children: children)
        builder.insertSibling(own, afterMenu: last)
        last = id
      }
    }
    // Cmd + W closes a tab as long as there are several.
    if used.contains("\(command) w") { builder.remove(menu: .close) }
  }

  /// The entries with a line at every gap.
  private static func blocks(_ items: Any?, _ used: inout Set<String>) -> [UIMenuElement] {
    var blocks: [[UIMenuElement]] = [[]]
    for item in items as? [[String: Any]] ?? [] {
      if item["gap"] as? Bool == true { blocks.append([]) }
      blocks[blocks.count - 1].append(element(item, &used))
    }
    blocks.removeAll(where: \.isEmpty)
    if blocks.count < 2 { return blocks.first ?? [] }
    return blocks.map { UIMenu(title: "", options: .displayInline, children: $0) }
  }

  private static func element(_ item: [String: Any], _ used: inout Set<String>) -> UIMenuElement {
    let title = item["label"] as? String ?? ""
    if let items = item["items"] { return UIMenu(title: title, children: blocks(items, &used)) }
    let action = #selector(EditorViewController.runMenuEntry(_:))
    let id = item["id"] as? String ?? ""
    let attributes: UIMenuElement.Attributes = item["on"] as? Bool == false ? .disabled : []
    let state: UIMenuElement.State = item["checked"] as? Bool == true ? .on : .off
    // Twice the same key is an error for UIKit.
    if let key = item["key"] as? String {
      let input = inputs[key] ?? key.lowercased()
      let flags = Self.flags(of: item)
      if used.insert("\(flags.rawValue) \(input)").inserted {
        return UIKeyCommand(
          title: title, action: action, input: input, modifierFlags: flags,
          propertyList: id, attributes: attributes, state: state)
      }
    }
    return UICommand(
      title: title, action: action, propertyList: id, attributes: attributes, state: state)
  }

  private static let inputs = [
    "↑": UIKeyCommand.inputUpArrow, "↓": UIKeyCommand.inputDownArrow,
  ]

  private static func flags(of item: [String: Any]) -> UIKeyModifierFlags {
    var flags: UIKeyModifierFlags = .command
    if item["shift"] as? Bool == true { flags.insert(.shift) }
    if item["alt"] as? Bool == true { flags.insert(.alternate) }
    return flags
  }

  /// For an entry that did not find its window.
  func run(_ entry: String) { windows.last?.report("menu", entry) }
}

/// A window with everything that its engine asks the system for.
final class EditorWindow {
  let id: Int
  let documents: DocumentBridge
  private(set) lazy var tabs = TabDrags(self)
  private(set) var bar: TabBar?

  private(set) weak var scene: UIWindowScene?
  private(set) var isConnected = false
  private(set) var title = ""

  /// What is open in its tabs.
  private(set) var places: Set<String> = []
  private(set) var menus: [[String: Any]] = []

  private let channel: FlutterMethodChannel

  /// The tab that it begins with, and whether that is still on its way.
  private var tab: String?
  private(set) var expectsTab = false

  /// The engine asks before the scene is there.
  private var waiting: FlutterResult?

  init(id: Int, messenger: FlutterBinaryMessenger) {
    self.id = id
    documents = DocumentBridge(messenger)
    channel = FlutterMethodChannel(name: "punktir/desktop", binaryMessenger: messenger)
    channel.setMethodCallHandler { [weak self] call, result in
      guard let self = self else { return result(nil) }
      self.handle(call, result)
    }
  }

  func connect(_ scene: UIWindowScene, tab: String?, expectsTab: Bool) {
    self.scene = scene
    self.tab = tab
    self.expectsTab = expectsTab
    documents.scene = scene
    scene.title = title
    isConnected = true
    begin()
  }

  /// The interface starts as soon as it is clear what it has to show.
  private func begin() {
    guard isConnected, !expectsTab, let waiting = waiting else { return }
    self.waiting = nil
    answer(waiting)
  }

  /// The tab that it was opened for does not come.
  func beginEmpty() {
    expectsTab = false
    begin()
  }

  func report(_ method: String, _ arguments: Any?) {
    channel.invokeMethod(method, arguments: arguments)
  }

  func ask(_ method: String, _ arguments: Any?, _ answer: @escaping (Any?) -> Void) {
    channel.invokeMethod(method, arguments: arguments, result: answer)
  }

  func take(_ tab: String, x: Double?, _ answer: @escaping (Bool) -> Void) {
    if expectsTab {
      self.tab = tab
      expectsTab = false
      begin()
      return answer(true)
    }
    var values: [String: Any] = ["tab": tab]
    values["x"] = x
    ask("takeTab", values) { answer($0 as? Bool ?? false) }
  }

  func comeForward() {
    guard let session = scene?.session else { return }
    UIApplication.shared.requestSceneSessionActivation(
      session, userActivity: nil, options: nil, errorHandler: nil)
  }

  private func handle(_ call: FlutterMethodCall, _ result: @escaping FlutterResult) {
    let values = call.arguments as? [String: Any] ?? [:]
    let windows = EditorWindows.shared
    switch call.method {
    case "start":
      waiting = result
      return begin()
    case "ready":
      windows.tell()
    case "window":
      title = values["title"] as? String ?? ""
      places = Set((values["places"] as? String ?? "").split(separator: "\n").map(String.init))
      // iPadOS shows it below the window and in its menu.
      scene?.title = title
      windows.tell()
    case "menus":
      menus = call.arguments as? [[String: Any]] ?? []
      windows.changed(self)
    case "tabBar":
      bar = TabBar(values)
      tabs.update()
    case "front":
      windows.focus(self)
    case "wrote":
      windows.wrote(call.arguments as? String ?? "", by: self)
    case "newWindow":
      return windows.open(tab: values["tab"] as? String, from: self, result)
    case "giveTab":
      return windows.give(
        values["tab"] as? String ?? "", to: values["to"] as? Int, x: values["x"] as? Double, result)
    case "showElsewhere":
      return result(windows.show(call.arguments as? String ?? "", except: self))
    case "leave":
      guard let session = scene?.session else { break }
      // The engine only gets an answer if the window stays after all.
      return UIApplication.shared.requestSceneSessionDestruction(session, options: nil) { _ in
        DispatchQueue.main.async { result(nil) }
      }
    default:
      return result(FlutterMethodNotImplemented)
    }
    result(nil)
  }

  /// Which window this is among those that iPadOS remembers.
  private func answer(_ result: FlutterResult) {
    var values: [String: Any] = [
      "sessions": UIApplication.shared.openSessions.map(\.persistentIdentifier)
    ]
    values["session"] = scene?.session.persistentIdentifier
    values["tab"] = tab
    tab = nil
    result(values)
  }
}
