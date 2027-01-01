import XCTest

/// Runs a plugin with a window on an iPad, as `tool/live/android_plugin.py` does
/// it on Android: installs it from a server on this machine, touches its page,
/// types, lets it ask, save and choose something, and moves its window.
final class PluginTests: XCTestCase {
  private let app = XCUIApplication(bundleIdentifier: "de.girafic.punktir")
  private let pictures = ProcessInfo.processInfo.environment["PICTURES"] ?? "/tmp"

  private func shot(_ name: String) {
    let png = XCUIScreen.main.screenshot().pngRepresentation
    try? png.write(to: URL(fileURLWithPath: "\(pictures)/\(name).png"))
  }

  /// Flutter puts everything that belongs to one thing into one name, line by
  /// line.
  private func all(_ label: String) -> [XCUIElement] {
    let named = NSPredicate(
      format: "label ==[c] %@ OR label BEGINSWITH[c] %@ OR placeholderValue ==[c] %@",
      label, label + "\n", label)
    return app.descendants(matching: .any).matching(named).allElementsBoundByIndex
  }

  /// The last one is in front.
  private func find(_ label: String, seconds: Double = 15) -> XCUIElement? {
    let end = Date().addingTimeInterval(seconds)
    repeat {
      if let found = all(label).last(where: { $0.exists && !$0.frame.isEmpty }) { return found }
      Thread.sleep(forTimeInterval: 1)
    } while Date() < end
    return nil
  }

  private func check(_ name: String, _ isRight: Bool) {
    print("\(isRight ? "ok" : "FAILED"): \(name)")
    if !isRight { XCTFail(name) }
  }

  /// In the middle, whatever XCUITest thinks of what lies there.
  @discardableResult
  private func tap(_ label: String, wait: Double = 2, seconds: Double = 15) -> Bool {
    guard let element = find(label, seconds: seconds) else {
      print("not found: \(label)")
      shot("missing-\(label.prefix(12))")
      return false
    }
    element.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
    Thread.sleep(forTimeInterval: wait)
    return true
  }

  private func at(_ x: CGFloat, _ y: CGFloat) -> XCUICoordinate {
    app.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: x, dy: y))
  }

  /// Draws something on the canvas with the shortcut of a tool, as with a
  /// keyboard that belongs to the iPad.
  private func draw(_ key: String, _ name: String) -> Bool {
    app.typeKey(key, modifierFlags: [])
    Thread.sleep(forTimeInterval: 1)
    let from = at(app.frame.width * 0.4, app.frame.height * 0.62)
    from.press(forDuration: 0.05, thenDragTo: from.withOffset(CGVector(dx: 70, dy: 40)))
    return find(name, seconds: 5) != nil
  }

  func testPlugin() {
    continueAfterFailure = true
    app.launch()
    check("starts", find("Open file", seconds: 120) != nil)
    shot("1-start")
    tap("Show demo", wait: 5)
    check("shortcuts work", draw("e", "Ellipse"))
    tap("Main menu")
    shot("2-menu")
    check("the menu offers plugins", tap("Plugins"))
    tap("Plugins manager", wait: 3)
    // It has the keyboard already, but XCUITest does not know that. The tap opens
    // the menu of the field, and the next one beside it only closes it again.
    tap("Write a plugin URL")
    app.typeText("http://127.0.0.1:8124/manifest.json")
    shot("3-address")
    for _ in 0..<3 {
      tap("Install", wait: 2)
      if find("Allow", seconds: 4) != nil { break }
    }
    shot("4-question")
    tap("Allow", wait: 4)
    shot("5-installed")
    tap("Open", wait: 10)
    shot("6-open")
    check("the page and the code talk to each other", find("Answer äöü RangeError") != nil)

    let keyboard = app.keyboards.firstMatch
    if let field = find("Name") {
      field.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
      Thread.sleep(forTimeInterval: 3)
      shot("7-keyboard")
      print("keyboard \(keyboard.exists ? "\(keyboard.frame)" : "none"), field \(field.frame)")
      check(
        "the field is above the keyboard",
        !keyboard.exists || field.frame.maxY <= keyboard.frame.minY)
      // V, T and R are shortcuts for tools.
      app.typeText("vtr\n")
      check("what someone types gets there", find("Typed vtr") != nil)
      // On the canvas, above the keyboard.
      at(app.frame.width * 0.4, app.frame.height * 0.65).tap()
      Thread.sleep(forTimeInterval: 2)
      shot("8-beside")
      check("a tap beside it closes the keyboard", !keyboard.exists)
      check("and shortcuts belong to the app again", draw("r", "Rectangle"))
      shot("8-drawn")
    } else {
      check("there is a field", false)
    }

    tap("Ask", wait: 2)
    shot("9-prompt")
    tap("OK", wait: 2)
    shot("10-confirm")
    tap("OK", wait: 2)
    check("the page can ask", find("Asked Nobody") != nil)

    tap("Kind", wait: 2)
    shot("11-select")
    tap("Square", wait: 2)
    check("the page can offer a choice", find("Kind Square") != nil)

    tap("Copy text")
    shot("11-copy")
    // iPadOS asks beside the finger before a page may read.
    if find("Paste", seconds: 3) != nil { tap("Paste") }
    check("the page can copy", find("Copied From the page") != nil)

    if let line = find("Line 4") {
      let from = line.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
      from.press(
        forDuration: 0.05, thenDragTo: from.withOffset(CGVector(dx: 0, dy: -220)))
      check("the page scrolls", find("Scrolled true") != nil)
    }
    shot("12-scrolled")

    if let title = find("Test plugin") {
      let before = title.frame
      let from = title.coordinate(withNormalizedOffset: CGVector(dx: 0.2, dy: 0.5))
      from.press(forDuration: 0.1, thenDragTo: from.withOffset(CGVector(dx: -250, dy: 150)))
      Thread.sleep(forTimeInterval: 1)
      let after = find("Test plugin")?.frame ?? .zero
      print("window from \(before) to \(after)")
      check("the window moves", after.minX < before.minX - 150)
    }
    shot("13-moved")
    tap("Main menu")
    shot("14-menu-above")
    at(app.frame.width * 0.5, app.frame.height * 0.95).tap()
    Thread.sleep(forTimeInterval: 2)
    check("the page still takes touches after that", tap("Ask") && find("What is it called?") != nil)
    tap("Cancel")

    tap("Choose image", wait: 3)
    shot("15-choose")
    at(20, app.frame.height * 0.5).tap()
    Thread.sleep(forTimeInterval: 2)

    tap("Save text", wait: 4)
    shot("16-save")
    check("the page can save a file", find("greeting", seconds: 5) != nil || find("greeting.txt", seconds: 2) != nil)
    at(20, app.frame.height * 0.5).tap()
    Thread.sleep(forTimeInterval: 2)

    tap("Somewhere else", wait: 6)
    shot("17-browser")
    let browser = XCUIApplication(bundleIdentifier: "com.apple.mobilesafari")
    check("links open in the browser", browser.state == .runningForeground)
    app.activate()
    Thread.sleep(forTimeInterval: 3)
    shot("18-back")
    check("the page is still there", find("Test plugin") != nil)
    tap("Close")
    shot("19-closed")
    check("it closes", find("Somewhere else", seconds: 2) == nil)
  }
}
