import 'dart:async';
import 'dart:convert';
import 'package:http/http.dart' as http;
import '../utils/tunnel_probe.dart';

/// 出口信息探测：连接后经隧道请求 ipwho.is，拿真实出口 IP / 地区 / 运营商，
/// 供首页 secl 行展示（设计稿：「IP 185.97.134.21 · 西班牙 马德里 · Telefónica」）。
/// 仅在已连接时调用 —— App 流量走隧道，探测到的就是节点出口。
class EgressInfo {
  final String ip;
  final String place;  // 城市/地区/国家（取最具体的一层）
  final String isp;
  const EgressInfo({required this.ip, required this.place, required this.isp});
}

class EgressProbe {
  EgressProbe._();
  static final EgressProbe instance = EgressProbe._();

  EgressInfo? _info;
  DateTime?   _at;
  bool        _inflight = false;
  static const _ttl = Duration(minutes: 5);

  EgressInfo? get cached =>
      (_at != null && DateTime.now().difference(_at!) < _ttl) ? _info : null;

  /// 探测出口信息。成功返回 EgressInfo，失败/超时返回 null。
  /// 5 分钟内缓存（隧道不切换节点时出口不变）。
  /// App 已排除出 tun——优先走 sing-box 本地 probe 入站(真隧道，国内也能探)；
  /// 不通再退回直连 ipwho.is（海外可用）。
  Future<EgressInfo?> probe({bool force = false}) async {
    if (!force) {
      final c = cached;
      if (c != null) return c;
    }
    if (_inflight) return _info;
    _inflight = true;
    try {
      // 隧道内：ip-api.com 免费档支持裸 http。
      final tr = await TunnelProbe.httpGet(
          'http://ip-api.com/json/?fields=status,country,regionName,city,isp,org,query',
          timeout: const Duration(seconds: 6));
      if (tr != null && tr.$1 == 200) {
        final j = jsonDecode(tr.$2) as Map<String, dynamic>;
        if (j['status'] == 'success') {
          final ip = (j['query'] ?? '') as String;
          if (ip.isNotEmpty) {
            _info = EgressInfo(
              ip: ip,
              place: [
                (j['city'] ?? '') as String,
                (j['regionName'] ?? '') as String,
                (j['country'] ?? '') as String,
              ].firstWhere((s) => s.isNotEmpty, orElse: () => ''),
              isp: ((j['isp'] ?? j['org']) ?? '') as String,
            );
            _at = DateTime.now();
            return _info;
          }
        }
      }
      // 直连兜底
      final res = await http
          .get(Uri.parse('https://ipwho.is/'))
          .timeout(const Duration(seconds: 6));
      if (res.statusCode != 200) return _info;
      final j = jsonDecode(utf8.decode(res.bodyBytes)) as Map<String, dynamic>;
      if (j['success'] == false) return _info;
      final ip = (j['ip'] ?? '') as String;
      if (ip.isEmpty) return _info;
      final conn = (j['connection'] as Map?)?.cast<String, dynamic>() ?? const {};
      final place = [
        (j['city'] ?? '') as String,
        (j['region'] ?? '') as String,
        (j['country'] ?? '') as String,
      ].firstWhere((s) => s.isNotEmpty, orElse: () => '');
      _info = EgressInfo(
        ip: ip,
        place: place,
        isp: (conn['isp'] ?? conn['org'] ?? '') as String,
      );
      _at = DateTime.now();
      return _info;
    } catch (_) {
      return _info;
    } finally {
      _inflight = false;
    }
  }

  /// 换节点/断开时调用，清掉缓存避免显示上一个出口的残留信息。
  void reset() { _info = null; _at = null; }
}
