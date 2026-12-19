import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:http/http.dart' as http;
import 'package:flutter/foundation.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import '../env.dart';
import '../utils/tunnel_probe.dart';
import '../models/server_config.dart';
import '../models/app_link.dart';
import 'free_node_service.dart';

class ApiService {
  static ApiService get instance => _instance;
  static final ApiService _instance = ApiService._();
  ApiService._() { _loadFrontsFromStore(); }

  // 优质节点配置（含 wg 私钥）本地缓存：存加密的 secure storage，不落明文。
  // 作用：冷启动先读缓存秒出节点列表；当 www.mirrorspeed.com（引导域名）被墙/超时
  // 导致刷新失败时，用户仍能看到并连接上次的优质节点，打破「要拉节点先连 VPN、
  // 要连 VPN 先拉节点」的死锁。
  final _secure = const FlutterSecureStorage();
  static const _kConfigCacheKey = 'cached_configs_body_v1';

  /// 券商等「必须显示境外」的域名默认列表——服务端 force_proxy_domains 未下发/离线时的兜底。
  /// 智能模式下这些域名被强制走代理，避免连到中国 IP 被 airlane-cn 的 ip_cidr 判直连而暴露国内。
  static const List<String> defaultForceProxyDomains = [
    // 老虎证券
    'tigerfintech.com', 'itigerup.net', 'itiger.com', 'laohu8.com',
    'tigersecurities.com', 'tigerbrokers.com', 'tigertrade.com',
    // 富途 / moomoo
    'futunn.com', 'futu5.com', 'moomoo.com', 'futuhk.com',
  ];

  String? get _token => Supabase.instance.client.auth.currentSession?.accessToken;

  Map<String, String> get _headers => {
    'Content-Type':  'application/json',
    if (_token != null) 'Authorization': 'Bearer $_token',
  };

  // ── 引导域名 failover ─────────────────────────────────────────
  // 主域名被墙（DNS 污染 / SNI 阻断 / 连接被重置）时自动切到兜底域名。
  // 只在【连接级失败】时换域名；收到任何 HTTP 响应（含 4xx/5xx）即认定该
  // 域名可达并记住，本会话后续请求优先用它（避免每次从头试）。
  String? _activeBase;
  static const Duration _kNetTimeout = Duration(seconds: 12);

  // ── 动态前置（入口发现机制）─────────────────────────────────────
  // 连上节点后【经隧道】从 /api/mobile/current-fronts 拉到的备用引导域名，持久化后
  // 插到静态 kApiBases 前面。关键：即便主/兜底域名在公网被 GFW 封，隧道一旦建立就能
  // 更新"回家路"——这是 App 必须提前内置、事后补不了的逻辑。见 project_censorship_resilience_plan。
  static const _kFrontsKey = 'dynamic_fronts_v1';
  List<String> _dynamicBases = const [];

  static bool _validFront(String u) =>
      u.startsWith('https://') && (Uri.tryParse(u)?.host.isNotEmpty ?? false);

  Future<void> _loadFrontsFromStore() async {
    try {
      final raw = await _secure.read(key: _kFrontsKey);
      if (raw == null || raw.isEmpty) return;
      _dynamicBases = (jsonDecode(raw) as List)
          .map((e) => e.toString()).where(_validFront).toList();
    } catch (_) {/* ignore：静态兜底仍在 */}
  }

  /// 连上节点后经隧道刷新动态前置清单；失败静默（静态 kApiBases 仍兜底）。
  /// 须在隧道已连通时调用。App 自身已排除出 tun，普通 http 走直连（被封域名
  /// 拉不到），所以逐个 base 走 sing-box 本地 probe 入站（真隧道数据面）；
  /// 隧道探测口不可用时退回直连 _get。
  Future<void> refreshFronts() async {
    String? body;
    for (final base in _bases) {
      final r = await TunnelProbe.httpGet('$base/api/mobile/current-fronts',
          headers: _headers, timeout: const Duration(seconds: 8));
      if (r != null) { body = r.$1 == 200 ? r.$2 : null; break; }
    }
    // probe 入站不在（老配置/引擎未起）→ 退回直连尽力一试。
    body ??= await () async {
      try {
        final res = await _get('/api/mobile/current-fronts');
        return res.statusCode == 200 ? res.body : null;
      } catch (_) { return null; }
    }();
    if (body == null) return;
    try {
      final j = jsonDecode(body) as Map<String, dynamic>;
      final fronts = ((j['fronts'] as List?) ?? const [])
          .map((e) => e.toString()).where(_validFront).toList();
      if (fronts.isEmpty) return;
      _dynamicBases = fronts;
      await _secure.write(key: _kFrontsKey, value: jsonEncode(fronts));
      if (kDebugMode) debugPrint('动态前置已更新: ${fronts.length} 个');
    } catch (_) {/* ignore：静态兜底仍在 */}
  }

  List<String> get _bases {
    final seen = <String>{};
    final out  = <String>[];
    if (_activeBase != null && seen.add(_activeBase!)) out.add(_activeBase!);
    for (final b in _dynamicBases) { if (seen.add(b)) out.add(b); }  // 动态前置优先于静态
    for (final b in kApiBases) { if (seen.add(b)) out.add(b); }
    return out;
  }

  Future<http.Response> _send(
      Future<http.Response> Function(String base) run) async {
    Object? lastErr;
    for (final base in _bases) {
      try {
        final res = await run(base).timeout(_kNetTimeout);
        _activeBase = base;               // 记住可达域名
        return res;
      } on TimeoutException catch (e)     { lastErr = e; }
        on SocketException catch (e)      { lastErr = e; }
        on HandshakeException catch (e)   { lastErr = e; }
        on http.ClientException catch (e) { lastErr = e; }  // 连接被重置等
      if (kDebugMode) debugPrint('引导域名 $base 连接失败，尝试下一个: $lastErr');
    }
    throw ApiException('无法连接服务器（已尝试全部线路）');
  }

  Future<http.Response> _get(String path) =>
      _send((base) => http.get(Uri.parse('$base$path'), headers: _headers));

  Future<http.Response> _post(String path, Object body) =>
      _send((base) => http.post(Uri.parse('$base$path'),
          headers: _headers, body: jsonEncode(body)));

  // ── 设备注册/获取 ────────────────────────────────────────────
  Future<Map<String, dynamic>> registerDevice({
    required String platform,
    required String deviceName,
    String? cachedDeviceId,          // UUID cached from previous registration
    String? fingerprint,             // 硬件指纹：区分同账号的不同终端
  }) async {
    final body = <String, dynamic>{
      'platform':    platform,
      'device_name': deviceName,
    };
    if (cachedDeviceId != null) body['device_id'] = cachedDeviceId;
    if (fingerprint != null)    body['fingerprint'] = fingerprint;

    final res = await _post('/api/mobile/device', body);
    if (res.statusCode == 200 || res.statusCode == 201) {
      return jsonDecode(res.body) as Map<String, dynamic>;
    }
    final err = jsonDecode(res.body) as Map<String, dynamic>;
    throw ApiException(
      err['error'] ?? '注册设备失败 (${res.statusCode})',
      code: err['code'] as String?,
      data: err,
    );
  }

  // ── 邀请信息 ─────────────────────────────────────────────────
  Future<Map<String, dynamic>> fetchReferralInfo() async {
    final res = await _get('/api/mobile/referral');
    if (res.statusCode != 200) {
      final err = jsonDecode(res.body);
      throw ApiException(err['error'] ?? '获取邀请信息失败 (${res.statusCode})');
    }
    return jsonDecode(res.body) as Map<String, dynamic>;
  }

  // ── 绑定邀请码 ────────────────────────────────────────────────
  Future<void> applyReferralCode(String code) async {
    final res = await _post('/api/mobile/referral', {'code': code});
    if (res.statusCode != 200) {
      final err = jsonDecode(res.body);
      throw ApiException(err['error'] ?? '绑定邀请码失败 (${res.statusCode})');
    }
  }

  // ── 拉取 WireGuard 配置 ──────────────────────────────────────
  Future<List<DeviceInfo>> fetchConfigs({ String? deviceId }) async {
    final qs = (deviceId != null && deviceId.isNotEmpty)
        ? '?device_id=${Uri.encodeQueryComponent(deviceId)}'
        : '';
    final res = await _get('/api/mobile/configs$qs');
    if (res.statusCode != 200) {
      final err = jsonDecode(res.body);
      throw ApiException(err['error'] ?? '获取配置失败 (${res.statusCode})');
    }
    final body    = jsonDecode(res.body) as Map<String, dynamic>;
    // 服务端下发的免费订阅源配置：无论是否有设备都缓存（免费用户常无 vpn_devices）。
    // 换 URL/路径只改后端 app_config.free_sub 即可，App 无需发版。
    if (body.containsKey('free_sub')) {
      await FreeNodeService.cacheRemoteConfig(body['free_sub']);
    }
    lastIsPaid = body['is_paid'] as bool?;
    final devices = body['devices'] as List;
    final parsed  = devices.map((d) => DeviceInfo.fromJson(d as Map<String, dynamic>)).toList();
    // 仅缓存「有设备配置」的成功响应；空列表不覆盖旧缓存（避免误清空可用节点）。
    if (devices.isNotEmpty) {
      try {
        await _secure.write(key: _kConfigCacheKey, value: res.body);
      } catch (e) {
        if (kDebugMode) debugPrint('缓存优质配置失败: $e');
      }
    }
    return parsed;
  }

  /// 最近一次 configs 响应里服务端明示的会员状态（null = 老版本服务端未下发）。
  /// fetchConfigs / loadCachedConfigs 都会更新——冷启动读缓存时同样可用。
  bool? lastIsPaid;

  /// 读取上次成功拉取的优质节点配置缓存（冷启动/网络不可用时使用）。
  /// 解析失败或无缓存时返回空列表，调用方据此回退到正常刷新流程。
  Future<List<DeviceInfo>> loadCachedConfigs() async {
    try {
      final raw = await _secure.read(key: _kConfigCacheKey);
      if (raw == null || raw.isEmpty) return [];
      final body    = jsonDecode(raw) as Map<String, dynamic>;
      lastIsPaid    = body['is_paid'] as bool?;
      final devices = body['devices'] as List;
      return devices
          .map((d) => DeviceInfo.fromJson(d as Map<String, dynamic>))
          .toList();
    } catch (e) {
      if (kDebugMode) debugPrint('读取优质配置缓存失败: $e');
      return [];
    }
  }

  /// 读取券商强制代理域名：优先用上次 configs 响应里下发的 force_proxy_domains
  /// （随 _kConfigCacheKey 一起缓存），没有或解析失败则回退内置默认。
  /// 构建 sing-box 配置时注入，使这些域名在智能模式下也强制走代理。
  Future<List<String>> loadForceProxyDomains() async {
    try {
      final raw = await _secure.read(key: _kConfigCacheKey);
      if (raw != null && raw.isNotEmpty) {
        final body = jsonDecode(raw) as Map<String, dynamic>;
        final list = (body['force_proxy_domains'] as List?)
            ?.whereType<String>()
            .map((s) => s.trim())
            .where((s) => s.isNotEmpty)
            .toList();
        if (list != null && list.isNotEmpty) return list;
      }
    } catch (_) {/* 回退默认 */}
    return defaultForceProxyDomains;
  }

  /// 登出时清除优质配置缓存（不保留上一账号的节点/私钥）。
  Future<void> clearCachedConfigs() async {
    lastIsPaid = null;
    try {
      await _secure.delete(key: _kConfigCacheKey);
    } catch (_) {/* ignore */}
  }

  // ── 按需建 peer（连接前 / 节点列表预热）──────────────────────
  // serverIds 为空 = 全部活跃节点（列表预热）；给定 = 仅这些（连接前单台）。
  // 失败不抛异常（尽力而为），返回是否至少成功一个。
  Future<bool> ensurePeer({ String? deviceId, List<String>? serverIds }) async {
    if (_token == null) return false;
    try {
      final res = await _post('/api/mobile/ensure-peer', {
        if (deviceId != null)  'device_id':  deviceId,
        if (serverIds != null) 'server_ids': serverIds,
        // 本客户端 100% 走 sing-box，不用 AWG → 让 portal 跳过 AWG /peers/ensure，
        // 避免每次连接白等存量节点那 ~8s 的 AWG 往返(见 ensure-peer 路由)。
        'singbox_only': true,
      });
      if (res.statusCode != 200) return false;
      final body = jsonDecode(res.body) as Map<String, dynamic>;
      return (body['ensured'] as int? ?? 0) > 0;
    } catch (_) {
      return false;
    }
  }

  // ── App Store 购买核验：后端校验苹果签名并开通会员 ──────────────
  Future<Map<String, dynamic>> verifyApplePurchase({
    String? transactionId,
    String? signedTransaction,
  }) async {
    final res = await _post('/api/iap/apple/verify', {
      if (transactionId != null)     'transactionId':     transactionId,
      if (signedTransaction != null) 'signedTransaction': signedTransaction,
    });
    final body = jsonDecode(res.body) as Map<String, dynamic>;
    if (res.statusCode != 200 || body['ok'] != true) {
      throw ApiException(body['error']?.toString() ?? '核验失败 (${res.statusCode})');
    }
    return body;
  }

  /// Google Play 购买核验：把 purchaseToken(+productId) 发给后端，后端经 Play
  /// Developer API 核验并开通会员。对称于 [verifyApplePurchase]。
  Future<Map<String, dynamic>> verifyGooglePurchase({
    required String purchaseToken,
    String? productId,
  }) async {
    final res = await _post('/api/iap/google/verify', {
      'purchaseToken': purchaseToken,
      if (productId != null) 'productId': productId,
    });
    final body = jsonDecode(res.body) as Map<String, dynamic>;
    if (res.statusCode != 200 || body['ok'] != true) {
      throw ApiException(body['error']?.toString() ?? '核验失败 (${res.statusCode})');
    }
    return body;
  }

  // ── 公开节点列表（无需登录，仅展示用，不含密钥/配置）#1 ────────────
  Future<List<ServerConfig>> fetchPublicServers() async {
    try {
      final res = await _get('/api/servers');
      if (res.statusCode != 200) return [];
      final body = jsonDecode(res.body) as Map<String, dynamic>;
      final list = (body['servers'] as List?) ?? [];
      return list
          .map((s) => ServerConfig.fromPublicJson(s as Map<String, dynamic>))
          .toList();
    } catch (_) {
      return [];
    }
  }

  // ── 节点质量(cms 自建,公开只读)─────────────────────────────────
  /// cms 控制机域名：节点忙闲分(load_percent)高频刷新专用通道。数据与官网
  /// /api/servers 同口径(本就公开)，走自建 Oracle,不占 Vercel/Supabase 额度。
  static const String _kCmsBase = 'https://cms.mirrorspeed.com';

  /// 拉各节点最新质量分 {serverId: loadPercent}。失败静默返回 null，调用方保留旧值。
  Future<Map<String, int>?> fetchNodeQuality() async {
    try {
      final res = await http.get(Uri.parse('$_kCmsBase/nodes'))
          .timeout(_kNetTimeout);
      if (res.statusCode != 200) return null;
      final j = jsonDecode(res.body) as Map<String, dynamic>;
      final out = <String, int>{};
      for (final n in (j['nodes'] as List?) ?? const []) {
        final id = n['id']?.toString();
        if (id == null || id.isEmpty) continue;
        out[id] = (n['load_percent'] as num?)?.toInt() ?? 0;
      }
      return out;
    } catch (_) {
      return null;
    }
  }

  // ── 删除账号（Apple Guideline 5.1.1(v)：支持注册就必须支持 App 内删除）──
  /// 永久删除当前账号。成功返回服务端响应，失败抛异常（调用方展示 message）。
  ///
  /// 服务端会先摘掉各节点上的 peer / sing-box 凭证，再删 auth 用户（级联清库）。
  /// 若存在无法自动取消的订阅会返回 502，此时账号**不会**被删除。
  Future<Map<String, dynamic>> deleteAccount() async {
    final res = await _send((base) => http.delete(
          Uri.parse('$base/api/account'), headers: _headers));
    final body = res.body.isEmpty
        ? <String, dynamic>{}
        : jsonDecode(res.body) as Map<String, dynamic>;
    if (res.statusCode != 200) {
      throw Exception(body['message'] ?? body['error'] ?? 'HTTP ${res.statusCode}');
    }
    return body;
  }

  // ── 最新版本（用于更新提示）#2 ────────────────────────────────────
  // 返回 {version, url}；失败返回 null。
  Future<Map<String, String?>?> fetchLatestVersion() async {
    try {
      final res = await _get('/api/releases/latest');
      if (res.statusCode != 200) return null;
      final b = jsonDecode(res.body) as Map<String, dynamic>;
      final v = b['version'] as String?;
      if (v == null) return null;
      return {
        'version':     v,
        'url':         'https://www.mirrorspeed.com/download',
        'min_version': b['min_version'] as String?,   // 低于此版本强制更新
      };
    } catch (_) {
      return null;
    }
  }

  // ── 全局通告（运营下发，公开）#2 ──────────────────────────────────
  // 返回 {id,title,body,level}；无通告返回 null。
  Future<Map<String, dynamic>?> fetchAnnouncement() async {
    try {
      final res = await _get('/api/announcement');
      if (res.statusCode != 200) return null;
      final b = jsonDecode(res.body) as Map<String, dynamic>;
      if (b['announcement'] == null) return null;
      return b['announcement'] as Map<String, dynamic>;
    } catch (_) {
      return null;
    }
  }

  // ── 「相关资源」外链（公开）#2 ────────────────────────────────────
  // 返回 AppLink 列表；失败/为空返回 null，由 AppLinksService 回落缓存/默认。
  Future<List<AppLink>?> fetchAppLinks() async {
    try {
      final res = await _get('/api/app/links.json');
      if (res.statusCode != 200) return null;
      final b = jsonDecode(res.body) as Map<String, dynamic>;
      final raw = b['links'] as List?;
      if (raw == null || raw.isEmpty) return null;
      return [
        for (final e in raw)
          AppLink.fromJson((e as Map).cast<String, dynamic>())
      ]..removeWhere((l) => l.url.isEmpty || l.label.isEmpty);
    } catch (_) {
      return null;
    }
  }
}

class ApiException implements Exception {
  final String message;
  final String? code;                 // 结构化错误码，如 'DEVICE_LIMIT'
  final Map<String, dynamic>? data;   // 附带字段，如 {max, is_paid}
  ApiException(this.message, {this.code, this.data});
  @override String toString() => message;
}
