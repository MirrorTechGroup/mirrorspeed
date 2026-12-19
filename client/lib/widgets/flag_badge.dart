// 国旗渲染：emoji 区域指示符在 Windows 上没有字形（只显示两个字母），
// 统一改为内置 flag-icons SVG（assets/flags/<iso>.svg，MIT，4x3）。
// 传入旗帜 emoji 或 ISO；无资产/无法解析时回退 emoji 文本。
import 'package:flutter/material.dart';
import 'package:flutter_svg/flutter_svg.dart';

class FlagBadge extends StatelessWidget {
  /// 旗帜 emoji（如 🇺🇸）或 ISO alpha-2（如 'US'）。
  final String flag;
  /// 显示宽度；高度按 4:3 自动算出。
  final double width;
  const FlagBadge(this.flag, {super.key, this.width = 24});

  /// emoji/原文 → ISO alpha-2（大写）；识别不出返回 ''。
  static String isoOf(String flag) {
    if (flag.length == 2) {
      final up = flag.toUpperCase();
      if (up.codeUnitAt(0) >= 65 && up.codeUnitAt(0) <= 90 &&
          up.codeUnitAt(1) >= 65 && up.codeUnitAt(1) <= 90) return up;
    }
    final runes = flag.runes.toList();
    const base = 0x1F1E6;
    for (var i = 0; i + 1 < runes.length; i++) {
      final a = runes[i] - base, b = runes[i + 1] - base;
      if (a >= 0 && a <= 25 && b >= 0 && b <= 25) {
        return String.fromCharCode(65 + a) + String.fromCharCode(65 + b);
      }
    }
    return '';
  }

  @override
  Widget build(BuildContext context) {
    final iso = isoOf(flag);
    if (iso.isNotEmpty && _bundled.contains(iso)) {
      final r = BorderRadius.circular(width * 0.12);
      return Container(
        decoration: BoxDecoration(borderRadius: r,
          border: Border.all(color: Colors.black.withOpacity(0.10), width: 0.5)),
        child: ClipRRect(borderRadius: r, child: SvgPicture.asset(
          'assets/flags/${iso.toLowerCase()}.svg',
          width: width, height: width * 0.75, fit: BoxFit.cover)),
      );
    }
    return Text(flag.isEmpty ? '🌐' : flag,
      style: TextStyle(fontSize: width * 0.85, height: 1));
  }
}

// 已打包进 assets/flags/ 的 ISO 清单（构建时生成）。
const Set<String> _bundled = {
  'AD',
  'AE',
  'AF',
  'AL',
  'AM',
  'AO',
  'AQ',
  'AR',
  'AT',
  'AU',
  'AZ',
  'BA',
  'BD',
  'BE',
  'BG',
  'BH',
  'BN',
  'BO',
  'BR',
  'BS',
  'BT',
  'BW',
  'BY',
  'BZ',
  'CA',
  'CD',
  'CH',
  'CI',
  'CL',
  'CM',
  'CN',
  'CO',
  'CR',
  'CU',
  'CY',
  'CZ',
  'DE',
  'DK',
  'DO',
  'DZ',
  'EC',
  'EE',
  'EG',
  'ES',
  'ET',
  'EU',
  'FI',
  'FJ',
  'FO',
  'FR',
  'GB',
  'GE',
  'GG',
  'GH',
  'GI',
  'GR',
  'GT',
  'GY',
  'HK',
  'HN',
  'HR',
  'HT',
  'HU',
  'IC',
  'ID',
  'IE',
  'IL',
  'IM',
  'IN',
  'IQ',
  'IR',
  'IS',
  'IT',
  'JE',
  'JM',
  'JO',
  'JP',
  'KE',
  'KG',
  'KH',
  'KP',
  'KR',
  'KW',
  'KZ',
  'LA',
  'LB',
  'LI',
  'LK',
  'LT',
  'LU',
  'LV',
  'LY',
  'MA',
  'MC',
  'MD',
  'ME',
  'MK',
  'MM',
  'MN',
  'MO',
  'MT',
  'MU',
  'MV',
  'MX',
  'MY',
  'MZ',
  'NA',
  'NG',
  'NI',
  'NL',
  'NO',
  'NP',
  'NZ',
  'OM',
  'PA',
  'PE',
  'PG',
  'PH',
  'PK',
  'PL',
  'PR',
  'PS',
  'PT',
  'PY',
  'QA',
  'RO',
  'RS',
  'RU',
  'SA',
  'SD',
  'SE',
  'SG',
  'SI',
  'SK',
  'SM',
  'SN',
  'SR',
  'ST',
  'SV',
  'SY',
  'TH',
  'TJ',
  'TL',
  'TM',
  'TN',
  'TR',
  'TT',
  'TW',
  'TZ',
  'UA',
  'UG',
  'UN',
  'US',
  'UY',
  'UZ',
  'VE',
  'VN',
  'XK',
  'YE',
  'ZA',
  'ZW',
};
