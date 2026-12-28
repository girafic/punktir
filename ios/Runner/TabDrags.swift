import Flutter
import UIKit

/// The bar with the tabs as the interface has laid it out. UIKit wants to know
/// at once what is below the finger, there is no time to ask the engine.
struct TabBar {
  private struct Tab {
    let title: String
    let left: Double
    let right: Double
  }

  private let top: Double
  private let bottom: Double
  private let tabs: [Tab]
  let background: UIColor
  let foreground: UIColor

  /// `nil` if there is no bar.
  init?(_ values: [String: Any]) {
    guard let top = values["top"] as? Double, let bottom = values["bottom"] as? Double,
      let tabs = values["tabs"] as? [[String: Any]]
    else { return nil }
    self.top = top
    self.bottom = bottom
    self.tabs = tabs.map {
      Tab(
        title: $0["title"] as? String ?? "", left: $0["left"] as? Double ?? 0,
        right: $0["right"] as? Double ?? 0)
    }
    background = Self.color(values["background"])
    foreground = Self.color(values["foreground"])
  }

  var count: Int { tabs.count }

  func title(of index: Int) -> String { tabs[index].title }

  func frame(of index: Int) -> CGRect {
    let tab = tabs[index]
    // The bar has a small margin above and below.
    return CGRect(
      x: tab.left, y: top + 4, width: tab.right - tab.left, height: bottom - top - 8)
  }

  func isOver(_ place: CGPoint) -> Bool { (top...bottom).contains(Double(place.y)) }

  func index(at place: CGPoint) -> Int? {
    guard isOver(place) else { return nil }
    // Those that are scrolled out of sight have no width.
    return tabs.firstIndex { $0.left < $0.right && ($0.left...$0.right).contains(Double(place.x)) }
  }

  private static func color(_ value: Any?) -> UIColor {
    let argb = value as? Int ?? 0
    func part(_ shift: Int) -> CGFloat { CGFloat((argb >> shift) & 0xFF) / 255 }
    return UIColor(red: part(16), green: part(8), blue: part(0), alpha: part(24))
  }
}

/// A tab that someone holds. Its window only packs it once it is clear where it
/// goes.
final class DraggedTab {
  /// A new window comes with nothing but this.
  let token = UUID().uuidString
  let index: Int
  private(set) weak var source: EditorWindow?

  init(index: Int, source: EditorWindow) {
    self.index = index
    self.source = source
  }

  /// `x` is the place on the bar of `window`, without it the tab comes last.
  func send(to window: EditorWindow, x: Double? = nil, _ done: @escaping (Bool) -> Void) {
    guard let source = source else { return done(false) }
    var values: [String: Any] = ["to": window.id]
    values["x"] = x
    source.ask("sendTab", values) { done($0 as? Bool ?? false) }
  }
}

/// Lets iPadOS drag the tabs of a window: along the bar, into other windows, and
/// to the edge of the screen for a window of their own. Files that are dropped
/// go on to `DocumentBridge`.
final class TabDrags: NSObject {
  private weak var window: EditorWindow?
  private var interaction: UIDragInteraction?

  /// Where the interface shows a tab from another window right now.
  private var landing: Double?
  private var moved: Double?

  /// A tab has been dropped here and is on its way.
  private var isArriving = false

  init(_ window: EditorWindow) {
    self.window = window
  }

  func attach(to view: UIView) {
    let interaction = UIDragInteraction(delegate: self)
    self.interaction = interaction
    view.addInteraction(interaction)
    view.addInteraction(UIDropInteraction(delegate: self))
    update()
  }

  /// Without a bar, long presses belong to the canvas alone.
  func update() { interaction?.isEnabled = window?.bar != nil }

  private func land(_ x: Double?) {
    if x == landing { return }
    landing = x
    window?.report("tabOver", x)
  }
}

extension TabDrags: UIDragInteractionDelegate {
  func dragInteraction(
    _ interaction: UIDragInteraction, itemsForBeginning session: UIDragSession
  ) -> [UIDragItem] {
    guard let view = interaction.view, let window = window, let bar = window.bar,
      let index = bar.index(at: session.location(in: view))
    else { return [] }
    let tab = DraggedTab(index: index, source: window)
    EditorWindows.shared.dragged = tab
    let provider = NSItemProvider()
    // With this, iPadOS offers a new window at the edge of the screen. For the
    // only tab that would just be the same window again.
    if bar.count > 1 && UIApplication.shared.supportsMultipleScenes {
      let activity = NSUserActivity(activityType: EditorWindows.activity)
      activity.title = bar.title(of: index)
      activity.userInfo = ["drag": tab.token]
      provider.registerObject(activity, visibility: .all)
    }
    let item = UIDragItem(itemProvider: provider)
    item.localObject = tab
    return [item]
  }

  /// Flutter cannot hand out a picture of the tab that fast, so it is drawn once
  /// more.
  func dragInteraction(
    _ interaction: UIDragInteraction, previewForLifting item: UIDragItem, session: UIDragSession
  ) -> UITargetedDragPreview? {
    guard let view = interaction.view, let bar = window?.bar,
      let tab = item.localObject as? DraggedTab, tab.index < bar.count
    else { return nil }
    let frame = bar.frame(of: tab.index)
    let chip = UIView(frame: CGRect(origin: .zero, size: frame.size))
    chip.backgroundColor = bar.background
    let label = UILabel(frame: chip.bounds.insetBy(dx: 12, dy: 0))
    label.text = bar.title(of: tab.index)
    label.font = .systemFont(ofSize: 12)
    label.textColor = bar.foreground
    chip.addSubview(label)
    let look = UIDragPreviewParameters()
    look.backgroundColor = .clear
    look.visiblePath = UIBezierPath(roundedRect: chip.bounds, cornerRadius: 8)
    let place = UIDragPreviewTarget(
      container: view, center: CGPoint(x: frame.midX, y: frame.midY))
    return UITargetedDragPreview(view: chip, parameters: look, target: place)
  }

  func dragInteraction(
    _ interaction: UIDragInteraction, willAnimateLiftWith animator: UIDragAnimating,
    session: UIDragSession
  ) {
    guard let view = interaction.view, let tab = Self.tab(in: session) else { return }
    let place = session.location(in: view)
    moved = nil
    window?.report("liftTab", tab.index)
    // Let go without moving it: that is how the menu opens on a touch screen.
    animator.addCompletion { [weak self] position in
      guard position == .start else { return }
      self?.window?.report("endTab", nil)
      self?.window?.report("tabMenu", ["x": Double(place.x), "y": Double(place.y)])
    }
  }

  func dragInteraction(
    _ interaction: UIDragInteraction, session: UIDragSession,
    didEndWith operation: UIDropOperation
  ) {
    window?.report("endTab", nil)
  }

  private static func tab(in session: UIDragSession?) -> DraggedTab? {
    session?.items.first?.localObject as? DraggedTab
  }
}

extension TabDrags: UIDropInteractionDelegate {
  func dropInteraction(_ interaction: UIDropInteraction, canHandle session: UIDropSession) -> Bool {
    if let tab = Self.tab(in: session.localDragSession) { return tab.source != nil }
    return window?.documents.dropInteraction(interaction, canHandle: session) ?? false
  }

  func dropInteraction(
    _ interaction: UIDropInteraction, sessionDidUpdate session: UIDropSession
  ) -> UIDropProposal {
    guard let window = window, let view = interaction.view else {
      return UIDropProposal(operation: .cancel)
    }
    guard let tab = Self.tab(in: session.localDragSession) else {
      return window.documents.dropInteraction(interaction, sessionDidUpdate: session)
    }
    let place = session.location(in: view)
    let isOver = window.bar?.isOver(place) ?? false
    let x = Double(place.x).rounded()
    if tab.source === window {
      if isOver && x != moved {
        moved = x
        window.report("moveTab", x)
      }
      return UIDropProposal(operation: isOver ? .move : .cancel)
    }
    // Anywhere in another window will do. Beside the bar, the tab comes last.
    if !isArriving { land(isOver ? x : 1_000_000) }
    return UIDropProposal(operation: .move)
  }

  func dropInteraction(_ interaction: UIDropInteraction, sessionDidExit session: UIDropSession) {
    if !isArriving { land(nil) }
  }

  func dropInteraction(_ interaction: UIDropInteraction, sessionDidEnd session: UIDropSession) {
    if !isArriving { land(nil) }
  }

  func dropInteraction(_ interaction: UIDropInteraction, performDrop session: UIDropSession) {
    guard let window = window, let view = interaction.view else { return }
    guard let tab = Self.tab(in: session.localDragSession) else {
      return window.documents.dropInteraction(interaction, performDrop: session)
    }
    // Along its own bar it has moved already.
    if tab.source === window { return }
    let place = session.location(in: view)
    isArriving = true
    tab.send(to: window, x: window.bar?.isOver(place) == true ? Double(place.x) : nil) { _ in
      self.isArriving = false
      self.land(nil)
    }
  }
}
