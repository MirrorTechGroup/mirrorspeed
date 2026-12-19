import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:go_router/go_router.dart';
import 'package:provider/provider.dart';
import 'providers/auth_provider.dart';
import 'providers/vpn_provider.dart';
import 'providers/shared_node_provider.dart';
import 'screens/splash_screen.dart';
import 'screens/login_screen.dart';
import 'screens/home_screen.dart';
import 'screens/profile_screen.dart';
import 'screens/main_shell.dart';
import 'screens/no_subscription_screen.dart';
import 'screens/vip_screen.dart';
import 'screens/settings_screen.dart';
import 'screens/help_screen.dart';
import 'screens/server_list_screen.dart';
import 'theme.dart';
import 'brand.dart';
import 'services/ad_service.dart';
import 'services/iap_service.dart';
import 'services/free_node_service.dart';
import 'services/desktop_tray.dart';
import 'widgets/desktop_titlebar.dart';

/// 全局 ScaffoldMessenger：用于在导航切换后仍能可靠弹出提示（如免费节点
/// 「连上但不通外网」），不依赖某个已卸载页面的 context。
final GlobalKey<ScaffoldMessengerState> rootMessengerKey =
    GlobalKey<ScaffoldMessengerState>();

class MirrorSpeedApp extends StatefulWidget {
  const MirrorSpeedApp({super.key});
  @override State<MirrorSpeedApp> createState() => _MirrorSpeedAppState();
}

class _MirrorSpeedAppState extends State<MirrorSpeedApp>
    with WidgetsBindingObserver {
  late final AuthProvider _auth;
  late final VpnProvider  _vpn;
  late final SharedNodeProvider _shared;
  late final ThemeController _theme;
  late final LocaleController _locale;
  late final GoRouter     _router;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _theme = ThemeController()..load();
    _locale = LocaleController()..load();
    _auth = AuthProvider();
    // App Store 购买/恢复核验成功（含启动时补投递的交易）→ 刷新会员状态、关广告。
    IapService.instance.events.listen((e) {
      if (e.type == IapEventType.purchased || e.type == IapEventType.restored) {
        _auth.refreshMembership();
      }
    });
    _vpn  = VpnProvider()..initialize();
    _shared = SharedNodeProvider(_vpn);   // 合并：免费节点编排,连接/状态委托给同一个 VpnProvider
    // 合并后全 App 单一引擎/状态机：连一条前由 connect 内部停掉当前隧道,无需再互相 onNeedStopOther。
    _vpn.onBeforeConnect = () async {
      _shared.clearPreferShared();   // 用户改连优质节点 → 切回优质档
    };
    // 【不自动连 VPN 拉广告】——用户没主动连接时,App 绝不自己连(否则状态栏 VPN 图标
    // 无故亮起,用户会觉得蹊跷/怀疑偷跑流量)。广告只在用户【已连接】时后台预热;用户点
    // 「看广告」若没就绪且未连接,由 UI 提示其先连免费节点(见 home_screen._watchAd)。
    // 故不再设置 onNeedProxyForAds(保持为 null,ad_service 据此不做任何自动连接)。
    // 桌面托盘（macOS 菜单栏 / Windows 通知区）：状态与节点列表推给原生菜单，
    // 移动端此调用为空操作。
    DesktopTray.instance.attach(auth: _auth, vpn: _vpn, shared: _shared);
    // 语言切换也要同步托盘菜单语言（TrayController 只在 update 时读 'zh'）。
    _locale.addListener(DesktopTray.instance.sync);
    // 连上任一隧道（Google 此刻可达）→ 立即预热广告到 SDK 本地缓存，并在连通期间
    // 每 50 分钟刷新一次（激励广告缓存有效期约 1 小时），保证用户随时有有效广告可看。
    // 国内直连 AdMob 被墙，若等到用户点「看广告」才加载多半拉不到。边沿触发：连通
    // 启动预热+周期刷新，断开停止刷新。
    var adTunnelUp = false;
    void syncAdWarmup() {
      final up = _vpn.isConnected || _shared.isConnected;
      if (up && !adTunnelUp) {
        adTunnelUp = true;
        AdService.instance.onTunnelUp();
      } else if (!up && adTunnelUp) {
        adTunnelUp = false;
        AdService.instance.onTunnelDown();
      }
    }
    _vpn.addListener(syncAdWarmup);
    _shared.addListener(syncAdWarmup);
    // #5 冷启动清理：停掉上次未正常退出而残留的 sing-box 隧道，避免死 tun 黑洞
    // 导致拉不到配置、一直卡在加载。冷启动 = 本 initState 只执行一次。
    _shared.disconnect();
    // #4 启动即后台预热共享节点（拉清单 + 测速），用户点进去就已就绪，不显慢。
    Future(() async {
      await _shared.load();
      await _shared.testAll();
    });
    // 免费额度从服务器拉取：auth 配置变化时同步给 VpnProvider。
    // 时间试用(#3)为强制额度；流量值仅作展示。
    var _premiumWarmed = false;
    _auth.addListener(() {
      _vpn.setDailyQuota(_auth.dailyQuotaBytes);
      _vpn.setTimeQuota(_auth.dailyQuotaSeconds);
      // 冷启动采纳已运行隧道后，把 activeServer 绑回上次节点。
      _vpn.bindActiveServer(_auth.displayServers);
      // #4 配置就绪后后台预测一次优质节点延迟（只做一次），进列表即有数据。
      final servers = _auth.displayServers;
      if (!_premiumWarmed && servers.isNotEmpty) {
        _premiumWarmed = true;
        _vpn.measureLatencies(servers, rounds: 1);
      }
    });

    _router = GoRouter(
      initialLocation: '/',
      // GoRouter re-evaluates redirect whenever AuthProvider calls notifyListeners()
      refreshListenable: _auth,
      redirect: _authRedirect,
      routes: [
        GoRoute(path: '/',                builder: (_, __) => const SplashScreen()),
        GoRoute(path: '/login',           builder: (_, __) => const LoginScreen()),
        GoRoute(path: '/no-subscription', builder: (_, __) => const NoSubscriptionScreen()),
        // OAuth / magic-link callback deep link (mirrorspeed://login-callback)
        GoRoute(path: '/login-callback',  builder: (_, __) => const SplashScreen()),

        // ── 二级页（全屏，自带返回；从“我的”内打开）────────────
        GoRoute(path: '/settings', builder: (_, __) => const SettingsScreen()),
        GoRoute(path: '/help',     builder: (_, __) => const HelpScreen()),

        // ── 主界面（带底部导航栏：主页 / 服务器 / 会员 / 我的）──
        ShellRoute(
          builder: (context, state, child) => MainShell(child: child),
          routes: [
            GoRoute(path: '/home',    builder: (_, __) => const HomeScreen()),
            GoRoute(path: '/servers', builder: (_, __) => const ServerListScreen()),
            GoRoute(path: '/vip',     builder: (_, __) => const VipScreen()),
            GoRoute(path: '/profile', builder: (_, __) => const ProfileScreen()),
          ],
        ),
      ],
    );
  }

  /// Central auth redirect — called by GoRouter on every notifyListeners().
  ///
  /// 不再设登录墙（#7）：无论是否登录，打开 App 都直接进入连接界面 /home。
  /// 登录是可选的，由用户在「我的」页自行发起；登录成功后停留在当前页。
  String? _authRedirect(BuildContext context, GoRouterState state) {
    final loc = state.matchedLocation;
    // 初始化中：停在启动屏 / 回调页等待
    if (_auth.status == AuthStatus.loading) {
      return (loc == '/' || loc == '/login-callback') ? null : '/home';
    }
    // 启动屏 / OAuth 回调完成 → 进入主页
    if (loc == '/' || loc == '/login-callback') return '/home';
    // 登录成功后自动离开登录页回到主页（登录是可选入口，不是墙）
    if (loc == '/login' && _auth.status == AuthStatus.authenticated) return '/home';
    // 其余页面（/home /profile /login /no-subscription）一律放行，不强制跳转
    return null;
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    // 从后台/深度休眠恢复时，检查直连隧道是否在休眠期间因端口轮换+conntrack
    // 过期而失效；若已死则自动重连（见 VpnProvider.onAppResumed）。
    if (state == AppLifecycleState.resumed) {
      // 切后台期间可能换了网络、甚至跨境漫游 → 出口国家判定作废，下次重新探测。
      // 否则智能分流会按"上次在哪"的旧结论工作（在国外判定过、漫游回国内不重启
      // App，国内流量就会继续全部走隧道）。
      FreeNodeService.instance.resetEgressCache();
      _vpn.onAppResumed();
      // 免费用户每次从后台切回都展示开屏广告（会员被 AdService 内部 _enabled 屏蔽）。
      AdService.instance.showAppOpenIfAvailable();
    } else if (state == AppLifecycleState.paused ||
               state == AppLifecycleState.inactive ||
               state == AppLifecycleState.hidden) {
      // 切后台/即将被冻结或强杀前的最后机会：强制把试用状态落盘（flush），
      // 避免任务管理器强杀后免费额度/看广告奖励丢失被重置到 30 分钟。
      _vpn.saveTrialState();
    }
    // 注意：detached（被系统回收/结束）时【不】断开 VPN——返回键/切后台/被杀都
    // 应保持隧道运行（前台服务），下次打开自动采纳。只有右上角「退出」键才主动断开。
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _router.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return MultiProvider(
      providers: [
        ChangeNotifierProvider.value(value: _auth),
        ChangeNotifierProvider.value(value: _vpn),
        ChangeNotifierProvider.value(value: _shared),
        ChangeNotifierProvider.value(value: _theme),
        ChangeNotifierProvider.value(value: _locale),
      ],
      child: Consumer2<ThemeController, LocaleController>(
        builder: (_, theme, __, ___) {
          // 同步全局配色，供无 context 的 helper 取色（msNow）。
          msNow = theme.isDark ? MsColors.dark : MsColors.light;
          return MaterialApp.router(
          title:                Brand.appName,
          theme:                buildLightTheme(),
          darkTheme:            buildDarkTheme(),
          themeMode:            theme.mode,
          routerConfig:         _router,
          scaffoldMessengerKey: rootMessengerKey,
          debugShowCheckedModeBanner: false,
          // 多语言：locale 驱动 Material 组件本地化 + fa 时自动 RTL。
          locale:               Locale(Brand.lang),
          supportedLocales:     [for (final l in Brand.supportedLangs) Locale(l)],
          localizationsDelegates: const [
            GlobalMaterialLocalizations.delegate,
            GlobalWidgetsLocalizations.delegate,
            GlobalCupertinoLocalizations.delegate,
          ],
          // 切主题/语言时，用 key 强制整棵路由树重建——否则用 msNow(非响应式)取色的
          // const 子组件不会重建，出现「切一半」。key 变化即全量重刷配色/文案。
          builder: (context, child) => KeyedSubtree(
            key: ValueKey('${theme.mode}_${Brand.lang}'),
            // Windows 无边框窗口：顶部叠自绘标题栏（其它平台 shrink 不占位）。
            child: Column(children: [
              const DesktopTitleBar(),
              Expanded(child: child ?? const SizedBox.shrink()),
            ])),
          );
        },
      ),
    );
  }
}
