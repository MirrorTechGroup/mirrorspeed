import 'dart:async';
import 'dart:io' show Platform;
import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';
import 'package:provider/provider.dart';
import '../brand.dart';
import '../env.dart';
import '../theme.dart';
import '../providers/vpn_provider.dart';
import '../providers/shared_node_provider.dart';
import '../services/ad_service.dart';

// 广告仅在 Android/iOS 可用（AdMob 不支持 Windows/桌面）。
bool get adsSupported => !kIsWeb && (Platform.isAndroid || Platform.isIOS);

/// 免费用户的优质时长条（设计稿 .mem.ad / .tstrip）：
/// ⏱ 优质节点剩 mm:ss ······ [▶ +30 分钟]（黑金按钮）
/// 主页与节点页（优质 tab）共用。桌面端无广告 → 按钮改为「升级」跳 /vip。
class AdTimeStrip extends StatefulWidget {
  const AdTimeStrip({super.key});
  @override State<AdTimeStrip> createState() => _AdTimeStripState();
}

class _AdTimeStripState extends State<AdTimeStrip> {
  bool _busy = false;
  bool _justRewarded = false;
  Timer? _rewardTimer;

  @override
  void initState() { super.initState(); if (adsSupported) AdService.instance.warmUp(); }
  @override
  void dispose() { _rewardTimer?.cancel(); super.dispose(); }

  String _fmt(int s) =>
      '${(s ~/ 60).toString().padLeft(2, '0')}:${(s % 60).toString().padLeft(2, '0')}';

  // 桌面端无广告 SDK → 金色按钮改为「升级」跳会员页。
  void _upgrade() => context.go('/vip');

  Future<void> _watchAd() async {
    if (_busy || !adsSupported) return;
    final vpn = context.read<VpnProvider>();
    final shared = context.read<SharedNodeProvider>();
    final messenger = ScaffoldMessenger.of(context);
    final connected = vpn.isConnected || shared.isConnected;
    if (!AdService.instance.rewardedReady) {
      if (!connected) {
        messenger.showSnackBar(SnackBar(
          content: Text(tr('看广告需先下载广告。请先连接免费节点，连上后广告会自动在后台准备好，再回来看广告加时长。',
                           'To watch an ad, connect a free node first — ads download in the background once connected.')),
          duration: const Duration(seconds: 6)));
        return;
      }
      messenger.showSnackBar(SnackBar(
        content: Text(tr('广告正在后台下载，请稍候…', 'Loading ad, please wait…')),
        duration: const Duration(seconds: 15)));
    }
    setState(() => _busy = true);
    await AdService.instance.showRewardedForReward(
      onEarned: () async {
        messenger.hideCurrentSnackBar();
        await vpn.addAdBonusMinutes(kAdRewardMinutes);
        if (!mounted) return;
        setState(() { _busy = false; _justRewarded = true; });
        _rewardTimer?.cancel();
        _rewardTimer = Timer(const Duration(seconds: 4),
            () { if (mounted) setState(() => _justRewarded = false); });
      },
      onUnavailable: () {
        if (!mounted) return;
        setState(() => _busy = false);
        messenger.hideCurrentSnackBar();
        messenger.showSnackBar(SnackBar(
          content: Text(tr('广告暂时没准备好。请确认已连接节点（连上后会自动后台下载），稍后重试，或升级会员免广告。',
                           'Ad not ready. Make sure you\'re connected (ads download in the background), then retry — or go Premium.')),
          backgroundColor: context.ms.danger, duration: const Duration(seconds: 4)));
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    final ms = context.ms;
    final vpn = context.watch<VpnProvider>();
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
      decoration: BoxDecoration(
        color: ms.card, borderRadius: BorderRadius.circular(18),
        border: Border.all(color: ms.cardBorder)),
      child: Row(children: [
        Icon(Icons.access_time_rounded, size: 18, color: ms.gold),
        const SizedBox(width: 8),
        Expanded(child: Text.rich(TextSpan(children: [
          TextSpan(text: tr('优质节点剩 ', 'Premium left '),
            style: TextStyle(fontSize: 12.5, color: ms.textSecondary)),
          TextSpan(text: _fmt(vpn.trialRemainingSec),
            style: TextStyle(fontSize: 12.5, color: ms.gold,
              fontWeight: FontWeight.w700, fontFamily: 'monospace')),
        ]), maxLines: 1, overflow: TextOverflow.ellipsis)),
        const SizedBox(width: 8),
        _justRewarded
          ? Padding(
              padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 7),
              child: Text(tr('已到账', 'Added'),
                style: TextStyle(fontSize: 11.5, fontWeight: FontWeight.w800, color: ms.accentOn)))
          : GestureDetector(
              onTap: _busy ? null : (adsSupported ? _watchAd : _upgrade),
              child: Container(
                padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 7),
                decoration: BoxDecoration(
                  gradient: const LinearGradient(colors: kGoldGrad),
                  borderRadius: BorderRadius.circular(12)),
                child: Row(mainAxisSize: MainAxisSize.min, children: [
                  Icon(
                    !adsSupported ? Icons.workspace_premium_rounded
                      : _busy ? Icons.hourglass_top_rounded : Icons.play_arrow_rounded,
                    size: 13, color: kGoldInk),
                  const SizedBox(width: 4),
                  Text(
                    !adsSupported ? tr('升级', 'Upgrade')
                      : _busy ? tr('播放中…', 'Playing…')
                            : tr('+$kAdRewardMinutes 分钟', '+$kAdRewardMinutes min'),
                    style: const TextStyle(fontSize: 11.5, fontWeight: FontWeight.w800,
                      color: kGoldInk)),
                ]),
              ),
            ),
      ]),
    );
  }
}

/// 会员时长条（设计稿 .mem）：♛ 尊享会员 · YYYY-MM-DD 到期
class MemberStrip extends StatelessWidget {
  final DateTime? expiresAt;
  const MemberStrip({super.key, this.expiresAt});

  @override
  Widget build(BuildContext context) {
    final ms = context.ms;
    final d = expiresAt;
    final date = d == null
        ? ''
        : '${d.year}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}';
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
      decoration: BoxDecoration(
        gradient: LinearGradient(
          colors: [ms.gold.withOpacity(0.14), ms.gold.withOpacity(0.03)],
          begin: Alignment.topLeft, end: Alignment.bottomRight),
        borderRadius: BorderRadius.circular(18),
        border: Border.all(color: ms.gold.withOpacity(0.25))),
      child: Row(children: [
        Icon(Icons.workspace_premium_rounded, size: 18, color: ms.gold),
        const SizedBox(width: 8),
        Text.rich(TextSpan(children: [
          TextSpan(text: tr('尊享会员', 'Premium'),
            style: TextStyle(fontSize: 13, fontWeight: FontWeight.w700, color: ms.gold)),
          if (date.isNotEmpty)
            TextSpan(text: tr(' · $date 到期', ' · expires $date'),
              style: TextStyle(fontSize: 12, color: ms.textSecondary)),
        ])),
      ]),
    );
  }
}
