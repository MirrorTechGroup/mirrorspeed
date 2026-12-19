import 'dart:async';
import 'dart:io' show Platform;
import 'dart:math' as math;
import 'dart:ui' show FontFeature;
import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/material.dart';
import 'package:in_app_purchase/in_app_purchase.dart';
import 'package:provider/provider.dart';
import 'package:url_launcher/url_launcher.dart';
import 'package:flutter_svg/flutter_svg.dart';
import '../brand.dart';
import '../theme.dart';
import '../services/iap_service.dart';
import '../utils/portal_link.dart';

class VipScreen extends StatefulWidget {
  const VipScreen({super.key});
  @override State<VipScreen> createState() => _VipScreenState();
}

// 套餐定义：官网价(cny 人民币总额 / usd 美元总额) + 周期(月数)。
class _Plan {
  final String key, nameZh, nameEn;
  final int    months;
  final int    cny;      // 官网人民币总额
  final double usd;      // 官网美元总额
  final bool   best;
  const _Plan(this.key, this.nameZh, this.nameEn, this.months, this.cny, this.usd, {this.best = false});

  String get name => Brand.isZh ? nameZh : nameEn;
  // 应用内购价 = 官网美元价 × 1.2 后向下取整（整数美元）。
  int get iapUsd => (usd * 1.2).floor();
  String cnyPerMonth() => '¥${(cny / months).round()}';
  String usdIapPerMonth() => '\$${(iapUsd / months).toStringAsFixed(2)}';
  /// 相对月付的折扣百分比（官网人民币口径）：季付 46 / 半年 54 / 年付 62 / 两年 67。
  int get savePct => ((1 - (cny / months) / 24) * 100).round();
}

const List<_Plan> _kPlans = [
  _Plan('monthly',   '月付',   'Monthly',   1,  24,  3.00),
  _Plan('quarterly', '季付',   'Quarterly', 3,  39,  5.00),
  _Plan('halfyear',  '半年',   'Half-Year', 6,  66,  9.00),
  _Plan('yearly',    '年付',   'Yearly',    12, 108, 12.00, best: true),
  _Plan('biennial',  '两年',   '2-Year',    24, 192, 21.00),
];

enum _Tab { iap, web }

// 官网购买的支付方式（.pay 两列）：alipay / wechat_pay。

class _VipScreenState extends State<VipScreen> {
  /// 本平台是否有 App Store 内购（iOS + macOS）。
  final bool _appStore = IapService.supported;

  /// Windows 无内购通道（_iapTab 是"敬请期待"死页），隐藏切换器只留官网购买。
  final bool _hideIapTab = !kIsWeb && Platform.isWindows;

  /// Apple 端是否展示「官网购买」入口。
  ///
  /// 仅在「中文界面」或「出口 IP 在中国境内」时展示 —— 国内用户常无法使用 App Store
  /// 支付（无海外支付方式），人民币直付是其唯一可行路径。
  ///
  /// 注意：App Store 审核指南 3.1.1 禁止在 App 内引导外部购买，中国区没有外部购买
  /// 链接豁免。此入口按产品决策保留，风险已知（见本次需求）。
  bool _showWebBuy = false;

  // iOS/macOS 以内购为主 tab；Android/Windows 等默认官网购买（人民币直付）。
  late _Tab _tab = (!kIsWeb && (Platform.isIOS || Platform.isMacOS) && _appStore)
      ? _Tab.iap : _Tab.web;
  String _pick = 'yearly';
  String _payMethod = 'alipay';   // 官网购买的选中支付方式

  // ── App Store 商品与购买状态（iOS + macOS）──
  List<ProductDetails> _products = [];
  bool _loadingProducts = false;
  bool _busy = false;
  StreamSubscription<IapEvent>? _iapSub;
  Timer? _restoreTimer;

  @override
  void initState() {
    super.initState();
    if (_appStore) {
      _loadProducts();
      _iapSub = IapService.instance.events.listen(_onIapEvent);
    }
    _resolveWebBuyVisibility();
  }

  /// 官网购买 + 私人定制一律展示：产品面向国内、APK/官网直分发，支付宝/微信/
  /// 银行卡人民币直付是主路径。若日后上商店且需收紧（Apple 3.1.1 / Play 政策），
  /// 按 git 历史恢复「中文界面或国内出口才显示」的门控。
  void _resolveWebBuyVisibility() {
    if (mounted) setState(() => _showWebBuy = true);
  }

  @override
  void dispose() {
    _iapSub?.cancel();
    _restoreTimer?.cancel();
    super.dispose();
  }

  Future<void> _loadProducts() async {
    setState(() => _loadingProducts = true);
    final list = await IapService.instance.queryProducts().catchError((_) => <ProductDetails>[]);
    if (!mounted) return;
    setState(() { _products = list; _loadingProducts = false; });
  }

  ProductDetails? _productFor(_Plan p) {
    final id = IapService.storeProductId(p.key);   // 按平台取商品 ID（iOS=vip_* / Android=mirrorspeed.*）
    if (id == null) return null;                    // biennial 等不走内购的档位
    for (final d in _products) { if (d.id == id) return d; }
    return null;
  }

  void _toast(String msg) => ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(msg), backgroundColor: msNow.brand, duration: const Duration(seconds: 3)));

  void _onIapEvent(IapEvent e) {
    if (!mounted) return;
    switch (e.type) {
      case IapEventType.pending:
        return;                                  // 仍在处理（如家长批准），保持 busy
      case IapEventType.purchased:
      case IapEventType.restored:
        _restoreTimer?.cancel();
        setState(() => _busy = false);
        _toast(e.type == IapEventType.restored
            ? tr('已恢复会员 🎉', 'Membership restored 🎉')
            : tr('开通成功，欢迎成为会员 🎉', 'Welcome to Premium 🎉'));
      case IapEventType.canceled:
        setState(() => _busy = false);
      case IapEventType.error:
        _restoreTimer?.cancel();
        setState(() => _busy = false);
        _toast(e.message ?? tr('购买失败', 'Purchase failed'));
    }
  }

  Future<void> _buy() async {
    final plan = _kPlans.firstWhere((p) => p.key == _pick);
    final product = _productFor(plan);
    if (product == null) return;
    setState(() => _busy = true);
    try {
      await IapService.instance.buy(product);
    } catch (e) {
      if (mounted) { setState(() => _busy = false); _toast('$e'); }
    }
  }

  Future<void> _restore() async {
    setState(() => _busy = true);
    await IapService.instance.restore();
    // 没有可恢复的订阅时 StoreKit 不会回调任何交易，超时提示。
    _restoreTimer?.cancel();
    _restoreTimer = Timer(const Duration(seconds: 10), () {
      if (!mounted || !_busy) return;
      setState(() => _busy = false);
      _toast(tr('未找到可恢复的订阅', 'No subscription to restore'));
    });
  }

  @override
  Widget build(BuildContext context) {
    final ms = context.ms;
    final theme = context.watch<ThemeController>();
    return Scaffold(
      backgroundColor: ms.bg,
      body: SafeArea(
        bottom: false,
        child: SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(18, 0, 18, 110),
          child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            // .top：h2 + 明暗切换（.ib 圆角方钮）——与其他 tab 页头部一致。
            Padding(
              padding: const EdgeInsets.fromLTRB(0, 14, 0, 16),
              child: Row(children: [
                Text(tr('会员', 'Premium'),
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
            _hero(),
            const SizedBox(height: 14),
            _benefits(),
            const SizedBox(height: 14),
            // Apple 端且不展示官网入口时：只有 App Store 内购，无需切换器。
            if (_hideIapTab) ..._webTab()
            else if (_appStore && !_showWebBuy) ..._appStoreTab() else ...[
              _tabSwitcher(),
              const SizedBox(height: 16),
              // Apple 的「应用内购」栏用真实 App Store 商品价；其它平台用官网价 ×1.2。
              if (_tab == _Tab.iap)    ...(_appStore ? _appStoreTab() : _iapTab()),
              if (_tab == _Tab.web)    ..._webTab(),
            ],
          ]),
        ),
      ),
    );
  }

  // 金色文字渐变（标题 / 价格高光用）。
  static const _goldGrad = LinearGradient(
    colors: [Color(0xFFF8E2AA), Color(0xFFD6A65A), Color(0xFFB07E3A)], stops: [0, 0.55, 1]);
  static const _goldInk = Color(0xFF2A1B05);   // 金底上的深色文字

  // ── Hero（黑金卡 .vip：放射黑金 + 斜纹 + 右上角光晕 + 皇冠）─────────
  Widget _hero() => Container(
    clipBehavior: Clip.antiAlias,
    decoration: BoxDecoration(
      borderRadius: BorderRadius.circular(26),
      gradient: const RadialGradient(
        center: Alignment(1.0, -1.0), radius: 1.5,
        colors: [Color(0xFF3A2C12), Color(0xFF120E07), Color(0xFF070605)], stops: [0, 0.45, 1]),
      border: Border.all(color: msNow.gold.withOpacity(0.35)),
      boxShadow: [BoxShadow(color: const Color(0xFFD6A65A).withOpacity(0.28), blurRadius: 40, offset: const Offset(0, 18))],
    ),
    child: Stack(children: [
      // ::before 斜纹（115° 细条纹）。
      Positioned.fill(child: CustomPaint(painter: _StripePainter())),
      // ::after 右上金色光晕。
      Positioned(right: -70, top: -90, child: Container(
        width: 220, height: 220,
        decoration: const BoxDecoration(shape: BoxShape.circle,
          gradient: RadialGradient(colors: [Color(0x59F8E2AA), Colors.transparent],
            stops: [0.0, 0.65])))),
      Padding(
        padding: const EdgeInsets.all(20),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Row(children: [
            const Icon(Icons.workspace_premium_rounded, size: 15, color: Color(0xFFE9C67F)),
            const SizedBox(width: 6),
            Text('MIRROR SPEED PRIME',
              style: const TextStyle(fontSize: 10, letterSpacing: 4, fontWeight: FontWeight.w700,
                color: Color(0xFFD6A65A), fontFamily: 'monospace')),
            const Spacer(),
            const Icon(Icons.workspace_premium_rounded, size: 34, color: Color(0xFFE9C67F)),
          ]),
          const SizedBox(height: 10),
          ShaderMask(
            shaderCallback: (r) => _goldGrad.createShader(r),
            child: Text(tr('解锁全部速度与节点', 'Unlock full speed & all nodes'),
              style: const TextStyle(fontSize: 22, fontWeight: FontWeight.w800, height: 1.2, color: Colors.white)),
          ),
          const SizedBox(height: 4),
          Text(tr('优质节点不限时 · 无广告 · 8 台设备', 'Unlimited premium · ad-free · 8 devices'),
            style: const TextStyle(fontSize: 12, color: Color(0xFFBCA77E))),
        ]),
      ),
    ]),
  );

  // ── 权益网格（4 项）─────────────────────────────────────────────────
  Widget _benefits() {
    final items = [
      (Icons.block_rounded,              tr('无广告', 'No ads')),
      (Icons.all_inclusive_rounded,      tr('不限时长', 'Unlimited')),
      (Icons.devices_rounded,            tr('8 台设备', '8 devices')),
      (Icons.rocket_launch_rounded,      tr('全部节点', 'All nodes')),
    ];
    return Row(children: [
      for (var i = 0; i < items.length; i++) ...[
        if (i > 0) const SizedBox(width: 8),
        Expanded(child: Container(
          padding: const EdgeInsets.symmetric(vertical: 12, horizontal: 4),
          decoration: msNow.cardDeco(r: 18),
          child: Column(children: [
            Container(width: 34, height: 34, alignment: Alignment.center,
              decoration: BoxDecoration(color: msNow.gold.withOpacity(0.14), borderRadius: BorderRadius.circular(12)),
              child: Icon(items[i].$1, size: 17, color: msNow.gold)),
            const SizedBox(height: 7),
            Text(items[i].$2, textAlign: TextAlign.center,
              style: TextStyle(fontSize: 11, fontWeight: FontWeight.w600, color: msNow.textPrimary)),
          ]),
        )),
      ],
    ]);
  }

  // ── 三档切换 ─────────────────────────────────────────────────────
  Widget _tabSwitcher() {
    Widget seg(_Tab t, String label) {
      final on = _tab == t;
      return Expanded(child: GestureDetector(
        onTap: () => setState(() => _tab = t),
        behavior: HitTestBehavior.opaque,
        child: Container(
          padding: const EdgeInsets.symmetric(vertical: 9),
          alignment: Alignment.center,
          decoration: BoxDecoration(
            color: on ? msNow.textPrimary : Colors.transparent,
            borderRadius: BorderRadius.circular(10)),
          child: Text(label, style: TextStyle(
            fontSize: 12.5, fontWeight: FontWeight.w700,
            color: on ? msNow.bg : msNow.textSecondary)),
        ),
      ));
    }
    return Container(
      padding: const EdgeInsets.all(4),
      decoration: msNow.cardDeco(r: 14),
      child: Row(children: [
        seg(_Tab.iap,    tr('应用内购', 'In-App')),
        if (_showWebBuy) seg(_Tab.web,    tr('官网购买', 'Website')),
      ]),
    );
  }

  // ── Tab 1：应用内购（美元，官网价 ×1.2 向下取整）─────────────────
  List<Widget> _iapTab() => [
    for (final p in _kPlans) ...[
      _planRow(
        p, selected: _pick == p.key, onTap: () => setState(() => _pick = p.key),
        priceBig: '\$${p.iapUsd}', priceSub: '${p.usdIapPerMonth()}/${tr('月','mo')}'),
      const SizedBox(height: 10),
    ],
    const SizedBox(height: 6),
    _goldCta(
      icon: Icons.workspace_premium_rounded,
      label: tr('开通会员 · 敬请期待', 'Subscribe · Coming soon'),
      onTap: () => ScaffoldMessenger.of(context).showSnackBar(SnackBar(
        content: Text(tr('应用内购买即将开放，敬请期待 🎉', 'In-app purchase coming soon 🎉')),
        backgroundColor: msNow.brand, duration: const Duration(seconds: 2)))),
    const SizedBox(height: 8),
    Center(child: Text(tr('通过 App Store / Google Play 计费', 'Billed via App Store / Google Play'),
      style: TextStyle(fontSize: 10, color: msNow.textSecondary.withOpacity(0.4)))),
  ];

  // ── iOS：App Store 自动续期订阅（价格取 App Store 本地化价格）──────
  static const _kTermsUrl   = 'https://www.mirrorspeed.com/terms';
  static const _kPrivacyUrl = 'https://www.mirrorspeed.com/privacy';

  String _periodText(String key) => switch (key) {
    'monthly'   => tr('每月自动续订', 'per month, auto-renews'),
    'quarterly' => tr('每 3 个月自动续订', 'every 3 months, auto-renews'),
    'halfyear'  => tr('每 6 个月自动续订', 'every 6 months, auto-renews'),
    _           => tr('每年自动续订', 'per year, auto-renews'),
  };

  List<Widget> _appStoreTab() {
    final muted = TextStyle(fontSize: 10.5, height: 1.5, color: msNow.textSecondary.withOpacity(0.5));
    if (_loadingProducts) {
      return [const Padding(padding: EdgeInsets.all(40), child: Center(child: CircularProgressIndicator()))];
    }
    final plans = _kPlans.where((p) => _productFor(p) != null).toList();
    if (plans.isEmpty) {
      return [
        const SizedBox(height: 20),
        Center(child: Text(tr('暂时无法获取订阅商品，请稍后重试', 'Subscriptions unavailable, please retry'),
          style: TextStyle(color: msNow.textSecondary.withOpacity(0.6)))),
        const SizedBox(height: 12),
        Center(child: TextButton(onPressed: _loadProducts, child: Text(tr('重试', 'Retry')))),
      ];
    }
    if (!plans.any((p) => p.key == _pick)) _pick = plans.last.key;

    return [
      for (final p in plans) ...[
        _planRow(p, selected: _pick == p.key, onTap: () => setState(() => _pick = p.key),
          priceBig: _productFor(p)!.price, priceSub: _periodText(p.key)),
        const SizedBox(height: 10),
      ],
      const SizedBox(height: 6),
      GestureDetector(
        onTap: _busy ? null : _buy,
        child: Container(
          height: 52, alignment: Alignment.center,
          decoration: BoxDecoration(
            gradient: const LinearGradient(colors: kGoldGrad, stops: [0, 0.55, 1]),
            borderRadius: BorderRadius.circular(17),
            boxShadow: [BoxShadow(color: const Color(0xFFD6A65A).withOpacity(0.5),
              blurRadius: 30, offset: const Offset(0, 14), spreadRadius: -12)]),
          child: Stack(alignment: Alignment.center, children: [
            Positioned(left: 2, right: 2, top: 2, child: Container(
              height: 20, decoration: BoxDecoration(
                borderRadius: const BorderRadius.vertical(top: Radius.circular(15)),
                gradient: LinearGradient(begin: Alignment.topCenter,
                  end: Alignment.bottomCenter,
                  colors: [Colors.white.withOpacity(0.38), Colors.white.withOpacity(0)])))),
            _busy
              ? const SizedBox(width: 20, height: 20,
                  child: CircularProgressIndicator(strokeWidth: 2, color: _goldInk))
              : Text(tr('立即订阅', 'Subscribe'),
                  style: const TextStyle(fontSize: 15.5, fontWeight: FontWeight.w800, color: _goldInk)),
          ]))),
      const SizedBox(height: 4),
      Center(child: TextButton(onPressed: _busy ? null : _restore,
        child: Text(tr('恢复购买', 'Restore Purchases'), style: TextStyle(fontSize: 13, color: msNow.brand)))),
      const SizedBox(height: 4),
      Text(Platform.isIOS || Platform.isMacOS
        ? tr(
            '订阅费用将在确认购买时从您的 Apple ID 账户扣除。除非在当前订阅期结束前至少 24 小时关闭自动续订，'
            '否则订阅将自动续订并按相同价格扣费。您可以在 App Store 的「账户设置」中管理或取消订阅。',
            'Payment is charged to your Apple ID at confirmation of purchase. The subscription renews automatically '
            'at the same price unless auto-renew is turned off at least 24 hours before the end of the current period. '
            'Manage or cancel in your App Store account settings.')
        : tr(
            '订阅费用将在确认购买时从您的 Google Play 账户扣除。除非在当前订阅期结束前至少 24 小时关闭自动续订，'
            '否则订阅将自动续订并按相同价格扣费。您可以在 Google Play 的「订阅」中管理或取消订阅。',
            'Payment is charged to your Google Play account at confirmation of purchase. The subscription renews '
            'automatically at the same price unless auto-renew is turned off at least 24 hours before the end of the '
            'current period. Manage or cancel in your Google Play subscriptions.'),
        style: muted, textAlign: TextAlign.center),
      const SizedBox(height: 8),
      Row(mainAxisAlignment: MainAxisAlignment.center, children: [
        TextButton(onPressed: () => launchUrl(Uri.parse(_kTermsUrl), mode: LaunchMode.externalApplication),
          child: Text(tr('使用条款', 'Terms of Use'), style: const TextStyle(fontSize: 11))),
        Text('·', style: muted),
        TextButton(onPressed: () => launchUrl(Uri.parse(_kPrivacyUrl), mode: LaunchMode.externalApplication),
          child: Text(tr('隐私政策', 'Privacy Policy'), style: const TextStyle(fontSize: 11))),
      ]),
    ];
  }

  // ── Tab 2：官网购买（人民币，.pay 三列支付方式 + 金色 CTA）──────────────
  List<Widget> _webTab() {
    final ms = context.ms;
    final plan = _kPlans.firstWhere((p) => p.key == _pick);
    return [
      for (final p in _kPlans) ...[
        _planRow(
          p, selected: _pick == p.key, onTap: () => setState(() => _pick = p.key),
          priceBig: '¥${p.cny}', priceSub: '${p.cnyPerMonth()}/${tr('月','mo')}'),
        const SizedBox(height: 8),
      ],
      // .gh「支付方式」
      Padding(
        padding: const EdgeInsets.fromLTRB(6, 10, 6, 8),
        child: Text(tr('支付方式', 'Payment method'),
          style: TextStyle(fontSize: 11.5, fontWeight: FontWeight.w700,
            letterSpacing: 0.8, color: ms.textMuted)),
      ),
      Row(children: [
        _payCell('alipay', tr('支付宝', 'Alipay'),
          const Color(0xFF1677FF), 'assets/icon/alipay.svg', recommend: true),
        const SizedBox(width: 12),
        _payCell('wechat_pay', tr('微信支付', 'WeChat'),
          const Color(0xFF07C160), 'assets/icon/wechat.svg'),
      ]),
      // .cta：金色主按钮（按选中套餐/方式出文案）+ 协议行。
      const SizedBox(height: 16),
      _goldCta(
        icon: Icons.workspace_premium_rounded,
        label: '${_payLabel(_payMethod)} ¥${plan.cny}',
        onTap: () => _payWeb(_payMethod)),
      const SizedBox(height: 8),
      Center(child: Text.rich(TextSpan(children: [
        TextSpan(text: tr('开通即同意 ', 'By subscribing you agree to the '),
          style: TextStyle(fontSize: 10.5, color: ms.textMuted)),
        WidgetSpan(child: GestureDetector(
          onTap: () => launchUrl(Uri.parse(_kTermsUrl), mode: LaunchMode.externalApplication),
          child: Text(tr('会员服务协议', 'Membership Terms'),
            style: TextStyle(fontSize: 10.5, color: ms.textSecondary,
              decoration: TextDecoration.underline)))),
        TextSpan(text: tr(' · 不自动续费', ' · no auto-renewal'),
          style: TextStyle(fontSize: 10.5, color: ms.textMuted)),
      ]))),
    ];
  }

  String _payLabel(String m) {
    switch (m) {
      case 'wechat_pay': return tr('微信支付', 'WeChat Pay');
      default:           return tr('支付宝支付', 'Alipay');
    }
  }

  // 支付方式格（两等分横排）：品牌色圆角块(内嵌官方 SVG logo) + 名称，整体严格居中；
  // 选中薄荷描边+浅绿底，推荐角标，勾选为右上角标不占位。
  Widget _payCell(String key, String label, Color bg, String svgAsset,
      {bool recommend = false}) {
    final ms = context.ms;
    final on = _payMethod == key;
    return Expanded(child: GestureDetector(
      onTap: () => setState(() => _payMethod = key),
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 150),
        height: 54,
        decoration: BoxDecoration(
          color: on ? ms.brand.withOpacity(0.08) : ms.card,
          borderRadius: BorderRadius.circular(13),
          border: Border.all(color: on ? ms.brand : ms.cardBorder,
            width: on ? 1.5 : 1),
          boxShadow: on ? [BoxShadow(color: ms.brand.withOpacity(0.24),
            blurRadius: 18, offset: const Offset(0, 7), spreadRadius: -7)]
            : ms.softShadow),
        child: Stack(clipBehavior: Clip.none, children: [
          Center(child: Row(mainAxisSize: MainAxisSize.min, children: [
            Container(width: 32, height: 32, alignment: Alignment.center,
              decoration: BoxDecoration(
                color: bg, borderRadius: BorderRadius.circular(9)),
              child: SvgPicture.asset(svgAsset, width: 17, height: 17,
                colorFilter: const ColorFilter.mode(Colors.white, BlendMode.srcIn))),
            const SizedBox(width: 9),
            Text(label, style: TextStyle(fontSize: 13, fontWeight: FontWeight.w700,
              color: ms.textPrimary)),
          ])),
          if (on)
            Positioned(top: 0, bottom: 0, right: 10, child: Center(
              child: Icon(Icons.check_circle_rounded, size: 16, color: ms.brand))),
          if (recommend)
            Positioned(top: -7, right: 8, child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 1.5),
              decoration: BoxDecoration(color: ms.brand,
                borderRadius: BorderRadius.circular(5)),
              child: Text(tr('推荐', 'Best'), style: TextStyle(fontSize: 8.5,
                fontWeight: FontWeight.w700, color: ms.onBrand)))),
        ]),
      ),
    ));
  }

  // .cta/.go：黑金渐变主按钮。
  Widget _goldCta({required IconData icon, required String label, required VoidCallback onTap}) {
    return GestureDetector(
      onTap: onTap,
      child: Container(
        height: 52, alignment: Alignment.center,
        decoration: BoxDecoration(
          gradient: const LinearGradient(colors: kGoldGrad, stops: [0, 0.55, 1]),
          borderRadius: BorderRadius.circular(17),
          boxShadow: [BoxShadow(color: const Color(0xFFD6A65A).withOpacity(0.45),
            blurRadius: 22, offset: const Offset(0, 10), spreadRadius: -10)]),
        // 顶部内高光：ClipRRect 裁进按钮圆角内的窄光带（视觉上是光泽，不是第二条）。
        child: ClipRRect(
          borderRadius: BorderRadius.circular(17),
          child: Stack(alignment: Alignment.center, children: [
            Positioned(left: 0, right: 0, top: 0,
              child: Container(height: 14,
                decoration: BoxDecoration(
                  gradient: LinearGradient(
                    begin: Alignment.topCenter, end: Alignment.bottomCenter,
                    colors: [Colors.white.withOpacity(0.30),
                      Colors.white.withOpacity(0)])))),
            Row(mainAxisAlignment: MainAxisAlignment.center, children: [
              Icon(icon, size: 18, color: kGoldInk),
              const SizedBox(width: 8),
              Text(label, style: const TextStyle(fontSize: 15.5,
                fontWeight: FontWeight.w800, color: kGoldInk)),
            ]),
          ]),
        ),
      ),
    );
  }

  // 复用 App 登录态跳转官网完成人民币支付（openPortal 走 /auth/app-bridge 免重复登录）。
  // card 无 autopay 直达 → 落计费页由用户选 Stripe 卡支付。
  void _payWeb(String method) {
    openPortal('/dashboard/billing?plan=$_pick&method=$method&autopay=1');
  }

  // ── 通用套餐行：未选白卡；选中浅金渐变底+金描边+左 4px 金条+金色勾选。──
  Widget _planRow(_Plan p, {required bool selected, required VoidCallback onTap,
      required String priceBig, required String priceSub}) {
    final ms = context.ms;
    final save = p.savePct;
    return GestureDetector(
      onTap: onTap,
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 160),
        height: 64,
        decoration: BoxDecoration(
          gradient: selected
              ? LinearGradient(colors: [ms.gold.withOpacity(0.20), ms.gold.withOpacity(0.06)],
                  begin: Alignment.topLeft, end: Alignment.bottomRight)
              : null,
          color: selected ? null : ms.card,
          borderRadius: BorderRadius.circular(14),
          border: Border.all(color: selected ? ms.gold : ms.cardBorder,
            width: selected ? 1.5 : 1),
          boxShadow: selected
              ? [BoxShadow(color: ms.gold.withOpacity(0.30), blurRadius: 22,
                  offset: const Offset(0, 8), spreadRadius: -7)]
              : ms.softShadow),
        child: Stack(children: [
          if (selected)
            Positioned(left: 0, top: 12, bottom: 12, child: Container(
              width: 4, decoration: const BoxDecoration(gradient: _goldGrad,
                borderRadius: BorderRadius.horizontal(right: Radius.circular(2))))),
          Padding(
            padding: EdgeInsets.only(left: selected ? 18 : 16, right: 14),
            child: Row(children: [
              Expanded(child: Column(
                mainAxisAlignment: MainAxisAlignment.center,
                crossAxisAlignment: CrossAxisAlignment.start, children: [
                Row(children: [
                  Text(p.name, style: TextStyle(fontSize: 14.5, fontWeight: FontWeight.w700,
                    color: ms.textPrimary)),
                  if (p.best) ...[
                    const SizedBox(width: 6),
                    Container(padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                      decoration: const BoxDecoration(gradient: _goldGrad,
                        borderRadius: BorderRadius.all(Radius.circular(6))),
                      child: Text(tr('最划算', 'BEST'), style: const TextStyle(fontSize: 9,
                        fontWeight: FontWeight.w800, color: _goldInk, height: 1.1))),
                  ],
                ]),
                const SizedBox(height: 3),
                Row(children: [
                  Text(priceSub, style: TextStyle(fontSize: 11, color: ms.textSecondary)),
                  if (save > 0) ...[
                    const SizedBox(width: 6),
                    Container(
                      padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 1.5),
                      decoration: BoxDecoration(
                        color: ms.gold.withOpacity(selected ? 0.30 : 0.16),
                        borderRadius: BorderRadius.circular(5)),
                      child: Text('${tr('省', 'save')} $save%',
                        style: TextStyle(fontSize: 9, fontWeight: FontWeight.w800,
                          color: ms.isDark ? kGold : _goldInk, height: 1.1))),
                  ],
                ]),
              ])),
              Column(mainAxisAlignment: MainAxisAlignment.center,
                crossAxisAlignment: CrossAxisAlignment.end, children: [
                Row(crossAxisAlignment: CrossAxisAlignment.baseline,
                  textBaseline: TextBaseline.alphabetic, children: [
                  Text(priceBig, style: TextStyle(fontSize: 19, fontWeight: FontWeight.w800,
                    letterSpacing: -0.5, fontFamily: 'monospace',
                    color: selected ? (ms.isDark ? kGold : _goldInk) : ms.textPrimary,
                    fontFeatures: const [FontFeature.tabularFigures()])),
                  if (selected) ...[
                    const SizedBox(width: 7),
                    Container(width: 18, height: 18, alignment: Alignment.center,
                      decoration: const BoxDecoration(gradient: _goldGrad,
                        shape: BoxShape.circle),
                      child: const Icon(Icons.check_rounded, size: 12, color: _goldInk)),
                  ],
                ]),
              ]),
            ]),
          ),
        ]),
      ),
    );
  }

}

// .vip::before 斜纹：115° 方向、间距 22px、宽 1px 的细金纹。
class _StripePainter extends CustomPainter {
  @override
  void paint(Canvas canvas, Size size) {
    final paint = Paint()
      ..color = const Color(0x0BE9C67F)
      ..strokeWidth = 1;
    // 115° 方向 → 法线角 -25°：沿法线方向每 22px 一条线。
    const spacing = 22.0;
    final theta = (115 - 90) * math.pi / 180;       // 25° 法线
    final dir = Offset(math.cos(theta), math.sin(theta));
    final perp = Offset(-dir.dy, dir.dx);            // 条纹方向
    final diag = (size.width + size.height) * 2;
    final span = size.width * dir.dx.abs() + size.height * dir.dy.abs();
    for (double d = -span; d < span; d += spacing) {
      final c = Offset(size.width / 2, size.height / 2) + dir * d;
      canvas.drawLine(c - perp * diag, c + perp * diag, paint);
    }
  }
  @override
  bool shouldRepaint(covariant CustomPainter old) => false;
}
