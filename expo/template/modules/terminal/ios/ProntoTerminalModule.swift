import DivKit
import ExpoModulesCore
import UIKit

public final class ProntoTerminalModule: Module {
  public func definition() -> ModuleDefinition {
    Name("ProntoTerminal")

    View(ProntoTerminalView.self) {
      Events("onEvent")

      Prop("programUri") { (view: ProntoTerminalView, uri: String) in
        view.setProgramUri(uri)
      }
    }
  }
}

final class ProntoTerminalView: ExpoView {
  let onEvent = EventDispatcher()
  private let cardView = DivView(divKitComponents: DivKitComponents())
  private var programUri: String?

  required init(appContext: AppContext? = nil) {
    super.init(appContext: appContext)
    cardView.frame = bounds
    cardView.autoresizingMask = [.flexibleWidth, .flexibleHeight]
    addSubview(cardView)
  }

  func setProgramUri(_ uri: String) {
    guard uri != programUri else { return }
    programUri = uri

    // The iOS QuickJS host is not wired yet. Let Expo finish installing the listener.
    DispatchQueue.main.async { [weak self] in
      guard let self, self.programUri == uri else { return }
      self.onEvent([
        "type": "error",
        "message": "The Pronto QuickJS engine is unavailable on iOS."
      ])
    }
  }

  // The native engine will supply DivKit JSON here, not through React props.
  func renderCard(_ json: Data, id: String) async {
    let source = DivViewSource(kind: .data(json), cardId: DivCardID(rawValue: id))
    await cardView.setSource(source)
  }
}
