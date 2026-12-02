import 'dart:io';
import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/services.dart';

/// iOS/macOS 的系统托管登录浏览视图（`ASWebAuthenticationSession`）。
///
/// 为什么需要它：App Store 审核指南 Guideline 4 判定「把用户送到默认浏览器登录/注册」
/// 为糟糕体验（2026-12-02 macOS 3.0.2 因此被拒）。苹果明确接受的替代就是
/// ASWebAuthenticationSession —— 在 App 内弹出系统安全视图，回调直接返回，
/// 用户不会被切出 App。原生实现见 ios/Runner/WebAuthChannel.swift 与
/// macos/Runner/WebAuthChannel.swift。
///
/// 安卓/Windows 没有这个通道（`supported == false`），仍走原来的
/// `signInWithOAuth` + mirrorspeed:// deep link，行为不变。
class WebAuth {
  WebAuth._();

  static const _channel = MethodChannel('mirrorspeed/webauth');

  /// 当前平台是否支持系统登录视图。
  static bool get supported => !kIsWeb && (Platform.isIOS || Platform.isMacOS);

  /// 打开 [url] 完成登录，返回回调 URL（形如 `mirrorspeed://login-callback?code=...`）。
  ///
  /// 用户取消返回 null（调用方应静默处理，不要弹错误）。
  /// 原生启动失败或会话出错抛 [PlatformException]。
  static Future<String?> authenticate({
    required String url,
    required String callbackScheme,
  }) async {
    if (!supported) return null;
    return _channel.invokeMethod<String>('authenticate', {
      'url': url,
      'callbackScheme': callbackScheme,
    });
  }
}
