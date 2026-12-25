import Flutter
import UIKit

class SceneDelegate: FlutterSceneDelegate {
  override func scene(
    _ scene: UIScene, willConnectTo session: UISceneSession, options connectionOptions: UIScene.ConnectionOptions
  ) {
    receive(connectionOptions.urlContexts)
    super.scene(scene, willConnectTo: session, options: connectionOptions)
  }

  override func scene(_ scene: UIScene, openURLContexts contexts: Set<UIOpenURLContext>) {
    receive(contexts)
    super.scene(scene, openURLContexts: contexts)
  }

  private func receive(_ contexts: Set<UIOpenURLContext>) {
    guard let url = contexts.first?.url, let app = UIApplication.shared.delegate as? AppDelegate else { return }
    if app.offlineModels.receive(url) { return }
    if #available(iOS 16.1, *), url == JournalActivityAttributes.destination {
      app.audioChannel?.invokeMethod("openJournal", arguments: nil)
      return
    }
    app.audio.receive(url)
  }
}
