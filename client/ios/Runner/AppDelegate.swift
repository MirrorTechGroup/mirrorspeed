import Flutter
import UIKit

@main
@objc class AppDelegate: FlutterAppDelegate, FlutterImplicitEngineDelegate {
  override func application(
    _ application: UIApplication,
    didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?
  ) -> Bool {
    return super.application(application, didFinishLaunchingWithOptions: launchOptions)
  }

  func didInitializeImplicitFlutterEngine(_ engineBridge: FlutterImplicitEngineBridge) {
    GeneratedPluginRegistrant.register(with: engineBridge.pluginRegistry)
    // Google 登录用 ASWebAuthenticationSession（Guideline 4：不得跳外部浏览器）
    if let registrar = engineBridge.pluginRegistry.registrar(forPlugin: "WebAuthChannel") {
      WebAuthChannel.register(messenger: registrar.messenger())
    }
  }
}
