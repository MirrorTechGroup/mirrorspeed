import 'dart:convert';
import 'package:crypto/crypto.dart';
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';
import 'package:yaml/yaml.dart';
import '../env.dart';
import '../models/free_node.dart';

/// 共享节点订阅：拉取(主/备 host 依次尝试)→ base64 解码 → 解析成 sing-box outbound。
///
/// 是 vpn/free-nodes/node_parser.py 的 Dart 移植。App 直连订阅服务，不经 Supabase
/// (避免 egress 成本)。地址走非标端口 HTTPS，证书须匹配域名。
class FreeNodeService {
  static final FreeNodeService instance = FreeNodeService._();
  FreeNodeService._();

  // ── 订阅源（单域名 + /cn//noncn/ 路径前缀，按裸 IP 归属地选择）──────────────
  // 境内走 /cn/（国内验证通过的列表），境外走 /noncn/（海外验证通过的列表）。
  // http 明文端口 10611 已在 network_security_config.xml 放行。
  //
  // 这些是**内置默认**：仅在服务端还没下发、或下发缺字段时用。线上换 URL/路径
  // 请改后端 app_config.free_sub（见 portal /api/mobile/configs），App 会随 configs
  // 响应拿到并缓存、无需发版。换成新 http 主机时其域名需在 Android 明文白名单内
  // （apex mirrorspeed.com 已含子域）或改用 https。
  // 裸 IP 优先：域名 freenodes.mirrorspeed.com 在云厂商被 ICP 备案拦截
  // （带域名 Host 访问返 403/302），裸 IP 直连正常。域名保留在末位，待备案通过
  // 后自动可用。线上轮换 IP 改后端 app_config.free_sub.hosts 即可，无需发版。
  static const List<String> _defHosts = [
    'https://sub.aioath.fans:8443',          // 新源（主）：境内外分区路径一致，https 免明文白名单
    'http://8.133.208.44:10611',             // ↓ 旧源（后备，主源故障时依次兜底）
    'http://106.52.220.196:10611',
    'http://freenodes.mirrorspeed.com:10611',
  ];
  static const String _defCnPrefix    = 'cn';
  static const String _defNonCnPrefix  = 'noncn';
  static const String _defTopFile     = 'clash_top50_geo.yaml';
  static const String _defAllFile     = 'subscribe.txt';

  // 服务端下发的订阅源配置缓存键（随 /api/mobile/configs 响应更新；非机密）。
  static const String _kRemoteCfgKey = 'free_sub_v1';

  /// 由 ApiService 在拿到 /configs 响应里的 free_sub 后调用，缓存到本地。
  /// 下次（含离线/未登录）拉取免费节点时据此构造 URL。坏值忽略。
  static Future<void> cacheRemoteConfig(dynamic freeSub) async {
    if (freeSub is! Map) return;
    try {
      (await SharedPreferences.getInstance())
          .setString(_kRemoteCfgKey, jsonEncode(freeSub));
    } catch (_) {/* 忽略：下次仍可用内置默认 */}
  }

  /// 读取缓存的服务端订阅源配置；无/坏 → null（调用方回退内置默认）。
  Future<Map<String, dynamic>?> _remoteCfg() async {
    try {
      final raw = (await SharedPreferences.getInstance()).getString(_kRemoteCfgKey);
      if (raw != null && raw.isNotEmpty) {
        final j = jsonDecode(raw);
        if (j is Map<String, dynamic>) return j;
      }
    } catch (_) {/* 回退默认 */}
    return null;
  }

  // 解析服务端配置（或内置默认）：主机列表 / 路径前缀 / 文件名。
  List<String> _cfgHosts(Map<String, dynamic>? c) {
    final h = (c?['hosts'] as List?)?.whereType<String>()
        .map((s) => s.trim()).where((s) => s.isNotEmpty).toList();
    return (h != null && h.isNotEmpty) ? h : _defHosts;
  }
  String _cfgStr(Map<String, dynamic>? c, String key, String def) {
    final v = c?[key];
    return (v is String && v.trim().isNotEmpty) ? v.trim() : def;
  }

  // 裸 IP 归属地判定结果缓存。null=未判定/无法识别。
  // 不能缓存一整个会话：用户出国/回国、或从国外热点漫游到国内接入点时，出口国家
  // 会变，沿用旧结论会让智能分流按错误的前提工作（实测：在国外判定过一次，漫游
  // 回国内后不重启 App，国内流量继续全部走隧道）。故加 TTL + 多处主动失效。
  bool? _egressIsCn;
  bool  _egressResolved = false;
  DateTime? _egressAt;
  static const Duration _egressTtl = Duration(minutes: 10);

  /// 最近一次出口判定 + 选源的可读报告（供「我的 → 错误信息」暗门排查"免费列表选错源"）。
  String? lastEgressReport;

  /// 判定「裸 IP」（未经本 App VPN 的真实出口）是否在中国境内。
  /// true=境内，false=境外，null=无法识别。
  ///
  /// 先问自家接口 `/api/geo`（与 App 其余请求同域，国内可达，国家码由边缘节点按
  /// 客户端 IP 注入），失败再退回 Cloudflare trace。
  /// 原先只用 Cloudflare —— 该域名在国内经常不可达，探测失败返回 null，而智能模式
  /// 对 null 的处理是「不分流」，于是退化成全局模式、国内流量也全进隧道。
  ///
  /// 只缓存成功结果；无法识别不缓存，下次可重试。调用方必须在**隧道未连接**时调用，
  /// 否则量到的是节点出口而不是本机出口（见 VpnProvider._applySmartRouting）。
  /// 公开：优质节点智能模式也据此决定是否用路由表分流。
  Future<bool?> egressInChina() async {
    if (_egressResolved &&
        _egressAt != null &&
        DateTime.now().difference(_egressAt!) < _egressTtl) {
      return _egressIsCn;
    }

    // 1) 自家接口（国内可达）
    for (final base in kApiBases) {
      try {
        final res = await http
            .get(Uri.parse('$base/api/geo'))
            .timeout(const Duration(seconds: 5));
        if (res.statusCode == 200) {
          final c = (jsonDecode(res.body) as Map)['country'];
          if (c is String && c.isNotEmpty) {
            _egressIsCn = (c == 'CN');
            _egressResolved = true;
            _egressAt = DateTime.now();
            lastEgressReport = 'api/geo=$c @ $base → ${_egressIsCn! ? '境内' : '境外'}';
            return _egressIsCn;
          }
          lastEgressReport = 'api/geo=200 但 country 空 @ $base';
        } else {
          lastEgressReport = 'api/geo=HTTP ${res.statusCode} @ $base';
        }
      } catch (e) {
        lastEgressReport = 'api/geo 异常 @ $base: $e';
      }
    }

    // 2) 退回 Cloudflare trace
    try {
      final res = await http
          .get(Uri.parse('https://www.cloudflare.com/cdn-cgi/trace'))
          .timeout(const Duration(seconds: 6));
      if (res.statusCode == 200) {
        final loc = RegExp(r'loc=([A-Z]{2})').firstMatch(res.body)?.group(1);
        if (loc != null && loc.isNotEmpty) {
          _egressIsCn = (loc == 'CN');
          _egressResolved = true;
          _egressAt = DateTime.now();
          lastEgressReport = '${lastEgressReport ?? ''}; cf loc=$loc → ${_egressIsCn! ? '境内' : '境外'}';
          return _egressIsCn;
        }
      }
    } catch (e) { lastEgressReport = '${lastEgressReport ?? ''}; cf 异常: $e'; }
    lastEgressReport = '${lastEgressReport ?? ''}; 均未识别→无法识别(退国内/兜底源)';
    return null;   // 无法识别：按需求退回国内/兜底源
  }

  /// 清掉出口判定缓存。在隧道断开、以及 App 从后台恢复时调用：
  /// 前者因为连接期间量到的是节点所在国，后者因为用户可能已经换网或跨境漫游。
  void resetEgressCache() {
    _egressIsCn = null;
    _egressResolved = false;
    _egressAt = null;
  }

  /// 订阅路径：境内用 cn_prefix，境外用 noncn_prefix；[top]=true 取精选清单，否则整份订阅。
  String _subPath(Map<String, dynamic>? c, bool cn, bool top) {
    final prefix = cn ? _cfgStr(c, 'cn_prefix', _defCnPrefix)
                      : _cfgStr(c, 'noncn_prefix', _defNonCnPrefix);
    final file = top ? _cfgStr(c, 'top_file', _defTopFile)
                     : _cfgStr(c, 'all_file', _defAllFile);
    return '/$prefix/$file';
  }

  /// 依次尝试各 host（同一路径），返回首个非空响应体；全失败返回 null。
  Future<String?> _download(List<String> hosts, String path) async {
    for (final host in hosts) {
      try {
        final res = await http
            .get(Uri.parse('$host$path'), headers: {'User-Agent': 'MirrorSpeed'})
            .timeout(const Duration(seconds: 12));
        if (res.statusCode == 200 && res.bodyBytes.isNotEmpty) {
          // 显式 UTF-8 解码：http 默认 latin1，会把 emoji/中文变乱码。
          final body = utf8.decode(res.bodyBytes, allowMalformed: true);
          if (body.trim().isNotEmpty) return body;
        }
      } catch (_) {/* 试下一个 host */}
    }
    return null;
  }

  /// 拉取并解析节点。[top]=true 取精选清单。
  /// 按裸 IP 归属地选择订阅源：境内 → 国内源；境外 → 土耳其源（失败再兜底回国内源）；
  /// 无法识别 → 国内/兜底源。全部失败返回空列表。
  Future<List<FreeNode>> fetch({bool top = false}) async {
    final inCn = await egressInChina();
    final useCn = inCn != false;   // 境内 or 无法识别 → /cn/；境外 → /noncn/
    final cfg = await _remoteCfg();   // 服务端下发（无则内置默认）
    final hosts = _cfgHosts(cfg);
    lastEgressReport = '${lastEgressReport ?? ''} → 源=${useCn ? 'CN(国内验证)' : 'Non-CN(海外验证)'}'
        '${cfg != null ? ' [远端配置]' : ''}';
    // 首选对应分区；万一拿不到，兜底换另一分区再试，保证总能出点。
    final body = await _download(hosts, _subPath(cfg, useCn, top))
              ?? await _download(hosts, _subPath(cfg, !useCn, top));
    if (body == null) return [];
    return _parseAny(body);
  }

  /// 按内容嗅探：Clash YAML(以 proxies: 开头) → parseClashYaml；否则当 base64/明文订阅。
  static List<FreeNode> _parseAny(String body) {
    final t = body.trimLeft();
    if (t.startsWith('proxies:') || t.contains('\nproxies:')) {
      return parseClashYaml(body);
    }
    return parseSubscription(body);
  }

  /// 诊断：判定归属地后逐个 host 尝试并返回可读报告（测试用）。
  Future<List<String>> diagnose({bool top = false}) async {
    final inCn = await egressInChina();
    final region = inCn == null ? '无法识别' : (inCn ? '境内' : '境外');
    final useCn = inCn != false;
    final cfg = await _remoteCfg();
    final hosts = _cfgHosts(cfg);
    final path = _subPath(cfg, useCn, top);
    final out = <String>['裸IP归属=$region → 源=${useCn ? 'CN' : 'Non-CN'}'
        '${cfg != null ? ' [远端配置]' : ' [内置默认]'}'];
    for (final host in hosts) {
      final url = '$host$path';
      try {
        final sw = Stopwatch()..start();
        final res = await http
            .get(Uri.parse(url), headers: {'User-Agent': 'MirrorSpeed'})
            .timeout(const Duration(seconds: 12));
        sw.stop();
        final bytes = res.bodyBytes.length;
        if (res.statusCode == 200 && res.bodyBytes.isNotEmpty) {
          final n = _parseAny(utf8.decode(res.bodyBytes, allowMalformed: true)).length;
          out.add('$host → 200, ${bytes}B, ${sw.elapsedMilliseconds}ms, 解析 $n 个');
        } else {
          out.add('$host → HTTP ${res.statusCode}, ${bytes}B (非200或空)');
        }
      } catch (e) {
        out.add('$host → 异常: $e');
      }
    }
    return out;
  }

  // ── 解析 ──────────────────────────────────────────────────────────────────

  /// 整份订阅(base64 或明文多行)→ 去重后的节点列表。
  static List<FreeNode> parseSubscription(String text) {
    var s = text.trim();
    // 尝试整体 base64 解码;失败则当明文
    final decoded = _tryB64(s);
    if (decoded != null && decoded.contains('://')) s = decoded;

    final out = <FreeNode>[];
    final seen = <String>{};
    for (var line in const LineSplitter().convert(s)) {
      line = line.trim();
      if (!line.contains('://')) continue;
      final n = parseUri(line);
      if (n != null && seen.add(n.fingerprint)) out.add(n);
    }
    return out;
  }

  static FreeNode? parseUri(String uri) {
    uri = uri.trim();
    final i = uri.indexOf('://');
    if (i < 0) return null;
    final scheme = uri.substring(0, i).toLowerCase();
    try {
      switch (scheme) {
        case 'vless':      return _vless(uri);
        case 'trojan':     return _trojan(uri);
        case 'ss':         return _ss(uri);
        case 'vmess':      return _vmess(uri);
        case 'hysteria2':
        case 'hy2':        return _hysteria2(uri);
        case 'anytls':     return _anytls(uri);
      }
    } catch (_) {
      return null;
    }
    return null;
  }

  // ── helpers ─────────────────────────────────────────────────────────────
  static String? _tryB64(String s) {
    try {
      var t = s.replaceAll('-', '+').replaceAll('_', '/').replaceAll(RegExp(r'\s'), '');
      t = t.padRight(t.length + ((4 - t.length % 4) % 4), '=');
      return utf8.decode(base64.decode(t), allowMalformed: true);
    } catch (_) {
      return null;
    }
  }

  static String _fp(String protocol, String server, int port, String secret) =>
      sha1.convert(utf8.encode('$protocol|$server|$port|$secret')).toString();

  static String _name(String frag, String def) {
    if (frag.isEmpty) return def;
    try { return Uri.decodeComponent(frag); } catch (_) { return def; }
  }

  /// 拆 userinfo@host:port?query#frag → (userinfo, host, port, query, frag)
  static _Parts _common(String uri) {
    var rest = uri.substring(uri.indexOf('://') + 3);
    final hashIdx = rest.indexOf('#');
    final frag = hashIdx >= 0 ? rest.substring(hashIdx + 1) : '';
    if (hashIdx >= 0) rest = rest.substring(0, hashIdx);
    final qIdx = rest.indexOf('?');
    final query = qIdx >= 0 ? rest.substring(qIdx + 1) : '';
    final main = qIdx >= 0 ? rest.substring(0, qIdx) : rest;
    final at = main.lastIndexOf('@');
    final userinfo = at >= 0 ? main.substring(0, at) : '';
    final hostport = at >= 0 ? main.substring(at + 1) : main;
    final colon = hostport.lastIndexOf(':');
    final host = hostport.substring(0, colon);
    final port = int.parse(hostport.substring(colon + 1));
    return _Parts(userinfo, host, port, Uri.splitQueryString(query), frag);
  }

  static Map<String, dynamic>? _transport(Map<String, String> q) {
    final net = q['type'] ?? '';
    if (net == 'ws' || net == 'httpupgrade') {
      final t = <String, dynamic>{'type': 'ws', 'path': q['path'] ?? '/'};
      final host = q['host'] ?? '';
      if (host.isNotEmpty) t['headers'] = {'Host': host};
      return t;
    }
    if (net == 'grpc') return {'type': 'grpc', 'service_name': q['serviceName'] ?? ''};
    return null;
  }

  static Map<String, dynamic> _tls(Map<String, String> q, [String defaultSni = '']) {
    final sec = q['security'] ?? '';
    final sni = q['sni'] ?? q['peer'] ?? defaultSni;
    final tls = <String, dynamic>{'enabled': true};
    if (sni.isNotEmpty) tls['server_name'] = sni;
    final fp = q['fp'] ?? '';
    if (fp.isNotEmpty) tls['utls'] = {'enabled': true, 'fingerprint': fp};
    if (sec == 'reality') {
      tls['reality'] = {
        'enabled': true,
        'public_key': q['pbk'] ?? '',
        'short_id': q['sid'] ?? '',
      };
    }
    if (q['allowInsecure'] == '1' || q['allowInsecure'] == 'true') tls['insecure'] = true;
    return tls;
  }

  static FreeNode _vless(String uri) {
    final p = _common(uri);
    final ob = <String, dynamic>{
      'type': 'vless', 'tag': 'proxy',
      'server': p.host, 'server_port': p.port, 'uuid': p.userinfo,
    };
    final flow = p.q['flow'] ?? '';
    if (flow.isNotEmpty) ob['flow'] = flow;
    final sec = p.q['security'] ?? '';
    if (sec == 'tls' || sec == 'reality' || sec == 'xtls') ob['tls'] = _tls(p.q);
    final tr = _transport(p.q);
    if (tr != null) ob['transport'] = tr;
    return FreeNode(fingerprint: _fp('vless', p.host, p.port, p.userinfo), protocol: 'vless',
        name: _name(p.frag, 'vless'), server: p.host, port: p.port, outbound: ob);
  }

  static FreeNode _trojan(String uri) {
    final p = _common(uri);
    final ob = <String, dynamic>{
      'type': 'trojan', 'tag': 'proxy',
      'server': p.host, 'server_port': p.port,
      'password': Uri.decodeComponent(p.userinfo), 'tls': _tls(p.q),
    };
    final tr = _transport(p.q);
    if (tr != null) ob['transport'] = tr;
    return FreeNode(fingerprint: _fp('trojan', p.host, p.port, p.userinfo), protocol: 'trojan',
        name: _name(p.frag, 'trojan'), server: p.host, port: p.port, outbound: ob);
  }

  static FreeNode _ss(String uri) {
    var rest = uri.substring(uri.indexOf('://') + 3);
    final hashIdx = rest.indexOf('#');
    final frag = hashIdx >= 0 ? rest.substring(hashIdx + 1) : '';
    if (hashIdx >= 0) rest = rest.substring(0, hashIdx);
    final main = rest.split('?').first;
    String method, password, host; int port;
    if (main.contains('@')) {
      final at = main.lastIndexOf('@');
      final ui = main.substring(0, at);
      final dec = _tryB64(ui) ?? Uri.decodeComponent(ui);
      final ci = dec.indexOf(':');
      method = dec.substring(0, ci); password = dec.substring(ci + 1);
      final hp = main.substring(at + 1); final c = hp.lastIndexOf(':');
      host = hp.substring(0, c); port = int.parse(hp.substring(c + 1));
    } else {
      final dec = _tryB64(main)!;
      final at = dec.lastIndexOf('@');
      final cred = dec.substring(0, at); final hp = dec.substring(at + 1);
      final ci = cred.indexOf(':');
      method = cred.substring(0, ci); password = cred.substring(ci + 1);
      final c = hp.lastIndexOf(':'); host = hp.substring(0, c); port = int.parse(hp.substring(c + 1));
    }
    final ob = <String, dynamic>{
      'type': 'shadowsocks', 'tag': 'proxy',
      'server': host, 'server_port': port, 'method': method, 'password': password,
    };
    return FreeNode(fingerprint: _fp('ss', host, port, password), protocol: 'ss',
        name: _name(frag, 'ss'), server: host, port: port, outbound: ob);
  }

  static FreeNode _vmess(String uri) {
    final raw = uri.substring(uri.indexOf('://') + 3);
    final cfg = jsonDecode(_tryB64(raw)!) as Map<String, dynamic>;
    final host = cfg['add'].toString();
    final port = int.parse(cfg['port'].toString());
    final uuid = cfg['id'].toString();
    final ob = <String, dynamic>{
      'type': 'vmess', 'tag': 'proxy',
      'server': host, 'server_port': port, 'uuid': uuid,
      'security': cfg['scy'] ?? 'auto',
      'alter_id': int.tryParse('${cfg['aid'] ?? 0}') ?? 0,
    };
    if (cfg['tls'] == 'tls') {
      ob['tls'] = {'enabled': true, 'server_name': cfg['sni'] ?? cfg['host'] ?? host};
    }
    final net = cfg['net'] ?? 'tcp';
    if (net == 'ws') {
      final t = <String, dynamic>{'type': 'ws', 'path': cfg['path'] ?? '/'};
      if ((cfg['host'] ?? '').toString().isNotEmpty) t['headers'] = {'Host': cfg['host']};
      ob['transport'] = t;
    } else if (net == 'grpc') {
      ob['transport'] = {'type': 'grpc', 'service_name': cfg['path'] ?? ''};
    }
    return FreeNode(fingerprint: _fp('vmess', host, port, uuid), protocol: 'vmess',
        name: _name('${cfg['ps'] ?? ''}', 'vmess'), server: host, port: port, outbound: ob);
  }

  static FreeNode _hysteria2(String uri) {
    final p = _common(uri);
    final ob = <String, dynamic>{
      'type': 'hysteria2', 'tag': 'proxy',
      'server': p.host, 'server_port': p.port,
      'password': Uri.decodeComponent(p.userinfo), 'tls': _tls(p.q),
    };
    return FreeNode(fingerprint: _fp('hysteria2', p.host, p.port, p.userinfo), protocol: 'hysteria2',
        name: _name(p.frag, 'hysteria2'), server: p.host, port: p.port, outbound: ob);
  }

  // ── Clash YAML(精选清单 clash_top50.yaml)────────────────────────────────
  /// 解析 Clash 配置的 proxies 列表 → sing-box outbound。支持 ss/vmess/vless/trojan/
  /// hysteria2；含 tls/reality/utls 与 ws/grpc transport。不支持的类型跳过。
  static List<FreeNode> parseClashYaml(String text) {
    // 快路径：整体解析(先把 name: 值安全加引号，避免个别未加引号的特殊字符名把整份
    // 文档解析搞挂)。
    final out = <FreeNode>[];
    final seen = <String>{};
    try {
      final doc = loadYaml(_quoteNames(text));
      final proxies = (doc is Map) ? doc['proxies'] : null;
      if (proxies is List) {
        for (final p in proxies) {
          if (p is! Map) continue;
          final n = _fromClash(_deepMap(p));
          if (n != null && seen.add(n.fingerprint)) out.add(n);
        }
      }
    } catch (_) { /* 落到宽松逐项解析 */ }
    if (out.isNotEmpty) return out;
    // 兜底：逐个节点独立解析，坏节点只丢自己。
    return _parseClashLenient(text);
  }

  /// 把每行 `name: xxx` 的值强制单引号包裹(已带引号则跳过)，防止 emoji/特殊字符
  /// 未加引号导致 YAML 解析失败。
  static String _quoteNames(String text) {
    final re = RegExp(r'^(\s*(?:-\s+)?name:\s*)(\S.*?)\s*$');
    return text.split('\n').map((line) {
      final m = re.firstMatch(line);
      if (m == null) return line;
      final v = m.group(2)!;
      if ((v.startsWith("'") && v.endsWith("'")) ||
          (v.startsWith('"') && v.endsWith('"'))) return line;
      return "${m.group(1)}'${v.replaceAll("'", "''")}'";
    }).join('\n');
  }

  /// 宽松解析：抽出 proxies 块，按 `- ` 边界切成单个节点，逐个 loadYaml，坏的跳过。
  static List<FreeNode> _parseClashLenient(String text) {
    final out = <FreeNode>[];
    final seen = <String>{};
    final lines = text.split('\n');
    var i = 0;
    while (i < lines.length && lines[i].trimRight() != 'proxies:') i++;
    i++;
    final buf = <String>[];
    void flush() {
      if (buf.isEmpty) return;
      try {
        final y = loadYaml(_quoteNames(buf.join('\n')));
        if (y is Map) {
          final n = _fromClash(_deepMap(y));
          if (n != null && seen.add(n.fingerprint)) out.add(n);
        }
      } catch (_) {}
      buf.clear();
    }
    for (; i < lines.length; i++) {
      final line = lines[i];
      // 下一个顶层键(proxy-groups:/rules: 等)→ proxies 块结束
      if (line.isNotEmpty && !line.startsWith(' ') && !line.startsWith('-')) break;
      if (line.startsWith('- ')) { flush(); buf.add(line.substring(2)); }
      else if (line.startsWith('  ')) buf.add(line.substring(2));
      else if (line.trim().isEmpty) buf.add('');
    }
    flush();
    return out;
  }

  /// YamlMap/YamlList → 普通 Dart Map/List(可 jsonEncode)。
  static dynamic _deep(dynamic v) {
    if (v is Map) return {for (final e in v.entries) e.key.toString(): _deep(e.value)};
    if (v is List) return v.map(_deep).toList();
    return v;
  }
  static Map<String, dynamic> _deepMap(Map m) => Map<String, dynamic>.from(_deep(m) as Map);

  static FreeNode? _fromClash(Map<String, dynamic> m) {
    final type = (m['type'] ?? '').toString().toLowerCase();
    final server = (m['server'] ?? '').toString();
    final port = int.tryParse('${m['port']}') ?? 0;
    if (server.isEmpty || port == 0) return null;
    final name = (m['name'] ?? type).toString();
    Map<String, dynamic>? ob;
    switch (type) {
      case 'ss':
      case 'shadowsocks':
        ob = {
          'type': 'shadowsocks', 'tag': 'proxy', 'server': server, 'server_port': port,
          'method': (m['cipher'] ?? '').toString(), 'password': (m['password'] ?? '').toString(),
        };
        break;
      case 'vmess':
        ob = {
          'type': 'vmess', 'tag': 'proxy', 'server': server, 'server_port': port,
          'uuid': (m['uuid'] ?? '').toString(),
          'security': (m['cipher'] ?? 'auto').toString(),
          'alter_id': int.tryParse('${m['alterId'] ?? 0}') ?? 0,
        };
        _clashTls(ob, m);
        _clashTransport(ob, m);
        break;
      case 'vless':
        ob = {
          'type': 'vless', 'tag': 'proxy', 'server': server, 'server_port': port,
          'uuid': (m['uuid'] ?? '').toString(),
        };
        final flow = (m['flow'] ?? '').toString();
        if (flow.isNotEmpty) ob['flow'] = flow;
        _clashTls(ob, m);
        _clashTransport(ob, m);
        break;
      case 'trojan':
        ob = {
          'type': 'trojan', 'tag': 'proxy', 'server': server, 'server_port': port,
          'password': (m['password'] ?? '').toString(),
        };
        _clashTls(ob, m, forceTls: true);
        _clashTransport(ob, m);
        break;
      case 'hysteria2':
      case 'hy2':
        ob = {
          'type': 'hysteria2', 'tag': 'proxy', 'server': server, 'server_port': port,
          'password': (m['password'] ?? '').toString(),
        };
        _clashTls(ob, m, forceTls: true);
        break;
      default:
        return null; // 不支持的协议(如 ssr/tuic/wireguard)跳过
    }
    final secret = (m['uuid'] ?? m['password'] ?? '').toString();
    return FreeNode(
      fingerprint: _fp(type, server, port, secret), protocol: type,
      name: name, server: server, port: port, outbound: ob,
    );
  }

  static void _clashTls(Map<String, dynamic> ob, Map<String, dynamic> m, {bool forceTls = false}) {
    final reality = m['reality-opts'];
    final on = forceTls || m['tls'] == true || m['tls'] == 'true' || reality is Map;
    if (!on) return;
    final tls = <String, dynamic>{'enabled': true};
    final sni = (m['servername'] ?? m['sni'] ?? '').toString();
    if (sni.isNotEmpty) tls['server_name'] = sni;
    final fp = (m['client-fingerprint'] ?? '').toString();
    if (fp.isNotEmpty) tls['utls'] = {'enabled': true, 'fingerprint': fp};
    if (reality is Map) {
      tls['reality'] = {
        'enabled': true,
        'public_key': (reality['public-key'] ?? '').toString(),
        'short_id': (reality['short-id'] ?? '').toString(),
      };
    }
    if (m['skip-cert-verify'] == true) tls['insecure'] = true;
    ob['tls'] = tls;
  }

  static void _clashTransport(Map<String, dynamic> ob, Map<String, dynamic> m) {
    final net = (m['network'] ?? '').toString();
    if (net == 'ws') {
      final t = <String, dynamic>{'type': 'ws', 'path': '/'};
      final w = m['ws-opts'];
      if (w is Map) {
        if (w['path'] != null) t['path'] = w['path'].toString();
        final h = w['headers'];
        if (h is Map && h['Host'] != null) t['headers'] = {'Host': h['Host'].toString()};
      }
      ob['transport'] = t;
    } else if (net == 'grpc') {
      final g = m['grpc-opts'];
      final sn = (g is Map ? (g['grpc-service-name'] ?? '') : '').toString();
      ob['transport'] = {'type': 'grpc', 'service_name': sn};
    }
  }

  static FreeNode _anytls(String uri) {
    final p = _common(uri);
    final ob = <String, dynamic>{
      'type': 'anytls', 'tag': 'proxy',
      'server': p.host, 'server_port': p.port,
      'password': Uri.decodeComponent(p.userinfo), 'tls': _tls(p.q),
    };
    return FreeNode(fingerprint: _fp('anytls', p.host, p.port, p.userinfo), protocol: 'anytls',
        name: _name(p.frag, 'anytls'), server: p.host, port: p.port, outbound: ob);
  }
}

class _Parts {
  final String userinfo, host, frag;
  final int port;
  final Map<String, String> q;
  _Parts(this.userinfo, this.host, this.port, this.q, this.frag);
}
