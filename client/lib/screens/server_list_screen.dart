import 'dart:async';
import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';
import 'package:provider/provider.dart';
import '../models/server_config.dart';
import '../providers/auth_provider.dart';
import '../providers/vpn_provider.dart';
import '../services/api_service.dart';
import '../providers/shared_node_provider.dart';
import '../models/free_node.dart';
import '../utils/free_country.dart';
import '../utils/dns_region.dart';
import '../brand.dart';
import '../theme.dart';
import '../app.dart' show rootMessengerKey;
import '../widgets/ms_top_controls.dart';

class ServerListScreen extends StatefulWidget {
  const ServerListScreen({super.key});
  @override State<ServerListScreen> createState() => _ServerListScreenState();
}

class _ServerListScreenState extends State<ServerListScreen> {
  Timer? _refreshTimer;
  late String _tier;   // premium=优质(WireGuard) / shared=共享(sing-box)
  bool _overseas = false;   // 用户是否确知在境外 → 忙闲分档按 ×0.8 显示（需求A）
  String _region = 'all';   // 地区筛选：'all' 或大洲代码(AS/EU/NA/…)

  @override
  void initState() {
    super.initState();
    // 隧道未连接时解析一次出口地区；境外用户忙闲分档整体下调（海外延迟更低、体感更轻）。
    DnsRegionStore.effectiveOverseas().then((v) {
      if (mounted && v != _overseas) setState(() => _overseas = v);
    });
    // 按当前偏好落到对应 tab：共享连着/偏好共享 → 直接进共享 tab，与主页当前节点卡一致。
    _tier = context.read<SharedNodeProvider>().preferShared ? 'shared' : 'premium';
    if (_tier == 'shared') {
      final p = context.read<SharedNodeProvider>();
      if (p.nodes.isEmpty && !p.loading) p.load().then((_) => p.testAll());
    }
    WidgetsBinding.instance.addPostFrameCallback((_) {
      final auth    = context.read<AuthProvider>();
      auth.ensurePublicServers();   // 启动时那次拉取失败的话，这里补拉
      final servers = auth.displayServers;
      // 初次只测 1 轮(每节点并行、2s 超时)→ 列表秒出；之后 30s 定时刷新(也 1 轮)再精修。
      context.read<VpnProvider>().measureLatencies(servers, rounds: 1);
      // 列表打开即后台批量预热：在所有节点上提前建好 peer，点哪个都即时连。
      if (auth.isLoggedIn) {
        ApiService.instance.ensurePeer();   // serverIds 省略 = 全部活跃节点
      }
    });
    // 延迟每 30 秒自动刷新一次（顶部仍保留手动刷新按钮）。
    _refreshTimer = Timer.periodic(const Duration(seconds: 30), (_) {
      if (!mounted) return;
      context.read<AuthProvider>().ensurePublicServers();
      final servers = context.read<AuthProvider>().displayServers;
      context.read<VpnProvider>().measureLatencies(servers, rounds: 1);
    });
  }

  @override
  void dispose() {
    _refreshTimer?.cancel();
    super.dispose();
  }

  // 优质节点按国家分组：{isoCountry: [servers]}，并记录每国所属大洲（用于地区筛选）。
  // 国家内按校正延迟升序；返回保持「大洲序 → 国家序」的有序 key 列表。
  List<String> _premiumCountryOrder(List<ServerConfig> servers, Map<String, List<ServerConfig>> out) {
    final sorted = [...servers]..sort((a, b) {
      final ca = kContinentOrder[a.continent] ?? 99;
      final cb = kContinentOrder[b.continent] ?? 99;
      if (ca != cb) return ca.compareTo(cb);
      final co = a.isoCountry.compareTo(b.isoCountry);
      if (co != 0) return co;
      return (a.displayLatencyMs ?? 9999).compareTo(b.displayLatencyMs ?? 9999);
    });
    final keys = <String>[];
    for (final s in sorted) {
      final k = s.isoCountry;
      if (!out.containsKey(k)) { out[k] = []; keys.add(k); }
      out[k]!.add(s);
    }
    return keys;
  }

  // 当前优质节点里出现过的大洲（有序），用于地区筛选条。
  List<String> _premiumContinents(List<ServerConfig> servers) {
    final set = <String>{};
    for (final s in servers) { set.add(s.continent); }
    final list = set.toList()
      ..sort((a, b) => (kContinentOrder[a] ?? 99).compareTo(kContinentOrder[b] ?? 99));
    return list;
  }

  // ── 优质节点列表 ───────────────────────────────────────────────────
  Widget _buildPremiumBody(BuildContext context) {
    final auth    = context.watch<AuthProvider>();
    final vpn     = context.watch<VpnProvider>();
    final servers = auth.displayServers;
    if (servers.isEmpty) {
      return Center(child: Text(tr('暂无可用节点','No nodes available'),
          style: TextStyle(color: msNow.textMuted)));
    }

    bool blockedByQuota() {
      if (vpn.quotaExceeded && !vpn.isConnected) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(
          content: Text(tr('免费时长已用完，看广告或升级后再连接',
              'Free time used up — watch an ad or upgrade to connect')),
          backgroundColor: kDanger, duration: const Duration(seconds: 2)));
        return true;
      }
      return false;
    }

    final grouped = <String, List<ServerConfig>>{};
    final keys = _premiumCountryOrder(servers, grouped);
    final continents = _premiumContinents(servers);

    final children = <Widget>[
      _SmartCard(
        isActive: vpn.autoSelect && vpn.activeServer != null,
        subtitle: tr('自动选最快、最空闲的节点', 'Auto · fastest, least-busy node'),
        onTap: () async {
          if (!auth.isLoggedIn) { context.go('/login'); return; }
          if (blockedByQuota()) return;
          context.go('/home');
          await vpn.connectAuto(servers);
        },
      ),
      if (continents.length > 1)
        _RegionChips(
          regions: continents,
          labelOf: (c) => continentLabel(c, Brand.isZh),
          selected: _region,
          onSel: (r) => setState(() => _region = r),
        ),
    ];

    for (final k in keys) {
      final list = grouped[k]!;
      if (_region != 'all' && list.first.continent != _region) continue;
      children.add(_GroupHeader(
        flag: list.first.flagEmoji,
        title: countryLabel(k, Brand.isZh),
        count: list.length,
      ));
      children.add(_NodeCard(children: [
        for (final server in list)
          _NodeRow(
            flag: server.flagEmoji,
            name: server.displayLabel(Brand.isZh),
            sub: _loadLabel5(server.loadTier5(_overseas)),
            subColor: _loadColor5(server.loadTier5(_overseas)),
            trailing: _latencyWidget(server),
            selected: !vpn.autoSelect && vpn.activeServer?.id == server.id,
            onTap: () async {
              vpn.markTap();
              if (!auth.isLoggedIn || server.isDisplayOnly) { context.go('/login'); return; }
              if (blockedByQuota()) return;
              context.go('/home');
              await vpn.setAutoSelect(false);
              if (vpn.isConnected && vpn.source == ConnSource.premium) {
                await vpn.switchServer(server);
              } else {
                await vpn.connect(server);
              }
            },
          ),
      ]));
    }
    children.add(const SizedBox(height: 8));

    return ListView(
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 110),
      children: children,
    );
  }

  // 优质节点延迟/状态 → 右侧控件（数字优先；测量中转圈；离线红字）。
  Widget _latencyWidget(ServerConfig server) {
    final dispLat = server.displayLatencyMs;
    if (!server.latencyMeasured) {
      return SizedBox(width: 14, height: 14,
          child: CircularProgressIndicator(strokeWidth: 2, color: msNow.textSecondary.withOpacity(0.3)));
    }
    if (dispLat != null) return _LatencyText(dispLat);
    if (server.status == 'offline') {
      return Text(tr('离线', 'Offline'),
          style: const TextStyle(color: kDanger, fontSize: 13, fontWeight: FontWeight.w700));
    }
    return _LatencyText(server.status == 'degraded' ? 180 : 120);   // 估值，仅着色
  }

  // ── 共享(免费)节点列表 ──────────────────────────────────────────────
  Widget _buildSharedBody(BuildContext context) {
    final p = context.watch<SharedNodeProvider>();
    if (p.nodes.isEmpty) {
      return Center(child: p.loading
          ? const CircularProgressIndicator()
          : Text(tr('暂无共享节点，点右上角刷新', 'No shared nodes — tap refresh'),
              style: TextStyle(color: msNow.textMuted)));
    }
    final zh = Brand.isZh;
    final groups = <String, List<FreeNode>>{};
    for (final n in p.nodes) {
      groups.putIfAbsent(freeCountryKey(n.name), () => []).add(n);
    }
    final keys = groups.keys.toList()
      ..sort((a, b) {
        if (a == '') return 1;
        if (b == '') return -1;
        return freeCountryLabel(a, zh).compareTo(freeCountryLabel(b, zh));
      });

    final children = <Widget>[
      _SmartCard(
        isActive: false,
        subtitle: p.autoTrying
            ? tr('智能选择中…${p.tryingName ?? ''}', 'Auto-selecting… ${p.tryingName ?? ''}')
            : tr('自动选可用的免费节点', 'Auto · pick a working free node'),
        onTap: p.autoTrying ? null : () {
          context.go('/home');
          context.read<SharedNodeProvider>().connectBest();
        },
      ),
    ];

    for (final k in keys) {
      final list = groups[k]!;
      children.add(_GroupHeader(
        flag: freeCountryFlag(k).isEmpty ? '🌐' : freeCountryFlag(k),
        title: freeCountryLabel(k, zh),
        count: list.length,
      ));
      children.add(_NodeCard(children: [
        for (final n in list) _sharedRow(context, p, n),
      ]));
    }
    children.add(_FreeUpsell());
    children.add(const SizedBox(height: 8));

    return ListView(
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 110),
      children: children,
    );
  }

  Widget _sharedRow(BuildContext context, SharedNodeProvider p, FreeNode n) {
    final ms = p.latencyOf(n);
    final dead = ms != null && ms < 0;
    final active = identical(n, p.active);
    return _NodeRow(
      flag: freeCountryFlag(freeCountryKey(n.name)).isEmpty ? '🌐' : freeCountryFlag(freeCountryKey(n.name)),
      name: freeLineName(n.name, n.server),
      sub: n.server,
      subColor: null,
      mono: true,
      trailing: dead
          ? Text(tr('爆满', 'Full'), style: const TextStyle(color: kDanger, fontSize: 13, fontWeight: FontWeight.w700))
          : (ms == null ? const SizedBox.shrink() : _LatencyText(ms)),
      selected: active && p.isConnected,
      onTap: () {
        // 「爆满」(dead=实测超时)只是不被「智能选择」自动选中，仍允许手动点连。
        final shared = context.read<SharedNodeProvider>();
        context.go('/home');
        shared.connectVerified(n).then((ok) {
          if (!ok) {
            rootMessengerKey.currentState?.showSnackBar(SnackBar(
              content: Text(shared.error ?? tr('连接失败，请换一个节点', 'Connection failed, try another node')),
              backgroundColor: kDanger, duration: const Duration(seconds: 4)));
          }
        });
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    final vpn     = context.watch<VpnProvider>();
    final servers = context.watch<AuthProvider>().displayServers;

    return Scaffold(
      appBar: AppBar(
        title: Text(tr('节点','Servers'), style: const TextStyle(fontWeight: FontWeight.bold)),
        automaticallyImplyLeading: false,
        backgroundColor: msNow.bg,
        surfaceTintColor: Colors.transparent,
        actions: [
          IconButton(
            icon: const Icon(Icons.refresh_rounded),
            tooltip: tr('刷新延迟','Refresh latency'),
            onPressed: () {
              if (_tier == 'shared') {
                final p = context.read<SharedNodeProvider>();
                p.load().then((_) => p.testAll());
              } else {
                vpn.measureLatencies(servers);
              }
            },
          ),
          const SizedBox(width: 2),
          const MsTopControls(),
          const SizedBox(width: 12),
        ],
        bottom: PreferredSize(
          preferredSize: const Size.fromHeight(50),
          child: Padding(
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 10),
            child: Container(
              padding: const EdgeInsets.all(4),
              decoration: BoxDecoration(
                color: msNow.card,
                borderRadius: BorderRadius.circular(16),
                border: Border.all(color: msNow.cardBorder),
              ),
              child: Row(children: [
                _TierChip(label: tr('优质节点','Premium'), hint: tr('固定 IP','Static IP'),
                  selected: _tier == 'premium', onTap: () => setState(() => _tier = 'premium')),
                _TierChip(label: tr('免费节点','Free'), hint: tr('动态刷新','Dynamic'),
                  selected: _tier == 'shared', onTap: () {
                    setState(() => _tier = 'shared');
                    final p = context.read<SharedNodeProvider>();
                    if (p.nodes.isEmpty && !p.loading) p.load().then((_) => p.testAll());
                  }),
              ]),
            ),
          ),
        ),
      ),
      body: _tier == 'shared' ? _buildSharedBody(context) : _buildPremiumBody(context),
    );
  }
}

// ── 五档负载色块通用工具（绿→红渐变）──────────────────────────────────
const List<Color> _kLoadColors5 = [
  kSuccess, Color(0xFF9CCC65), Colors.amber, Color(0xFFFF9800), kDanger,
];
Color _loadColor5(int tier) => _kLoadColors5[tier.clamp(0, 4)];
String _loadLabel5(int tier) {
  switch (tier.clamp(0, 4)) {
    case 0: return tr('空闲', 'Idle');
    case 1: return tr('较空', 'Light');
    case 2: return tr('适中', 'Moderate');
    case 3: return tr('较忙', 'Busy');
    default: return tr('繁忙', 'Full');
  }
}

// ── 延迟数字（按值着色：<80 绿 / <160 金 / 否则红）────────────────────
Color msLatencyColor(int ms) =>
    ms < 80 ? msNow.accentOn : ms < 160 ? msNow.gold : kDanger;

class _LatencyText extends StatelessWidget {
  final int ms;
  const _LatencyText(this.ms);
  @override
  Widget build(BuildContext context) {
    return Text('${ms}ms', style: TextStyle(
      fontSize: 13.5, fontWeight: FontWeight.w700, color: msLatencyColor(ms),
      fontFeatures: const [FontFeature.tabularFigures()]));
  }
}

// ── 优质/免费 分区切换胶囊（seg2：主标题 + 小副标）──────────────────────
class _TierChip extends StatelessWidget {
  final String label, hint;
  final bool   selected;
  final VoidCallback onTap;
  const _TierChip({required this.label, required this.hint, required this.selected, required this.onTap});
  @override
  Widget build(BuildContext context) {
    final onBrand = Theme.of(context).brightness == Brightness.dark ? Colors.black : Colors.white;
    return Expanded(child: GestureDetector(
      onTap: onTap,
      behavior: HitTestBehavior.opaque,
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 160),
        padding: const EdgeInsets.symmetric(vertical: 7),
        alignment: Alignment.center,
        decoration: BoxDecoration(
          color: selected ? msNow.brand : Colors.transparent,
          borderRadius: BorderRadius.circular(12),
        ),
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          Text(label, maxLines: 1, overflow: TextOverflow.ellipsis,
            style: TextStyle(color: selected ? onBrand : msNow.textPrimary,
              fontSize: 13.5, fontWeight: FontWeight.w700)),
          const SizedBox(height: 1),
          Text(hint, maxLines: 1, overflow: TextOverflow.ellipsis,
            style: TextStyle(
              color: selected ? onBrand.withOpacity(0.7) : msNow.textMuted, fontSize: 10.5)),
        ]),
      ),
    ));
  }
}

// ── 智能选择卡（渐变描边 + 闪光图标）──────────────────────────────────
class _SmartCard extends StatelessWidget {
  final bool isActive;
  final String subtitle;
  final VoidCallback? onTap;
  const _SmartCard({required this.isActive, required this.subtitle, required this.onTap});
  @override
  Widget build(BuildContext context) {
    final onBrand = Theme.of(context).brightness == Brightness.dark ? Colors.black : Colors.white;
    return Container(
      margin: const EdgeInsets.only(bottom: 14),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(20),
        gradient: LinearGradient(colors: [msNow.brand, msNow.accentOn]),
      ),
      padding: const EdgeInsets.all(1.5),
      child: GestureDetector(
        onTap: onTap,
        behavior: HitTestBehavior.opaque,
        child: Container(
          padding: const EdgeInsets.all(13),
          decoration: BoxDecoration(
            color: isActive ? msNow.brand.withOpacity(0.14) : msNow.card,
            borderRadius: BorderRadius.circular(19),
          ),
          child: Row(children: [
            Container(width: 40, height: 40, alignment: Alignment.center,
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(13),
                gradient: LinearGradient(colors: [msNow.brand, msNow.accentOn])),
              child: Icon(Icons.auto_awesome_rounded, color: onBrand, size: 20)),
            const SizedBox(width: 12),
            Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(tr('智能选择', 'Auto select'),
                style: TextStyle(fontSize: 14.5, fontWeight: FontWeight.w700, color: msNow.textPrimary)),
              const SizedBox(height: 2),
              Text(subtitle, maxLines: 1, overflow: TextOverflow.ellipsis,
                style: TextStyle(fontSize: 11.5, color: msNow.textSecondary)),
            ])),
            Container(width: 22, height: 22, alignment: Alignment.center,
              decoration: BoxDecoration(shape: BoxShape.circle,
                color: isActive ? msNow.brand : Colors.transparent,
                border: Border.all(color: isActive ? msNow.brand : msNow.cardBorder, width: 1.5)),
              child: isActive ? Icon(Icons.check_rounded, size: 14, color: onBrand) : null),
          ]),
        ),
      ),
    );
  }
}

// ── 地区筛选条（横向滚动胶囊）────────────────────────────────────────
class _RegionChips extends StatelessWidget {
  final List<String> regions;
  final String Function(String) labelOf;
  final String selected;
  final ValueChanged<String> onSel;
  const _RegionChips({required this.regions, required this.labelOf, required this.selected, required this.onSel});
  @override
  Widget build(BuildContext context) {
    Widget chip(String code, String label) {
      final on = selected == code;
      return Padding(
        padding: const EdgeInsets.only(right: 6),
        child: GestureDetector(
          onTap: () => onSel(code),
          behavior: HitTestBehavior.opaque,
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 7),
            decoration: BoxDecoration(
              color: on ? msNow.textPrimary : msNow.card,
              borderRadius: BorderRadius.circular(999),
              border: Border.all(color: on ? msNow.textPrimary : msNow.cardBorder),
            ),
            child: Text(label, style: TextStyle(
              fontSize: 12, fontWeight: FontWeight.w600,
              color: on ? msNow.bg : msNow.textSecondary)),
          ),
        ),
      );
    }
    return Padding(
      padding: const EdgeInsets.only(bottom: 10),
      child: SizedBox(
        height: 34,
        child: ListView(scrollDirection: Axis.horizontal, children: [
          chip('all', tr('全部', 'All')),
          for (final r in regions) chip(r, labelOf(r)),
        ]),
      ),
    );
  }
}

// ── 分组表头（国旗 + 国家/地区 + 数量）────────────────────────────────
class _GroupHeader extends StatelessWidget {
  final String flag, title;
  final int count;
  const _GroupHeader({required this.flag, required this.title, required this.count});
  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(6, 16, 6, 8),
      child: Row(children: [
        Text(flag, style: const TextStyle(fontSize: 15)),
        const SizedBox(width: 7),
        Text(title, style: TextStyle(
          fontSize: 12.5, fontWeight: FontWeight.w700, color: msNow.textSecondary)),
        const SizedBox(width: 6),
        Text('$count', style: TextStyle(fontSize: 11, color: msNow.textMuted)),
      ]),
    );
  }
}

// ── 节点卡（圆角容器，内含若干节点行，行间细分隔线）──────────────────
class _NodeCard extends StatelessWidget {
  final List<Widget> children;
  const _NodeCard({required this.children});
  @override
  Widget build(BuildContext context) {
    final rows = <Widget>[];
    for (var i = 0; i < children.length; i++) {
      rows.add(children[i]);
      if (i < children.length - 1) {
        rows.add(Divider(height: 1, thickness: 1, color: msNow.divider,
          indent: 58, endIndent: 0));
      }
    }
    return Container(
      decoration: BoxDecoration(
        color: msNow.card, borderRadius: BorderRadius.circular(20),
        border: Border.all(color: msNow.cardBorder),
      ),
      clipBehavior: Clip.antiAlias,
      child: Column(children: rows),
    );
  }
}

// ── 节点行（国旗框 + 名称 + 副标 + 右侧延迟 + 选中态）──────────────────
class _NodeRow extends StatelessWidget {
  final String flag, name, sub;
  final Color? subColor;
  final bool mono;      // 副标是否等宽（免费节点 IP）
  final Widget trailing;
  final bool selected;
  final VoidCallback? onTap;
  const _NodeRow({
    required this.flag, required this.name, required this.sub, this.subColor,
    this.mono = false, required this.trailing, required this.selected, required this.onTap});
  @override
  Widget build(BuildContext context) {
    return Material(
      color: selected ? msNow.brand.withOpacity(0.10) : Colors.transparent,
      child: InkWell(
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 11),
          child: Row(children: [
            Container(width: 34, height: 34, alignment: Alignment.center,
              decoration: BoxDecoration(color: msNow.bg, borderRadius: BorderRadius.circular(11),
                border: Border.all(color: msNow.cardBorder)),
              child: Text(flag, style: const TextStyle(fontSize: 18))),
            const SizedBox(width: 12),
            Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(name, maxLines: 1, overflow: TextOverflow.ellipsis,
                style: TextStyle(fontSize: 14, fontWeight: FontWeight.w600, color: msNow.textPrimary)),
              if (sub.isNotEmpty) ...[
                const SizedBox(height: 2),
                Text(sub, maxLines: 1, overflow: TextOverflow.ellipsis,
                  style: TextStyle(fontSize: 10.5, color: subColor ?? msNow.textMuted,
                    fontFeatures: mono ? const [FontFeature.tabularFigures()] : null)),
              ],
            ])),
            const SizedBox(width: 8),
            trailing,
            if (selected) ...[
              const SizedBox(width: 8),
              Icon(Icons.check_circle_rounded, color: msNow.brand, size: 18),
            ],
          ]),
        ),
      ),
    );
  }
}

// ── 免费列表底部升级入口（黑金）────────────────────────────────────────
class _FreeUpsell extends StatelessWidget {
  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(top: 16),
      child: GestureDetector(
        onTap: () => context.push('/vip'),
        child: Container(
          padding: const EdgeInsets.all(14),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(20),
            gradient: const LinearGradient(colors: [Color(0xFF1A1408), Color(0xFF0B0905)]),
            border: Border.all(color: msNow.gold.withOpacity(0.3)),
          ),
          child: Row(children: [
            Container(width: 38, height: 38, alignment: Alignment.center,
              decoration: BoxDecoration(color: msNow.gold.withOpacity(0.16), borderRadius: BorderRadius.circular(12)),
              child: Icon(Icons.workspace_premium_rounded, color: msNow.gold, size: 20)),
            const SizedBox(width: 12),
            Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(tr('升级尊享会员', 'Go Premium'),
                style: const TextStyle(fontSize: 14, fontWeight: FontWeight.w700, color: Color(0xFFF6DFA4))),
              const SizedBox(height: 2),
              Text(tr('优质节点不限时 · 无广告 · 更快更稳', 'Unlimited premium · ad-free · faster'),
                style: const TextStyle(fontSize: 11, color: Color(0xFFBCA77E))),
            ])),
            const Icon(Icons.chevron_right_rounded, color: Color(0xFFBCA77E)),
          ]),
        ),
      ),
    );
  }
}
