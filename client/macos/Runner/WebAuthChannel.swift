import AuthenticationServices
#if canImport(UIKit)
import Flutter
import UIKit
#else
import FlutterMacOS
import Cocoa
#endif

/// Google 等第三方登录的 OAuth 网页流程，用系统的 `ASWebAuthenticationSession` 承载。
///
/// 为什么不能直接开默认浏览器：App Store 审核指南 Guideline 4（Design）判定
/// 「把用户丢到外部浏览器登录」为糟糕体验 —— 2026-12-02 macOS 3.0.2 因此被拒。
/// 苹果明确接受的做法就是 ASWebAuthenticationSession：它在 App 内弹出系统托管的
/// 安全浏览视图，与 Safari 共享登录态，回调直接通过 completion 返回，不经过
/// deep link，也不会把用户切出 App。
///
/// 仅 iOS/macOS 编译；安卓/Windows 仍走原来的 `signInWithOAuth`（系统浏览器 +
/// mirrorspeed:// deep link 回传），两端行为不受影响。
final class WebAuthChannel: NSObject, ASWebAuthenticationPresentationContextProviding {
  /// 必须持有强引用：MethodChannel 的 handler 只弱持有，实例一被回收，
  /// ASWebAuthenticationSession 的 completion 就再也回不来（表现为点了登录没反应）。
  private static var shared: WebAuthChannel?
  private var session: ASWebAuthenticationSession?

  static func register(messenger: FlutterBinaryMessenger) {
    let channel  = FlutterMethodChannel(name: "mirrorspeed/webauth", binaryMessenger: messenger)
    let instance = WebAuthChannel()
    shared = instance
    channel.setMethodCallHandler { call, result in
      instance.handle(call, result: result)
    }
  }

  private func handle(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
    guard call.method == "authenticate",
          let args   = call.arguments as? [String: Any],
          let urlStr = args["url"] as? String,
          let url    = URL(string: urlStr),
          let scheme = args["callbackScheme"] as? String
    else {
      result(FlutterMethodNotImplemented)
      return
    }

    // completion 与 start() 失败分支都可能回结果，用一次性闸门防止 FlutterResult 被调两次（会崩）。
    var done = false
    let reply: (Any?) -> Void = { value in
      guard !done else { return }
      done = true
      result(value)
    }

    let s = ASWebAuthenticationSession(url: url, callbackURLScheme: scheme) { callbackURL, error in
      if let callbackURL {
        reply(callbackURL.absoluteString)
      } else if let err = error as? ASWebAuthenticationSessionError,
                err.code == .canceledLogin {
        reply(nil)   // 用户主动取消：返回 null，Dart 侧静默处理，不弹错误
      } else {
        reply(FlutterError(code: "webauth_failed",
                           message: error?.localizedDescription ?? "unknown error",
                           details: nil))
      }
    }
    // 不用 ephemeral：复用 Safari 的登录态，用户通常无需重新输入 Google 密码。
    s.prefersEphemeralWebBrowserSession = false
    s.presentationContextProvider = self
    session = s

    if !s.start() {
      reply(FlutterError(code: "webauth_start_failed",
                         message: "ASWebAuthenticationSession 启动失败",
                         details: nil))
    }
  }

  func presentationAnchor(for session: ASWebAuthenticationSession) -> ASPresentationAnchor {
    #if canImport(UIKit)
    return UIApplication.shared.connectedScenes
      .compactMap { ($0 as? UIWindowScene)?.keyWindow }
      .first ?? UIWindow()
    #else
    return NSApp.keyWindow ?? NSApp.windows.first ?? NSWindow()
    #endif
  }
}
