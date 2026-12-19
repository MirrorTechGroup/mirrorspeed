import 'invite_screen.dart';
import 'app_proxy_screen.dart';
import 'usage_stats_screen.dart';
import '../services/iap_service.dart';
import '../services/app_proxy_store.dart';
import '../utils/dns_region.dart';
import 'dart:io' show Platform;
import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:go_router/go_router.dart';
import 'package:provider/provider.dart';
import 'package:url_launcher/url_launcher.dart';
import 'package:flutter_svg/flutter_svg.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import '../providers/auth_provider.dart';
import '../providers/vpn_provider.dart';
import '../services/api_service.dart';
import '../services/ad_service.dart';
import '../services/app_links_service.dart';
import '../services/free_node_service.dart';
import '../models/app_link.dart';
import '../brand.dart';
import '../theme.dart';
import '../version.dart';
import '../utils/portal_link.dart';
import '../utils/accel_store.dart';
import '../utils/net_options_store.dart';

class ProfileScreen extends StatefulWidget {
  const ProfileScreen({super.key});
  @override State<ProfileScreen> createState() => _ProfileScreenState();
}

class _ProfileScreenState extends State<ProfileScreen> {
  @override
  Widget build(BuildContext context) {
    final auth  = context.watch<AuthProvider>();
    final vpn   = context.watch<VpnProvider>();
    final user  = Supabase.instance.client.auth.currentUser;
    final email = user?.email ?? '—';
    final isPaid = auth.isPaid;

    // 未登录：显示登录引导（#7，登录是可选的，从这里发起）
    if (!auth.isLoggedIn) {
      return Scaffold(
        backgroundColor: msNow.bg,
        appBar: AppBar(
          backgroundColor: Colors.transparent, elevation: 0,
          title: Text(tr('个人中心','Profile'),
            style: TextStyle(fontSize: 17, fontWeight: FontWeight.bold)),
          centerTitle: true,
        ),
        body: SafeArea(
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 24),
            child: Column(mainAxisAlignment: MainAxisAlignment.center, children: [
              Container(
                width: 72, height: 72,
                decoration: BoxDecoration(
                  gradient: LinearGradient(colors: [msNow.brand, kBrandDark]),
                  borderRadius: BorderRadius.circular(20),
                ),
                child: Icon(Icons.person_outline_rounded, size: 36, color: msNow.textPrimary),
              ),
              const SizedBox(height: 20),
              Text(tr('登录后开始加速', 'Sign in to get started'),
                style: const TextStyle(fontSize: 17, fontWeight: FontWeight.bold)),
              const SizedBox(height: 8),
              Text(tr('邮箱验证码登录，免费用户每日有时长额度',
                      'Email code sign-in. Free users get daily time.'),
                textAlign: TextAlign.center,
                style: TextStyle(color: msNow.textSecondary.withOpacity(0.5), fontSize: 13)),
              const SizedBox(height: 28),
              SizedBox(
                width: double.infinity,
                child: FilledButton.icon(
                  onPressed: () => context.go('/login'),
                  style: FilledButton.styleFrom(
                    backgroundColor: msNow.brand,
                    shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
                    padding: const EdgeInsets.symmetric(vertical: 16),
                  ),
                  icon: const Icon(Icons.login_rounded, size: 20),
                  label: Text(tr('登录 / 注册', 'Sign in / Sign up'),
                    style: const TextStyle(fontSize: 15, fontWeight: FontWeight.bold)),
                ),
              ),
              const SizedBox(height: 24),
              Text('MirrorSpeed VPN  v$kAppVersion',
                style: TextStyle(color: msNow.textSecondary.withOpacity(0.25), fontSize: 12)),
            ]),
          ),
        ),
      );
    }

    final theme = context.watch<ThemeController>();
    final ms = context.ms;
    return Scaffold(
      backgroundColor: ms.bg,
      body: SafeArea(
        bottom: false,
        child: SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(18, 0, 18, 110),
          child: Column(
            children: [
              // .top：h2 + 明暗切换（.ib 圆角方钮），与其他 tab 页一致。
              Padding(
                padding: const EdgeInsets.fromLTRB(0, 14, 0, 14),
                child: Row(children: [
                  Text(tr('我的','Me'),
                    style: TextStyle(fontSize: 24, fontWeight: FontWeight.w800,
                      letterSpacing: -0.2, color: ms.textPrimary)),
                  const Spacer(),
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
              ),

              // ── 用户信息卡片（头像 + 邮箱 + 徽标 + 续费 | 到期/设备）──
              _InfoCard(children: [
                _AvatarRow(email: email, isPaid: isPaid),
                _MetaRow(
                  expiresAt: auth.subExpiresAt,
                  deviceCount: auth.configs.length,
                  deviceMax: isPaid ? 8 : 4,
                  onDelete: () => _confirmDeleteAccount(context),
                ),
              ]),

              const SizedBox(height: 16),

              // ── 免费试用时长（按时间 #3）──────────────────────
              if (vpn.isFreeTrial) ...[
                _QuotaSection(
                  remainingSec: vpn.trialRemainingSec,
                  totalSec:     vpn.trialTotalSec,
                  exceeded:     vpn.quotaExceeded,
                ),
                const SizedBox(height: 16),
              ],

              // ── 升级卡片（免费用户）─────────────────────────
              if (!isPaid) ...[
                _UpgradeCard(),
                const SizedBox(height: 16),
              ],

              // 邀请好友已移至「设置 → 邀请好友」子页面（避免每次进「我的」重拉拖慢）。

              const SizedBox(height: 16),

              // ── 连接（只读信息，合并自原「设置」页）──────────────
              _SectionLabel(tr('连接', 'Connection')),
              _InfoCard(children: [
                _ConnModeRow(vpn: vpn),
                const _DnsRegionRow(),
                _InfoRow(icon: Icons.shield_outlined,    label: tr('加速协议', 'Acceleration protocol'),     value: 'MirrorTunnel V1.0'),
                _InfoRow(icon: Icons.lock_outline,       label: tr('加密', 'Encryption'),   value: 'ChaCha20'),
                _InfoRow(icon: Icons.blur_on_rounded,    label: tr('流量混淆', 'Obfuscation'), value: tr('已开启', 'On')),
              ]),

              const SizedBox(height: 16),

              // ── 加速与安全（多路复用/抗丢包默认开；其余按需 opt-in；改动重连生效）──
              _SectionLabel(tr('加速与安全 · 修改后重连生效', 'Acceleration & security · reconnect to apply')),
              _InfoCard(children: [
                _SwitchRow(
                  icon:  Icons.merge_type_rounded,
                  label: tr('连接多路复用', 'Connection multiplexing'),
                  hint:  tr('多条流复用少量连接，降握手暴露与重连开销（smux）',
                            'Multiplex streams over fewer connections (smux)'),
                  load:  AccelStore.mux,  save: AccelStore.setMux,  initial: true,
                ),
                _SwitchRow(
                  icon:  Icons.rocket_launch_outlined,
                  label: tr('抗丢包加速', 'Loss-resistant boost'),
                  hint:  tr('固定速率发包、无视丢包，治被封线路的限速（Brutal）',
                            'Fixed-rate congestion control (Brutal)'),
                  load:  AccelStore.brutal, save: AccelStore.setBrutal, initial: true,
                ),
                _SwitchRow(
                  icon:  Icons.shield_moon_outlined,
                  label: tr('增强断网保护', 'Kill switch'),
                  hint:  tr('严格路由：隧道在而代理断时也阻断逃逸流量（需重连生效）',
                            'Strict routing: block traffic escaping the tunnel (reconnect to apply)'),
                  load:  NetOptionsStore.killSwitch, save: NetOptionsStore.setKillSwitch, initial: false,
                ),
                _SwitchRow(
                  icon:  Icons.flash_on_outlined,
                  label: tr('fakeip 加速', 'Fake-IP'),
                  hint:  tr('DNS 返回假 IP、按域名直接分流，省真实 DNS 往返（本地缓存 1024 条，需重连生效）',
                            'Return fake IPs & route by domain; faster (1024-entry cache, reconnect to apply)'),
                  load:  NetOptionsStore.fakeip, save: NetOptionsStore.setFakeip, initial: false,
                ),
                _SwitchRow(
                  icon:  Icons.enhanced_encryption_outlined,
                  label: tr('安全 DNS', 'Secure DNS'),
                  hint:  tr('远端解析改用 DoH 加密（而非明文），防窥探（需重连生效）',
                            'Encrypt resolver queries with DoH (reconnect to apply)'),
                  load:  NetOptionsStore.secureDns, save: NetOptionsStore.setSecureDns, initial: false,
                ),
                _SwitchRow(
                  icon:  Icons.vpn_lock_outlined,
                  label: tr('防 DNS 泄漏', 'DNS leak protection'),
                  hint:  tr('所有域名解析都经隧道，不走本地明文 DNS（国内站点可能略慢，需重连生效）',
                            'Resolve all domains through the tunnel (reconnect to apply)'),
                  load:  NetOptionsStore.dnsLeak, save: NetOptionsStore.setDnsLeak, initial: false,
                ),
              ]),

              const SizedBox(height: 16),

              // ── 通用（外观 / 语言）────────────────────────────
              _SectionLabel(tr('通用', 'General')),
              _InfoCard(children: const [
                _AppearanceRow(),
                _LanguageRow(),
              ]),

              const SizedBox(height: 16),

              // ── 更多 ────────────────────────────────────────
              _SectionLabel(tr('更多', 'More')),
              _InfoCard(children: [
                _ActionRow(
                  icon:  Icons.bar_chart_rounded,
                  label: tr('流量统计', 'Traffic stats'),
                  onTap: () => Navigator.of(context).push(
                      MaterialPageRoute(builder: (_) => const UsageStatsScreen())),
                ),
                _ActionRow(
                  icon:  Icons.card_giftcard_rounded,
                  label: tr('邀请好友', 'Invite friends'),
                  onTap: () => Navigator.of(context).push(
                      MaterialPageRoute(builder: (_) => const InviteScreen())),
                ),
                if (AppProxyStore.supported)
                  _ActionRow(
                    icon:  Icons.apps_rounded,
                    label: tr('分应用代理', 'Per-app proxy'),
                    onTap: () => Navigator.of(context).push(
                        MaterialPageRoute(builder: (_) => const AppProxyScreen())),
                  ),
                _ActionRow(
                  icon:  Icons.error_outline_rounded,
                  label: vpn.error != null || auth.error != null
                      ? tr('错误信息 ●', 'Error info ●')
                      : tr('错误信息', 'Error info'),
                  onTap: () => _showErrorInfo(context),
                ),
                _ActionRow(
                  icon:  Icons.open_in_new_rounded,
                  label: tr('管理订阅', 'Manage subscription'),
                  onTap: () => openPortal('/dashboard'),
                ),
                _ActionRow(
                  icon:  Icons.privacy_tip_outlined,
                  label: tr('隐私政策', 'Privacy Policy'),
                  onTap: () => launchUrl(
                    Uri.parse('https://mirrorspeed.com/privacy'),
                    mode: LaunchMode.externalApplication,
                  ),
                ),
                _ActionRow(
                  icon:  Icons.description_outlined,
                  label: tr('服务条款', 'Terms of Service'),
                  onTap: () => launchUrl(
                    Uri.parse('https://mirrorspeed.com/terms'),
                    mode: LaunchMode.externalApplication,
                  ),
                ),
                _ActionRow(
                  icon:  Icons.help_outline_rounded,
                  label: tr('使用帮助', 'Help'),
                  onTap: () => context.push('/help'),   // 应用内 FAQ
                ),
              ]),

              const SizedBox(height: 16),

              // ── 退出登录（.lo：卡片底 + 红字居中）───────────────
              GestureDetector(
                onTap: () async {
                  final ok = await _confirmLogout(context);
                  if (!ok) return;
                  if (vpn.isConnected) await vpn.disconnect();
                  await auth.signOut();
                },
                child: Container(
                  width: double.infinity,
                  padding: const EdgeInsets.symmetric(vertical: 14),
                  decoration: msNow.cardDeco(r: 18),
                  child: Row(mainAxisAlignment: MainAxisAlignment.center, children: [
                    const Icon(Icons.logout_rounded, size: 18, color: kDanger),
                    const SizedBox(width: 6),
                    Text(tr('退出登录', 'Sign out'),
                      style: const TextStyle(color: kDanger, fontSize: 14,
                        fontWeight: FontWeight.w600)),
                  ]),
                ),
              ),

              const SizedBox(height: 10),

              // ── 退出程序（断开 VPN 并退出）：与退出登录同款卡片条，
              // 用次要色而非红色（退出程序不是危险操作）。
              GestureDetector(
                onTap: () => _confirmExitApp(context),
                child: Container(
                  width: double.infinity,
                  padding: const EdgeInsets.symmetric(vertical: 14),
                  decoration: msNow.cardDeco(r: 18),
                  child: Row(mainAxisAlignment: MainAxisAlignment.center, children: [
                    Icon(Icons.power_settings_new_rounded, size: 18,
                      color: msNow.textSecondary),
                    const SizedBox(width: 6),
                    Text(tr('退出程序', 'Exit app'),
                      style: TextStyle(color: msNow.textSecondary, fontSize: 14,
                        fontWeight: FontWeight.w600)),
                  ]),
                ),
              ),

              const SizedBox(height: 16),

              // ── 相关资源：portal /api/app/links.json 下发，按版本固化 ──
              const _ResourcesSection(),

              const SizedBox(height: 24),

              Text('MirrorSpeed VPN  v$kAppVersion',
                style: TextStyle(color: msNow.textSecondary.withOpacity(0.25),
                  fontSize: 12)),
              const SizedBox(height: 8),
            ],
          ),
        ),
      ),
    );
  }


  // 退出程序：断开 VPN（清理隧道/路由）后退出 App。
  Future<void> _confirmExitApp(BuildContext context) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: msNow.card,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
        title: Text(tr('退出程序', 'Exit app')),
        content: Text(tr('该操作将会断开 VPN 并退出程序。',
                         'This will disconnect the VPN and exit the app.'),
          style: TextStyle(color: msNow.textSecondary, fontSize: 13)),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false),
            child: Text(tr('取消', 'Cancel'), style: TextStyle(color: msNow.textMuted))),
          TextButton(onPressed: () => Navigator.pop(ctx, true),
            child: Text(tr('退出', 'Exit'), style: const TextStyle(color: kDanger))),
        ],
      ),
    ) ?? false;
    if (!ok) return;
    try { await context.read<VpnProvider>().disconnect(); } catch (_) {}
    await Future.delayed(const Duration(milliseconds: 500));  // 等原生隧道拆除
    await SystemNavigator.pop();
  }

  // ── 删除账号（App Store 审核指南 5.1.1(v)）───────────────────
  //
  // 要求「App 内可删」，且必须是真删除、不可逆。流程：
  //   二次确认（需手动输入 DELETE，防误触）→ 调 DELETE /api/account
  //   → 服务端摘节点凭证 + 取消订阅 + 删 auth 用户（级联清库）
  //   → 本地断开隧道 + 登出。
  // 订阅取消失败时服务端返回 502 且**不删账号**，这里把 message 原样提示用户。
  Future<void> _confirmDeleteAccount(BuildContext context) async {
    final ctrl = TextEditingController();
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setLocal) => AlertDialog(
          backgroundColor: msNow.card,
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
          title: Text(tr('删除账号', 'Delete account')),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                tr('此操作不可撤销。你的账号、订阅记录、已注册设备与节点凭证将被永久删除，'
                   '且无法恢复。',
                   'This cannot be undone. Your account, subscription records, registered '
                   'devices and VPN credentials will be permanently deleted and cannot be '
                   'recovered.'),
                style: TextStyle(color: msNow.textSecondary, fontSize: 13),
              ),
              const SizedBox(height: 12),
              Text(
                tr('若你通过 App Store 订阅，自动续订需另在「设置 → Apple 账户 → 订阅」中取消。',
                   'If you subscribed via the App Store, cancel the auto-renewal separately '
                   'in Settings → Apple Account → Subscriptions.'),
                style: TextStyle(color: msNow.textMuted, fontSize: 12),
              ),
              const SizedBox(height: 16),
              Text(tr('请输入 DELETE 以确认：', 'Type DELETE to confirm:'),
                style: TextStyle(color: msNow.textSecondary, fontSize: 13)),
              const SizedBox(height: 6),
              TextField(
                controller: ctrl,
                autocorrect: false,
                textCapitalization: TextCapitalization.characters,
                decoration: const InputDecoration(hintText: 'DELETE', isDense: true),
                onChanged: (_) => setLocal(() {}),
              ),
            ],
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: Text(tr('取消', 'Cancel'), style: TextStyle(color: msNow.textMuted)),
            ),
            TextButton(
              onPressed: ctrl.text.trim().toUpperCase() == 'DELETE'
                  ? () => Navigator.pop(ctx, true)
                  : null,
              child: Text(tr('永久删除', 'Delete permanently'),
                style: const TextStyle(color: kDanger)),
            ),
          ],
        ),
      ),
    ) ?? false;
    if (!confirmed || !context.mounted) return;

    // await 之后 context 可能已失效（删除成功会触发登出→路由跳转），
    // 所以先把需要的对象取出来，后面不再经 context 读 provider。
    final vpn       = context.read<VpnProvider>();
    final auth      = context.read<AuthProvider>();
    final navigator = Navigator.of(context);
    final messenger = ScaffoldMessenger.of(context);

    showDialog(
      context: context,
      barrierDismissible: false,
      builder: (_) => const Center(child: CircularProgressIndicator()),
    );

    try {
      final res = await ApiService.instance.deleteAccount();
      try { await vpn.disconnect(); } catch (_) {}
      await auth.signOut();
      navigator.pop();                             // 关掉进度圈
      final appleNotice = res['apple_subscription_notice'] == true;
      messenger.showSnackBar(SnackBar(
        content: Text(appleNotice
            ? tr('账号已删除。请记得在「设置 → Apple 账户 → 订阅」中取消自动续订。',
                 'Account deleted. Remember to cancel auto-renewal in Settings → Apple Account → Subscriptions.')
            : tr('账号已删除。', 'Account deleted.')),
        duration: const Duration(seconds: 8),
      ));
    } catch (e) {
      navigator.pop();
      messenger.showSnackBar(SnackBar(
        content: Text(e.toString().replaceFirst('Exception: ', '')),
        duration: const Duration(seconds: 8),
      ));
    }
  }

  Future<bool> _confirmLogout(BuildContext context) async {
    return await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: msNow.card,
        shape:           RoundedRectangleBorder(
                           borderRadius: BorderRadius.circular(16)),
        title:           Text(tr('退出登录', 'Sign out')),
        content:         Text(tr('确定要退出当前账号吗？', 'Sign out of this account?'),
                           style: TextStyle(color: msNow.textSecondary)),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: Text(tr('取消', 'Cancel'), style: TextStyle(color: msNow.textMuted)),
          ),
          TextButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: Text(tr('退出', 'Sign out'), style: const TextStyle(color: kDanger)),
          ),
        ],
      ),
    ) ?? false;
  }
}

// ── 信息卡片容器 ──────────────────────────────────────────────
class _InfoCard extends StatelessWidget {
  final List<Widget> children;
  const _InfoCard({required this.children});

  @override
  Widget build(BuildContext context) => Container(
    decoration: msNow.cardDeco(r: 20),
    clipBehavior: Clip.antiAlias,
    child: Column(children: children),
  );
}

// ── 头像行 ────────────────────────────────────────────────────
class _AvatarRow extends StatelessWidget {
  final String email;
  final bool   isPaid;
  const _AvatarRow({required this.email, required this.isPaid});

  @override
  Widget build(BuildContext context) {
    final initial = email.isNotEmpty ? email[0].toUpperCase() : '?';
    final onBrand = Theme.of(context).brightness == Brightness.dark ? Colors.black : Colors.white;
    final chipColor = isPaid ? msNow.gold : msNow.textMuted;
    return Padding(
      padding: const EdgeInsets.all(16),
      child: Row(children: [
        // 头像（渐变 + 付费会员金色角标）
        SizedBox(
          width: 56, height: 56,
          child: Stack(clipBehavior: Clip.none, children: [
            Container(
              width: 54, height: 54,
              decoration: BoxDecoration(
                gradient: LinearGradient(
                  colors: [msNow.brand, msNow.accentOn],
                  begin: Alignment.topLeft, end: Alignment.bottomRight),
                borderRadius: BorderRadius.circular(18),
              ),
              alignment: Alignment.center,
              child: Text(initial,
                style: TextStyle(fontSize: 22, fontWeight: FontWeight.w800, color: onBrand)),
            ),
            if (isPaid)
              Positioned(right: -2, bottom: -2, child: Container(
                width: 20, height: 20,
                decoration: BoxDecoration(
                  gradient: const LinearGradient(colors: [Color(0xFFF8E2AA), Color(0xFFD6A65A)]),
                  shape: BoxShape.circle,
                  border: Border.all(color: msNow.card, width: 2.5)),
                child: const Icon(Icons.star_rounded, size: 11, color: Color(0xFF2A1B05)))),
          ]),
        ),
        const SizedBox(width: 14),
        Expanded(child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(email,
              maxLines: 1, overflow: TextOverflow.ellipsis,
              style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w700)),
            const SizedBox(height: 5),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
              decoration: BoxDecoration(
                color:         chipColor.withOpacity(0.15),
                borderRadius:  BorderRadius.circular(20),
                border:        Border.all(color: chipColor.withOpacity(0.35)),
              ),
              child: Text(
                isPaid ? tr('✦ 尊享会员', '✦ Premium') : tr('免费用户', 'Free'),
                style: TextStyle(fontSize: 11, fontWeight: FontWeight.w700, color: chipColor),
              ),
            ),
          ],
        )),
        const SizedBox(width: 10),
        // 续费（会员）/ 升级（免费）
        GestureDetector(
          onTap: () => context.push('/vip'),
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 13, vertical: 8),
            decoration: BoxDecoration(
              gradient: const LinearGradient(colors: [Color(0xFFF8E2AA), Color(0xFFD6A65A)]),
              borderRadius: BorderRadius.circular(12)),
            child: Text(isPaid ? tr('续费', 'Renew') : tr('升级', 'Upgrade'),
              style: const TextStyle(fontSize: 12.5, fontWeight: FontWeight.w800, color: Color(0xFF2A1B05))),
          ),
        ),
      ]),
    );
  }
}

// ── 账号卡底部三栏（.mrow：到期 | 设备 | 删除账号）────────────────────
class _MetaRow extends StatelessWidget {
  final DateTime? expiresAt;
  final int deviceCount, deviceMax;
  final VoidCallback onDelete;   // 删除账号确认流程（宿主传入）
  const _MetaRow({required this.expiresAt, required this.deviceCount,
    required this.deviceMax, required this.onDelete});

  @override
  Widget build(BuildContext context) {
    final ms = context.ms;
    final d = expiresAt;
    final expiry = d == null ? '—'
        : '${d.year}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}';
    Widget cell(String label, String value) => Expanded(child: Column(children: [
      Text(label, style: TextStyle(fontSize: 10.5, color: ms.textSecondary)),
      const SizedBox(height: 4),
      Text(value, style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w700,
        color: ms.textPrimary, fontFamily: 'monospace')),
    ]));
    return Container(
      margin: const EdgeInsets.fromLTRB(14, 0, 14, 14),
      padding: const EdgeInsets.only(top: 12),
      decoration: BoxDecoration(
        border: Border(top: BorderSide(color: ms.divider))),
      child: Row(children: [
        cell(tr('到期', 'Expires'), expiry),
        Container(width: 1, height: 30, color: ms.divider),
        cell(tr('设备', 'Devices'), '$deviceCount / $deviceMax'),
        Container(width: 1, height: 30, color: ms.divider),
        // 删除账号（App Store 5.1.1(v) 要求 App 内入口可达）：第三格，红字。
        Expanded(child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: onDelete,
          child: Column(children: [
            Text(tr('账号', 'Account'),
              style: TextStyle(fontSize: 10.5, color: ms.textSecondary)),
            const SizedBox(height: 4),
            Text(tr('删除账号', 'Delete'),
              style: const TextStyle(fontSize: 12.5, fontWeight: FontWeight.w700,
                color: kDanger)),
          ]),
        )),
      ]),
    );
  }
}

// .li>i：30px 圆角图标框（card2 底 + mut 图标）。
Widget _liIcon(IconData icon) => Container(
  width: 30, height: 30, alignment: Alignment.center,
  decoration: BoxDecoration(color: msNow.card2, borderRadius: BorderRadius.circular(10)),
  child: Icon(icon, size: 16, color: msNow.textMuted));

// ── 相关资源（portal /api/app/links.json 下发，AppLinksService 按版本固化）──
// 图标：github/telegram/x 用打包的 SVG（白图→染成 mut 色）；airlane/poolvip 及
// 服务端新增的未知 key 用 Material 图标兜底，保证不下发新 App 也能渲染。
class _ResourcesSection extends StatefulWidget {
  const _ResourcesSection();
  @override State<_ResourcesSection> createState() => _ResourcesSectionState();
}

class _ResourcesSectionState extends State<_ResourcesSection> {
  List<AppLink> _links = AppLinksService.instance.links;

  @override
  void initState() {
    super.initState();
    AppLinksService.instance.load().then((l) {
      if (mounted) setState(() => _links = l);
    });
  }

  static const _svgKeys = {'github', 'telegram', 'x'};
  static const _fallbackIcons = <String, IconData>{
    'airlane': Icons.cloud_outlined,
    'poolvip': Icons.diamond_outlined,
  };

  Widget _icon(AppLink l) {
    if (_svgKeys.contains(l.key)) {
      return SvgPicture.asset('assets/icon/${l.key}.svg', width: 20, height: 20,
        colorFilter: ColorFilter.mode(msNow.textMuted, BlendMode.srcIn));
    }
    return Icon(_fallbackIcons[l.key] ?? Icons.link_rounded,
      size: 20, color: msNow.textMuted);
  }

  @override
  Widget build(BuildContext context) {
    final ms = context.ms;
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      Padding(
        padding: const EdgeInsets.only(left: 6, bottom: 8),
        child: Text(tr('相关资源', 'Resources'),
          style: TextStyle(fontSize: 11.5, fontWeight: FontWeight.w700,
            color: ms.textSecondary.withOpacity(0.5))),
      ),
      Container(
        width: double.infinity,
        padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 14),
        decoration: msNow.cardDeco(r: 18),
        child: Row(children: [
          for (final l in _links)
            Expanded(child: GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTap: () => launchUrl(Uri.parse(l.url),
                mode: LaunchMode.externalApplication),
              child: Column(children: [
                Container(
                  width: 38, height: 38, alignment: Alignment.center,
                  decoration: BoxDecoration(
                    color: ms.card2, borderRadius: BorderRadius.circular(12)),
                  child: _icon(l)),
                const SizedBox(height: 6),
                Text(l.label,
                  style: TextStyle(fontSize: 10, color: ms.textSecondary),
                  maxLines: 1, overflow: TextOverflow.ellipsis),
              ]),
            )),
        ]),
      ),
    ]);
  }
}

// ── 信息行 ────────────────────────────────────────────────────
class _InfoRow extends StatelessWidget {
  final IconData icon;
  final String   label;
  final String   value;
  const _InfoRow({required this.icon, required this.label, required this.value});

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
    child: Row(children: [
      _liIcon(icon),
      const SizedBox(width: 11),
      Text(label,
        style: TextStyle(color: msNow.textPrimary, fontSize: 13.5, fontWeight: FontWeight.w600)),
      const Spacer(),
      Text(value,
        style: TextStyle(color: msNow.textSecondary, fontSize: 12.5)),
    ]),
  );
}

// 「错误信息」弹窗。
//
// 默认只展示用户看得懂、也能据此行动的错误（登录失败、连接失败）。隧道收发字节、
// 扩展日志、AdMob 错误码、内购查询结果这些是排查用的，对用户没有意义、还显得像
// 出了故障，因此藏在暗门后面：连点标题 5 次才展开。正式包同样可用，便于远程支持。
void _showErrorInfo(BuildContext context) {
  final auth = context.read<AuthProvider>();
  final vpn  = context.read<VpnProvider>();

  // 面向用户的错误
  final items = <String>[];
  if (auth.error != null) items.add('${tr('配置 / 登录', 'Config / Login')}：${auth.error}');
  if (vpn.error  != null) items.add('${tr('连接', 'Connection')}：${vpn.error}');

  // 技术诊断（暗门内）
  final debugItems = <String>[];
  final iapReport = IapService.instance.lastQueryReport;
  if (IapService.supported && iapReport != null) {
    debugItems.add('${tr('内购', 'In-App Purchase')}：$iapReport');
  }
  final smartReport = vpn.smartRoutingReport;
  if (smartReport != null) {
    debugItems.add('${tr('智能分流', 'Smart routing')}：$smartReport');
  }
  debugItems.add('${tr('广告', 'Ads')}：${AdService.instance.diagnosticReport}');
  // 连接耗时分解(排查"某些节点连接慢"):各阶段毫秒数 + 原生起隧道分步。
  debugItems.add('连接耗时: ensure=${vpn.lastEnsurePeerMs ?? '-'}ms'
      ' engineStart=${vpn.lastEngineStartMs ?? '-'}ms'
      ' connected=${vpn.lastConnectedMs ?? '-'}ms'
      ' usable=${vpn.lastUsableMs ?? '-'}ms');
  if (vpn.lastNativeDiag != null) debugItems.add('原生起隧道: ${vpn.lastNativeDiag}');
  final egReport = FreeNodeService.instance.lastEgressReport;
  if (egReport != null) {
    debugItems.add('${tr('免费源', 'Free source')}：$egReport');
  }

  showDialog(
    context: context,
    builder: (ctx) => StatefulBuilder(
      builder: (ctx, setState) {
        return AlertDialog(
          backgroundColor: msNow.card,
          title: GestureDetector(
            // 暗门：连点 5 次标题展开技术诊断。
            onTap: () {
              _diagTaps++;
              if (_diagTaps >= 5) setState(() {});
            },
            behavior: HitTestBehavior.opaque,
            child: Row(mainAxisSize: MainAxisSize.min, children: [
              Text(tr('错误信息', 'Error info'), style: const TextStyle(fontSize: 16)),
              if (_diagTaps >= 5) ...[
                const SizedBox(width: 6),
                Icon(Icons.bug_report_outlined, size: 15, color: msNow.textSecondary),
              ],
            ]),
          ),
          content: _dialogBody(context, items,
              debugItems: _diagTaps >= 5 ? debugItems : const []),
          actions: [
            TextButton(
              onPressed: () { _diagTaps = 0; Navigator.pop(ctx); },
              child: Text(tr('关闭', 'Close'))),
          ],
        );
      },
    ),
  );
}

/// 暗门计数：连点「错误信息」标题 5 次展开技术诊断，关闭弹窗后归零。
int _diagTaps = 0;

// 错误信息弹窗正文。隧道诊断属于技术诊断，只在暗门展开后显示，
// 且现取一次（不依赖后台轮询时机）。
Widget _dialogBody(BuildContext context, List<String> items,
    {List<String> debugItems = const []}) {
  final vpn = context.read<VpnProvider>();
  final showTunnel = debugItems.isNotEmpty &&
      !kIsWeb && (Platform.isIOS || Platform.isMacOS) && vpn.isConnected;
  return Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
    if (items.isEmpty && debugItems.isEmpty)
      Text(tr('暂无错误信息 ✅', 'No errors ✅'),
        style: TextStyle(color: msNow.textSecondary.withOpacity(0.7), fontSize: 13)),
    for (final e in items)
      Padding(padding: const EdgeInsets.only(bottom: 10),
        child: SelectableText(e, style: const TextStyle(color: Colors.orange, fontSize: 13))),
    for (final e in debugItems)
      Padding(padding: const EdgeInsets.only(bottom: 10),
        child: SelectableText(e, style: TextStyle(color: msNow.textSecondary, fontSize: 12))),
    if (showTunnel)
      FutureBuilder<String?>(
        future: vpn.refreshTunnelDiagnostic(),
        builder: (_, snap) => SelectableText(
          '${tr('隧道', 'Tunnel')}：${snap.data ?? tr('读取中…', 'reading…')}',
          style: TextStyle(color: msNow.textSecondary, fontSize: 12)),
      ),
  ]);
}

// ── 连接模式选择行 ───────────────────────────────────────────────
/// DNS 方案选择行（自动/中国大陆/海外），风格对齐 _ConnModeRow。存 DnsRegionStore。
class _DnsRegionRow extends StatefulWidget {
  const _DnsRegionRow();
  @override
  State<_DnsRegionRow> createState() => _DnsRegionRowState();
}

class _DnsRegionRowState extends State<_DnsRegionRow> {
  DnsRegion _r = DnsRegion.auto;

  @override
  void initState() { super.initState(); _load(); }
  Future<void> _load() async {
    final r = await DnsRegionStore.load();
    if (mounted) setState(() => _r = r);
  }

  String _label(DnsRegion r) {
    switch (r) {
      case DnsRegion.auto:     return tr('自动', 'Auto');
      case DnsRegion.china:    return tr('中国大陆', 'China');
      case DnsRegion.overseas: return tr('海外', 'Outside China');
    }
  }
  String _desc(DnsRegion r) {
    switch (r) {
      case DnsRegion.auto:     return tr('按当前网络环境自动选择', 'Auto by network');
      case DnsRegion.china:    return tr('国内直连 + 防污染分流', 'CN direct + anti-pollution');
      case DnsRegion.overseas: return tr('全部经节点，不做国内分流', 'All via node');
    }
  }

  void _pick(BuildContext context) {
    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      useRootNavigator: true,
      backgroundColor: msNow.card,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(20))),
      builder: (ctx) => SafeArea(
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(20, 18, 20, 8),
            child: Align(alignment: Alignment.centerLeft,
              child: Text(tr('DNS 方案', 'DNS scheme'),
                style: const TextStyle(fontSize: 16, fontWeight: FontWeight.bold))),
          ),
          Flexible(
            child: SingleChildScrollView(
              child: Column(mainAxisSize: MainAxisSize.min, children: [
                for (final r in DnsRegion.values)
                  ListTile(
                    leading: Icon(
                      r == _r ? Icons.radio_button_checked : Icons.radio_button_unchecked,
                      color: r == _r ? msNow.brand : msNow.textMuted, size: 22),
                    title: Text(_label(r),
                      style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w600)),
                    subtitle: Text(_desc(r),
                      style: TextStyle(fontSize: 12, color: msNow.textSecondary.withOpacity(0.45))),
                    onTap: () async {
                      Navigator.pop(ctx);
                      await DnsRegionStore.save(r);
                      if (mounted) setState(() => _r = r);
                    },
                  ),
              ]),
            ),
          ),
          const SizedBox(height: 8),
        ]),
      ),
    );
  }

  @override
  Widget build(BuildContext context) => InkWell(
    onTap: () => _pick(context),
    child: Padding(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
      child: Row(children: [
        _liIcon(Icons.dns_outlined),
        const SizedBox(width: 11),
        Text(tr('DNS 方案', 'DNS scheme'),
          style: TextStyle(color: msNow.textPrimary, fontSize: 13.5, fontWeight: FontWeight.w600)),
        const Spacer(),
        Text(_label(_r),
          style: TextStyle(color: msNow.brand, fontSize: 14, fontWeight: FontWeight.w600)),
        const SizedBox(width: 4),
        Icon(Icons.chevron_right_rounded, size: 18, color: msNow.textSecondary.withOpacity(0.3)),
      ]),
    ),
  );
}

/// 语言选择行（跟随系统 + 六种语言），风格对齐 _DnsRegionRow。存 LocaleController。
class _LanguageRow extends StatelessWidget {
  const _LanguageRow();

  static const _names = {
    'zh': '中文', 'en': 'English', 'ru': 'Русский',
    'es': 'Español', 'fr': 'Français', 'fa': 'فارسی',
  };

  String _label(String? o) => _names[o] ?? tr('跟随系统', 'System');

  void _pick(BuildContext context, LocaleController lc) {
    final opts = <MapEntry<String?, String>>[
      MapEntry(null, tr('跟随系统', 'System')),
      for (final l in Brand.supportedLangs) MapEntry(l, _names[l]!),
    ];
    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      useRootNavigator: true,
      backgroundColor: msNow.card,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(20))),
      builder: (ctx) => SafeArea(
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(20, 18, 20, 8),
            child: Align(alignment: Alignment.centerLeft,
              child: Text(tr('语言', 'Language'),
                style: const TextStyle(fontSize: 16, fontWeight: FontWeight.bold))),
          ),
          Flexible(
            child: SingleChildScrollView(
              child: Column(mainAxisSize: MainAxisSize.min, children: [
                for (final e in opts)
                  ListTile(
                    leading: Icon(
                      e.key == lc.override ? Icons.radio_button_checked : Icons.radio_button_unchecked,
                      color: e.key == lc.override ? msNow.brand : msNow.textMuted, size: 22),
                    title: Text(e.value,
                      style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w600)),
                    onTap: () async {
                      Navigator.pop(ctx);
                      await lc.setOverride(e.key);
                    },
                  ),
              ]),
            ),
          ),
          const SizedBox(height: 8),
        ]),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final lc = context.watch<LocaleController>();
    return InkWell(
      onTap: () => _pick(context, lc),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 13),
        child: Row(children: [
          _liIcon(Icons.language_rounded),
          const SizedBox(width: 11),
          Text(tr('语言', 'Language'),
            style: TextStyle(color: msNow.textPrimary, fontSize: 13.5, fontWeight: FontWeight.w600)),
          const Spacer(),
          Text(_label(lc.override),
            style: TextStyle(color: msNow.brand, fontSize: 14, fontWeight: FontWeight.w600)),
          const SizedBox(width: 4),
          Icon(Icons.chevron_right_rounded, size: 18, color: msNow.textSecondary.withOpacity(0.3)),
        ]),
      ),
    );
  }
}

class _ConnModeRow extends StatelessWidget {
  final VpnProvider vpn;
  const _ConnModeRow({required this.vpn});

  String _desc(ConnMode m) {
    switch (m) {
      case ConnMode.auto:       return tr('直连优先，失败自动切换', 'Direct first, auto-fallback');
      case ConnMode.direct:     return tr('直连 UDP，速度最快', 'Direct UDP, fastest');
      case ConnMode.relay:      return tr('中继 443，抗封锁', 'Relay over 443');
      case ConnMode.cloudflare: return tr('Cloudflare 中继', 'Cloudflare relay');
    }
  }

  void _pick(BuildContext context) {
    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      useRootNavigator: true,
      backgroundColor: msNow.card,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(20))),
      builder: (ctx) => SafeArea(
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(20, 18, 20, 8),
            child: Align(alignment: Alignment.centerLeft,
              child: Text(tr('连接模式', 'Connection mode'),
                style: const TextStyle(fontSize: 16, fontWeight: FontWeight.bold))),
          ),
          Flexible(
            child: SingleChildScrollView(
              child: Column(mainAxisSize: MainAxisSize.min, children: [
                for (final m in ConnMode.values)
                  ListTile(
                    leading: Icon(
                      m == vpn.connMode ? Icons.radio_button_checked : Icons.radio_button_unchecked,
                      color: m == vpn.connMode ? msNow.brand : msNow.textMuted, size: 22),
                    title: Text(vpn.connModeLabel(m, Brand.isZh),
                      style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w600)),
                    subtitle: Text(_desc(m),
                      style: TextStyle(fontSize: 12, color: msNow.textSecondary.withOpacity(0.45))),
                    onTap: () { Navigator.pop(ctx); vpn.setConnMode(m); },
                  ),
              ]),
            ),
          ),
          const SizedBox(height: 8),
        ]),
      ),
    );
  }

  @override
  Widget build(BuildContext context) => InkWell(
    onTap: () => _pick(context),
    child: Padding(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
      child: Row(children: [
        _liIcon(Icons.swap_horiz_rounded),
        const SizedBox(width: 11),
        Text(tr('连接模式', 'Connection mode'),
          style: TextStyle(color: msNow.textPrimary, fontSize: 13.5, fontWeight: FontWeight.w600)),
        const Spacer(),
        Text(vpn.connModeLabel(vpn.connMode, Brand.isZh),
          style: TextStyle(color: msNow.brand, fontSize: 14, fontWeight: FontWeight.w600)),
        const SizedBox(width: 4),
        Icon(Icons.chevron_right_rounded, size: 18, color: msNow.textSecondary.withOpacity(0.3)),
      ]),
    ),
  );
}

// ── 外观行（浅色/深色/系统 三档分段切换，与顶部主题按钮同源）──────────
class _AppearanceRow extends StatelessWidget {
  const _AppearanceRow();
  @override
  Widget build(BuildContext context) {
    final theme = context.watch<ThemeController>();
    final onSel = theme.isDark ? Colors.black : Colors.white;
    Widget seg(String label, bool selected, VoidCallback onTap) => GestureDetector(
      onTap: onTap,
      behavior: HitTestBehavior.opaque,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 6),
        decoration: BoxDecoration(
          color: selected ? msNow.brand : Colors.transparent,
          borderRadius: BorderRadius.circular(8)),
        child: Text(label, style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600,
          color: selected ? onSel : msNow.textSecondary)),
      ),
    );
    final m = theme.mode;
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 9),
      child: Row(children: [
        _liIcon(Icons.light_mode_outlined),
        const SizedBox(width: 11),
        Text(tr('外观', 'Appearance'), style: TextStyle(color: msNow.textPrimary, fontSize: 13.5,
          fontWeight: FontWeight.w600)),
        const Spacer(),
        Container(
          padding: const EdgeInsets.all(3),
          decoration: BoxDecoration(color: msNow.bg, borderRadius: BorderRadius.circular(11),
            border: Border.all(color: msNow.cardBorder)),
          child: Row(children: [
            seg(tr('浅色', 'Light'),  m == ThemeMode.light,  () => theme.setMode(ThemeMode.light)),
            seg(tr('深色', 'Dark'),   m == ThemeMode.dark,   () => theme.setMode(ThemeMode.dark)),
            seg(tr('系统', 'System'), m == ThemeMode.system, () => theme.setMode(ThemeMode.system)),
          ]),
        ),
      ]),
    );
  }
}

// ── 分组小标题（卡片上方的小号加粗标签，对齐设计稿 .grp h5）──────────
class _SectionLabel extends StatelessWidget {
  final String text;
  const _SectionLabel(this.text);
  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.only(left: 6, bottom: 8),
    child: Align(
      alignment: Alignment.centerLeft,
      child: Text(text,
        style: TextStyle(fontSize: 11.5, letterSpacing: 0.3, fontWeight: FontWeight.w700,
          color: msNow.textMuted)),
    ),
  );
}

// ── 开关行（icon + 标题 + 副标题 + Switch，嵌在 _InfoCard 里，不再跳转子页）──
// load/save 走对应 Store；initial = 读到真实值前的占位（加速优化默认开、网络安全默认关）。
class _SwitchRow extends StatefulWidget {
  final IconData icon;
  final String   label;
  final String   hint;
  final Future<bool> Function() load;
  final Future<void> Function(bool) save;
  final bool     initial;
  const _SwitchRow({
    required this.icon, required this.label, required this.hint,
    required this.load, required this.save, this.initial = false,
  });
  @override
  State<_SwitchRow> createState() => _SwitchRowState();
}

class _SwitchRowState extends State<_SwitchRow> {
  late bool _v = widget.initial;
  @override
  void initState() { super.initState(); _init(); }
  Future<void> _init() async {
    final v = await widget.load();
    if (mounted) setState(() => _v = v);
  }

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
    child: Row(children: [
      _liIcon(widget.icon),
      const SizedBox(width: 11),
      Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Text(widget.label, style: TextStyle(color: msNow.textPrimary, fontSize: 13.5,
          fontWeight: FontWeight.w600)),
        Padding(padding: const EdgeInsets.only(top: 2),
          child: Text(widget.hint,
            style: TextStyle(fontSize: 10.5, color: msNow.textSecondary, height: 1.4))),
      ])),
      const SizedBox(width: 8),
      // .sw：44×26 胶囊开关（设计稿样式）
      GestureDetector(
        onTap: () async {
          final nv = !_v;
          setState(() => _v = nv);
          await widget.save(nv);
        },
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 200),
          width: 44, height: 26,
          decoration: BoxDecoration(
            color: _v ? msNow.brand : msNow.ringTrack,
            borderRadius: BorderRadius.circular(26)),
          child: AnimatedAlign(
            duration: const Duration(milliseconds: 200),
            alignment: _v ? Alignment.centerRight : Alignment.centerLeft,
            child: Container(
              width: 20, height: 20,
              margin: const EdgeInsets.symmetric(horizontal: 3),
              decoration: const BoxDecoration(
                color: Colors.white, shape: BoxShape.circle,
                boxShadow: [BoxShadow(color: Colors.black26, blurRadius: 4, offset: Offset(0, 2))])),
          ),
        ),
      ),
    ]),
  );
}

// ── 操作行 ────────────────────────────────────────────────────
class _ActionRow extends StatelessWidget {
  final IconData     icon;
  final String       label;
  final VoidCallback onTap;
  const _ActionRow({required this.icon, required this.label, required this.onTap});

  @override
  Widget build(BuildContext context) => InkWell(
    onTap:        onTap,
    child: Padding(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
      child: Row(children: [
        _liIcon(icon),
        const SizedBox(width: 11),
        Text(label,
          style: TextStyle(color: msNow.textPrimary, fontSize: 13.5, fontWeight: FontWeight.w600)),
        const Spacer(),
        Icon(Icons.chevron_right_rounded,
          size: 18, color: msNow.textMuted),
      ]),
    ),
  );
}

// ── 免费试用时长（按时间）─────────────────────────────────────
class _QuotaSection extends StatelessWidget {
  final int  remainingSec;
  final int  totalSec;
  final bool exceeded;
  const _QuotaSection({required this.remainingSec, required this.totalSec, required this.exceeded});

  String _fmt(int s) {
    final m = s ~/ 60, sec = s % 60;
    return '${m.toString().padLeft(2, '0')}:${sec.toString().padLeft(2, '0')}';
  }

  @override
  Widget build(BuildContext context) {
    final ratio = totalSec > 0 ? (remainingSec / totalSec).clamp(0.0, 1.0) : 0.0;
    final color = exceeded ? kDanger : (ratio < 0.2 ? Colors.amber : kSuccess);

    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color:         color.withOpacity(0.08),
        borderRadius:  BorderRadius.circular(16),
        border:        Border.all(color: color.withOpacity(0.2)),
      ),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Row(children: [
          Icon(Icons.timer_outlined, size: 15, color: color),
          const SizedBox(width: 6),
          Text(tr('今日免费时长', "Today's free time"),
            style: TextStyle(color: color, fontSize: 13,
              fontWeight: FontWeight.w600)),
          const Spacer(),
          Text(exceeded
            ? tr('已用完', 'Used up')
            : tr('剩余 ${_fmt(remainingSec)}', '${_fmt(remainingSec)} left'),
            style: TextStyle(color: color, fontSize: 12)),
        ]),
        const SizedBox(height: 10),
        ClipRRect(
          borderRadius: BorderRadius.circular(4),
          child: LinearProgressIndicator(
            value:           ratio,
            minHeight:       6,
            backgroundColor: msNow.textSecondary.withOpacity(0.08),
            valueColor:      AlwaysStoppedAnimation<Color>(color),
          ),
        ),
      ]),
    );
  }
}

// ── 升级卡片（免费用户）──────────────────────────────────────
class _UpgradeCard extends StatelessWidget {
  static const _upgradeUrl = 'https://mirrorspeed.com/pricing';

  @override
  Widget build(BuildContext context) => Container(
    padding: const EdgeInsets.all(16),
    decoration: BoxDecoration(
      gradient: LinearGradient(
        colors: [msNow.brand.withOpacity(0.25), kBrandDark.withOpacity(0.15)],
        begin: Alignment.topLeft, end: Alignment.bottomRight,
      ),
      borderRadius: BorderRadius.circular(16),
      border:       Border.all(color: msNow.brand.withOpacity(0.3)),
    ),
    child: Row(children: [
      Icon(Icons.workspace_premium_rounded, color: msNow.brand, size: 28),
      const SizedBox(width: 12),
      Expanded(child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(tr('升级会员', 'Upgrade to Premium'),
            style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 15)),
          const SizedBox(height: 3),
          Text(tr('不限时长 · 全部节点 · 无广告', 'Unlimited time · All nodes · No ads'),
            style: TextStyle(color: msNow.textMuted, fontSize: 12)),
        ],
      )),
      FilledButton(
        onPressed: () => launchUrl(
          Uri.parse(_upgradeUrl),
          mode: LaunchMode.externalApplication,
        ),
        style: FilledButton.styleFrom(
          backgroundColor: msNow.brand,
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
        ),
        child: Text(tr('升级', 'Upgrade'), style: const TextStyle(fontSize: 13)),
      ),
    ]),
  );
}

