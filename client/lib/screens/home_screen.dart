import 'dart:async';
import 'dart:io' show Platform, InternetAddress, InternetAddressType;
import 'dart:math' as math;
import 'dart:ui' show FontFeature;
import 'package:flutter/material.dart';
import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/services.dart';
import 'package:go_router/go_router.dart';
import 'package:provider/provider.dart';
import 'package:url_launcher/url_launcher.dart';
import '../utils/portal_link.dart';
import '../widgets/traffic_card.dart';
import '../providers/auth_provider.dart';
import '../providers/shared_node_provider.dart';
import '../models/free_node.dart';
import '../models/server_config.dart';
import '../utils/free_country.dart';
import '../providers/vpn_provider.dart';
import '../brand.dart';
import '../theme.dart';
import '../app.dart' show rootMessengerKey;
import '../widgets/ad_time_strip.dart';

// 返回键 → 退到后台（不退出应用，VPN 保持运行）。
const MethodChannel _lifecycleChannel = MethodChannel('com.mirrorspeed.app/lifecycle');
Future<void> _moveAppToBackground() async {
  try { await _lifecycleChannel.invokeMethod('moveToBackground'); } catch (_) {}
}

bool _updateDialogShown = false;
Object? _latencyProbedFor;   // 已补测过延迟的节点 id

class HomeScreen extends StatelessWidget {
  const HomeScreen({super.key});

  @override
  Widget build(BuildContext context) {
    final ms   = context.ms;
    final auth = context.watch<AuthProvider>();
    final vpn  = context.watch<VpnProvider>();
    final shared = context.watch<SharedNodeProvider>();

    if (auth.forceUpdate || (auth.updateAvailable && !_updateDialogShown)) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        _showUpdateDialog(context, version: auth.latestVersion ?? '', force: auth.forceUpdate, url: auth.downloadUrl);
      });
    }

    final realServers = auth.displayServers.where((s) => !s.isDisplayOnly).toList();
    final server = vpn.displayServer ??
        (realServers.isNotEmpty
            ? realServers.first
            : (auth.displayServers.isNotEmpty ? auth.displayServers.first : null));

    final vpnBusy = vpn.isBusy && !vpn.isConnected;
    final showShared = shared.isConnected || shared.isConnecting ||
        (shared.preferShared && !vpn.isConnected && !vpnBusy);

    final connected     = showShared ? shared.isConnected : vpn.isConnected;

    // 延迟兜底：已连接但没有任何延迟样本时，后台补测当前节点一轮（每节点一次）。
    if (connected && !showShared && server != null &&
        vpn.connectedPingMs == null && server.displayLatencyMs == null &&
        _latencyProbedFor != server.id) {
      _latencyProbedFor = server.id;
      WidgetsBinding.instance.addPostFrameCallback((_) =>
        vpn.measureLatencies([server], rounds: 1));
    }
    final disconnecting = showShared ? shared.isDisconnecting : vpn.isDisconnecting;
    final connecting = (showShared ? (shared.isBusy || shared.autoTrying) : vpnBusy) && !disconnecting;

    Future<void> onConnect() async {
      if (showShared) {
        if (shared.isConnected || shared.isConnecting) {
          await shared.disconnect();
        } else if (shared.selected != null) {
          final ok = await shared.connectVerified(shared.selected!);
          if (!ok) {
            rootMessengerKey.currentState?.showSnackBar(SnackBar(
              content: Text(shared.error ?? tr('连接失败，请换一个节点', 'Connection failed, try another node')),
              backgroundColor: ms.danger, duration: const Duration(seconds: 4)));
          }
        } else {
          context.go('/servers');
        }
        return;
      }
      vpn.markTap();   // 诊断：标记点击时刻，measure 点击→connect() 的导航/预处理耗时
      if (vpn.isConnected) {
        await vpn.disconnect();
      } else if (!auth.isLoggedIn) {
        context.go('/login');
      } else if (server == null || server.isDisplayOnly) {
        await auth.refreshConfigs();
      } else if (vpn.autoSelect) {
        await vpn.connectAuto(realServers);
      } else {
        await vpn.connect(server);
      }
    }

    // 会员判定与免费试用状态。
    final isPaid = auth.isLoggedIn && auth.dailyQuotaBytes == null && auth.dailyQuotaSeconds == null;
    final usedUp = vpn.quotaExceeded && !vpn.isConnected;

    // 当前节点卡数据。
    final sNode = shared.active ?? shared.selected;
    final flag = showShared
        ? (sNode != null ? freeCountryFlag(freeCountryKey(sNode.name)) : '⚡')
        : (server?.flagEmoji ?? '');
    final nodeName = showShared
        ? (sNode != null ? _sharedNodeName(sNode) : tr('智能选择', 'Auto select'))
        : (server != null ? server.displayLabel(Brand.isZh) : tr('未选择', 'Not selected'));

    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (didPop, _) { if (!didPop) _moveAppToBackground(); },
      child: Scaffold(
        body: Container(
          color: ms.bg,
          child: SafeArea(
            bottom: false,
            child: Stack(children: [
              // 顶部薄荷光晕（连接时增亮）——设计稿 .glow。
              Positioned(
                top: -140, left: 0, right: 0,
                child: IgnorePointer(
                  child: Center(child: AnimatedOpacity(
                    duration: const Duration(milliseconds: 600),
                    opacity: connected ? 1.0 : 0.35,
                    child: Container(
                      width: 420, height: 420,
                      decoration: BoxDecoration(
                        shape: BoxShape.circle,
                        gradient: RadialGradient(colors: [
                          ms.brand.withOpacity(0.16), Colors.transparent],
                          stops: const [0.0, 0.62]),
                      ),
                    ),
                  )),
                ),
              ),
              SingleChildScrollView(
                physics: const AlwaysScrollableScrollPhysics(),
                // 底部留足空间清开悬浮底部导航（extendBody），并保证内容可上滑。
                padding: const EdgeInsets.only(bottom: 110),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    const _Header(),

                    // 运营 banner（通告 / 更新 / 到期）
                    Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 18),
                      child: Column(children: [
                        if (auth.announcement != null) _AnnouncementBanner(data: auth.announcement!),
                        if (auth.updateAvailable) _UpdateBanner(version: auth.latestVersion!),
                        if (auth.daysUntilExpiry != null && auth.daysUntilExpiry! <= 7)
                          _ExpiryBanner(days: auth.daysUntilExpiry!),
                      ]),
                    ),

                    // 大圆环连接钮（含轨道环 / 光点 / 状态 / 计时）
                    _HeroOrb(
                      connected: connected,
                      connecting: connecting,
                      disconnecting: disconnecting,
                      // 已连接副标：优质=当前连接模式(快速/强力/暴力)，免费=计时。
                      elapsed: showShared ? vpn.elapsedFormatted : vpn.modeLabel,
                      onTap: (connecting || disconnecting) ? null : onConnect,
                    ),

                    // secl：连接后出口 IP · 地区 · 运营商；未连接提示语。
                    _SecLine(connected: connected, server: showShared ? null : server,
                      sharedNode: showShared ? sNode : null),

                    // 当前节点卡片
                    Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 18),
                      child: _CurrentNodeCard(
                        flag: flag,
                        label: tr('当前节点', 'Current node'),
                        title: nodeName,
                        tier: showShared ? tr('免费', 'Free') : tr('优质', 'Premium'),
                        premium: !showShared,
                        latencyMs: showShared ? _sharedPing(shared) : server?.displayLatencyMs,
                        onTap: () => context.go('/servers'),
                      ),
                    ),
                    const SizedBox(height: 12),

                    // 三栏数据：延迟 / 下载 / 上传
                    Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 18),
                      child: _StatsRow(
                        pingMs: showShared ? _sharedPing(shared)
                            : (vpn.isConnected ? (vpn.connectedPingMs ?? server?.displayLatencyMs) : server?.displayLatencyMs),
                        // 速率：优质节点读引擎计数；免费节点在原生实现了计量的平台(iOS/macOS
                        // 读 utun 接口字节)也显示，未实现的平台(安卓/Windows)保持「—」。
                        downStr: showShared
                            ? (shared.speedAvailable ? shared.downloadSpeedStr : '—')
                            : (vpn.isConnected ? vpn.downloadSpeedStr : '—'),
                        upStr: showShared
                            ? (shared.speedAvailable ? shared.uploadSpeedStr : '—')
                            : (vpn.isConnected ? vpn.uploadSpeedStr : '—'),
                      ),
                    ),
                    const SizedBox(height: 12),

                    // 实时流量卡（下载/上传速率 + 今日已用 + 火花线），优质/免费统一读引擎计量
                    if (connected)
                      const Padding(
                        padding: EdgeInsets.symmetric(horizontal: 18),
                        child: TrafficCard(),
                      ),
                    if (connected) const SizedBox(height: 12),

                    if (Brand.showSmartRouting)
                      Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 18),
                        child: Opacity(
                          opacity: (connected || connecting) ? 0.45 : 1.0,
                          child: _RoutingModeToggle(
                            mode: vpn.routingMode,
                            onChanged: (m) {
                              if (connected || connecting) {
                                ScaffoldMessenger.of(context).showSnackBar(SnackBar(
                                  content: Text(tr('请先断开连接再切换模式', 'Disconnect first to switch mode')),
                                  duration: const Duration(seconds: 2)));
                                return;
                              }
                              vpn.setRoutingMode(m);
                            },
                          ),
                        ),
                      ),

                    // 底条：免费 → 优质时长 + 看广告；会员 → 尊享会员到期条。
                    if (isPaid) ...[
                      const SizedBox(height: 12),
                      Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 18),
                        child: MemberStrip(expiresAt: auth.subExpiresAt),
                      ),
                    ] else if (auth.isLoggedIn && (vpn.isFreeTrial || usedUp)) ...[
                      const SizedBox(height: 12),
                      Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 18),
                        child: Column(children: [
                          const AdTimeStrip(),
                          if (usedUp) ...[
                            const SizedBox(height: 10),
                            _UseFreeNodeBtn(),
                          ],
                        ]),
                      ),
                    ],

                    if (auth.isSuspended) ...[
                      const SizedBox(height: 12),
                      const Padding(
                        padding: EdgeInsets.symmetric(horizontal: 18),
                        child: _QuotaSuspendedBanner(),
                      ),
                    ],
                  ],
                ),
              ),
            ]),
          ),
        ),
      ),
    );
  }

  Future<void> _showUpdateDialog(BuildContext context,
      {required String version, required bool force, required String url}) async {
    final ms = context.ms;
    if (!force) {
      if (_updateDialogShown) return;
      _updateDialogShown = true;
    }
    await showDialog<void>(
      context: context,
      barrierDismissible: !force,
      builder: (ctx) => PopScope(
        canPop: !force,
        child: AlertDialog(
          backgroundColor: ms.card,
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
          title: Row(children: [
            Icon(Icons.system_update_rounded, color: ms.brand, size: 20),
            const SizedBox(width: 8),
            Text(tr('发现新版本', 'Update available')),
          ]),
          content: Text(
            force
              ? tr('当前版本过旧，需更新到 v$version 才能继续使用。', 'Your version is outdated. Please update to v$version to continue.')
              : tr('新版本 v$version 已发布，建议立即更新以获得最新修复与体验。', 'Version v$version is available. Update now for the latest fixes and improvements.'),
            style: TextStyle(color: ms.textSecondary, fontSize: 13)),
          actions: [
            if (!force)
              TextButton(onPressed: () => Navigator.pop(ctx),
                child: Text(tr('稍后', 'Later'), style: TextStyle(color: ms.textMuted))),
            FilledButton(
              style: FilledButton.styleFrom(backgroundColor: ms.brand),
              onPressed: () => launchUrl(Uri.parse(url), mode: LaunchMode.externalApplication),
              child: Text(tr('立即更新', 'Update now')),
            ),
          ],
        ),
      ),
    );
  }
}

// ── 头部：Logo + 名称 | 明暗切换（.ib 圆角方钮）──────────────────────────
class _Header extends StatelessWidget {
  const _Header();
  @override
  Widget build(BuildContext context) {
    final ms = context.ms;
    final theme = context.watch<ThemeController>();
    return Padding(
      padding: const EdgeInsets.fromLTRB(18, 10, 18, 4),
      child: Row(children: [
        Container(
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(11),
            boxShadow: [BoxShadow(color: ms.brand.withOpacity(0.5),
              blurRadius: 16, offset: const Offset(0, 6))]),
          child: ClipRRect(
            borderRadius: BorderRadius.circular(11),
            child: Image.asset('assets/icon/app_icon.png', width: 38, height: 38, fit: BoxFit.cover)),
        ),
        const SizedBox(width: 10),
        Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text(Brand.isZh ? '镜速' : Brand.appName,
            style: TextStyle(fontSize: 17, fontWeight: FontWeight.w800, letterSpacing: 0.4,
              color: ms.textPrimary)),
          Text('MIRROR SPEED', style: TextStyle(
            fontSize: 8, letterSpacing: 2.6, fontWeight: FontWeight.w600,
            color: ms.textSecondary, fontFamily: 'monospace')),
        ])),
        // 明暗切换（.ib：38×38 圆角方钮）
        GestureDetector(
          onTap: () => theme.toggle(),
          child: Container(
            width: 38, height: 38, alignment: Alignment.center,
            decoration: BoxDecoration(
              color: ms.card, borderRadius: BorderRadius.circular(13),
              border: Border.all(color: ms.cardBorder)),
            child: Icon(theme.isDark ? Icons.light_mode_rounded : Icons.dark_mode_rounded,
              size: 18, color: ms.textPrimary)),
        ),
      ]),
    );
  }
}

// ── 大圆环连接钮（设计稿 .orbw/.orb：轨道环 + 虚线环 + 光点 + 流光环 + 状态）─
class _HeroOrb extends StatefulWidget {
  final bool connected, connecting, disconnecting;
  final String elapsed;
  final VoidCallback? onTap;
  const _HeroOrb({required this.connected, required this.connecting,
    this.disconnecting = false, this.elapsed = '', this.onTap});
  @override State<_HeroOrb> createState() => _HeroOrbState();
}

class _HeroOrbState extends State<_HeroOrb> with TickerProviderStateMixin {
  // 注意：**不要**在这里就 ..repeat()。原先无条件永久运行，即使按钮没在转
  // 控制器照样每帧驱动 AnimatedBuilder 重建 → 界面满帧重绘却什么都没变。
  // 手机上被廉价 GPU 掩盖了，Intel Mac 上实测空闲烧 60~78% CPU。
  // 现在按需启停（见 _syncAnim），且不转时根本不包 AnimatedBuilder。
  late final AnimationController _spin =
      AnimationController(vsync: this, duration: const Duration(milliseconds: 2400));
  late final AnimationController _orbit =
      AnimationController(vsync: this, duration: const Duration(seconds: 40));
  @override void dispose() { _spin.dispose(); _orbit.dispose(); super.dispose(); }

  /// 只在需要转的时候让 ticker 跑。幂等，可每帧调用。
  void _syncAnim({required bool spin, required bool orbit}) {
    if (spin) { if (!_spin.isAnimating) _spin.repeat(); }
    else if (_spin.isAnimating) _spin.stop();
    if (orbit) { if (!_orbit.isAnimating) _orbit.repeat(); }
    else if (_orbit.isAnimating) _orbit.stop();
  }

  @override
  Widget build(BuildContext context) {
    final ms = context.ms;
    final active = widget.connected;
    final busy = widget.connecting || widget.disconnecting;
    // 装饰动画仅移动端开：桌面（macOS/Windows）低配机上实测烧 60~78% CPU。
    final canAnimate = !kIsWeb && !(Platform.isMacOS || Platform.isWindows);
    final spin = canAnimate && widget.connecting;              // 流光环 2.4s
    final orbit = canAnimate && active;                        // 虚线环 + 轨道光点
    _syncAnim(spin: spin, orbit: orbit);

    // ── 流光环（SweepGradient 外圈）：连接中旋转，已连接静止全渐变，未连接素环。
    Widget ring() {
      final Widget ringCircle = active || widget.connecting
          ? Container(width: 184, height: 184, decoration: BoxDecoration(
              shape: BoxShape.circle,
              gradient: SweepGradient(
                colors: active
                    ? [ms.grad[0], ms.grad[1], ms.grad[0]]
                    : [ms.grad[0], ms.grad[1], ms.grad[0], Colors.transparent],
                stops: active ? const [0.0, 0.5, 1.0] : const [0.0, 0.3, 0.6, 0.6001],
              )))
          : Container(width: 184, height: 184, decoration: BoxDecoration(
              shape: BoxShape.circle,
              border: Border.all(color: ms.ringTrack, width: 1.2)));
      if (!spin) return ringCircle;
      return AnimatedBuilder(
        animation: _spin,
        builder: (_, __) => Transform.rotate(
          angle: _spin.value * 2 * math.pi, child: ringCircle));
    }

    // ── 虚线中环（206px，40s 慢转）。
    Widget dashedRing() {
      final d = SizedBox(width: 206, height: 206,
        child: CustomPaint(painter: _DashedCirclePainter(color: ms.ringTrack)));
      if (!orbit) return Opacity(opacity: 0.8, child: d);
      return AnimatedBuilder(
        animation: _orbit,
        builder: (_, __) => Opacity(opacity: 0.8,
          child: Transform.rotate(angle: _orbit.value * 2 * math.pi, child: d)));
    }

    // ── 轨道光点（250px 轨道，连接态可见）：mint 9s 正向 / cyan 14s 反向。
    Widget orbitDot(double turns, Color color) {
      final dot = SizedBox(width: 250, height: 250,
        child: Align(alignment: Alignment.topCenter,
          child: Container(width: 8, height: 8, decoration: BoxDecoration(
            shape: BoxShape.circle, color: color,
            boxShadow: [BoxShadow(color: color, blurRadius: 14)]))));
      return AnimatedBuilder(
        animation: _orbit,
        builder: (_, __) => Transform.rotate(
          angle: _orbit.value * 2 * math.pi * turns, child: dot));
    }

    // ── 核心圆（158px）：径向渐变底 + 电源图标 + 状态 + 计时。
    final isDark = context.read<ThemeController>().isDark;
    final coreColors = active
        ? (isDark ? const [Color(0xFF1C3A35), Color(0xFF07140F)]
                  : const [Color(0xFF2BE0AC), Color(0xFF0C9C79)])
        : (isDark ? const [Color(0xFF1B2326), Color(0xFF0B1114)]
                  : const [Color(0xFFFFFFFF), Color(0xFFE6EEEC)]);
    final contentColor = active
        ? (isDark ? ms.brand : Colors.white)
        : ms.textSecondary;
    final stText = active ? tr('已连接', 'Connected')
        : widget.disconnecting ? tr('断开中', 'Stopping')
        : widget.connecting ? tr('正在连接', 'Connecting')
        : tr('点击连接', 'Tap to connect');
    final tmText = active
        ? (widget.elapsed.isNotEmpty ? widget.elapsed : '00:00')
        : widget.connecting ? tr('握手中…', 'Handshaking…')
        : widget.disconnecting ? '…'
        : tr('未连接', 'Not connected');

    return SizedBox(
      height: 244,
      child: Stack(alignment: Alignment.center, children: [
        // 素轨道环（250px）。
        Container(width: 250, height: 250, decoration: BoxDecoration(
          shape: BoxShape.circle, border: Border.all(color: ms.cardBorder))),
        dashedRing(),
        if (active) ...[
          orbitDot(40 / 9, ms.brand),       // 9s 一圈
          orbitDot(-(40 / 14), ms.brand2),  // 14s 反向
        ],
        // orb 本体：184 渐变环 + 158 核心。
        GestureDetector(
          onTap: widget.onTap,
          child: SizedBox(width: 184, height: 184,
            child: Stack(alignment: Alignment.center, children: [
              ring(),
              AnimatedContainer(
                duration: const Duration(milliseconds: 400),
                width: 158, height: 158,
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  gradient: RadialGradient(
                    center: const Alignment(-0.4, -0.5), radius: 1.15,
                    colors: coreColors),
                  border: Border.all(
                    color: active ? ms.brand.withOpacity(0.35) : ms.ringTrack),
                  boxShadow: active
                      ? [BoxShadow(color: ms.brand.withOpacity(0.45),
                          blurRadius: 60, spreadRadius: -10)]
                      : [BoxShadow(color: Colors.black.withOpacity(isDark ? 0.5 : 0.08),
                          blurRadius: 30, offset: const Offset(0, 15)),
                         const BoxShadow(color: Color(0x0DFFFFFF),
                          blurRadius: 0, offset: Offset(0, -2), spreadRadius: -1)],
                ),
                child: Column(mainAxisAlignment: MainAxisAlignment.center, children: [
                  busy
                      ? SizedBox(width: 40, height: 40,
                          child: CircularProgressIndicator(strokeWidth: 3,
                            color: active ? contentColor : ms.brand))
                      : Icon(Icons.power_settings_new_rounded,
                          size: 40, color: active ? contentColor : ms.textMuted),
                  const SizedBox(height: 5),
                  Text(stText, style: TextStyle(fontSize: 13.5,
                    fontWeight: FontWeight.w700,
                    color: active ? contentColor : ms.textPrimary)),
                  Text(tmText, style: TextStyle(fontSize: 12,
                    fontFamily: 'monospace', letterSpacing: 0.8,
                    color: active
                        ? (isDark ? ms.textSecondary : Colors.white.withOpacity(0.85))
                        : ms.textMuted)),
                ]),
              ),
            ])),
        ),
      ]),
    );
  }
}

// 虚线圆环画笔（.orbw .rg.r2）。
class _DashedCirclePainter extends CustomPainter {
  final Color color;
  _DashedCirclePainter({required this.color});
  @override
  void paint(Canvas canvas, Size size) {
    final paint = Paint()
      ..color = color..strokeWidth = 1.0..style = PaintingStyle.stroke;
    final r = size.width / 2 - 1;
    final c = Offset(size.width / 2, size.height / 2);
    const seg = 5.0, gap = 5.0;
    final step = (seg + gap) / r;
    for (double a = 0; a < 2 * math.pi; a += step) {
      canvas.drawArc(Rect.fromCircle(center: c, radius: r), a, seg / r, false, paint);
    }
  }
  @override
  bool shouldRepaint(covariant _DashedCirclePainter old) => old.color != color;
}

// ── secl：出口安全行（连接后 IP · 地区 · 运营商）──────────────────────────
class _SecLine extends StatefulWidget {
  final bool connected;
  final ServerConfig? server;
  final FreeNode? sharedNode;
  const _SecLine({required this.connected, this.server, this.sharedNode});
  @override State<_SecLine> createState() => _SecLineState();
}

class _SecLineState extends State<_SecLine> {
  String? _ip;
  String _resolvingFor = '';

  // 出口 IP = 所连节点的公网 IP。endpoint 可能是域名 → 本地解析成 IP 显示；
  // 绝不显示域名本身、也绝不显示本机 IP（App 自身流量不一定过隧道，
  // 走外部 IP echo 探测会拿到本机出口，不可靠，已废弃该方案）。
  @override
  void didUpdateWidget(covariant _SecLine old) {
    super.didUpdateWidget(old);
    if (widget.connected && _resolvingFor != _host()) _resolve();
    if (!widget.connected && old.connected) setState(() => _ip = null);
  }

  @override
  void initState() {
    super.initState();
    if (widget.connected) _resolve();
  }

  String _host() =>
      widget.sharedNode?.server ?? widget.server?.endpoint ?? '';

  Future<void> _resolve() async {
    final host = _host();
    if (host.isEmpty) return;
    _resolvingFor = host;
    if (RegExp(r'^\d{1,3}(\.\d{1,3}){3}$').hasMatch(host)) {
      if (mounted) setState(() => _ip = host);
      return;
    }
    try {
      final addrs = await InternetAddress.lookup(host);
      final ip = addrs.firstWhere((a) => a.type == InternetAddressType.IPv4,
          orElse: () => addrs.first).address;
      if (mounted && _resolvingFor == host) setState(() => _ip = ip);
    } catch (_) {}
  }

  @override
  Widget build(BuildContext context) {
    final ms = context.ms;
    if (!widget.connected) {
      return Center(child: Padding(
        padding: const EdgeInsets.only(bottom: 14),
        child: Row(mainAxisSize: MainAxisSize.min, children: [
          Icon(Icons.shield_outlined, size: 13, color: ms.brand),
          const SizedBox(width: 5),
          Text(tr('轻点圆环开始加速', 'Tap the ring to accelerate'),
            style: TextStyle(fontSize: 11.5, color: ms.textSecondary)),
        ])));
    }
    // 地区：免费节点取国家码标签，优质节点取下发数据里的国家+城市。
    String place;
    if (widget.sharedNode != null) {
      final key = freeCountryKey(widget.sharedNode!.name);
      place = key.isNotEmpty ? freeCountryLabel(key, Brand.isZh) : '';
    } else {
      final s = widget.server;
      place = s == null ? ''
          : countryLabel(s.isoCountry, Brand.isZh)
            + (s.location.isNotEmpty ? ' ${s.location}' : '');
    }
    final text = 'IP ${_ip ?? '…'}' + (place.isNotEmpty ? ' · $place' : '');
    return Center(child: Padding(
      padding: const EdgeInsets.only(bottom: 14),
      child: Row(mainAxisSize: MainAxisSize.min, children: [
        Icon(Icons.lock_outline_rounded, size: 13, color: ms.brand),
        const SizedBox(width: 5),
        Flexible(child: Text(text, maxLines: 1, overflow: TextOverflow.ellipsis,
          style: TextStyle(fontSize: 11.5, color: ms.textSecondary,
            fontFamily: 'monospace'))),
      ])));
  }
}

// ── 当前节点卡片（.node：国旗框 + 当前节点 + 名称 + 等级标 + 延迟 + 箭头）───
Color msLatencyColor(BuildContext c, int? ms) {
  final t = c.ms;
  if (ms == null) return t.textMuted;
  return ms < 80 ? t.accentOn : ms < 160 ? t.warn : t.danger;
}

class _CurrentNodeCard extends StatelessWidget {
  final String flag;
  final String label;
  final String title;
  final String tier;
  final bool premium;   // true=优质(薄荷标) / false=免费(灰标)
  final int? latencyMs;
  final VoidCallback onTap;
  const _CurrentNodeCard({
    required this.flag, required this.label, required this.title,
    required this.tier, required this.premium, this.latencyMs, required this.onTap});
  @override
  Widget build(BuildContext context) {
    final ms = context.ms;
    final tierColor = premium ? ms.brand : ms.textMuted;
    return GestureDetector(
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
        decoration: ms.cardDeco(r: 22),
        child: Row(children: [
          Container(width: 40, height: 40, alignment: Alignment.center,
            decoration: BoxDecoration(color: ms.card2, borderRadius: BorderRadius.circular(13),
              border: Border.all(color: ms.cardBorder)),
            child: flag.isNotEmpty
                ? Text(flag, style: const TextStyle(fontSize: 22))
                : Icon(Icons.public_rounded, color: ms.brand, size: 20)),
          const SizedBox(width: 12),
          Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(label, maxLines: 1, overflow: TextOverflow.ellipsis,
              style: TextStyle(fontSize: 11, color: ms.textSecondary)),
            const SizedBox(height: 2),
            Text(title, maxLines: 1, overflow: TextOverflow.ellipsis,
              style: TextStyle(fontSize: 16, fontWeight: FontWeight.w700, color: ms.textPrimary)),
          ])),
          Container(
            margin: const EdgeInsets.only(right: 10),
            padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
            decoration: BoxDecoration(
              color: premium ? ms.brand.withOpacity(0.15) : ms.card2,
              borderRadius: BorderRadius.circular(5)),
            child: Text(tier, style: TextStyle(fontSize: 9.5, fontWeight: FontWeight.w700,
              letterSpacing: 0.4, color: tierColor)),
          ),
          if (latencyMs != null) ...[
            Text('${latencyMs}', style: TextStyle(fontSize: 17, height: 1,
              color: msLatencyColor(context, latencyMs), fontWeight: FontWeight.w700,
              fontFeatures: const [FontFeature.tabularFigures()])),
            Text('ms', style: TextStyle(fontSize: 10.5, fontWeight: FontWeight.w600,
              color: msLatencyColor(context, latencyMs))),
            const SizedBox(width: 6),
          ] else
            Text('—', style: TextStyle(fontSize: 15, color: ms.textMuted)),
          const SizedBox(width: 2),
          Icon(Icons.chevron_right_rounded, color: ms.textMuted, size: 18),
        ]),
      ),
    );
  }
}

// ── 三栏数据（.st3：延迟 / 下载 / 上传，分隔竖线）──────────────────────────
class _StatsRow extends StatelessWidget {
  final int? pingMs;
  final String upStr, downStr;
  const _StatsRow({this.pingMs, required this.upStr, required this.downStr});
  @override
  Widget build(BuildContext context) {
    final ms = context.ms;
    Widget item(String label, String value, String unit) => Expanded(child: Column(children: [
      Text(label, style: TextStyle(fontSize: 11, color: ms.textSecondary)),
      const SizedBox(height: 5),
      RichText(text: TextSpan(children: [
        TextSpan(text: value, style: TextStyle(fontSize: 19, fontWeight: FontWeight.w700,
          letterSpacing: -0.5, color: ms.textPrimary, fontFamily: 'monospace')),
        TextSpan(text: ' $unit', style: TextStyle(fontSize: 10.5,
          fontWeight: FontWeight.w600, color: ms.textSecondary)),
      ])),
    ]));
    final div = Container(width: 1, height: 30, color: ms.divider);
    // 解析 "288 KB/s" → value + unit。
    List<String> sp(String s) {
      final i = s.indexOf(' ');
      return i < 0 ? [s, ''] : [s.substring(0, i), s.substring(i + 1)];
    }
    final up = sp(upStr), down = sp(downStr);
    return Container(
      padding: const EdgeInsets.symmetric(vertical: 14),
      decoration: ms.cardDeco(r: 22),
      child: Row(children: [
        item(tr('延迟', 'Ping'), pingMs != null ? '$pingMs' : '--', 'ms'),
        div,
        item(tr('下载', 'Download'), down[0], down[1]),
        div,
        item(tr('上传', 'Upload'), up[0], up[1]),
      ]),
    );
  }
}

// ── 智能 / 全局 模式切换（seg4：单容器两段胶囊，选中薄荷染色）────────────────
class _RoutingModeToggle extends StatelessWidget {
  final RoutingMode mode;
  final ValueChanged<RoutingMode> onChanged;
  const _RoutingModeToggle({required this.mode, required this.onChanged});
  @override
  Widget build(BuildContext context) {
    final ms = context.ms;
    Widget seg(String label, bool selected, VoidCallback onTap) => Expanded(
      child: GestureDetector(
        onTap: onTap,
        behavior: HitTestBehavior.opaque,
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 160),
          padding: const EdgeInsets.symmetric(vertical: 10),
          alignment: Alignment.center,
          decoration: BoxDecoration(
            color: selected ? ms.brand.withOpacity(0.15) : Colors.transparent,
            borderRadius: BorderRadius.circular(12),
            boxShadow: selected ? [BoxShadow(color: ms.brand.withOpacity(0.25),
              blurRadius: 16, offset: const Offset(0, 4), spreadRadius: -4)] : null,
          ),
          child: Text(label, style: TextStyle(
            fontSize: 13.5, fontWeight: FontWeight.w600,
            color: selected ? ms.brand : ms.textMuted)),
        ),
      ),
    );
    return Container(
      padding: const EdgeInsets.all(4),
      decoration: ms.cardDeco(r: 16),
      child: Row(children: [
        seg(tr('智能模式', 'Smart'), mode == RoutingMode.smart, () => onChanged(RoutingMode.smart)),
        seg(tr('全局模式', 'Global'), mode == RoutingMode.global, () => onChanged(RoutingMode.global)),
      ]),
    );
  }
}

// ── 免费时长用完后的「直接使用免费服务器」按钮 ────────────────────────────
class _UseFreeNodeBtn extends StatelessWidget {
  @override
  Widget build(BuildContext context) {
    final ms = context.ms;
    return SizedBox(width: double.infinity, child: OutlinedButton.icon(
      onPressed: () async {
        final shared = context.read<SharedNodeProvider>();
        await shared.connectBest();
        if (shared.error != null && !shared.isConnected) {
          rootMessengerKey.currentState?.showSnackBar(SnackBar(
            content: Text(shared.error!), backgroundColor: ms.danger,
            duration: const Duration(seconds: 4)));
        }
      },
      icon: Icon(Icons.wifi_rounded, size: 18, color: ms.textPrimary),
      label: Text(tr('直接使用免费服务器', 'Use a free server'),
        style: TextStyle(fontSize: 14, fontWeight: FontWeight.w600, color: ms.textPrimary)),
      style: OutlinedButton.styleFrom(side: BorderSide(color: ms.cardBorder),
        padding: const EdgeInsets.symmetric(vertical: 10),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14))),
    ));
  }
}

// ── 运营 banners（主题感知，简化）─────────────────────────────────────────
class _UpdateBanner extends StatelessWidget {
  final String version;
  const _UpdateBanner({required this.version});
  @override
  Widget build(BuildContext context) {
    final ms = context.ms;
    return _BannerBox(color: ms.brand, icon: Icons.system_update_rounded,
      text: tr('发现新版本 v$version，点击前往下载更新', 'New version v$version — tap to update'),
      trailing: tr('更新 →', 'Update →'),
      onTap: () => launchUrl(Uri.parse('https://www.mirrorspeed.com/download'), mode: LaunchMode.externalApplication));
  }
}

class _AnnouncementBanner extends StatelessWidget {
  final Map<String, dynamic> data;
  const _AnnouncementBanner({required this.data});
  @override
  Widget build(BuildContext context) {
    final ms = context.ms;
    final title = (data['title'] ?? '') as String;
    final body  = (data['body']  ?? '') as String;
    final level = (data['level'] ?? 'info') as String;
    final color = level == 'warning' ? ms.warn : level == 'critical' ? ms.danger : ms.brand;
    final url   = data['url'] as String?;
    return _BannerBox(color: color, icon: Icons.campaign_rounded,
      text: [title, body].where((s) => s.isNotEmpty).join('  '),
      onTap: (url != null && url.isNotEmpty)
          ? () => launchUrl(Uri.parse(url), mode: LaunchMode.externalApplication) : null);
  }
}

class _ExpiryBanner extends StatelessWidget {
  final int days;
  const _ExpiryBanner({required this.days});
  @override
  Widget build(BuildContext context) {
    final ms = context.ms;
    final isUrgent = days <= 2;
    final color = isUrgent ? ms.danger : ms.warn;
    final text = days == 0
        ? tr('您的订阅今天到期，请尽快续费', 'Your subscription expires today — please renew')
        : tr('您的订阅将在 $days 天后到期', 'Your subscription expires in $days days');
    return _BannerBox(color: color, icon: isUrgent ? Icons.warning_rounded : Icons.access_time_rounded,
      text: text, trailing: tr('续费 →', 'Renew →'), onTap: () => openPortal('/dashboard/billing'));
  }
}

class _BannerBox extends StatelessWidget {
  final Color color; final IconData icon; final String text; final String? trailing; final VoidCallback? onTap;
  const _BannerBox({required this.color, required this.icon, required this.text, this.trailing, this.onTap});
  @override
  Widget build(BuildContext context) {
    final w = Container(
      width: double.infinity,
      margin: const EdgeInsets.only(top: 10, bottom: 4),
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
      decoration: BoxDecoration(color: color.withOpacity(0.10), borderRadius: BorderRadius.circular(18),
        border: Border.all(color: color.withOpacity(0.25))),
      child: Row(children: [
        Icon(icon, color: color, size: 16), const SizedBox(width: 8),
        Expanded(child: Text(text, style: TextStyle(color: msNow.textSecondary, fontSize: 11.5, height: 1.4))),
        if (trailing != null) Text(trailing!, style: TextStyle(color: color, fontSize: 12, fontWeight: FontWeight.bold)),
      ]),
    );
    return onTap == null ? w : GestureDetector(onTap: onTap, child: w);
  }
}

class _QuotaSuspendedBanner extends StatelessWidget {
  const _QuotaSuspendedBanner();
  @override
  Widget build(BuildContext context) {
    final ms = context.ms;
    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(color: ms.gold.withOpacity(0.12), borderRadius: BorderRadius.circular(18),
        border: Border.all(color: ms.gold.withOpacity(0.35))),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Row(children: [
          Icon(Icons.info_outline_rounded, color: ms.gold, size: 18), const SizedBox(width: 8),
          Expanded(child: Text(tr('今日流量已达上限', "Today's data limit reached"),
            style: TextStyle(color: ms.gold, fontWeight: FontWeight.w700, fontSize: 14))),
        ]),
        const SizedBox(height: 6),
        Text(tr('已超出当日免费流量阈值。请明日自动刷新，或升级会员享不限流量。',
               'You reached the daily free-data threshold. It resets tomorrow, or upgrade for unlimited data.'),
          style: TextStyle(color: ms.textSecondary, fontSize: 12.5, height: 1.4)),
        const SizedBox(height: 12),
        SizedBox(width: double.infinity, child: OutlinedButton(
          onPressed: () => context.push('/vip'),
          style: OutlinedButton.styleFrom(foregroundColor: ms.gold, side: BorderSide(color: ms.gold.withOpacity(0.6)),
            padding: const EdgeInsets.symmetric(vertical: 11)),
          child: Text(tr('升级会员', 'Upgrade')))),
      ]),
    );
  }
}

// 共享节点当前测速延迟。
int? _sharedPing(SharedNodeProvider s) {
  final n = s.active ?? s.selected;
  if (n == null) return null;
  final l = s.latencyOf(n);
  return (l != null && l >= 0) ? l : null;
}

// 共享节点名称（不含旗帜，国旗单独放卡片左侧框）：「本地化国家 · IP」。
String _sharedNodeName(FreeNode n) {
  final key = freeCountryKey(n.name);
  final country = freeCountryLabel(key, Brand.isZh);
  final ip = freeLineName(n.name, n.server);
  return key.isEmpty ? ip : '$country · $ip';
}
