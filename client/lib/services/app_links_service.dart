import 'dart:convert';
import 'package:shared_preferences/shared_preferences.dart';
import '../models/app_link.dart';
import '../version.dart';
import 'api_service.dart';

/// 「相关资源」外链服务：portal /api/app/links.json 下发，**按 App 版本固化**。
///
/// 读取策略（用户指定）：
/// - 首次安装 → 拉线上，成功后固化到本地（json + 当时的 kAppVersion）；
/// - 版本升级（kAppVersion 变化）→ 重新拉一次并固化；
/// - 其余情况 → 只用本地固化值，不发请求；
/// - 拉取失败 → 回落旧缓存（即使版本不同）→ 再回落内置默认。
class AppLinksService {
  AppLinksService._();
  static final AppLinksService instance = AppLinksService._();

  static const _kJson = 'app_links_json';
  static const _kVer  = 'app_links_ver';

  // 线上不可达且无任何缓存时的兜底（与 portal 路由 DEFAULTS 保持一致）。
  static const List<AppLink> defaults = [
    AppLink(key: 'github',   url: 'https://github.com/Mirrorspeed',     label: 'GitHub'),
    AppLink(key: 'telegram', url: 'https://t.me/mirrorspeed',           label: 'Telegram'),
    AppLink(key: 'x',        url: 'https://x.com/MirrorspeedVPN',       label: 'X · @MirrorspeedVPN'),
    AppLink(key: 'airlane',  url: 'https://www.airlane.cloud',          label: 'airlane.cloud'),
    AppLink(key: 'poolvip',  url: 'https://poolvip.airlane.cloud',      label: 'poolvip'),
  ];

  List<AppLink>? _links;

  /// 当前可用链接（未加载时给内置默认，保证 UI 永远有内容可画）。
  List<AppLink> get links => _links ?? defaults;

  /// 装载：命中同版本缓存直接返回；否则尝试线上拉取一次。
  /// 幂等，可在页面 initState 调，每次启动最多一次网络请求（仅版本变化时）。
  Future<List<AppLink>> load() async {
    final p = await SharedPreferences.getInstance();
    final savedJson = p.getString(_kJson);
    final savedVer  = p.getString(_kVer);

    if (_links != null) return _links!;
    if (savedVer == kAppVersion && savedJson != null) {
      return _links = _parse(savedJson) ?? defaults;
    }

    // 版本变化 / 首次安装 → 拉线上固化一次。
    final remote = await ApiService.instance.fetchAppLinks();
    if (remote != null && remote.isNotEmpty) {
      _links = remote;
      await p.setString(_kJson, jsonEncode(remote.map((e) => e.toJson()).toList()));
      await p.setString(_kVer, kAppVersion);
      return _links!;
    }
    // 拉取失败：优先用旧缓存，再不行默认。
    return _links = _parse(savedJson ?? '') ?? defaults;
  }

  static List<AppLink>? _parse(String s) {
    try {
      final raw = jsonDecode(s) as List;
      final out = [
        for (final e in raw) AppLink.fromJson((e as Map).cast<String, dynamic>())
      ]..removeWhere((l) => l.url.isEmpty || l.label.isEmpty);
      return out.isEmpty ? null : out;
    } catch (_) {
      return null;
    }
  }
}
