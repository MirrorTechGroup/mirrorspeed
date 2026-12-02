import 'dart:async';
import 'dart:io';
import 'package:flutter/foundation.dart';
import 'package:app_tracking_transparency/app_tracking_transparency.dart';
import 'package:google_mobile_ads/google_mobile_ads.dart';
import '../env.dart';

/// AdMob 封装：开屏(App Open，可跳过) + 激励视频(Rewarded，看完延长试用)。
/// 仅 Android / iOS 生效；Windows / Web 上全部为安全空操作。
/// 付费会员通过 initialize(enabled:false) 关闭所有广告（#2）。
class AdService {
  AdService._();
  static final AdService instance = AdService._();

  bool get _platformOk => !kIsWeb && (Platform.isAndroid || Platform.isIOS);
  bool _enabled = true;                 // 付费会员为 false
  bool get _supported => _platformOk && _enabled;
  // 看完激励广告后的一段时间内，抑制开屏广告（避免手动看完广告紧接着又弹开屏，#2）。
  DateTime _suppressAppOpenUntil = DateTime.fromMillisecondsSinceEpoch(0);

  /// iOS 14+：展示个性化广告前必须先征得「允许跟踪」授权（ATT）。
  /// 必须在 MobileAds 初始化之前调用，否则本次启动只能投非个性化广告。
  /// 用户拒绝也照常投放，只是变成非个性化（收入略低），不影响看广告加时长。
  /// 安卓/桌面不需要，直接跳过。
  Future<void> _requestTrackingAuthorizationIOS() async {
    if (kIsWeb || !Platform.isIOS) return;
    try {
      var status = await AppTrackingTransparency.trackingAuthorizationStatus;
      if (status == TrackingStatus.notDetermined) {
        // 系统要求 App 进入前台后再弹，稍等一下更稳。
        await Future.delayed(const Duration(milliseconds: 300));
        status = await AppTrackingTransparency.requestTrackingAuthorization();
      }
      _attStatus = status.name;
    } catch (e) {
      debugPrint('[AD] ATT 请求失败(忽略): $e');
    }
  }

  /// 运行时启用/关闭所有广告（付费会员关闭，#3）。关闭时立即丢弃已加载的广告，
  /// 防止冷启动以"非会员"加载后、会员身份确认前残留的开屏/激励被展示。
  void setEnabled(bool enabled) {
    _enabled = enabled;
    if (!enabled) {
      _refreshTimer?.cancel(); _refreshTimer = null;
      _appOpenAd?.dispose(); _appOpenAd = null;
      for (final a in _rewardedPool) { a.dispose(); }
      _rewardedPool.clear();
    }
  }

  /// 广告加载不到时（大概率国内直连被墙）回调此钩子：连一个随机共享节点(sing-box)
  /// 把广告请求经代理发出，再重试加载。由 app 层注入（见 app.dart）。
  Future<void> Function()? onNeedProxyForAds;

  bool _initialized = false;
  Future<void> initialize({bool enabled = true}) async {
    _enabled = enabled;
    if (!_platformOk || !enabled || _initialized) return;
    await _requestTrackingAuthorizationIOS();
    try {
      await MobileAds.instance.initialize();
      _initialized = true;
      loadAppOpen();
      loadRewarded();
    } catch (e) {
      debugPrint('[Ad] init failed: $e');
    }
  }

  // ── 开屏广告（可跳过：全屏自带关闭，用户点 X 即跳过）────────────
  AppOpenAd? _appOpenAd;
  bool _showingFullScreen = false;
  int _appOpenRetry = 0;

  void loadAppOpen() {
    if (!_supported || _appOpenAd != null) return;
    AppOpenAd.load(
      adUnitId: kAdAppOpenUnitId,
      request: const AdRequest(),
      adLoadCallback: AppOpenAdLoadCallback(
        onAdLoaded: (ad) { _appOpenAd = ad; _appOpenRetry = 0; },
        onAdFailedToLoad: (e) {
          _appOpenAd = null;
          debugPrint('[Ad] appOpen load failed: $e');
          _noteAd('开屏广告', e);
          _retry(() => loadAppOpen(), _appOpenRetry++);
        },
      ),
    );
  }

  /// 启动时调用：已加载则展示开屏；未加载则静默跳过并预加载（绝不阻塞启动）。
  void showAppOpenIfAvailable() {
    // 连播激励广告期间 / 刚看完激励广告的冷却期内，绝不插入开屏广告。
    if (!_supported || _showingFullScreen || _chaining) return;
    if (DateTime.now().isBefore(_suppressAppOpenUntil)) return;
    final ad = _appOpenAd;
    if (ad == null) { loadAppOpen(); return; }
    _appOpenAd = null;
    _showingFullScreen = true;
    ad.fullScreenContentCallback = FullScreenContentCallback(
      onAdDismissedFullScreenContent: (a) {
        a.dispose(); _showingFullScreen = false;
        // 关闭开屏会立刻触发 App「resumed」→ 若不抑制会马上再弹一个，连播多个。
        // 抑制 3 秒打断这个循环，保证一次切屏只播一次。
        _suppressAppOpenUntil = DateTime.now().add(const Duration(seconds: 3));
        loadAppOpen();
      },
      onAdFailedToShowFullScreenContent: (a, e) {
        a.dispose(); _showingFullScreen = false;
        _suppressAppOpenUntil = DateTime.now().add(const Duration(seconds: 3));
        loadAppOpen();
      },
    );
    ad.show();
  }

  // ── 激励视频：预加载广告池，支持无缝连播 ───────────────────────
  // 维持一个 3 条的预加载池，连播时取一条立即补一条，避免「放完一条要等下一条」
  // 的卡顿/断链（断链会让用户被迫再点一次）。
  static const int _kRewardedPoolTarget = 3;
  final List<RewardedAd> _rewardedPool = [];
  int  _rewardedInFlight = 0;     // 正在加载中的数量
  int  _rewardedRetry    = 0;
  bool _chaining         = false; // 连播进行中（用于抑制开屏广告插入）

  /// 把池子补满到目标数量（幂等，可随时调用）。
  void loadRewarded() {
    if (!_supported) return;
    while (_rewardedPool.length + _rewardedInFlight < _kRewardedPoolTarget) {
      _rewardedInFlight++;
      RewardedAd.load(
        adUnitId: kAdRewardedUnitId,
        request: const AdRequest(),
        rewardedAdLoadCallback: RewardedAdLoadCallback(
          onAdLoaded: (ad) {
            _rewardedInFlight--;
            _rewardedPool.add(ad);
            _rewardedRetry = 0;
            _noteAd('激励广告', null);
          },
          onAdFailedToLoad: (e) {
            _rewardedInFlight--;
            debugPrint('[Ad] rewarded load failed: $e');
            _noteAd('激励广告', e);
            _retry(() => loadRewarded(), _rewardedRetry++);
          },
        ),
      );
    }
  }

  /// 最近一次广告加载结果，显示在「我的 → 错误信息」里。
  /// TestFlight/正式包看不到控制台日志，而 AdMob 的失败原因决定了完全不同的处理：
  /// 【错误码分平台，别混用】安卓：0 internal / 1 invalid request / 2 network / 3 no fill。
  /// iOS 编号不同，**code 1 就是 No Fill**（曾因按安卓编号误判成「广告位 ID 不对」）。
  ///   网络类（安卓 0/2）         → 到不了 AdMob（国内直连被墙、代理没生效）
  ///   no fill（安卓 3 / iOS 1）  → 请求正常但没广告可投。iOS 上最常见的是
  ///       「应用尚未上架 / AdMob 未关联已上架应用」——同一份代码、同一欧洲真实 IP 下
  ///       安卓有广告而 iOS 零填充，即此原因；叠加 iOS 默认无 IDFA 会更严重。
  ///   想区分「客户端接入问题」还是「账号侧没库存」：打 AD_TEST=true 的包，
  ///   测试广告位 100% 有填充，能播就说明接入没问题。
  ///   "No ad config"               → AdMob 后台该应用/广告位尚未就绪（多因未关联已上架应用）
  String? lastAdReport;

  void _noteAd(String kind, Object? err) {
    final t = DateTime.now().toIso8601String().substring(11, 19);
    lastAdReport = err == null
        ? '[$t] $kind 加载成功（池 ${_rewardedPool.length}）'
        : '[$t] $kind 失败：$err';
  }

  /// 诊断快照：ATT 授权状态 + 池子情况 + 最近一次结果。
  String get diagnosticReport {
    final parts = <String>[
      '池=${_rewardedPool.length}/$_kRewardedPoolTarget 加载中=$_rewardedInFlight 开屏=${_appOpenAd != null ? '有' : '无'}'
          '${kAdTestMode ? '（测试广告位）' : ''}',
      'ATT=${_attStatus ?? '未知'}',
      lastAdReport ?? '尚无加载记录',
    ];
    return parts.join('\n');
  }

  String? _attStatus;

  bool get rewardedReady => _supported && _rewardedPool.isNotEmpty;
  bool get appOpenReady  => _supported && _appOpenAd != null;
  /// 调试暗门用：当前是否有已加载且有效的广告(激励或开屏)可展示。
  bool get hasReadyAd    => rewardedReady || appOpenReady;

  /// 提前预热：进入会展示激励广告的界面时调用，把池子提前填满（#4）。
  void warmUp() {
    if (!_supported) return;
    loadRewarded();
    loadAppOpen();
  }

  // ── 隧道连通期的广告预热 + 周期刷新 ─────────────────────────────
  // 国内直连 AdMob 被墙，必须趁隧道连通(Google 可达)把广告灌进 SDK 缓存。
  // 激励广告缓存有效期约 1 小时，故连通期间每 45 分钟刷新一次(留足重试余量)，
  // 保证用户随时有有效广告可看。
  Timer? _refreshTimer;
  static const Duration _kAdRefreshEvery = Duration(minutes: 45);

  /// 隧道刚连通：稍等隧道底层就绪后预热，并启动每 50 分钟一次的周期刷新。
  /// 连上那一瞬间隧道还没完全 ready，立刻发广告请求常被 reset（code 0 连接中断），
  /// 故延迟 ~2 秒再首次预热，避开这个窗口。
  void onTunnelUp() {
    if (!_supported) return;
    Timer(const Duration(seconds: 2), () { if (_supported) warmUp(); });
    _refreshTimer ??= Timer.periodic(_kAdRefreshEvery, (_) => _refreshRewarded());
  }

  /// 隧道断开：停止周期刷新（已缓存的广告仍可在有效期内展示，不清空）。
  void onTunnelDown() {
    _refreshTimer?.cancel();
    _refreshTimer = null;
  }

  /// 丢弃可能临近过期的激励广告并重新加载，保持缓存新鲜；顺带补开屏。
  /// 连播/正在展示的那条不在池中，不受影响。
  void _refreshRewarded() {
    if (!_supported) return;
    for (final a in _rewardedPool) { a.dispose(); }
    _rewardedPool.clear();
    loadRewarded();
    loadAppOpen();
  }

  /// 展示单条激励视频，返回 (earned 是否获奖, watchedSec 本条观看秒数)。
  /// 从池中取一条并立即补池。
  Future<({bool earned, int watchedSec})> _showOne() {
    if (!_supported || _rewardedPool.isEmpty) {
      loadRewarded();
      return Future.value((earned: false, watchedSec: 0));
    }
    final ad = _rewardedPool.removeAt(0);
    loadRewarded();                 // 立即补池
    // 看激励广告会触发 paused→resumed，resume 时不要再弹开屏：冷却 90 秒。
    _suppressAppOpenUntil = DateTime.now().add(const Duration(seconds: 90));
    final completer = Completer<({bool earned, int watchedSec})>();
    _showingFullScreen = true;
    var earned = false;
    final start = DateTime.now();
    void finish(bool ok) {
      if (completer.isCompleted) return;
      final secs = ok ? DateTime.now().difference(start).inSeconds : 0;
      completer.complete((earned: ok, watchedSec: secs));
    }
    ad.fullScreenContentCallback = FullScreenContentCallback(
      onAdDismissedFullScreenContent: (a) { a.dispose(); _showingFullScreen = false; finish(earned); },
      onAdFailedToShowFullScreenContent: (a, e) { a.dispose(); _showingFullScreen = false; finish(false); },
    );
    ad.show(onUserEarnedReward: (a, reward) { earned = true; });
    return completer.future;
  }

  /// 等待池中出现可播广告（边等边补池），最多 [timeout]。
  Future<bool> _waitRewardedReady(Duration timeout) async {
    final deadline = DateTime.now().add(timeout);
    while (DateTime.now().isBefore(deadline)) {
      if (_rewardedPool.isNotEmpty) return true;
      loadRewarded();
      await Future.delayed(const Duration(milliseconds: 400));
    }
    return _rewardedPool.isNotEmpty;
  }

  /// 展示**一条**激励广告：看到奖励点 → onEarned；未就绪/未看完 → onUnavailable。
  /// （Rewarded 广告通常较长，看完即满足要求，立即发放奖励。）
  Future<void> showRewardedForReward({
    required void Function() onEarned,
    required void Function() onUnavailable,
  }) async {
    if (!_supported) { onUnavailable(); return; }
    if (_rewardedPool.isEmpty) {
      var ok = await _waitRewardedReady(const Duration(seconds: 8));
      // 直连加载不到（国内被墙）→ 经共享节点重试
      if (!ok && onNeedProxyForAds != null) {
        try { await onNeedProxyForAds!(); } catch (_) {}
        loadRewarded();
        ok = await _waitRewardedReady(const Duration(seconds: 15));
      }
      if (!ok) { onUnavailable(); return; }
    }
    final res = await _showOne();
    if (res.earned) { onEarned(); } else { onUnavailable(); }
  }

  /// 连续播放激励广告，累计满 [targetSec] 秒（一条不够自动接着播下一条，
  /// 全程无需用户再次点击）。每条结束回调 [onProgress]（本条秒数, 累计秒数）；
  /// 用户中途跳过(未获奖)即停止。结束时回调 [onDone]（累计秒数, 是否达标）。
  Future<void> showRewardedChain({
    required int targetSec,
    void Function(int watchedSec, int totalSec)? onProgress,
    required void Function(int totalSec, bool reached) onDone,
  }) async {
    if (!_supported) { onDone(0, false); return; }
    _chaining = true;
    int total = 0;
    int shows = 0;
    try {
      // 最多连播 8 条，防止极端情况下无限循环。
      while (total < targetSec && shows < 8) {
        if (_rewardedPool.isEmpty) {
          final ok = await _waitRewardedReady(const Duration(seconds: 12));
          if (!ok) break;           // 始终拉不到广告 → 结束
        }
        final res = await _showOne();
        shows++;
        total += res.watchedSec;
        onProgress?.call(res.watchedSec, total);
        if (!res.earned) break;     // 用户跳过/未看完 → 停止连播
      }
    } finally {
      _chaining = false;
    }
    onDone(total, total >= targetSec);
  }

  // 加载失败按指数退避重试（最多 ~5 次：5s,10s,20s,40s,80s），缓解新账号填充慢。
  void _retry(void Function() fn, int attempt) {
    if (!_supported || attempt >= 5) return;
    final secs = 5 * (1 << attempt);
    Timer(Duration(seconds: secs), fn);
  }
}
