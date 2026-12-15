import 'package:shared_preferences/shared_preferences.dart';

/// 「加速优化」本地开关组（设置页分区）。每项独立、默认开（= 允许服务端下发时生效）；
/// 关掉即**本地强制禁用**该项，无视服务端下发——这是用户/你手里的逃生舱与灰度回退闸。
/// 新增优化项（如竞速拨号）往这里加一个 key + 一对 get/set 即可。
class AccelStore {
  AccelStore._();

  static const _kMux    = 'accel_mux';     // reality 连接多路复用 (smux/yamux/h2mux)
  static const _kBrutal = 'accel_brutal';  // Brutal 固定速率拥塞控制 (抗 GFW 丢包)

  static Future<bool> _get(String k) async {
    try {
      return (await SharedPreferences.getInstance()).getBool(k) ?? true; // 缺省开
    } catch (_) {
      return true;
    }
  }

  static Future<void> _set(String k, bool v) async {
    try {
      await (await SharedPreferences.getInstance()).setBool(k, v);
    } catch (_) {/* ignore */}
  }

  static Future<bool> mux()    => _get(_kMux);
  static Future<bool> brutal() => _get(_kBrutal);
  static Future<void> setMux(bool v)    => _set(_kMux, v);
  static Future<void> setBrutal(bool v) => _set(_kBrutal, v);
}
