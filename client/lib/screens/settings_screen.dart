import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';
import 'package:url_launcher/url_launcher.dart';
import '../brand.dart';
import '../theme.dart';
import '../version.dart';
import 'sub_page.dart';
import 'invite_screen.dart';
import 'app_proxy_screen.dart';
import '../services/app_proxy_store.dart';
import '../utils/dns_region.dart';
import '../utils/accel_store.dart';
import '../utils/net_options_store.dart';
import 'usage_stats_screen.dart';

class SettingsScreen extends StatelessWidget {
  const SettingsScreen({super.key});

  @override
  Widget build(BuildContext context) {
    return SubPage(
      title: tr('加速设置', 'Settings'),
      child: Padding(
        padding: const EdgeInsets.only(bottom: 28),
        child: Column(children: [
          _group(tr('协议', 'Protocol'), [
            _row(tr('协议', 'Protocol'), 'MirrorTunnel V1.0', locked: true),
            const DnsRegionRow(),
            _row('IPv6', tr('已保护', 'Protected'), locked: true),
          ]),
          _group(tr('安全', 'Security'), [
            AccelSwitchRow(
              label: tr('增强断网保护', 'Kill switch'),
              hint:  tr('严格路由：装防火墙规则，隧道在而代理断时也阻断逃逸流量（需重连生效）',
                        'Strict routing: block any traffic escaping the tunnel (reconnect to apply)'),
              load:  NetOptionsStore.killSwitch, save: NetOptionsStore.setKillSwitch, initial: false,
            ),
            _row(tr('加密', 'Encryption'), 'ChaCha20', locked: true),
            _row(tr('流量混淆', 'Obfuscation'), tr('已开启', 'Enabled'), locked: true),
          ]),
          _group(tr('加速优化', 'Acceleration'), [
            AccelSwitchRow(
              label: tr('连接多路复用', 'Connection multiplexing'),
              hint:  tr('多条流复用少量连接，降握手暴露与重连开销（smux）', 'Multiplex streams over fewer connections'),
              load:  AccelStore.mux, save: AccelStore.setMux,
            ),
            AccelSwitchRow(
              label: tr('抗丢包加速', 'Loss-resistant boost'),
              hint:  tr('固定速率发包、无视丢包，治被封线路的限速（Brutal）', 'Fixed-rate congestion control (Brutal)'),
              load:  AccelStore.brutal, save: AccelStore.setBrutal,
              last:  true,
            ),
          ]),
          _group(tr('网络', 'Network'), [
            AccelSwitchRow(
              label: tr('fakeip 加速', 'Fake-IP'),
              hint:  tr('DNS 返回假 IP、按域名直接分流，省真实 DNS 往返、更快（本地缓存 1024 条，需重连生效）',
                        'Return fake IPs & route by domain; faster (1024-entry cache, reconnect to apply)'),
              load:  NetOptionsStore.fakeip, save: NetOptionsStore.setFakeip, initial: false,
            ),
            AccelSwitchRow(
              label: tr('安全 DNS', 'Secure DNS'),
              hint:  tr('远端解析改用 DoH 加密（而非明文），防窥探（需重连生效）',
                        'Encrypt resolver queries with DoH (reconnect to apply)'),
              load:  NetOptionsStore.secureDns, save: NetOptionsStore.setSecureDns, initial: false,
            ),
            AccelSwitchRow(
              label: tr('防 DNS 泄漏', 'DNS leak protection'),
              hint:  tr('所有域名解析都经隧道，不走本地明文 DNS（国内站点可能略慢，需重连生效）',
                        'Resolve all domains through the tunnel (reconnect to apply)'),
              load:  NetOptionsStore.dnsLeak, save: NetOptionsStore.setDnsLeak, initial: false,
              last:  true,
            ),
          ]),
          if (AppProxyStore.supported)
            _group(tr('智能模式', 'Smart mode'), [
              _link(context, tr('分应用代理', 'Per-app proxy'),
                  onTap: () => Navigator.of(context).push(
                      MaterialPageRoute(builder: (_) => const AppProxyScreen()))),
            ]),
          _group(tr('通用', 'General'), [
            _link(context, tr('流量统计', 'Traffic stats'), onTap: () => Navigator.of(context).push(
                MaterialPageRoute(builder: (_) => const UsageStatsScreen()))),
            _link(context, tr('邀请好友', 'Invite friends'), onTap: () => Navigator.of(context).push(
                MaterialPageRoute(builder: (_) => const InviteScreen()))),
            _row(tr('语言', 'Language'), tr('跟随系统', 'System'), locked: true),
            _link(context, tr('使用帮助', 'Help'), onTap: () => context.push('/help')),
            _link(context, tr('隐私政策', 'Privacy Policy'), onTap: () => _open('https://www.mirrorspeed.com/privacy')),
            _link(context, tr('服务条款', 'Terms'), onTap: () => _open('https://www.mirrorspeed.com/terms')),
            _row(tr('版本', 'Version'), 'v$kAppVersion'),
          ]),
        ]),
      ),
    );
  }

  static void _open(String url) => launchUrl(Uri.parse(url), mode: LaunchMode.externalApplication);

  Widget _group(String title, List<Widget> rows) => Padding(
    padding: const EdgeInsets.fromLTRB(20, 20, 20, 0),
    child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      Text(title.toUpperCase(), style: TextStyle(fontSize: 10, letterSpacing: 2, fontWeight: FontWeight.w600, color: msNow.textSecondary.withOpacity(0.4))),
      const SizedBox(height: 10),
      Container(
        decoration: BoxDecoration(color: msNow.card, borderRadius: BorderRadius.circular(18), border: Border.all(color: msNow.textSecondary.withOpacity(0.05))),
        child: Column(children: rows),
      ),
    ]),
  );

  Widget _row(String label, String value, {bool locked = false, String? hint}) => Container(
    padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 13),
    decoration: BoxDecoration(border: Border(bottom: BorderSide(color: msNow.textSecondary.withOpacity(0.04)))),
    child: Row(children: [
      Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Text(label, style: const TextStyle(fontSize: 14)),
        if (hint != null) Padding(padding: const EdgeInsets.only(top: 2),
          child: Text(hint, style: TextStyle(fontSize: 11, color: msNow.textSecondary.withOpacity(0.4)))),
      ])),
      Text(value, style: TextStyle(fontSize: 12, color: msNow.textSecondary.withOpacity(0.5))),
      if (locked) Padding(padding: const EdgeInsets.only(left: 6),
        child: Icon(Icons.lock_outline_rounded, size: 14, color: msNow.textSecondary.withOpacity(0.3))),
    ]),
  );

  Widget _link(BuildContext context, String label, {required VoidCallback onTap}) => InkWell(
    onTap: onTap,
    child: Container(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
      decoration: BoxDecoration(border: Border(bottom: BorderSide(color: msNow.textSecondary.withOpacity(0.04)))),
      child: Row(children: [
        Expanded(child: Text(label, style: const TextStyle(fontSize: 14))),
        Icon(Icons.chevron_right_rounded, size: 18, color: msNow.textSecondary.withOpacity(0.35)),
      ]),
    ),
  );
}

/// DNS 方案选择行：自动 / 中国大陆 / 海外。点开底部选择,存 DnsRegionStore。
class DnsRegionRow extends StatefulWidget {
  const DnsRegionRow({super.key});
  @override
  State<DnsRegionRow> createState() => _DnsRegionRowState();
}

class _DnsRegionRowState extends State<DnsRegionRow> {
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
      case DnsRegion.overseas: return tr('海外', 'Overseas');
    }
  }
  String _desc(DnsRegion r) {
    switch (r) {
      case DnsRegion.auto:     return tr('按当前网络环境自动选择', 'Auto by network');
      case DnsRegion.china:    return tr('国内直连 + 防污染分流', 'CN direct + anti-pollution');
      case DnsRegion.overseas: return tr('全部经节点，不做国内分流', 'All via node');
    }
  }

  Future<void> _choose() async {
    final sel = await showModalBottomSheet<DnsRegion>(
      context: context,
      isScrollControlled: true,
      useRootNavigator: true,
      backgroundColor: msNow.card,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(18))),
      builder: (ctx) => SafeArea(child: Column(mainAxisSize: MainAxisSize.min, children: [
        Padding(padding: const EdgeInsets.fromLTRB(20, 16, 20, 8),
          child: Align(alignment: Alignment.centerLeft,
            child: Text(tr('DNS 方案', 'DNS scheme'),
              style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w700)))),
        Flexible(
          child: SingleChildScrollView(
            child: Column(mainAxisSize: MainAxisSize.min, children: [
              for (final r in DnsRegion.values)
                ListTile(
                  title: Text(_label(r)),
                  subtitle: Text(_desc(r), style: const TextStyle(fontSize: 11)),
                  trailing: _r == r ? Icon(Icons.check_rounded, color: msNow.accentOn) : null,
                  onTap: () => Navigator.pop(ctx, r),
                ),
            ]),
          ),
        ),
        const SizedBox(height: 8),
      ])),
    );
    if (sel != null) {
      await DnsRegionStore.save(sel);
      if (mounted) setState(() => _r = sel);
    }
  }

  @override
  Widget build(BuildContext context) => InkWell(
    onTap: _choose,
    child: Container(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 13),
      decoration: BoxDecoration(border: Border(bottom: BorderSide(color: msNow.textSecondary.withOpacity(0.04)))),
      child: Row(children: [
        Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text(tr('DNS 方案', 'DNS scheme'), style: const TextStyle(fontSize: 14)),
          Padding(padding: const EdgeInsets.only(top: 2),
            child: Text(_desc(_r), style: TextStyle(fontSize: 11, color: msNow.textSecondary.withOpacity(0.4)))),
        ])),
        Text(_label(_r), style: TextStyle(fontSize: 12, color: msNow.textSecondary.withOpacity(0.5))),
        Icon(Icons.chevron_right_rounded, size: 18, color: msNow.textSecondary.withOpacity(0.35)),
      ]),
    ),
  );
}

/// 「加速优化」下的单个开关项。默认开（= 允许服务端下发时生效）；关掉本地强制禁用该项。
/// 改动重连后生效。每新增一项优化就在设置页加一个 AccelSwitchRow + AccelStore 的一对 get/set。
class AccelSwitchRow extends StatefulWidget {
  final String label;
  final String hint;
  final Future<bool> Function() load;
  final Future<void> Function(bool) save;
  final bool last;      // 末行不画下分隔线
  final bool initial;   // 读到真实值前的占位态（加速优化=true 默认开；网络开关=false 默认关）
  const AccelSwitchRow({super.key, required this.label, required this.hint,
    required this.load, required this.save, this.last = false, this.initial = true});
  @override
  State<AccelSwitchRow> createState() => _AccelSwitchRowState();
}

class _AccelSwitchRowState extends State<AccelSwitchRow> {
  bool _v = true;
  @override
  void initState() { super.initState(); _v = widget.initial; _init(); }
  Future<void> _init() async {
    final v = await widget.load();
    if (mounted) setState(() => _v = v);
  }

  @override
  Widget build(BuildContext context) => Container(
    padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
    decoration: BoxDecoration(border: widget.last ? null
        : Border(bottom: BorderSide(color: msNow.textSecondary.withOpacity(0.04)))),
    child: Row(children: [
      Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Text(widget.label, style: const TextStyle(fontSize: 14)),
        Padding(padding: const EdgeInsets.only(top: 2),
          child: Text(widget.hint, style: TextStyle(fontSize: 11, color: msNow.textSecondary.withOpacity(0.4)))),
      ])),
      Switch.adaptive(
        value: _v,
        activeColor: msNow.accentOn,
        onChanged: (nv) async {
          setState(() => _v = nv);
          await widget.save(nv);
        },
      ),
    ]),
  );
}
