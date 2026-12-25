import Flutter
import UIKit

@main
@objc class AppDelegate: FlutterAppDelegate, FlutterImplicitEngineDelegate {
  let audio = AudioBridge()
  let offlineModels = OfflineModelDownloads()
  private let processing = MeetingProcessing()
  private let appleMinutes = AppleMinutes()
  private(set) var audioChannel: FlutterMethodChannel?

  override func application(
    _ application: UIApplication,
    didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?
  ) -> Bool {
    if #available(iOS 16.1, *) {
      JournalLiveActivity.shared.clearInterruptedSessions()
    }
    // A device-bound Keychain key cannot unlock an iCloud copy on another device.
    // Exclude the library before Dart creates its database and audio directories.
    if var support = try? FileManager.default.url(
      for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true
    ) {
      var values = URLResourceValues()
      values.isExcludedFromBackup = true
      try? support.setResourceValues(values)
    }
    return super.application(application, didFinishLaunchingWithOptions: launchOptions)
  }

  func didInitializeImplicitFlutterEngine(_ engineBridge: FlutterImplicitEngineBridge) {
    GeneratedPluginRegistrant.register(with: engineBridge.pluginRegistry)
    processing.attach(to: engineBridge.applicationRegistrar.messenger())
    appleMinutes.attach(to: engineBridge.applicationRegistrar.messenger())
    let channel = FlutterMethodChannel(
      name: "vm/audio", binaryMessenger: engineBridge.applicationRegistrar.messenger())
    channel.setMethodCallHandler(audio.handle)
    audioChannel = channel
    let models = FlutterMethodChannel(
      name: "vm/offline_models", binaryMessenger: engineBridge.applicationRegistrar.messenger())
    models.setMethodCallHandler(offlineModels.handle)
  }

  override func application(
    _ application: UIApplication, handleEventsForBackgroundURLSession identifier: String,
    completionHandler: @escaping () -> Void
  ) {
    if !offlineModels.handleBackground(identifier, completion: completionHandler) {
      super.application(application, handleEventsForBackgroundURLSession: identifier, completionHandler: completionHandler)
    }
  }
}
