import 'dart:io';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart' show PlatformException;
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:device_info_plus/device_info_plus.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../services/api_service.dart';
import '../services/ad_service.dart';
import '../models/server_config.dart';
import '../env.dart';
import '../services/web_auth.dart';
import '../version.dart';
import '../brand.dart';

enum AuthStatus { loading, unauthenticated, authenticated, noSubscription }

class AuthProvider extends ChangeNotifier {
  final _supabase = Supabase.instance.client;
  final _storage  = const FlutterSecureStorage();

  AuthStatus          _status    = AuthStatus.loading;
  String?             _deviceId;
  String?             _deviceLabel;
  List<DeviceInfo>    _configs   = [];
  String?             _error;
  DateTime?           _subExpiresAt;

  // 公开节点（未登录展示）+ 版本/通告（#1 #2）
  List<ServerConfig>     _publicServers = [];
  String?                _latestVersion;
  String?                _minVersion;
  Map<String, dynamic>?  _announcement;

  AuthStatus       get status      => _status;
  String?          get deviceId    => _deviceId;
  String?          get deviceLabel => _deviceLabel;
  List<DeviceInfo> get configs          => _configs;
  List<ServerConfig> get servers        => _configs.isNotEmpty ? _configs.first.servers : [];
  /// 列表展示用：已登录用真实节点；未登录用公开节点（仅展示，连接前需登录）。
  List<ServerConfig> get displayServers => servers.isNotEmpty ? servers : _publicServers;
  String?          get error            => _error;
  DateTime?        get subExpiresAt     => _subExpiresAt;

  // ── 版本/通告（#2）────────────────────────────────────────────
  String?               get latestVersion => _latestVersion;
  Map<String, dynamic>? get announcement  => _announcement;
  /// Apple 平台(iOS/macOS)一律不做 App 内更新提示。
  ///
  /// Mac App Store 审核指南 2.4.5(vii) 明确禁止 App 自带更新检查/自行分发更新
  /// （2026-12-02 macOS 3.0.2 因此被拒）；iOS 同理——我们的更新横幅跳的是
  /// mirrorspeed.com/download，属于引导站外下载。更新一律交给 App Store。
  /// 安卓(自有渠道分发)与 Windows 仍保留提示。
  static final bool _kNoInAppUpdate = Platform.isIOS || Platform.isMacOS;

  /// 线上版本是否比当前 App 新（简单 semver 比较）。
  bool get updateAvailable =>
      !_kNoInAppUpdate &&
      _latestVersion != null && _isNewer(_latestVersion!, kAppVersion);
  /// 强制更新：当前版本低于线上下发的最低支持版本（min_supported_version）。
  bool get forceUpdate =>
      !_kNoInAppUpdate &&
      _minVersion != null && _isNewer(_minVersion!, kAppVersion);
  String get downloadUrl => 'https://www.mirrorspeed.com/download';

  static bool _isNewer(String remote, String local) {
    List<int> parse(String v) => v
        .replaceAll(RegExp(r'^v'), '')
        .split('+').first
        .split('.')
        .map((p) => int.tryParse(RegExp(r'\d+').stringMatch(p) ?? '0') ?? 0)
        .toList();
    final r = parse(remote), l = parse(local);
    for (var i = 0; i < 3; i++) {
      final rv = i < r.length ? r[i] : 0;
      final lv = i < l.length ? l[i] : 0;
      if (rv != lv) return rv > lv;
    }
    return false;
  }

  /// Days until subscription expires. null = no subscription or already expired.
  int? get daysUntilExpiry {
    if (_subExpiresAt == null) return null;
    final days = _subExpiresAt!.difference(DateTime.now()).inDays;
    return days >= 0 ? days : null;
  }

  // ── 流量额度（取第一个设备，通常用户只有一台设备）──────────
  int?  get dailyQuotaBytes   => _configs.isNotEmpty ? _configs.first.dailyQuotaBytes   : null;
  int?  get dailyQuotaSeconds => _configs.isNotEmpty ? _configs.first.dailyQuotaSeconds : null;
  int   get dailyBytesUsed   => _configs.isNotEmpty ? _configs.first.dailyBytesUsed   : 0;
  bool  get isSuspended      => _configs.isNotEmpty ? _configs.first.isSuspended      : false;
  double? get usageRatio     => _configs.isNotEmpty ? _configs.first.usageRatio       : null;
  bool get isLoggedIn => _supabase.auth.currentSession != null;

  /// 会员判定：优先用服务端下发的 is_paid；老版本服务端未下发时回退到
  /// 「拿到配置且无每日额度」的推断。_configs 为空且无服务端明示时必须
  /// 按免费处理，否则任何配置获取失败都会把免费用户误显示为会员。
  bool get isPaid {
    if (!isLoggedIn) return false;
    final serverPaid = ApiService.instance.lastIsPaid;
    if (_configs.isEmpty) return serverPaid == true;
    if (serverPaid != null) return serverPaid;
    return _configs.first.dailyQuotaBytes == null &&
        _configs.first.dailyQuotaSeconds == null;
  }

  AuthProvider() {
    _supabase.auth.onAuthStateChange.listen((data) {
      if (data.session != null) {
        _onLoggedIn();
      } else {
        _status = AuthStatus.unauthenticated;
        _configs = [];
        notifyListeners();
      }
    });
  }

  // ── 初始化（app 启动时调用）──────────────────────────────────
  Future<void> initialize() async {
    _loadAppMeta();   // 公开节点 + 版本 + 通告（无需登录，后台拉取）
    if (_supabase.auth.currentSession != null) {
      await _onLoggedIn();
    } else {
      _status = AuthStatus.unauthenticated;
      notifyListeners();
    }
  }

  // 拉取公开节点列表 + 最新版本 + 全局通告（#1 #2）。失败均静默。
  Future<void> _loadAppMeta() async {
    // Apple 平台连「请求版本接口」这一步都跳过，不只是不显示提示：
    // Guideline 2.4.5(vii) 禁止 App 自带任何独立于商店的更新机制，自建的版本
    // 检查 API 也算 —— 结果虽然不展示，但请求本身抓包可见，按字面即属违规。
    final results = await Future.wait([
      ApiService.instance.fetchPublicServers(),
      if (!_kNoInAppUpdate) ApiService.instance.fetchLatestVersion(),
      ApiService.instance.fetchAnnouncement(),
    ]);
    _publicServers = results[0] as List<ServerConfig>;
    refreshNodeQuality();
    if (!_kNoInAppUpdate) {
      final ver    = results[1] as Map<String, String?>?;
      _latestVersion = ver?['version'];
      _minVersion    = ver?['min_version'];
    }
    // 跳过版本请求时 announcement 的下标前移一位。
    _announcement = results[_kNoInAppUpdate ? 1 : 2] as Map<String, dynamic>?;
    notifyListeners();
  }

  /// 公开节点列表为空时补拉一次（节点页进入 / 定时刷新时调用）。
  ///
  /// 启动时的那次拉取可能失败而且不会重试：典型是国行 iPhone 首次启动，
  /// 系统「允许使用无线数据」的弹窗还没点，第一批请求全部失败 —— 结果未登录
  /// 用户的优质节点列表整个会话都是空的。这里只在列表为空时才发请求。
  bool _publicLoading = false;
  Future<void> ensurePublicServers() async {
    if (_publicServers.isNotEmpty || _publicLoading) return;
    _publicLoading = true;
    try {
      final list = await ApiService.instance.fetchPublicServers();
      if (list.isNotEmpty) {
        _publicServers = list;
        notifyListeners();
      }
      refreshNodeQuality();
    } catch (_) {
      // 静默：下次进入节点页/定时刷新再试
    } finally {
      _publicLoading = false;
    }
  }

  // ── 登录后流程 ───────────────────────────────────────────────
  Future<void> _onLoggedIn() async {
    _status = AuthStatus.loading;
    notifyListeners();

    // 冷启动先读优质配置缓存：秒出节点列表，且在引导域名被墙/超时时仍可连接。
    // 后续 refreshConfigs 成功会覆盖；失败则保留缓存内容。
    if (_configs.isEmpty) {
      final cached = await ApiService.instance.loadCachedConfigs();
      if (cached.isNotEmpty) {
        _configs = cached;
        notifyListeners();
      }
    }

    try {
      // 自动注册/获取设备
      // Pass cached device_id (if any) so the server can recognise returning devices
      // without relying on a device_fingerprint column that doesn't exist in the schema.
      final cachedId    = await _storage.read(key: 'device_id');
      final platform    = _getPlatform();
      final deviceName  = await _getDeviceName();
      final fingerprint = await _getDeviceFingerprint();   // 硬件指纹，区分不同终端

      final info = await ApiService.instance.registerDevice(
        platform:        platform,
        deviceName:      deviceName,
        cachedDeviceId:  cachedId,
        fingerprint:     fingerprint,
      );
      _deviceId    = info['device_id']    as String?;
      _deviceLabel = info['device_label'] as String?;

      // 缓存 device_id
      await _storage.write(key: 'device_id', value: _deviceId);

      // 拉取所有节点配置
      await refreshConfigs();

      // 拉取订阅到期时间（用于到期提醒）
      await _fetchSubscriptionExpiry();

      _status = AuthStatus.authenticated;
    } on ApiException catch (e) {
      if (e.code == 'DEVICE_LIMIT') {
        final max    = (e.data?['max'] as num?)?.toInt() ?? 2;
        final isPaid = e.data?['is_paid'] == true;
        _error  = _deviceLimitMessage(max: max, isPaid: isPaid);
        _status = AuthStatus.authenticated;
      } else if (e.message.contains('订阅')) {
        _status = AuthStatus.noSubscription;
      } else {
        _error  = e.message;
        _status = AuthStatus.authenticated; // 仍然已登录，只是配置获取失败
      }
    } catch (e) {
      _error  = e.toString();
      _status = AuthStatus.authenticated;
    }
    notifyListeners();
  }

  // ── 订阅到期时间 ─────────────────────────────────────────────
  Future<void> _fetchSubscriptionExpiry() async {
    try {
      final userId = _supabase.auth.currentUser?.id;
      if (userId == null) return;
      final res = await _supabase
          .from('subscriptions')
          .select('expires_at')
          .eq('user_id', userId)
          .eq('status', 'active')
          .maybeSingle();
      if (res != null && res['expires_at'] != null) {
        _subExpiresAt = DateTime.parse(res['expires_at'] as String).toLocal();
      }
    } catch (_) {
      // non-fatal
    }
  }

  /// 购买/恢复会员后调用：重新拉配置（额度→不限时）与订阅到期时间。
  Future<void> refreshMembership() async {
    await refreshConfigs();
    await _fetchSubscriptionExpiry();
    notifyListeners();
  }

  /// 用 cms(自建)最新质量分刷新节点忙闲档位。
  /// configs/public 响应里的 load_percent 是拉取时快照；cms 上每 60s 更新，
  /// 节点页进入/定时刷新时调用，档位分钟级新鲜且不占 Vercel/Supabase 额度。
  /// 失败静默（沿用 configs 里的旧值）。
  Future<void> refreshNodeQuality() async {
    final q = await ApiService.instance.fetchNodeQuality();
    if (q == null || q.isEmpty) return;
    var changed = false;
    for (final s in [...servers, ..._publicServers]) {
      final v = q[s.id];
      if (v != null && v != s.loadPercent) {
        s.loadPercent = v;
        changed = true;
      }
    }
    if (changed) notifyListeners();
  }

  // ── 刷新配置 ─────────────────────────────────────────────────
  Future<void> refreshConfigs() async {
    final devId = _deviceId ?? await _storage.read(key: 'device_id');
    try {
      _configs = await ApiService.instance.fetchConfigs(deviceId: devId);
      _error   = null;
    } on ApiException catch (e) {
      // 如果是 401 Unauthorized，先刷新 token 再重试一次
      if (e.message.contains('401') || e.message.contains('Unauthorized')) {
        try {
          await _supabase.auth.refreshSession();
          _configs = await ApiService.instance.fetchConfigs(deviceId: devId);
          _error   = null;
        } catch (_) {
          _error = e.message;
        }
      } else {
        _error = e.message;
      }
    } catch (e) {
      _error = e.toString();
    }
    refreshNodeQuality();   // cms 打补丁最新忙闲分(不阻塞/不报错)
    // 缓存会员标记：付费用户(无每日额度)下次冷启动可跳过开屏广告（#2）。
    await _persistMemberFlag();
    notifyListeners();
  }

  // 付费会员 = 服务端 is_paid，或无每日时长/流量额度。缓存供启动时（auth 未就绪前）判断。
  Future<void> _persistMemberFlag() async {
    final paid = ApiService.instance.lastIsPaid ??
        (_configs.isNotEmpty &&
            _configs.first.dailyQuotaSeconds == null &&
            _configs.first.dailyQuotaBytes == null);
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool('is_member', paid);
    // 运行时立即生效：会员 → 关停并丢弃所有广告（修复会员偶尔仍看到开屏，#3）。
    AdService.instance.setEnabled(!paid);
  }

  // ── 登出 ─────────────────────────────────────────────────────
  Future<void> signOut() async {
    await _supabase.auth.signOut();
    await _storage.delete(key: 'device_id');
    await ApiService.instance.clearCachedConfigs();  // 不保留上一账号的节点/私钥
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool('is_member', false);
    _deviceId = null; _configs = [];
    _status   = AuthStatus.unauthenticated;
    notifyListeners();
  }

  // ── 发送 OTP 验证码 ───────────────────────────────────────────
  Future<void> signInWithEmail(String email) async {
    try {
      await _supabase.auth.signInWithOtp(
        email:            email,
        shouldCreateUser: true,
        emailRedirectTo:  kAuthCallbackUrl,
      );
    } on AuthException catch (e) {
      // Map common Supabase error codes to friendlier Chinese messages
      final msg = e.message.toLowerCase();
      if (msg.contains('rate limit') || msg.contains('too many')) {
        throw Exception('发送太频繁，请稍后再试（每小时限 5 次）');
      } else if (msg.contains('invalid email') || msg.contains('email')) {
        throw Exception('邮箱地址无效，请检查后重试');
      } else if (msg.contains('server') || msg.contains('500')) {
        throw Exception('服务器暂时出错，请稍等片刻再重试');
      } else {
        throw Exception('发送失败：${e.message}');
      }
    }
  }

  // ── 验证 OTP 验证码 ──────────────────────────────────────────
  Future<void> verifyOtp(String email, String token) async {
    await _supabase.auth.verifyOTP(
      email: email,
      token: token,
      type:  OtpType.email,
    );
    // 验证成功后 onAuthStateChange 会自动触发 _onLoggedIn()
  }

  // ── 邮箱 + 密码 登录 ──────────────────────────────────────────
  Future<void> signInWithPassword(String email, String password) async {
    try {
      await _supabase.auth.signInWithPassword(email: email, password: password);
      // 成功后 onAuthStateChange 自动触发 _onLoggedIn()
    } on AuthException catch (e) {
      final msg = e.message.toLowerCase();
      if (msg.contains('invalid login') || msg.contains('credentials')) {
        throw Exception('邮箱或密码错误');
      } else if (msg.contains('not confirmed') || msg.contains('confirm')) {
        throw Exception('邮箱尚未确认，请先到邮箱点击确认链接');
      } else {
        throw Exception('登录失败：${e.message}');
      }
    }
  }

  // ── 邮箱 + 密码 注册 ──────────────────────────────────────────
  // 注册后通常需到邮箱点确认链接才能登录（取决于后台是否开启邮箱确认）。
  Future<void> signUpWithPassword(String email, String password) async {
    try {
      await _supabase.auth.signUp(
        email:           email,
        password:        password,
        emailRedirectTo: kAuthCallbackUrl,
      );
    } on AuthException catch (e) {
      final msg = e.message.toLowerCase();
      if (msg.contains('already') || msg.contains('registered')) {
        throw Exception('该邮箱已注册，请直接登录');
      } else if (msg.contains('weak') || msg.contains('password')) {
        throw Exception('密码太弱，至少 6 位');
      } else {
        throw Exception('注册失败：${e.message}');
      }
    }
  }

  // ── OAuth 登录 ───────────────────────────────────────────────
  /// Google 登录。
  ///
  /// Apple(iOS/macOS)：用系统的 ASWebAuthenticationSession 在 App 内完成
  /// —— App Store 审核指南 Guideline 4 禁止把用户送到默认浏览器登录
  /// （2026-12-02 macOS 3.0.2 因此被拒）。自己拿 authorize URL、自己接回调、
  /// 再把回调 URL 交给 Supabase 换 session（PKCE，code_verifier 由
  /// getOAuthSignInUrl 时存下，见 main.dart 的 authFlowType）。
  ///
  /// 安卓/Windows：保持原有 signInWithOAuth（系统浏览器 + mirrorspeed:// deep
  /// link 回传，由 main.dart 的 app_links 监听完成），行为不变。
  ///
  /// 返回 true=已登录；false=用户取消。
  Future<bool> signInWithGoogle() async {
    try {
      if (!WebAuth.supported) {
        await _supabase.auth.signInWithOAuth(
          OAuthProvider.google,
          redirectTo: kAuthCallbackUrl,
        );
        return true;   // 结果经 deep link 异步回来，这里只代表「已拉起」
      }

      final res = await _supabase.auth.getOAuthSignInUrl(
        provider:   OAuthProvider.google,
        redirectTo: kAuthCallbackUrl,
      );
      final callback = await WebAuth.authenticate(
        url:            res.url,
        callbackScheme: kAuthCallbackScheme,
      );
      if (callback == null) return false;             // 用户取消
      await _supabase.auth.getSessionFromUrl(Uri.parse(callback));
      return true;
    } on AuthException catch (e) {
      throw Exception('Google 登录失败：${e.message}');
    } on PlatformException catch (e) {
      throw Exception('Google 登录失败：${e.message ?? e.code}');
    }
  }

  // ── 工具方法 ─────────────────────────────────────────────────
  // 设备数量超限提示：跟随系统语言；免费用户额外引导升级到收费版（更多终端）。
  String _deviceLimitMessage({required int max, required bool isPaid}) {
    if (isPaid) {
      return tr(
        '设备数量已达上限（$max 台），请在网页端删除旧设备后再试。',
        'Device limit reached ($max devices). Remove an old device on the web portal to add a new one.',
      );
    }
    return tr(
      '免费版最多 $max 台设备。升级到会员可同时使用 8 台设备，请在网页端删除旧设备或升级会员。',
      'The free plan allows up to $max devices. Upgrade to Premium to use 8 devices at once, or remove an old device on the web portal.',
    );
  }

  Future<String> _getDeviceFingerprint() async {
    // 先尝试从安全存储读取缓存的指纹
    final cached = await _storage.read(key: 'device_fingerprint');
    if (cached != null) return cached;

    final info = DeviceInfoPlugin();
    String fp;
    if (Platform.isAndroid) {
      final d = await info.androidInfo;
      fp = d.id; // Android hardware device ID
    } else if (Platform.isIOS) {
      final d = await info.iosInfo;
      fp = d.identifierForVendor ?? 'ios_unknown_${DateTime.now().millisecondsSinceEpoch}';
    } else if (Platform.isWindows) {
      final d = await info.windowsInfo;
      fp = d.deviceId;
    } else if (Platform.isMacOS) {
      final d = await info.macOsInfo;
      fp = d.systemGUID ?? 'macos_unknown_${DateTime.now().millisecondsSinceEpoch}';
    } else {
      fp = 'unknown_${DateTime.now().millisecondsSinceEpoch}';
    }
    await _storage.write(key: 'device_fingerprint', value: fp);
    return fp;
  }

  String _getPlatform() {
    if (Platform.isAndroid) return 'android';
    if (Platform.isIOS)     return 'ios';
    if (Platform.isWindows) return 'windows';
    if (Platform.isMacOS)   return 'macos';
    return 'linux';
  }

  Future<String> _getDeviceName() async {
    final info = DeviceInfoPlugin();
    if (Platform.isAndroid) {
      final d = await info.androidInfo;
      return '${d.brand} ${d.model}';
    } else if (Platform.isIOS) {
      final d = await info.iosInfo;
      return d.name;
    } else if (Platform.isWindows) {
      final d = await info.windowsInfo;
      return d.computerName;
    } else if (Platform.isMacOS) {
      final d = await info.macOsInfo;
      return d.computerName;
    }
    return 'My Device';
  }
}
