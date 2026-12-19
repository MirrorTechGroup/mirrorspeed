import 'dart:ui';
import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'l10n/strings.dart';

/// 语言覆盖：用户在设置里手动选语言（不跟随系统）；未设置则跟随设备。
/// 切换后 App 顶层 Consumer 重建 → 全局 tr()/Brand 重新求值。
class LocaleController extends ChangeNotifier {
  static const _kKey = 'lang_override';   // 'zh' | 'en' | 'ru' | 'es' | 'fr' | 'fa' | null(跟随系统)
  static String? _override;               // 供 Brand.lang 同步读取
  String? get override => _override;

  Future<void> load() async {
    try {
      _override = (await SharedPreferences.getInstance()).getString(_kKey);
    } catch (_) {}
    notifyListeners();
  }

  /// 在 中文 ↔ 英文 间切换（以当前生效语言为准）。
  Future<void> toggle() async {
    _override = Brand.isZh ? 'en' : 'zh';
    notifyListeners();
    try {
      await (await SharedPreferences.getInstance()).setString(_kKey, _override!);
    } catch (_) {}
  }

  /// 设置语言：null=跟随系统 / 任一支持的语言码。切换后顶层 Consumer 重建。
  Future<void> setOverride(String? v) async {
    _override = v;
    notifyListeners();
    try {
      final p = await SharedPreferences.getInstance();
      if (v == null) { await p.remove(_kKey); } else { await p.setString(_kKey, v); }
    } catch (_) {}
  }
}

/// 双壳品牌抽象（单 App，运行时按设备语言切壳）。
///
/// 背景 / 设计说明（给后续开发者 / AI）：
/// - 本 App 是**单一安装包**(applicationId=com.mirrorspeed.vpn)，上架 Google Play 用一个 listing，
///   以减少维护成本。原来的 `global` / `cn` 两个 flavor 已**合并**。
/// - "壳"由**运行时设备语言**决定，不再用编译期 `--dart-define=APP_FLAVOR`：
///     · 中文环境  → 镜速加速器（合规：面向中文用户**不出现 "VPN" 字样**）
///     · 其它语言  → MirrorSpeed VPN（正常显示）
/// - 启动器图标名称由 Android 资源限定符自动切换（res/values 与 res/values-zh 的 app_name），
///   与本类无关；本类负责 **App 内**的文案 / 功能开关。
/// - 未来两壳的功能可能分化（不同特性 / 不同合规策略）——一切差异都应集中到本类，
///   通过新增 getter 扩展，**不要**把 `Brand.isZh` 判断散落到各处。
class Brand {
  Brand._();

  /// 支持的语言码（'zh'/'en' + kL10n 里有译文的语言）。
  static const supportedLangs = ['zh', 'en', 'ru', 'es', 'fr', 'fa'];

  /// 当前语言码：优先用户覆盖（LocaleController），否则跟随设备语言；
  /// 设备语言不在支持列表时回落 'en'。
  static String get lang {
    final o = LocaleController._override;
    if (o != null && supportedLangs.contains(o)) return o;
    final d = PlatformDispatcher.instance.locale.languageCode.toLowerCase();
    return supportedLangs.contains(d) ? d : 'en';
  }

  /// 当前是否中文（= lang == 'zh'）。注意：合规/功能门控请继续用本 getter，
  /// 只有文案才应该走 tr()。
  static bool get isZh => lang == 'zh';

  /// 波斯语 RTL：fa 下界面应镜像。
  static bool get isRtl => lang == 'fa';

  /// App 内显示的产品名称。
  static String get appName => isZh ? '镜速加速器' : 'MirrorSpeed VPN';

  /// 合规：中文壳不显示 "VPN" 字样。
  static bool get hideVpnWording => isZh;

  /// 是否展示「智能/全局」路由切换。国内外都适用：智能=按地区/规则分流（境内直连、
  /// 境外走 VPN），全局=所有流量走 VPN。故两壳都展示。
  /// 注：分应用黑白名单仍仅中文壳生效（见 vpn/shared 里的 isZh 门控）。
  static bool get showSmartRouting => true;
}

/// 轻量本地化：`tr('已连接', 'Connected')`。
/// zh→zh；en→en；其它语言按英文字符串查 kL10n，查不到回落英文。
/// 含 $var 插值的 key 按模板匹配并把运行值回填进译文占位符。
String tr(String zh, String en) {
  final l = Brand.lang;
  if (l == 'zh') return zh;
  if (l == 'en') return en;
  final hit = kL10n[en]?[l];
  if (hit != null) return hit;
  // 模板匹配：key 里带 $x/${x} 的按占位符正则比对运行串，命中则回填译文占位符。
  for (final t in _templates) {
    final m = t.key.matchAsPrefix(en);
    if (m != null) {
      final v = t.value[l];
      return v == null ? en : _fill(v, m);
    }
  }
  return en;
}

final _ident = RegExp(r'[A-Za-z0-9_]');

// 懒建模板正则表：kL10n 中含 '$' 的 key → (regex, 该 key 的译文 map)。
final List<MapEntry<RegExp, Map<String, String>>> _templates = [
  for (final e in kL10n.entries)
    if (e.key.contains(r'$')) MapEntry(_tmplRe(e.key), e.value),
];

// "Your version is outdated. Please update to v$version to continue." →
// ^Your\ version\ ...\ v(.+?)\ to\ continue\.$（每个 $x/${x} → 捕获组）
RegExp _tmplRe(String k) {
  final b = StringBuffer('^');
  var i = 0;
  while (i < k.length) {
    if (k[i] == r'$') {
      if (i + 1 < k.length && k[i + 1] == '{') {
        final j = k.indexOf('}', i + 2);
        b.write('(.+?)');
        i = j < 0 ? k.length : j + 1;
      } else {
        var j = i + 1;
        while (j < k.length && _ident.hasMatch(k[j])) j++;
        b.write('(.+?)');
        i = j;
      }
    } else {
      b.write(RegExp.escape(k[i]));
      i++;
    }
  }
  b.write(r'$');
  return RegExp(b.toString());
}

// 把译文中第 N 个占位符替换为匹配到的第 N 个捕获组。
String _fill(String tmpl, Match m) {
  final b = StringBuffer();
  var i = 0, n = 0;
  while (i < tmpl.length) {
    if (tmpl[i] == r'$') {
      String? val;
      int next;
      if (i + 1 < tmpl.length && tmpl[i + 1] == '{') {
        final j = tmpl.indexOf('}', i + 2);
        next = j < 0 ? tmpl.length : j + 1;
      } else {
        var j = i + 1;
        while (j < tmpl.length && _ident.hasMatch(tmpl[j])) j++;
        next = j;
      }
      n++;
      if (n <= m.groupCount) val = m.group(n);
      b.write(val ?? tmpl.substring(i, next));
      i = next;
    } else {
      b.write(tmpl[i]);
      i++;
    }
  }
  return b.toString();
}
