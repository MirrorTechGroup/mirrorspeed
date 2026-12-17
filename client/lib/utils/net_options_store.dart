import 'package:shared_preferences/shared_preferences.dart';

/// 「网络」高级开关组（设置页分区）。与 [AccelStore] 不同：这些都**默认关（opt-in）**，
/// 开启才改变 DNS 走向 / tun 行为。保持默认关 = 老用户行为完全不变，逐个自行开启。
/// 改动需**重连**后生效（在下一次组装 sing-box 配置时读取）。
class NetOptionsStore {
  NetOptionsStore._();

  static const _kFakeip     = 'net_fakeip';         // fakeip（DNS 返回假 IP，按域名路由，省真实 DNS 往返）
  static const _kSecureDns  = 'net_secure_dns';     // 安全 DNS（远端解析用 DoH 加密，而非 TCP 明文）
  static const _kDnsLeak    = 'net_dns_leak';       // 防 DNS 泄漏（所有查询经隧道，不走本地明文 DNS）
  static const _kKillSwitch = 'net_kill_switch';    // 增强断网保护（strict_route 严格路由，阻断逃逸流量）

  /// fakeip 假 IP 池大小（= 条目上限）。用户要求本地默认 1024（/22）。
  static const int fakeipPoolSize = 1024;

  static Future<bool> _get(String k) async {
    try {
      return (await SharedPreferences.getInstance()).getBool(k) ?? false; // 缺省关
    } catch (_) {
      return false;
    }
  }

  static Future<void> _set(String k, bool v) async {
    try {
      await (await SharedPreferences.getInstance()).setBool(k, v);
    } catch (_) {/* ignore */}
  }

  static Future<bool> fakeip()     => _get(_kFakeip);
  static Future<bool> secureDns()  => _get(_kSecureDns);
  static Future<bool> dnsLeak()    => _get(_kDnsLeak);
  static Future<bool> killSwitch() => _get(_kKillSwitch);

  static Future<void> setFakeip(bool v)     => _set(_kFakeip, v);
  static Future<void> setSecureDns(bool v)  => _set(_kSecureDns, v);
  static Future<void> setDnsLeak(bool v)    => _set(_kDnsLeak, v);
  static Future<void> setKillSwitch(bool v) => _set(_kKillSwitch, v);
}
