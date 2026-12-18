import 'dart:convert';
import 'dart:io' show Platform;
import '../models/free_node.dart';
import '../utils/tunnel_probe.dart';

/// sing-box 以**独立进程**运行、自己管 tun 的平台：目前只有 Windows
/// （`SingboxWindowsRunner` 跑 sing-box.exe + wintun）。这类平台要 strict_route 堵漏、
/// 要收 MTU、要开 external_controller 读速率。
///
/// **不要把 macOS 算进来**：macOS 与 iOS 一样跑在 NEPacketTunnelProvider 扩展里，
/// tun 由系统创建、路由由扩展用 NEPacketTunnelNetworkSettings 下发。给它套桌面设置会
/// 让 sing-box 在沙箱里尝试自己装路由/绑端口（都没权限）→ 隧道连上了但路由没装成，
/// 表现为「已连接、IP 不变、没有速度」（踩过，排查了很久）。
final bool _kSelfManagedTun = Platform.isWindows;
/// 桌面 clash_api 仅本机监听端口(供 Windows runner 读流量统计)。SingboxWindowsRunner 用同一端口。
const int kDesktopClashApiPort = 9595;

/// Apple（iOS/macOS）：智能分流用 sing-box 的 rule_set 能力（geoip-cn + geosite-cn），
/// 规则集随隧道扩展打包，路径占位符 `$RULESET_DIR` 由扩展换成真实 bundle 路径。
/// 其它平台维持原状（Windows/安卓的免费节点仍是全局隧道，行为不变）。
final bool _kIsApple = Platform.isIOS || Platform.isMacOS;
const String _kRuleSetDir = r'$RULESET_DIR';

/// 把单个免费节点的 outbound 组装成一份完整、可直接交给 sing-box(libbox)运行的
/// 配置 JSON。含 tun 入站 + 路由规则 + DNS。
///
/// 参数：
///   [outbound]    选中节点的 sing-box outbound(会被标 tag=proxy)。免费节点来自
///                 订阅解析，优质节点来自 /api/mobile/configs 的 singbox 块 ——
///                 两者在这一层没有区别，所以共用同一套路由/DNS/分应用逻辑。
///   [smart]       true=智能分流(中国大陆/局域网直连,其余走代理);false=全局
///   [cnRuleSet]   中国 IP 规则集(智能分流用;为空则退化为仅按 geoip=cn 直连)
///   [adOnly]      true=广告受限隧道:只放行 Google 广告域名走代理,其余直连
class SingboxConfig {
  /// 强制 tun 用 gvisor(纯用户态栈,只读写 fd) 的覆盖开关。两个来源：
  ///   1) dart-define MS_FORCE_SYSTEM 的反向兜底——见 _forceSystemStack；
  ///   2) main.dart 用 device_info_plus 探测到 redroid/模拟器时置 true（容器
  ///      的网络命名空间里 system(内核)栈配 tun 接口必失败）。
  /// 现状下 Android 默认即 gVisor，本开关只在 MS_FORCE_SYSTEM 也开时仲裁。
  static bool forceGvisor = false;

  /// 逃逸舱口：MS_FORCE_SYSTEM=true 让 Android 回到 system(内核)栈。
  /// 仅用于性能对比/回归测试——个别设备(实测 SM-G986B/Exynos/Android13)
  /// system 栈静默丢包且 App 侧无法探测（见下方 stack 注释），不能对用户默认开。
  static const _forceSystemStack = bool.fromEnvironment('MS_FORCE_SYSTEM');

  static const List<String> _adDomains = [
    'doubleclick.net',
    'googlesyndication.com',
    'googleadservices.com',
    'google-analytics.com',
    'googletagservices.com',
    'admob.com',
    'gstatic.com',    // 广告 SDK 资源
  ];

  static Map<String, dynamic> build(
    Map<String, dynamic> outbound, {
    bool smart = true,
    bool adOnly = false,
    String? logPath,   // 非空则把 sing-box 日志(debug)写到该文件，供诊断
    List<String>? includePackages,   // 分应用(Android)：只有这些 App 进隧道(白名单)
    List<String>? excludePackages,   // 分应用(Android)：这些 App 绕过隧道(黑名单)
    List<String>? includeProcesses,  // 分应用(桌面)：只有这些进程走代理(白名单，process_name)
    List<String>? excludeProcesses,  // 分应用(桌面)：这些进程直连(黑名单，process_name)
    List<String>? cnCidrs,           // 回退：中国 IP 段(assets/routes/cn_cidr.txt)，仅 IP 级
    String? cnRuleSetPath,           // 首选：airlane-cn.srs 的本地绝对路径(仅域名级)；非 Apple 由调用方释放后传入
    bool overseas = false,           // 海外方案：不加 airlane-cn 国内直连条件(无 GFW,国内外都经节点)
    bool ipv6 = false,               // 仅当系统确有可用 IPv6 时给 tun 加 v6 地址（见下）
    List<String>? forceProxyDomains, // 券商等"必须显示境外"的域名(服务端下发)：强制走代理，压过 airlane-cn
    // ── 「网络」高级开关（NetOptionsStore，全部默认关 opt-in）──────────────
    bool fakeip = false,             // fakeip：DNS 返回假 IP(198.18.0.0/22=1024)，按域名(sniff)路由，省真实 DNS 往返
    bool secureDns = false,          // 安全 DNS：远端解析改用 DoH 加密(而非 TCP 明文)
    bool dnsLeakProtect = false,     // 防 DNS 泄漏：国内域名也经隧道解析，不走本地明文 DNS(223.5.5.5)
    bool killSwitch = false,         // 增强断网保护：Android 也开 strict_route(装防火墙规则堵逃逸)
  }) {
    // 选中节点的 outbound(强制 tag=proxy)
    final proxy = Map<String, dynamic>.from(outbound)..['tag'] = 'proxy';

    // airlane-cn 规则集(仅域名级 CN 直连，三端统一；裸 IP 流量无域名可匹配→走代理)：Apple 走扩展占位符，其它平台用调用方
    // 释放到磁盘后传入的绝对路径。海外方案(overseas)一律不启用——国内外都经节点。
    final bool useCnRuleSet = !overseas &&
        (_kIsApple || (cnRuleSetPath != null && cnRuleSetPath.isNotEmpty));
    final String? cnRsPath = !useCnRuleSet
        ? null
        : (_kIsApple ? '$_kRuleSetDir/airlane-cn.srs' : cnRuleSetPath);

    // 分应用两种名单(代理名单/直连名单)：
    //   • Android：由 tun 的 include/exclude_package 在系统层面限定(见 inbounds)，此处【不】下发
    //     package_name 路由规则——那需对每条连接反查归属 App，MIUI 报「绕过安全防护」且反查不可靠。
    //   • 桌面(process_name)：反查可靠无警告，用路由规则实现(代理名单用 invert=非名单直连)。
    // 分应用名单【仅在智能模式(smart=true)生效】：全局模式(smart=false)忽略名单，全部走代理。
    // 不论哪种，“进了隧道”的流量都继续按下面的规则集/final 走(智能=airlane 分流，海外/全局=全代理)。
    final hasWhiteProc = includeProcesses != null && includeProcesses.isNotEmpty;
    final hasBlackProc = excludeProcesses != null && excludeProcesses.isNotEmpty;

    final route = <String, dynamic>{
      'auto_detect_interface': true,
      // 节点服务器域名用【local=223.5.5.5 直连】解析(bootstrap)，避免"要连节点先解析域名、
      // 解析域名又要先连上节点"的死锁。
      // 【切勿用 'system'】sing-box 的 system/address:'local' 在安卓 libbox 上会去查
      // 127.0.0.1:53 / [::1]:53(无人监听)→ connection refused → 节点域名永远解析不了 →
      // 代理拨不通 → "已连接却上不了网"。223.5.5.5 全球可达(境外略慢但必成)。
      'default_domain_resolver': 'local',
      'final': adOnly ? 'direct' : 'proxy',
      'rules': <Map<String, dynamic>>[
        // 域名嗅探(sing-box 1.12+ 用 route action，不再放 inbound)
        {'action': 'sniff'},
        // DNS 劫持(1.13 起 dns outbound 已移除，改用 hijack-dns action)
        {'protocol': 'dns', 'action': 'hijack-dns'},
        // 局域网 / 私有地址直连
        {'ip_is_private': true, 'outbound': 'direct'},
      ],
    };

    // 广告域名始终走代理：即便处于白名单/黑名单/智能直连，也不让 App 自身的广告请求
    // 走直连——国内直连 AdMob/Google 被墙会导致广告加载不出。放在分应用/地区规则之前，
    // 优先级最高。（adOnly 模式本就只代理广告域名，不重复加。）
    if (!adOnly) {
      route['rules'].add({'domain_suffix': _adDomains, 'outbound': 'proxy'});
    }

    // 券商等"必须显示境外"的域名始终走代理：放在分应用/airlane-cn 规则之前，优先级最高。
    // 否则智能模式下这些域名连到中国 IP，会被 airlane-cn 的 ip_cidr 判直连 → 暴露国内 IP、
    // 被券商判「国内网络」禁止下单。列表由 /api/mobile/configs 下发(force_proxy_domains)，
    // 增删券商无需发版；靠 sniff 取 SNI 命中，早于 ip_cidr。
    if (!adOnly && forceProxyDomains != null && forceProxyDomains.isNotEmpty) {
      route['rules'].add({'domain_suffix': forceProxyDomains, 'outbound': 'proxy'});
    }

    if (adOnly) {
      // 广告模式:只有广告域名走代理,其余全直连
      route['rules'].add({
        'domain_suffix': _adDomains,
        'outbound': 'proxy',
      });
      route['final'] = 'direct';
    } else {
      // 桌面分应用(process_name)，放在规则集之前：
      //   代理名单：非名单进程直连(invert)——仅名单内进程继续走规则集/final。
      //   直连名单：名单内进程直连——其余继续走规则集/final。
      // Android 不在此加包名规则(由 tun include/exclude_package 完成)。
      // 【仅智能模式生效】全局模式(smart=false)忽略分应用名单，全部走代理。
      if (smart && hasWhiteProc) route['rules'].add({'process_name': includeProcesses, 'invert': true, 'outbound': 'direct'});
      if (smart && hasBlackProc) route['rules'].add({'process_name': excludeProcesses, 'outbound': 'direct'});
      // 规则集(智能模式)：airlane-cn 按域名直连（靠 sniff 取 SNI/Host）；拿不到规则集时
      // 回退 cn_cidr(仅 IP 级)。两者互补：域名级覆盖 CDN 在境外 IP 的国内站点，IP 级覆盖裸 IP。
      // 海外/全局不加 → 落到 final 全代理。进了隧道、未被上面命中的流量走到这里。
      if (smart && useCnRuleSet) {
        route['rules'].add({'rule_set': ['airlane-cn'], 'outbound': 'direct'});
      } else if (smart && cnCidrs != null && cnCidrs.isNotEmpty) {
        route['rules'].add({'ip_cidr': cnCidrs, 'outbound': 'direct'});
      }
      route['final'] = 'proxy';
    }

    // 本地规则集声明（智能模式且拿到 airlane-cn 路径时；其它情况不写，避免多余文件依赖）。
    if (smart && useCnRuleSet && !adOnly) {
      route['rule_set'] = [
        {'type': 'local', 'tag': 'airlane-cn', 'format': 'binary', 'path': cnRsPath},
      ];
    }

    // ── DNS（含「网络」高级开关：安全DNS / 防泄漏 / fakeip）─────────────────
    // 远端解析器：安全DNS 开 → DoH 加密(https)；否则 TCP 明文(皮实，坏节点对 DoH 常回 403/证书错)。
    final String remoteAddr     = secureDns ? 'https://1.1.1.1/dns-query' : 'tcp://1.1.1.1';
    final String remoteAuthAddr = secureDns ? 'https://8.8.8.8/dns-query' : 'tcp://8.8.8.8';
    // 国内域名解析去向：防泄漏开 → 经隧道(remote)解析，不把国内浏览域名暴露给本地明文 DNS；
    // 否则 local(223.5.5.5 直连，快但明文，ISP 可见)。注意：节点域名的 bootstrap 解析始终走
    // default_domain_resolver=local（连隧道前的鸡生蛋，无法经隧道），这条无法消除、也只暴露节点域名。
    final String cnDnsServer = dnsLeakProtect ? 'remote' : 'local';
    // fakeip 仅非广告隧道启用：DNS 返回假 IP，流量靠 sniff 取域名在 route 层分流(本配置本就按域名)。
    // 国内域名(airlane-cn)排在 fakeip 兜底之前，仍解析为真实 IP → 可被 ip_cidr 判直连，不受影响。
    final bool useFakeip = fakeip && !adOnly;

    final dns = <String, dynamic>{
      'servers': [
        {'tag': 'remote',      'address': remoteAddr,     'detour': 'proxy'},
        {'tag': 'remote_auth', 'address': remoteAuthAddr, 'detour': 'proxy'},
        {'tag': 'local',  'address': '223.5.5.5', 'detour': 'direct'},
        {'tag': 'system', 'address': 'local',     'detour': 'direct'},
        if (useFakeip) {'tag': 'fakeip', 'address': 'fakeip'},
      ],
      'rules': [
        if (smart && !adOnly && useCnRuleSet) {'rule_set': 'airlane-cn', 'server': cnDnsServer},
        if (useFakeip) {'query_type': ['A', 'AAAA'], 'server': 'fakeip'},
      ],
      'final': adOnly ? 'local' : 'remote',
      'strategy': 'ipv4_only',
      if (useFakeip) 'independent_cache': true,
      if (useFakeip) 'fakeip': {
        'enabled': true,
        'inet4_range': '198.18.0.0/22',   // 1024 个假 IP(= fakeip 条目上限)
        'inet6_range': 'fc00::/18',
      },
    };

    return {
      'log': logPath != null
          ? {'level': 'debug', 'output': logPath, 'timestamp': true}
          : {'level': 'warn', 'timestamp': true},
      // clash_api：仅为启用流量统计跟踪器(command server 的 StatusMessage 上下行字节靠它;
      //   不开它 trafficAvailable=false、速率恒 0)。不设 external_controller=不监听任何端口。
      // cache_file：持久化 DNS/fakeip 缓存到 work 目录,切换节点(reload)后 DNS 不清空 → 平滑。
      'experimental': {
        // clash_api：开启流量统计跟踪器。桌面(Windows)额外在【仅本机】开一个 external_controller，
        // 供 SingboxWindowsRunner 通过 /connections 读上下行字节(否则桌面无 libbox CommandClient，
        // 速率恒 0/不显示)。移动端走原生 CommandClient，不需要 external_controller。
        'clash_api': _kSelfManagedTun
            ? <String, dynamic>{'external_controller': '127.0.0.1:$kDesktopClashApiPort'}
            : <String, dynamic>{},
        // store_fakeip：fakeip 开启时把 域名→假IP 映射持久化到 cache.db，重启/重连后不丢。
        'cache_file': {'enabled': true, 'path': 'cache.db', 'store_fakeip': useFakeip},
      },
      'dns': dns,
      'inbounds': [
        {
          'type': 'tun',
          'tag': 'tun-in',
          'interface_name': 'mirrorspeed-sb',
          // 1.13：inet4_address 已改名 address(列表)。
          // IPv6：仅当系统确有可用 IPv6 时才给 tun 加 v6 地址，让 auto_route 也张 ::/0、
          // 堵住 IPv6 泄漏（双栈网络下 IPv6 流量会绕过隧道）。但在 **IPv6 被禁用** 的机器上
          // （很多企业 Windows），sing-box 设 v6 地址会 FATAL「set ipv6 address: Element not
          // found」→ 整个隧道起不来。故由上层探测后用 [ipv6] 控制，无 v6 环境退回纯 IPv4。
          'address': ipv6 ? ['172.19.0.1/30', 'fdfe:dcba:9876::1/126'] : ['172.19.0.1/30'],
          // Windows(gvisor+wintun)把 tun MTU 收到隧道安全值：默认 9000 时大响应分片在用户态栈里
          // 卡住 → 页面/IP 能显示但浏览器一直转圈(大数据包过不去)。安卓内核栈处理得好，不设。
          if (_kSelfManagedTun) 'mtu': 1400,
          'auto_route': true,
          // Windows 开 strict_route：强制所有流量进隧道、堵住泄漏。Apple 由系统管路由，不能开。
          // 增强断网保护(killSwitch)：Android 也开 strict_route——sing-box 会装 nftables/iptables
          // 规则拒绝一切不走 tun 的流量，即「隧道在但代理断」时也不漏。Apple 仍不能开(系统管路由)。
          'strict_route': _kSelfManagedTun || (killSwitch && Platform.isAndroid),
          // TUN 协议栈：
          //   Android 默认 gvisor(用户态栈)——实测 SM-G986B(Exynos/Android13) system(内核)
          //   栈静默丢包：tun 能建、fakeip DNS 能答(本地终结不经转发)、全部出站 TCP 超时，
          //   而 App 被 addDisallowedApplication 排除出 tun 无法向隧道注入探测包
          //   (TunnelProbe 走本地 SOCKS，只测 outbound 不测 tun 数据面→必然漏判)，
          //   自动回退探测不可行 → 只能默认可靠栈。MS_FORCE_SYSTEM=true 可回 system。
          //   Windows 维持 system——gVisor 在 Windows 上 TCP 吞吐很差(大流量跑不动)。
          //   Apple(iOS/macOS)扩展里仍用 gVisor(系统栈在 NE 下不可用)。
          //   redroid/模拟器(forceGvisor)：system 栈在容器网络命名空间里建不了接口。
          'stack': forceGvisor
              ? 'gvisor'
              : ((Platform.isAndroid && _forceSystemStack) || Platform.isWindows)
                  ? 'system'
                  : 'gvisor',
          // 分应用：白名单只放这些 App 进隧道；黑名单让这些 App 绕过。
          // 【仅智能模式生效】全局模式(smart=false)忽略名单，所有 App 都进隧道→全代理。
          if (smart && includePackages != null && includePackages.isNotEmpty)
            'include_package': includePackages,
          if (smart && excludePackages != null && excludePackages.isNotEmpty)
            'exclude_package': excludePackages,
        },
        // 隧道内探测口：本机 127.0.0.1 SOCKS5(mixed)。App 被排除出 tun 后普通 http 走直连，
        // 隧道健康/延迟探测改走这里(经 sing-box 转发=真实数据面)。随机口令防本机其它
        // App 蹭代理；密码与 TunnelProbe.username/password 同步（在 build 时生成）。
        {
          'type': 'mixed', 'tag': 'local-probe',
          'listen': '127.0.0.1', 'listen_port': TunnelProbe.port,
          'users': [{'username': TunnelProbe.user, 'password': TunnelProbe.pass}],
        },
      ],
      'outbounds': [
        proxy,
        {'type': 'direct', 'tag': 'direct'},
        // dns outbound 已在 1.13 移除，DNS 劫持改由 route action hijack-dns 处理
      ],
      'route': route,
    };
  }

  /// 便捷:直接产出配置的 JSON 字符串(交给原生 libbox)。
  static String buildJson(FreeNode node, {bool smart = true, bool adOnly = false}) =>
      jsonEncode(build(node.outbound, smart: smart, adOnly: adOnly));
}
