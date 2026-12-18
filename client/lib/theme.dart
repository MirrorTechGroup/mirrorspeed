import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:shared_preferences/shared_preferences.dart';

// ── 兼容旧代码的顶层常量（深色值；尚未适配主题的页面仍在用）───────────────
// 新代码请用 context.ms.<token>（见 MsColors）以支持明/暗切换。
const kBrand     = Color(0xFF34EDBB);  // 品牌薄荷绿（设计稿 --pri）
const kBrandDark = Color(0xFF0DB388);  // 浅色主题 --pri
const kSuccess   = Color(0xFF34D399);  // 设计稿 --ok
const kDanger    = Color(0xFFF87171);  // 设计稿 --err
const kSurface   = Color(0xFF0B1114);  // 设计稿 --bg2
const kCard      = Color(0xFF0E1416);  // rgba(255,255,255,.045) 叠在 #05080A 上的实色近似
const kBg        = Color(0xFF05080A);  // 设计稿 --bg
const kPanel     = Color(0xFF0B1114);
const kAccentOn  = Color(0xFF34D399);  // 连接态绿
const kGold      = Color(0xFFE9C67F);  // 设计稿 --gold
const kMuted     = Color(0xFF8D9D9C);  // 设计稿 --mut

// 品牌渐变：135° 薄荷 → 天青（设计稿 --grad）。
const kGradDark  = [Color(0xFF43F7C6), Color(0xFF1FB7EA)];
const kGradLight = [Color(0xFF17C995), Color(0xFF0EA5D6)];
// 黑金渐变：会员卡片 / 金色按钮（设计稿 --goldG）。
const kGoldGrad  = [Color(0xFFF8E2AA), Color(0xFFD6A65A), Color(0xFFB07E3A)];
const kGoldInk   = Color(0xFF2A1B05);  // 金底上的深色文字

/// 语义化配色令牌（明/暗各一套，对齐 mirrorspeed-app-redesign 设计稿的 CSS 变量）。
/// 新 UI 一律通过 `context.ms.xxx` 取色。
@immutable
class MsColors extends ThemeExtension<MsColors> {
  final Color bg;          // --bg    页面背景
  final Color bgGradTop;   // --bg2   背景渐变顶 / 次背景
  final Color card;        // --card  卡片/面板
  final Color card2;       // --card2 卡内小块（国旗框/图标框）
  final Color cardBorder;  // --line  卡片描边
  final Color divider;     // --line  分隔线
  final Color textPrimary; // --fg
  final Color textSecondary; // --mut
  final Color textMuted;   // --dim
  final Color brand;       // --pri   品牌薄荷绿
  final Color brand2;      // --pri2  品牌天青（渐变终点）
  final Color onBrand;     // --priT  薄荷/渐变底上的文字色
  final Color accentOn;    // --ok    已连接绿 / 延迟优
  final Color warn;        // --warn  延迟中
  final Color gold;        // --gold  会员金
  final Color goldBannerBg;
  final Color danger;      // --err
  final Color navBg;       // --glass 底部导航玻璃底
  final Color pill;        // 顶部小胶囊/图标钮背景
  final Color ringTrack;   // --line2 圆环底色/轨道
  final List<Color> grad;  // --grad  品牌渐变（135° 薄荷 → 天青）

  const MsColors({
    required this.bg, required this.bgGradTop, required this.card, required this.card2,
    required this.cardBorder, required this.divider,
    required this.textPrimary, required this.textSecondary, required this.textMuted,
    required this.brand, required this.brand2, required this.onBrand, required this.accentOn,
    required this.warn, required this.gold, required this.goldBannerBg, required this.danger,
    required this.navBg, required this.pill, required this.ringTrack, required this.grad,
  });

  /// 品牌渐变（--grad）。135°。
  LinearGradient get brandGrad =>
      LinearGradient(colors: grad, begin: Alignment.topLeft, end: Alignment.bottomRight);

  bool get _isLight => bg.computeLuminance() > 0.5;
  bool get isDark   => !_isLight;

  /// 柔和染色阴影（skill 规范：阴影色带环境色、永不纯灰，模糊大、扩散负值）。
  List<BoxShadow> get softShadow => _isLight
      ? const [BoxShadow(color: Color(0x140A2A25), blurRadius: 28,
          offset: Offset(0, 12), spreadRadius: -10)]
      : const [BoxShadow(color: Color(0x73000000), blurRadius: 28,
          offset: Offset(0, 12), spreadRadius: -10)];

  /// 主操作（连接钮/CTA）的品牌色光晕。
  List<BoxShadow> brandGlow([double a = 0.45]) => [BoxShadow(
      color: brand.withOpacity(a), blurRadius: 36,
      offset: const Offset(0, 12), spreadRadius: -8)];

  /// 会员金 CTA 的金色光晕。
  List<BoxShadow> goldGlow([double a = 0.4]) => [BoxShadow(
      color: gold.withOpacity(a), blurRadius: 30,
      offset: const Offset(0, 12), spreadRadius: -8)];

  /// 统一卡片装饰：card 底 + 细描边 + 柔和阴影。
  BoxDecoration cardDeco({double r = 18, Color? border}) => BoxDecoration(
      color: card, borderRadius: BorderRadius.circular(r),
      border: Border.all(color: border ?? cardBorder),
      boxShadow: softShadow);

  static const dark = MsColors(
    // 深色整体抬亮一档：纯黑底(05080A)观感太闷，卡片与描边同步加强出层次。
    bg:            Color(0xFF0A1013),
    bgGradTop:     Color(0xFF121A1E),
    card:          Color(0x12FFFFFF),  // rgba(255,255,255,.07)
    card2:         Color(0x1AFFFFFF),  // rgba(255,255,255,.10)
    cardBorder:    Color(0x1AFFFFFF),  // rgba(255,255,255,.10)
    divider:       Color(0x16FFFFFF),
    textPrimary:   Color(0xFFEEF5F3),
    textSecondary: Color(0xFF8D9D9C),
    textMuted:     Color(0xFF66797C),
    brand:         Color(0xFF34EDBB),
    brand2:        Color(0xFF20C4EC),
    onBrand:       Color(0xFF04140F),
    accentOn:      Color(0xFF34D399),
    warn:          Color(0xFFF5B544),
    gold:          Color(0xFFE9C67F),
    goldBannerBg:  Color(0xFF211B0E),
    danger:        Color(0xFFF87171),
    navBg:         Color(0xB8141D21),  // rgba(20,29,33,.72)
    pill:          Color(0x1AFFFFFF),
    ringTrack:     Color(0x29FFFFFF),  // rgba(255,255,255,.16)
    grad:          kGradDark,
  );

  static const light = MsColors(
    // 浅色拉低一档灰度：纯白底( F2F6F5 )+白卡片几乎无边界，背景压灰出层次。
    bg:            Color(0xFFE5ECEA),
    bgGradTop:     Color(0xFFDAE4E0),
    card:          Color(0xFFFFFFFF),
    card2:         Color(0xFFEDF3F1),
    cardBorder:    Color(0x1F0A1E1E),  // rgba(10,30,30,.12)
    divider:       Color(0x1A0A1E1E),
    textPrimary:   Color(0xFF0A1517),
    textSecondary: Color(0xFF5C6E6E),
    textMuted:     Color(0xFF93A3A2),
    brand:         Color(0xFF0DB388),
    brand2:        Color(0xFF0EA5D6),
    onBrand:       Color(0xFFFFFFFF),
    accentOn:      Color(0xFF17A974),  // --ok 在浅底上压深一档保证可读
    warn:          Color(0xFFD97706),
    gold:          Color(0xFFB6842F),
    goldBannerBg:  Color(0xFFFBEFCF),
    danger:        Color(0xFFE5484D),
    navBg:         Color(0xCCFFFFFF),  // rgba(255,255,255,.8)
    pill:          Color(0xFFFFFFFF),
    ringTrack:     Color(0x210A1E1E),  // rgba(10,30,30,.13)
    grad:          kGradLight,
  );

  @override
  MsColors copyWith({
    Color? bg, Color? bgGradTop, Color? card, Color? card2, Color? cardBorder,
    Color? divider, Color? textPrimary, Color? textSecondary, Color? textMuted,
    Color? brand, Color? brand2, Color? onBrand, Color? accentOn, Color? warn,
    Color? gold, Color? goldBannerBg, Color? danger, Color? navBg, Color? pill,
    Color? ringTrack, List<Color>? grad,
  }) => MsColors(
    bg: bg ?? this.bg, bgGradTop: bgGradTop ?? this.bgGradTop, card: card ?? this.card,
    card2: card2 ?? this.card2, cardBorder: cardBorder ?? this.cardBorder,
    divider: divider ?? this.divider,
    textPrimary: textPrimary ?? this.textPrimary, textSecondary: textSecondary ?? this.textSecondary,
    textMuted: textMuted ?? this.textMuted,
    brand: brand ?? this.brand, brand2: brand2 ?? this.brand2, onBrand: onBrand ?? this.onBrand,
    accentOn: accentOn ?? this.accentOn, warn: warn ?? this.warn,
    gold: gold ?? this.gold, goldBannerBg: goldBannerBg ?? this.goldBannerBg,
    danger: danger ?? this.danger, navBg: navBg ?? this.navBg, pill: pill ?? this.pill,
    ringTrack: ringTrack ?? this.ringTrack, grad: grad ?? this.grad,
  );

  @override
  MsColors lerp(ThemeExtension<MsColors>? other, double t) {
    if (other is! MsColors) return this;
    Color c(Color a, Color b) => Color.lerp(a, b, t)!;
    return MsColors(
      bg: c(bg, other.bg), bgGradTop: c(bgGradTop, other.bgGradTop),
      card: c(card, other.card), card2: c(card2, other.card2),
      cardBorder: c(cardBorder, other.cardBorder), divider: c(divider, other.divider),
      textPrimary: c(textPrimary, other.textPrimary),
      textSecondary: c(textSecondary, other.textSecondary),
      textMuted: c(textMuted, other.textMuted),
      brand: c(brand, other.brand), brand2: c(brand2, other.brand2),
      onBrand: c(onBrand, other.onBrand), accentOn: c(accentOn, other.accentOn),
      warn: c(warn, other.warn), gold: c(gold, other.gold),
      goldBannerBg: c(goldBannerBg, other.goldBannerBg), danger: c(danger, other.danger),
      navBg: c(navBg, other.navBg), pill: c(pill, other.pill),
      ringTrack: c(ringTrack, other.ringTrack),
      grad: t < 0.5 ? grad : other.grad,
    );
  }
}

/// 便捷取色：`context.ms.brand`。
extension MsColorsX on BuildContext {
  MsColors get ms => Theme.of(this).extension<MsColors>() ?? MsColors.dark;
}

/// 全局当前配色：App 顶层在每次构建时同步（见 app.dart）。供无 context 的
/// helper 方法/静态构造直接取色（`msNow.textPrimary`）。有 context 时优先用 `context.ms`。
MsColors msNow = MsColors.dark;

ThemeData _base(Brightness b, MsColors ms) {
  final base = b == Brightness.dark ? ThemeData.dark() : ThemeData.light();
  return base.copyWith(
    brightness: b,
    scaffoldBackgroundColor: ms.bg,
    extensions: [ms],
    colorScheme: (b == Brightness.dark ? const ColorScheme.dark() : const ColorScheme.light())
        .copyWith(primary: ms.brand, secondary: ms.accentOn, error: ms.danger, surface: ms.card),
    textTheme: base.textTheme.apply(bodyColor: ms.textPrimary, displayColor: ms.textPrimary),
    cardTheme: CardThemeData(
      color: ms.card, elevation: 0,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
    ),
    inputDecorationTheme: InputDecorationTheme(
      filled: true, fillColor: ms.card,
      border: OutlineInputBorder(borderRadius: BorderRadius.circular(12), borderSide: BorderSide.none),
      focusedBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(12),
        borderSide: BorderSide(color: ms.brand, width: 1.5)),
      contentPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
    ),
    elevatedButtonTheme: ElevatedButtonThemeData(
      style: ElevatedButton.styleFrom(
        backgroundColor: ms.brand, foregroundColor: ms.onBrand,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
        padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 14), elevation: 0,
        textStyle: const TextStyle(fontSize: 15, fontWeight: FontWeight.w600),
      ),
    ),
  );
}

ThemeData buildDarkTheme()  => _base(Brightness.dark,  MsColors.dark);
ThemeData buildLightTheme() => _base(Brightness.light, MsColors.light);
// 兼容旧调用（app.dart 会改用 dark/light 双主题）。
ThemeData buildTheme() => buildDarkTheme();

/// 主题模式控制器：浅色 / 深色 / 跟随系统 三档 + 持久化。默认跟随系统。
class ThemeController extends ChangeNotifier {
  static const _kKey = 'theme_mode';   // 'system' | 'light' | 'dark'
  ThemeMode _mode = ThemeMode.system;  // 默认跟随系统
  ThemeMode get mode => _mode;

  /// 当前**有效**是否深色：system 档解析为系统当前明暗。
  bool get isDark => _mode == ThemeMode.dark ||
      (_mode == ThemeMode.system &&
       WidgetsBinding.instance.platformDispatcher.platformBrightness == Brightness.dark);

  static String _enc(ThemeMode m) =>
      m == ThemeMode.dark ? 'dark' : m == ThemeMode.light ? 'light' : 'system';

  Future<void> load() async {
    try {
      final v = (await SharedPreferences.getInstance()).getString(_kKey);
      _mode = v == 'dark' ? ThemeMode.dark
            : v == 'light' ? ThemeMode.light
            : ThemeMode.system;   // 无记录/'system' → 跟随系统
    } catch (_) {}
    _syncOverlay();
    notifyListeners();
  }

  /// 显式设定某一档（「我的 → 外观」浅色/深色/系统）。
  Future<void> setMode(ThemeMode m) async {
    if (m == _mode) return;
    _mode = m;
    _syncOverlay();
    notifyListeners();
    try {
      await (await SharedPreferences.getInstance()).setString(_kKey, _enc(m));
    } catch (_) {}
  }

  /// 快捷反色（首页右上角按钮）：按当前有效明暗切到相反的显式档。
  Future<void> toggle() => setMode(isDark ? ThemeMode.light : ThemeMode.dark);

  // 状态栏图标随有效主题反色。
  void _syncOverlay() {
    SystemChrome.setSystemUIOverlayStyle(
      isDark ? SystemUiOverlayStyle.light : SystemUiOverlayStyle.dark);
  }
}
