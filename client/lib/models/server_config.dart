import 'singbox_premium.dart';

class ServerConfig {
  final String  id;
  final String  displayName;
  final String  flagEmoji;
  final String  location;
  final String  endpoint;
  /// Hostname for wstunnel TLS relay connections.
  /// Always a domain name (never a raw IP), derived from the server's api_url
  /// by the portal. Falls back to [endpoint] if the portal doesn't provide it.
  final String  relayHost;
  final int     port;
  final String  wgConf;
  /// HMAC-SHA256 secret used for server-side port hopping.
  /// Null means port hopping is disabled for this server (use [port] directly).
  final String? portSecret;
  /// 优质节点的 sing-box 凭证与协议参数。为空表示该节点尚未开通 sing-box，
  /// 本客户端（纯 sing-box）无法连接它。
  /// 见 docs/singbox-migration.md §8.1。
  final SingboxPremium? singbox;

  /// Cloudflare Tunnel WebSocket base URL, e.g. "wss://xxx.cfargotunnel.com".
  /// Used as tertiary relay if wstunnel on 443 fails.
  /// Null means Cloudflare relay is not configured for this server.
  final String? cfRelayUrl;

  // ── 负载信息（来自 portal，每分钟刷新）────────────────────────
  /// 当前活跃隧道数。
  int           activePeers;
  /// 容量上限（peer 数）。
  int           maxPeers;
  /// 负载百分比 0–100。
  int           loadPercent;
  /// online / degraded / offline。
  String        status;

  // ── 延迟：10 秒滚动平均 ───────────────────────────────────────
  // 每次 ping 把样本(毫秒,时间戳)压入；读取时丢弃 10 秒前的样本再求平均。
  final List<int> _latMs = [];
  final List<int> _latAt = [];

  /// 当前的 10 秒滚动平均延迟（毫秒）；无有效样本时为 null。
  int? latencyMs;

  /// 是否已经测量过（无论成功失败）。用于区分「测量中(转圈)」与「测量失败(超时)」，
  /// 避免失败节点永久转圈。
  bool latencyMeasured = false;

  /// 记录一次 ping 结果。[ms] 为 null 表示本次失败（仅清理过期样本，不计入）。
  void addLatencySample(int? ms) {
    latencyMeasured = true;
    final now = DateTime.now().millisecondsSinceEpoch;
    while (_latAt.isNotEmpty && now - _latAt.first > 10000) {
      _latAt.removeAt(0);
      _latMs.removeAt(0);
    }
    if (ms != null) { _latMs.add(ms); _latAt.add(now); }
    if (_latMs.isEmpty) { latencyMs = null; return; }
    latencyMs = (_latMs.reduce((a, b) => a + b) / _latMs.length).round();
  }

  ServerConfig({
    required this.id,
    this.singbox,
    required this.displayName,
    required this.flagEmoji,
    required this.location,
    required this.endpoint,
    String?  relayHost,
    required this.port,
    required this.wgConf,
    this.portSecret,
    this.cfRelayUrl,
    int? latencyMs,
    this.activePeers = 0,
    this.maxPeers    = 0,
    this.loadPercent = 0,
    this.status      = 'online',
  }) : relayHost = relayHost ?? endpoint,
       latencyMs = latencyMs;

  factory ServerConfig.fromJson(Map<String, dynamic> j) => ServerConfig(
    id:          j['id']           as String,
    displayName: j['display_name'] as String,
    flagEmoji:   j['flag_emoji']   as String? ?? '',
    location:    j['location']     as String? ?? '',
    endpoint:    j['endpoint']     as String,
    relayHost:   j['relay_host']   as String?,  // null → falls back to endpoint
    port:        j['port']         as int,
    wgConf:      j['wg_conf']      as String,
    portSecret:  j['port_secret']  as String?,
    cfRelayUrl:  j['cf_relay_url'] as String?,
    singbox:     SingboxPremium.fromJson(j['singbox'] as Map<String, dynamic>?),
    activePeers: (j['active_peers'] as num?)?.toInt() ?? 0,
    maxPeers:    (j['max_peers']    as num?)?.toInt() ?? 0,
    loadPercent: (j['load_percent'] as num?)?.toInt() ?? 0,
    status:      j['status'] as String? ?? 'online',
  );

  // ── 负载分档（五档色块）────────────────────────────────────────
  // 注意：**不**把 status==offline 当作繁忙——可用性由客户端实测可达性决定并单独
  // 以「离线」文字展示；否则后端过时的 offline 会让能连的节点误显示「繁忙」。

  /// 海外系数修正后的综合评分。`loadPercent` = portal collect-stats 写入的**加权健康分**
  /// （后端综合 CPU/内存/在线 + 境内扫描延迟/丢包，越大越忙）。海外用户延迟普遍更低、
  /// 同样后端繁忙度体感更轻，故海外 ×0.8 显示（国内 90 → 海外 72）。
  /// 仅影响**显示分档**，不影响选节点排序（同一用户对所有节点等比缩放，排序不变）。
  int effectiveLoad(bool overseas) =>
      (overseas ? (loadPercent * 0.8).round() : loadPercent).clamp(0, 100);

  /// 5 档忙闲：0 最闲(绿) · 1 · 2 · 3 · 4 最忙(红)。由 [effectiveLoad] 分档。
  /// 配色/文案见 server_list_screen 的 _loadColor5 / _loadLabel5。
  int loadTier5(bool overseas) {
    final v = effectiveLoad(overseas);
    if (v < 20) return 0;
    if (v < 40) return 1;
    if (v < 60) return 2;
    if (v < 80) return 3;
    return 4;
  }

  /// 公开节点（/api/servers）——仅用于未登录时展示列表，无 wg_conf/密钥。
  /// 连接前必须登录拉取真实配置。
  factory ServerConfig.fromPublicJson(Map<String, dynamic> j) => ServerConfig(
    id:          (j['id'] ?? '').toString(),
    displayName: (j['display_name'] ?? j['name'] ?? '') as String,
    flagEmoji:   j['flag_emoji'] as String? ?? '',
    location:    j['location']   as String? ?? '',
    endpoint:    (j['endpoint'] ?? '') as String,
    port:        (j['port'] as num?)?.toInt() ?? 51820,
    wgConf:      '',          // 占位：未登录无配置
    latencyMs:   (j['latency_ms'] as num?)?.toInt(),
    loadPercent: (j['load_percent'] as num?)?.toInt() ?? 0,
  );

  /// 是否为「仅展示」的公开节点（无可用配置，连接前需登录）。
  /// 纯 sing-box 节点 wg_conf 为空但有可用 singbox 块 → 可连，不算仅展示。
  bool get isDisplayOnly => wgConf.isEmpty && !(singbox?.usable ?? false);

  String get label => '$flagEmoji $displayName';

  // ── 信号/延迟展示处理 ─────────────────────────────────────────────
  // 用户回访反馈：原始 RTT 比体感偏大。按经验校正显示值（仅影响展示，不影响选路评分）：
  //   <100ms   → 原值
  //   100–200ms → 原值 / 2
  //   >200ms   → 原值 / 3
  /// 校正后用于展示的延迟（毫秒）；无样本时 null。
  int? get displayLatencyMs {
    final ms = latencyMs;
    if (ms == null) return null;
    if (ms < 100) return ms;
    if (ms <= 200) return (ms / 2).round();
    return (ms / 3).round();
  }

  /// 信号格数（基于校正后延迟）：4=满格 ·3 ·2 ·1 ·0=无样本。
  /// ≤100→4 · 100–200→3 · 200–300→2 · >300→1。
  int get signalBars {
    final ms = displayLatencyMs;
    if (ms == null) return 0;
    if (ms <= 100) return 4;
    if (ms <= 200) return 3;
    if (ms <= 300) return 2;
    return 1;
  }

  // ── 地理分组 ───────────────────────────────────────────────────────
  /// 由旗帜 emoji（两个区域指示符）解析出 ISO-3166 alpha-2 国家码（大写）。无法解析时 ''。
  String get isoCountry {
    final runes = flagEmoji.runes.toList();
    if (runes.length < 2) return '';
    const base = 0x1F1E6; // 区域指示符 'A'
    final a = runes[0] - base, b = runes[1] - base;
    if (a < 0 || a > 25 || b < 0 || b > 25) return '';
    return String.fromCharCode(65 + a) + String.fromCharCode(65 + b);
  }

  /// 国家所属大洲（用于分组）。未知归入「其他」。
  String get continent => _continentByIso[isoCountry] ?? 'OT';
}

// ISO alpha-2 → 大洲代码（AS 亚洲 / EU 欧洲 / NA 北美 / SA 南美 / OC 大洋洲 / AF 非洲 / OT 其他）。
// 覆盖与 free_country.dart 的 _kByIso 同步扩展；未列出的归 OT。
const Map<String, String> _continentByIso = {
  // 亚洲
  'CN': 'AS', 'HK': 'AS', 'TW': 'AS', 'MO': 'AS', 'JP': 'AS', 'KR': 'AS',
  'KP': 'AS', 'SG': 'AS', 'MY': 'AS', 'TH': 'AS', 'VN': 'AS', 'ID': 'AS',
  'PH': 'AS', 'MM': 'AS', 'KH': 'AS', 'LA': 'AS', 'BN': 'AS', 'TL': 'AS',
  'IN': 'AS', 'PK': 'AS', 'BD': 'AS', 'LK': 'AS', 'NP': 'AS', 'BT': 'AS',
  'MV': 'AS', 'AF': 'AS', 'MN': 'AS', 'KZ': 'AS', 'KG': 'AS', 'UZ': 'AS',
  'TJ': 'AS', 'TM': 'AS',
  // 中东
  'AE': 'AS', 'SA': 'AS', 'QA': 'AS', 'KW': 'AS', 'BH': 'AS', 'OM': 'AS',
  'JO': 'AS', 'LB': 'AS', 'IQ': 'AS', 'IR': 'AS', 'SY': 'AS', 'IL': 'AS',
  'PS': 'AS', 'YE': 'AS', 'TR': 'AS', 'CY': 'AS', 'GE': 'AS', 'AM': 'AS',
  'AZ': 'AS',
  // 欧洲
  'GB': 'EU', 'DE': 'EU', 'FR': 'EU', 'NL': 'EU', 'IT': 'EU', 'ES': 'EU',
  'PT': 'EU', 'SE': 'EU', 'CH': 'EU', 'PL': 'EU', 'FI': 'EU', 'NO': 'EU',
  'IE': 'EU', 'AT': 'EU', 'BE': 'EU', 'DK': 'EU', 'CZ': 'EU', 'SK': 'EU',
  'HU': 'EU', 'RO': 'EU', 'BG': 'EU', 'GR': 'EU', 'UA': 'EU', 'BY': 'EU',
  'MD': 'EU', 'RU': 'EU', 'EE': 'EU', 'LV': 'EU', 'LT': 'EU', 'SI': 'EU',
  'HR': 'EU', 'RS': 'EU', 'BA': 'EU', 'MK': 'EU', 'AL': 'EU', 'ME': 'EU',
  'IS': 'EU', 'LU': 'EU', 'MT': 'EU', 'LI': 'EU', 'MC': 'EU', 'AD': 'EU',
  'FO': 'EU', 'GI': 'EU', 'JE': 'EU', 'GG': 'EU', 'IM': 'EU', 'SM': 'EU',
  // 北美（含中美/加勒比）
  'US': 'NA', 'CA': 'NA', 'MX': 'NA', 'BZ': 'NA', 'GT': 'NA', 'SV': 'NA',
  'HN': 'NA', 'NI': 'NA', 'CR': 'NA', 'PA': 'NA', 'CU': 'NA', 'JM': 'NA',
  'HT': 'NA', 'DO': 'NA', 'PR': 'NA', 'BS': 'NA', 'TT': 'NA',
  // 南美
  'BR': 'SA', 'AR': 'SA', 'CL': 'SA', 'CO': 'SA', 'PE': 'SA', 'VE': 'SA',
  'EC': 'SA', 'BO': 'SA', 'PY': 'SA', 'UY': 'SA', 'GY': 'SA', 'SR': 'SA',
  // 非洲
  'ZA': 'AF', 'EG': 'AF', 'NG': 'AF', 'KE': 'AF', 'ET': 'AF', 'GH': 'AF',
  'TZ': 'AF', 'UG': 'AF', 'DZ': 'AF', 'MA': 'AF', 'TN': 'AF', 'LY': 'AF',
  'SD': 'AF', 'AO': 'AF', 'MZ': 'AF', 'ZW': 'AF', 'NA': 'AF', 'BW': 'AF',
  'MU': 'AF', 'CI': 'AF', 'SN': 'AF', 'CM': 'AF', 'CD': 'AF', 'ST': 'AF',
  // 大洋洲
  'AU': 'OC', 'NZ': 'OC', 'FJ': 'OC', 'PG': 'OC',
};

/// ISO alpha-2 → 大洲代码（免费节点等国家→大洲映射用；未识别 → 'OT'）。
String continentOfIso(String iso) => _continentByIso[iso] ?? 'OT';

/// 大洲展示名（中/英）与排序权重。
const Map<String, int> kContinentOrder = {
  'AS': 0, 'EU': 1, 'NA': 2, 'SA': 3, 'OC': 4, 'AF': 5, 'OT': 6,
};
String continentLabel(String code, bool isZh) {
  switch (code) {
    case 'AS': return isZh ? '亚洲' : 'Asia';
    case 'EU': return isZh ? '欧洲' : 'Europe';
    case 'NA': return isZh ? '北美洲' : 'North America';
    case 'SA': return isZh ? '南美洲' : 'South America';
    case 'OC': return isZh ? '大洋洲' : 'Oceania';
    case 'AF': return isZh ? '非洲' : 'Africa';
    default:   return isZh ? '其他' : 'Other';
  }
}

// ISO alpha-2 → 国家/地区展示名（中/英）。覆盖本服务网络可能出现的国家；
// 未收录时回退到 ISO 码本身。用于节点列表按国家分组的表头。
const Map<String, List<String>> _countryNames = {
  'CN': ['中国', 'China'], 'HK': ['中国香港', 'Hong Kong'], 'TW': ['中国台湾', 'Taiwan'],
  'MO': ['中国澳门', 'Macau'], 'JP': ['日本', 'Japan'], 'KR': ['韩国', 'South Korea'],
  'SG': ['新加坡', 'Singapore'], 'MY': ['马来西亚', 'Malaysia'], 'TH': ['泰国', 'Thailand'],
  'VN': ['越南', 'Vietnam'], 'ID': ['印度尼西亚', 'Indonesia'], 'PH': ['菲律宾', 'Philippines'],
  'IN': ['印度', 'India'], 'AE': ['阿联酋', 'UAE'], 'TR': ['土耳其', 'Türkiye'],
  'IL': ['以色列', 'Israel'], 'KZ': ['哈萨克斯坦', 'Kazakhstan'],
  'DE': ['德国', 'Germany'], 'FR': ['法国', 'France'], 'GB': ['英国', 'United Kingdom'],
  'NL': ['荷兰', 'Netherlands'], 'IT': ['意大利', 'Italy'], 'ES': ['西班牙', 'Spain'],
  'SE': ['瑞典', 'Sweden'], 'CH': ['瑞士', 'Switzerland'], 'PL': ['波兰', 'Poland'],
  'FI': ['芬兰', 'Finland'], 'NO': ['挪威', 'Norway'], 'IE': ['爱尔兰', 'Ireland'],
  'AT': ['奥地利', 'Austria'], 'BE': ['比利时', 'Belgium'], 'DK': ['丹麦', 'Denmark'],
  'RU': ['俄罗斯', 'Russia'], 'UA': ['乌克兰', 'Ukraine'], 'RO': ['罗马尼亚', 'Romania'],
  'CZ': ['捷克', 'Czechia'], 'PT': ['葡萄牙', 'Portugal'], 'GR': ['希腊', 'Greece'],
  'HU': ['匈牙利', 'Hungary'],
  'US': ['美国', 'United States'], 'CA': ['加拿大', 'Canada'], 'MX': ['墨西哥', 'Mexico'],
  'BR': ['巴西', 'Brazil'], 'AR': ['阿根廷', 'Argentina'], 'CL': ['智利', 'Chile'],
  'CO': ['哥伦比亚', 'Colombia'], 'PE': ['秘鲁', 'Peru'],
  'AU': ['澳大利亚', 'Australia'], 'NZ': ['新西兰', 'New Zealand'],
  'ZA': ['南非', 'South Africa'], 'EG': ['埃及', 'Egypt'], 'NG': ['尼日利亚', 'Nigeria'],
};
String countryLabel(String iso, bool isZh) {
  final n = _countryNames[iso];
  if (n == null) return iso.isEmpty ? (isZh ? '其他' : 'Other') : iso;
  return isZh ? n[0] : n[1];
}

// display_name 在 DB 里通常是中文（如「德国 法兰克福 01」）。非中文设备改用
// 英文的 location（如 Frankfurt）；location 为空时回退 display_name。
extension ServerConfigName on ServerConfig {
  String displayLabel(bool isZh) =>
      isZh ? displayName : (location.isNotEmpty ? location : displayName);
}

class DeviceInfo {
  final String             id;
  final String             label;
  final List<ServerConfig> servers;
  final int?               dailyQuotaBytes;   // null = unlimited (paid users)
  final int?               dailyQuotaSeconds; // 时间试用上限（秒）；null = 无限
  final int                dailyBytesUsed;
  final bool               isSuspended;

  DeviceInfo({
    required this.id,
    required this.label,
    required this.servers,
    this.dailyQuotaBytes,
    this.dailyQuotaSeconds,
    this.dailyBytesUsed = 0,
    this.isSuspended    = false,
  });

  factory DeviceInfo.fromJson(Map<String, dynamic> j) => DeviceInfo(
    id:                j['id']    as String,
    label:             j['label'] as String,
    dailyQuotaBytes:   j['daily_quota_bytes']   as int?,
    dailyQuotaSeconds: (j['daily_quota_seconds'] as num?)?.toInt(),
    dailyBytesUsed:    (j['daily_bytes_used'] as num?)?.toInt() ?? 0,
    isSuspended:       j['is_suspended'] as bool? ?? false,
    servers: (j['servers'] as List)
        .map((s) => ServerConfig.fromJson(s as Map<String, dynamic>))
        .toList(),
  );

  /// Remaining free quota (null = unlimited)
  int? get dailyBytesRemaining =>
      dailyQuotaBytes == null ? null : (dailyQuotaBytes! - dailyBytesUsed).clamp(0, dailyQuotaBytes!);

  /// Usage ratio 0.0–1.0 (null = unlimited)
  double? get usageRatio => dailyQuotaBytes == null
      ? null
      : (dailyBytesUsed / dailyQuotaBytes!).clamp(0.0, 1.0);
}
