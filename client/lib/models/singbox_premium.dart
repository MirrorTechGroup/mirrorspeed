/// 优质节点的 sing-box 凭证与协议参数（`/api/mobile/configs` 的 `singbox` 块）。
///
/// 此块为空表示该节点尚未开通 sing-box；本客户端已是纯 sing-box，无法连接这种节点
/// （服务端仍为老客户端保留 AWG，与本客户端无关）。
/// 三层协议对应「快速 / 强力 / 超级」，任一层缺失即该模式不可选 ——
/// 阶段 1 只会下发 hysteria2 与 reality，ws 留到阶段 2（见
/// docs/singbox-migration.md §8.1）。
///
/// 设计原则：**客户端不内置任何默认值**（端口、SNI、跳跃范围全部来自后端），
/// 后端改参数即时生效，不用发版 —— iOS 发版要过审核，这一点尤其重要。
class SingboxPremium {
  /// VLESS 认证用，reality 与 ws 共用。按设备下发。
  final String uuid;
  /// Hysteria2 认证用。按设备下发。
  final String hy2Password;

  final Hysteria2Params? hysteria2;   // 快速
  final RealityParams?   reality;     // 强力
  final WsParams?        ws;          // 超级（阶段 2）

  const SingboxPremium({
    required this.uuid,
    required this.hy2Password,
    this.hysteria2,
    this.reality,
    this.ws,
  });

  static SingboxPremium? fromJson(Map<String, dynamic>? j) {
    if (j == null) return null;
    final uuid = j['uuid'] as String?;
    final pwd  = j['hy2_password'] as String?;
    // 凭证缺失说明后端还没给这台设备发 —— 当作「未开通」处理，而不是半残运行。
    if (uuid == null || uuid.isEmpty) return null;
    return SingboxPremium(
      uuid: uuid,
      hy2Password: pwd ?? '',
      hysteria2: Hysteria2Params.fromJson(j['hysteria2'] as Map<String, dynamic>?),
      reality:   RealityParams.fromJson(j['reality']     as Map<String, dynamic>?),
      ws:        WsParams.fromJson(j['ws']               as Map<String, dynamic>?),
    );
  }

  /// 至少有一层可用，才谈得上用 sing-box 连这个节点。
  bool get usable => hysteria2 != null || reality != null || ws != null;
}

/// 快速层：Hysteria2(QUIC)。端口跳跃由 sing-box 原生完成，客户端只是透传范围。
class Hysteria2Params {
  final String  server;
  final int     port;        // 服务端实际监听端口
  final String? ports;       // 可空；跳跃范围，如 "30000-49999"
  final String? obfsPassword;
  // Hysteria2 原生带宽（= Brutal 式拥塞控制：按固定速率发包、无视丢包，专治 GFW 丢包限速）。
  // 服务端下发才启用，默认不设（走 BBR 自适应）。按 tier 下发（免费小、付费大）。见 [[project_gfw_sni_block_reality]]。
  final int? upMbps;
  final int? downMbps;

  const Hysteria2Params({required this.server, required this.port, this.ports, this.obfsPassword,
    this.upMbps, this.downMbps});

  static Hysteria2Params? fromJson(Map<String, dynamic>? j) {
    if (j == null) return null;
    final server = j['server'] as String?;
    final port   = (j['port'] as num?)?.toInt();
    if (server == null || server.isEmpty || port == null) return null;
    return Hysteria2Params(
      server: server,
      port: port,
      ports: (j['ports'] as String?)?.trim().isEmpty ?? true ? null : (j['ports'] as String).trim(),
      obfsPassword: j['obfs_password'] as String?,
      upMbps:   (j['up_mbps']   as num?)?.toInt(),
      downMbps: (j['down_mbps'] as num?)?.toInt(),
    );
  }

  /// [allowBrutal] = 本地「加速优化·Brutal」开关；关则不下发带宽(退回自适应 CC)。
  Map<String, dynamic> outbound(String password, {bool allowBrutal = true}) => {
    'type': 'hysteria2',
    'server': server,
    'server_port': port,
    // sing-box 的 server_ports 用冒号 "start:end"(后端可能发连字符 "start-end"，这里统一）。
    if (ports != null) 'server_ports': [ports!.replaceAll('-', ':')],
    'password': password,
    if (obfsPassword != null && obfsPassword!.isNotEmpty)
      'obfs': {'type': 'salamander', 'password': obfsPassword},
    // 带宽二者需同时 >0 才有意义（hysteria2 只在两侧都给时启用固定速率 CC）；本地开关可关。
    if (allowBrutal && upMbps != null && upMbps! > 0) 'up_mbps': upMbps,
    if (allowBrutal && downMbps != null && downMbps! > 0) 'down_mbps': downMbps,
    'tls': {'enabled': true, 'server_name': server, 'insecure': true},
  };
}

/// 连接多路复用（smux/yamux/h2mux）+ 可选 Brutal 拥塞控制。
/// 服务端下发 `multiplex` 块才启用，默认不启用（保持每连接独立 TCP，= 现状）。
/// 作用：① mux 把多条流复用进少量 TCP → 减少新建连接/握手指纹暴露与重连开销；
/// ② brutal 固定速率发包、无视丢包 → 专治 GFW 对标记 IP 的大比例丢包限速（见 [[project_gfw_sni_block_reality]]）。
/// ⚠️ 服务端入站必须对开相同 multiplex(+brutal) 才生效；brutal 估错速率会伤带宽，按 tier 下发并灰度。
class MuxParams {
  final String protocol;    // smux | yamux | h2mux
  final int    maxConnections;
  final int    minStreams;
  final bool   padding;
  final int?   brutalUpMbps;
  final int?   brutalDownMbps;

  const MuxParams({
    required this.protocol,
    this.maxConnections = 4,
    this.minStreams = 4,
    this.padding = false,
    this.brutalUpMbps,
    this.brutalDownMbps,
  });

  static MuxParams? fromJson(Map<String, dynamic>? j) {
    if (j == null) return null;
    // 显式 enabled:false → 不启用；protocol 缺失也当未启用。
    if (j['enabled'] == false) return null;
    final proto = (j['protocol'] as String?)?.trim();
    if (proto == null || proto.isEmpty) return null;
    return MuxParams(
      protocol: proto,
      maxConnections: (j['max_connections'] as num?)?.toInt() ?? 4,
      minStreams:     (j['min_streams']     as num?)?.toInt() ?? 4,
      padding:        j['padding'] as bool? ?? false,
      brutalUpMbps:   (j['brutal_up_mbps']   as num?)?.toInt(),
      brutalDownMbps: (j['brutal_down_mbps'] as num?)?.toInt(),
    );
  }

  /// [allowBrutal] = 本地「加速优化·Brutal」开关；关则只保留多路复用、去掉 brutal 子项。
  Map<String, dynamic> toOutbound({bool allowBrutal = true}) => {
    'enabled': true,
    'protocol': protocol,
    'max_connections': maxConnections,
    'min_streams': minStreams,
    'padding': padding,
    if (allowBrutal && brutalUpMbps != null && brutalUpMbps! > 0 &&
        brutalDownMbps != null && brutalDownMbps! > 0)
      'brutal': {'enabled': true, 'up_mbps': brutalUpMbps, 'down_mbps': brutalDownMbps},
  };
}

/// 强力层：VLESS + Reality（偷大站 TLS 握手，无需证书）。必须直连节点，不能经 CF。
class RealityParams {
  final String  server;
  final int     port;
  final String  publicKey;
  final String  shortId;
  final String  sni;
  final String? flow;
  final MuxParams? mux;   // 服务端下发 multiplex 块才启用，默认 null = 不复用

  const RealityParams({
    required this.server, required this.port,
    required this.publicKey, required this.shortId, required this.sni, this.flow,
    this.mux,
  });

  static RealityParams? fromJson(Map<String, dynamic>? j) {
    if (j == null) return null;
    final server = j['server'] as String?;
    final port   = (j['port'] as num?)?.toInt();
    final pbk    = j['public_key'] as String?;
    final sni    = j['sni'] as String?;
    // Reality 少任何一个参数都握不了手，宁可当作该层不可用。
    if (server == null || port == null || pbk == null || sni == null) return null;
    return RealityParams(
      server: server, port: port, publicKey: pbk,
      shortId: j['short_id'] as String? ?? '',
      sni: sni,
      flow: (j['flow'] as String?)?.trim().isEmpty ?? true ? null : (j['flow'] as String).trim(),
      mux: MuxParams.fromJson(j['multiplex'] as Map<String, dynamic>?),
    );
  }

  /// [allowMux]/[allowBrutal] = 本地「加速优化」开关。allowMux 关则完全不复用（退回每连接独立
  /// TCP + 恢复 xtls flow）；allowMux 开但 allowBrutal 关则只复用、不带 brutal。
  Map<String, dynamic> outbound(String uuid, {bool allowMux = true, bool allowBrutal = true}) {
    final useMux = allowMux && mux != null;
    return {
      'type': 'vless',
      'server': server,
      'server_port': port,
      'uuid': uuid,
      // mux 与 xtls flow 互斥：启用 mux 时不能带 flow（sing-box 要求），故仅无 mux 时下发 flow。
      if (flow != null && !useMux) 'flow': flow,
      'tls': {
        'enabled': true,
        'server_name': sni,
        'utls': {'enabled': true, 'fingerprint': 'chrome'},
        'reality': {
          'enabled': true,
          'public_key': publicKey,
          if (shortId.isNotEmpty) 'short_id': shortId,
        },
      },
      if (useMux) 'multiplex': mux!.toOutbound(allowBrutal: allowBrutal),
    };
  }
}

/// 超级层：VLESS + WS + TLS，经 Cloudflare。阶段 2 才会下发。
class WsParams {
  final String host;   // CF 域名，同时用作 TLS SNI 与 Host 头
  final int    port;
  final String path;

  const WsParams({required this.host, required this.port, required this.path});

  static WsParams? fromJson(Map<String, dynamic>? j) {
    if (j == null) return null;
    final host = j['host'] as String?;
    final path = j['path'] as String?;
    if (host == null || host.isEmpty || path == null || path.isEmpty) return null;
    return WsParams(host: host, port: (j['port'] as num?)?.toInt() ?? 443, path: path);
  }

  Map<String, dynamic> outbound(String uuid) => {
    'type': 'vless',
    'server': host,
    'server_port': port,
    'uuid': uuid,
    'tls': {'enabled': true, 'server_name': host},
    'transport': {'type': 'ws', 'path': path, 'headers': {'Host': host}},
  };
}
