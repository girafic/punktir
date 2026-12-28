import Flutter
import UIKit

class SceneDelegate: FlutterSceneDelegate {
  /// The window that this scene shows.
  private var editor: EditorWindow?

  override func scene(
    _ scene: UIScene, willConnectTo session: UISceneSession,
    options connectionOptions: UIScene.ConnectionOptions
  ) {
    if let scene = scene as? UIWindowScene {
      editor = EditorWindows.shared.connect(scene, connectionOptions)
    }
    editor?.documents.receive(connectionOptions.urlContexts.map(\.url))
    super.scene(scene, willConnectTo: session, options: connectionOptions)
    guard let controller = window?.rootViewController, let view = controller.view,
      let editor = editor
    else { return }
    (controller as? EditorViewController)?.editor = editor
    editor.tabs.attach(to: view)
    #if compiler(>=6.2)
      if #available(iOS 26.0, *) {
        view.addSubview(WindowCorner(frame: view.bounds, editor.documents))
      }
    #endif
  }

  override func scene(_ scene: UIScene, openURLContexts URLContexts: Set<UIOpenURLContext>) {
    editor?.documents.receive(URLContexts.map(\.url))
    super.scene(scene, openURLContexts: URLContexts)
  }

  override func sceneDidBecomeActive(_ scene: UIScene) {
    super.sceneDidBecomeActive(scene)
    if let editor = editor { EditorWindows.shared.focus(editor) }
  }

  /// iPadOS takes a window apart when it needs the memory, and builds it again
  /// when someone comes back to it.
  override func sceneDidDisconnect(_ scene: UIScene) {
    super.sceneDidDisconnect(scene)
    if let editor = editor { EditorWindows.shared.remove(editor) }
    editor = nil
  }
}

/// UIKit looks for the target of a menu entry in the window that has the
/// keyboard, so it gets to the right one of several.
final class EditorViewController: FlutterViewController {
  weak var editor: EditorWindow?

  @objc func runMenuEntry(_ sender: UICommand) {
    let entry = sender.propertyList as? String ?? ""
    if let editor = editor { editor.report("menu", entry) } else { EditorWindows.shared.run(entry) }
  }
}

#if compiler(>=6.2)
  /// In a window, iPadOS lays its buttons over the upper left corner of the
  /// interface. Only the layout of a view tells how much room they take, this
  /// one is there for nothing else.
  @available(iOS 26.0, *)
  private final class WindowCorner: UIView {
    private let free = UIView()
    private weak var documents: DocumentBridge?

    init(frame: CGRect, _ documents: DocumentBridge) {
      self.documents = documents
      super.init(frame: frame)
      autoresizingMask = [.flexibleWidth, .flexibleHeight]
      isUserInteractionEnabled = false
      accessibilityElementsHidden = true
      free.translatesAutoresizingMaskIntoConstraints = false
      addSubview(free)
      let guide = layoutGuide(for: .safeArea(cornerAdaptation: .vertical))
      NSLayoutConstraint.activate([
        free.topAnchor.constraint(equalTo: guide.topAnchor),
        free.bottomAnchor.constraint(equalTo: guide.bottomAnchor),
        free.leadingAnchor.constraint(equalTo: guide.leadingAnchor),
        free.trailingAnchor.constraint(equalTo: guide.trailingAnchor),
      ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override func layoutSubviews() {
      super.layoutSubviews()
      documents?.buttons = free.frame.minY
    }
  }
#endif
