import Flutter
import UIKit

@main
@objc class AppDelegate: FlutterAppDelegate {
  override func application(
    _ application: UIApplication,
    didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?
  ) -> Bool {
    GeneratedPluginRegistrant.register(with: self)

    // Movie Studio's export pipeline: the Dart renderer sends frames here and
    // AVAssetWriter turns them into the MP4 the user saves.
    if let registrar = registrar(forPlugin: "MovieEncoder") {
      MovieEncoder.shared.register(with: registrar)
    }

    // Studio reads the user's local media through AVFoundation, so decoding
    // never requires a copy of the file on a server.
    if let registrar = registrar(forPlugin: "StudioMedia") {
      StudioMediaPlugin.register(with: registrar)
    }

    return super.application(application, didFinishLaunchingWithOptions: launchOptions)
  }
}
