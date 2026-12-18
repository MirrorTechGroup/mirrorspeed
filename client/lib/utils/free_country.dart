// 共享节点名解析：新版格式「英文国家名 - IP」（如 "South Korea - 1.2.3.4"），
// 兼容旧版旗帜 emoji。供服务器列表与主页统一使用，避免各处重复。
import '../models/server_config.dart' show continentOfIso;

// 分组 key：英文国家名 / ISO 码（旗帜）/ ''。
String freeCountryKey(String name) {
  final idx = name.indexOf(' - ');
  if (idx > 0) {
    var c = name.substring(0, idx);
    // key 里可能带旗帜 emoji（如 "🇺🇸 United States - 1.2.3.4"），先剥掉再查表
    c = c.replaceAll(RegExp(r'[\u{1F1E6}-\u{1F1FF}]', unicode: true), '').trim();
    if (c.isNotEmpty) return c;
  }
  return _isoFromFlag(name);
}

String _isoFromFlag(String name) {
  final runes = name.runes.toList();
  const base = 0x1F1E6;
  for (var i = 0; i < runes.length - 1; i++) {
    final a = runes[i] - base, b = runes[i + 1] - base;
    if (a >= 0 && a <= 25 && b >= 0 && b <= 25) {
      return String.fromCharCode(65 + a) + String.fromCharCode(65 + b);
    }
  }
  return '';
}

String freeFlagOf(String iso) {
  if (iso.length != 2) return '';
  const base = 0x1F1E6;
  return String.fromCharCodes([base + (iso.codeUnitAt(0) - 65), base + (iso.codeUnitAt(1) - 65)]);
}

/// key（英文国家名 / ISO / 常见别名）→ ISO alpha-2；识别不出返回 ''。
/// 查询链：ISO 直中 → 英文全名 → 别名表 → key 内含旗帜。
String _isoOfKey(String key) {
  if (key.isEmpty) return '';
  final up = key.toUpperCase();
  if (up.length == 2 && _kByIso.containsKey(up)) return up;
  final byName = _kByName[key] ?? _kByNameL[key.toLowerCase()];
  if (byName != null) return byName[1];
  final alias = _kAlias[key.toLowerCase()];
  if (alias != null) return alias;
  return _isoFromFlag(key);
}

// 分组/国家的本地化显示名（key 可能是英文国家名或 ISO 码）。
String freeCountryLabel(String key, bool zh) {
  if (key.isEmpty) return zh ? '其他' : 'Other';
  final byName = _kByName[key] ?? _kByNameL[key.toLowerCase()];
  if (byName != null) return zh ? byName[0] : key;
  final byIso = _kByIso[_isoOfKey(key)];
  if (byIso != null) return zh ? byIso[0] : byIso[1];
  return key;
}

String freeCountryFlag(String key) => freeFlagOf(_isoOfKey(key));

/// 国家所属大洲（AS/EU/NA/SA/OC/AF/OT），供免费列表地区筛选复用优质节点那套。
String freeCountryContinent(String key) => continentOfIso(_isoOfKey(key));

// 单条线路名：「Country - IP」→ IP（带 -1/-2 后缀原样保留）；否则清理后的名。
String freeLineName(String name, String server) {
  final idx = name.indexOf(' - ');
  if (idx > 0) {
    final rest = name.substring(idx + 3).trim();
    return rest.isEmpty ? server : rest;
  }
  var s = name.replaceAll(RegExp(r'[\u{1F1E6}-\u{1F1FF}]', unicode: true), '');
  s = s.replaceAll(RegExp(r'\d+(\.\d+)?\s*[KMG]B/s'), '');
  s = s.split('|').first.split('·').first.trim();
  s = s.replaceAll(RegExp(r'^\W+'), '').trim();
  if (s.length > 26) s = '${s.substring(0, 26)}…';
  return s.isEmpty ? server : s;
}

// ISO → [中文名, 英文名]
const Map<String, List<String>> _kByIso = {
  // ── 亚太 ──
  'HK': ['香港', 'Hong Kong'], 'TW': ['台湾', 'Taiwan'], 'MO': ['澳门', 'Macau'],
  'CN': ['中国', 'China'], 'JP': ['日本', 'Japan'], 'KR': ['韩国', 'South Korea'],
  'KP': ['朝鲜', 'North Korea'], 'SG': ['新加坡', 'Singapore'], 'MY': ['马来西亚', 'Malaysia'],
  'TH': ['泰国', 'Thailand'], 'VN': ['越南', 'Vietnam'], 'ID': ['印尼', 'Indonesia'],
  'PH': ['菲律宾', 'Philippines'], 'MM': ['缅甸', 'Myanmar'], 'KH': ['柬埔寨', 'Cambodia'],
  'LA': ['老挝', 'Laos'], 'BN': ['文莱', 'Brunei'], 'TL': ['东帝汶', 'Timor-Leste'],
  'IN': ['印度', 'India'], 'PK': ['巴基斯坦', 'Pakistan'], 'BD': ['孟加拉', 'Bangladesh'],
  'LK': ['斯里兰卡', 'Sri Lanka'], 'NP': ['尼泊尔', 'Nepal'], 'BT': ['不丹', 'Bhutan'],
  'MV': ['马尔代夫', 'Maldives'], 'AF': ['阿富汗', 'Afghanistan'], 'MN': ['蒙古', 'Mongolia'],
  'KZ': ['哈萨克斯坦', 'Kazakhstan'], 'KG': ['吉尔吉斯斯坦', 'Kyrgyzstan'],
  'UZ': ['乌兹别克斯坦', 'Uzbekistan'], 'TJ': ['塔吉克斯坦', 'Tajikistan'],
  'TM': ['土库曼斯坦', 'Turkmenistan'],
  // ── 中东 ──
  'AE': ['阿联酋', 'United Arab Emirates'], 'SA': ['沙特阿拉伯', 'Saudi Arabia'],
  'QA': ['卡塔尔', 'Qatar'], 'KW': ['科威特', 'Kuwait'], 'BH': ['巴林', 'Bahrain'],
  'OM': ['阿曼', 'Oman'], 'JO': ['约旦', 'Jordan'], 'LB': ['黎巴嫩', 'Lebanon'],
  'IQ': ['伊拉克', 'Iraq'], 'IR': ['伊朗', 'Iran'], 'SY': ['叙利亚', 'Syria'],
  'IL': ['以色列', 'Israel'], 'PS': ['巴勒斯坦', 'Palestine'], 'YE': ['也门', 'Yemen'],
  'TR': ['土耳其', 'Turkey'], 'CY': ['塞浦路斯', 'Cyprus'], 'GE': ['格鲁吉亚', 'Georgia'],
  'AM': ['亚美尼亚', 'Armenia'], 'AZ': ['阿塞拜疆', 'Azerbaijan'],
  // ── 欧洲 ──
  'GB': ['英国', 'United Kingdom'], 'DE': ['德国', 'Germany'], 'FR': ['法国', 'France'],
  'NL': ['荷兰', 'Netherlands'], 'IT': ['意大利', 'Italy'], 'ES': ['西班牙', 'Spain'],
  'PT': ['葡萄牙', 'Portugal'], 'SE': ['瑞典', 'Sweden'], 'CH': ['瑞士', 'Switzerland'],
  'PL': ['波兰', 'Poland'], 'FI': ['芬兰', 'Finland'], 'NO': ['挪威', 'Norway'],
  'IE': ['爱尔兰', 'Ireland'], 'AT': ['奥地利', 'Austria'], 'BE': ['比利时', 'Belgium'],
  'DK': ['丹麦', 'Denmark'], 'CZ': ['捷克', 'Czechia'], 'SK': ['斯洛伐克', 'Slovakia'],
  'HU': ['匈牙利', 'Hungary'], 'RO': ['罗马尼亚', 'Romania'], 'BG': ['保加利亚', 'Bulgaria'],
  'GR': ['希腊', 'Greece'], 'UA': ['乌克兰', 'Ukraine'], 'BY': ['白俄罗斯', 'Belarus'],
  'MD': ['摩尔多瓦', 'Moldova'], 'RU': ['俄罗斯', 'Russia'], 'EE': ['爱沙尼亚', 'Estonia'],
  'LV': ['拉脱维亚', 'Latvia'], 'LT': ['立陶宛', 'Lithuania'], 'SI': ['斯洛文尼亚', 'Slovenia'],
  'HR': ['克罗地亚', 'Croatia'], 'RS': ['塞尔维亚', 'Serbia'], 'BA': ['波黑', 'Bosnia and Herzegovina'],
  'MK': ['北马其顿', 'North Macedonia'], 'AL': ['阿尔巴尼亚', 'Albania'],
  'ME': ['黑山', 'Montenegro'], 'IS': ['冰岛', 'Iceland'], 'LU': ['卢森堡', 'Luxembourg'],
  'MT': ['马耳他', 'Malta'], 'LI': ['列支敦士登', 'Liechtenstein'], 'MC': ['摩纳哥', 'Monaco'],
  'AD': ['安道尔', 'Andorra'], 'FO': ['法罗群岛', 'Faroe Islands'], 'GI': ['直布罗陀', 'Gibraltar'],
  'JE': ['泽西岛', 'Jersey'], 'GG': ['根西岛', 'Guernsey'], 'IM': ['马恩岛', 'Isle of Man'],
  'SM': ['圣马力诺', 'San Marino'],
  // ── 北美(含中美/加勒比) ──
  'US': ['美国', 'United States'], 'CA': ['加拿大', 'Canada'], 'MX': ['墨西哥', 'Mexico'],
  'BZ': ['伯利兹', 'Belize'], 'GT': ['危地马拉', 'Guatemala'], 'SV': ['萨尔瓦多', 'El Salvador'],
  'HN': ['洪都拉斯', 'Honduras'], 'NI': ['尼加拉瓜', 'Nicaragua'], 'CR': ['哥斯达黎加', 'Costa Rica'],
  'PA': ['巴拿马', 'Panama'], 'CU': ['古巴', 'Cuba'], 'JM': ['牙买加', 'Jamaica'],
  'HT': ['海地', 'Haiti'], 'DO': ['多米尼加', 'Dominican Republic'], 'PR': ['波多黎各', 'Puerto Rico'],
  'BS': ['巴哈马', 'Bahamas'], 'TT': ['特立尼达和多巴哥', 'Trinidad and Tobago'],
  // ── 南美 ──
  'BR': ['巴西', 'Brazil'], 'AR': ['阿根廷', 'Argentina'], 'CL': ['智利', 'Chile'],
  'CO': ['哥伦比亚', 'Colombia'], 'PE': ['秘鲁', 'Peru'], 'VE': ['委内瑞拉', 'Venezuela'],
  'EC': ['厄瓜多尔', 'Ecuador'], 'BO': ['玻利维亚', 'Bolivia'], 'PY': ['巴拉圭', 'Paraguay'],
  'UY': ['乌拉圭', 'Uruguay'], 'GY': ['圭亚那', 'Guyana'], 'SR': ['苏里南', 'Suriname'],
  // ── 非洲 ──
  'ZA': ['南非', 'South Africa'], 'EG': ['埃及', 'Egypt'], 'NG': ['尼日利亚', 'Nigeria'],
  'KE': ['肯尼亚', 'Kenya'], 'ET': ['埃塞俄比亚', 'Ethiopia'], 'GH': ['加纳', 'Ghana'],
  'TZ': ['坦桑尼亚', 'Tanzania'], 'UG': ['乌干达', 'Uganda'], 'DZ': ['阿尔及利亚', 'Algeria'],
  'MA': ['摩洛哥', 'Morocco'], 'TN': ['突尼斯', 'Tunisia'], 'LY': ['利比亚', 'Libya'],
  'SD': ['苏丹', 'Sudan'], 'AO': ['安哥拉', 'Angola'], 'MZ': ['莫桑比克', 'Mozambique'],
  'ZW': ['津巴布韦', 'Zimbabwe'], 'NA': ['纳米比亚', 'Namibia'], 'BW': ['博茨瓦纳', 'Botswana'],
  'MU': ['毛里求斯', 'Mauritius'], 'CI': ['科特迪瓦', 'Ivory Coast'], 'SN': ['塞内加尔', 'Senegal'],
  'CM': ['喀麦隆', 'Cameroon'], 'CD': ['刚果金', 'DR Congo'], 'ST': ['圣多美', 'Sao Tome'],
  // ── 大洋洲 ──
  'AU': ['澳大利亚', 'Australia'], 'NZ': ['新西兰', 'New Zealand'], 'FJ': ['斐济', 'Fiji'],
  'PG': ['巴布亚新几内亚', 'Papua New Guinea'],
};

// 英文国家名 → [中文名, ISO]（由 _kByIso 反转）。
final Map<String, List<String>> _kByName = {
  for (final e in _kByIso.entries) e.value[1]: [e.value[0], e.key],
};
// 小写键版本，查询时大小写归一。
final Map<String, List<String>> _kByNameL = {
  for (final e in _kByName.entries) e.key.toLowerCase(): e.value,
};

// 常见别名/异写（小写键）→ ISO。订阅源命名千奇百怪，靠这张表兜底。
const Map<String, String> _kAlias = {
  'usa': 'US', 'us': 'US', 'america': 'US', 'united states of america': 'US',
  'u.s.a.': 'US', 'u.s.': 'US', 'the united states': 'US',
  'uk': 'GB', 'u.k.': 'GB', 'britain': 'GB', 'england': 'GB',
  'great britain': 'GB', 'the uk': 'GB', 'united kingdom of great britain': 'GB',
  'hongkong': 'HK', 'hong kong sar': 'HK', 'hk': 'HK',
  'korea': 'KR', 'republic of korea': 'KR', 'korea, republic of': 'KR', 'southkorea': 'KR',
  'dprk': 'KP', 'north korea': 'KP', 'northkorea': 'KP',
  'taiwan china': 'TW', 'taiwan, china': 'TW', 'taiwan province of china': 'TW', 'tw': 'TW',
  'macao': 'MO', 'macau sar': 'MO',
  'holland': 'NL', 'the netherlands': 'NL', 'netherlands, the': 'NL',
  'uae': 'AE', 'u.a.e.': 'AE', 'emirates': 'AE', 'united arab emirates': 'AE',
  'viet nam': 'VN', 'vietnam': 'VN',
  'czech': 'CZ', 'czech republic': 'CZ',
  'russia': 'RU', 'russian federation': 'RU',
  'moldova, republic of': 'MD',
  'bosnia': 'BA', 'bosnia and herzegovina': 'BA', 'bosnia & herzegovina': 'BA',
  'macedonia': 'MK',
  'turkiye': 'TR', 'türkiye': 'TR',
  'iran, islamic republic of': 'IR',
  'syrian arab republic': 'SY',
  'laos': 'LA', 'lao pdr': 'LA', "lao people's democratic republic": 'LA',
  'state of palestine': 'PS',
  'brunei darussalam': 'BN',
  'burma': 'MM',
  'congo': 'CD', 'dr congo': 'CD', 'democratic republic of the congo': 'CD',
  "cote d'ivoire": 'CI', "côte d'ivoire": 'CI',
  'sao tome': 'ST',
  // ── 中文名别名 ──
  '美国': 'US', '美國': 'US', '日本': 'JP', '韩国': 'KR', '韓國': 'KR',
  '新加坡': 'SG', '香港': 'HK', '台湾': 'TW', '臺灣': 'TW', '澳门': 'MO', '澳門': 'MO',
  '中国': 'CN', '中國': 'CN', '大陆': 'CN', '大陸': 'CN',
  '英国': 'GB', '英國': 'GB', '德国': 'DE', '德國': 'DE', '法国': 'FR', '法國': 'FR',
  '俄罗斯': 'RU', '俄羅斯': 'RU', '加拿大': 'CA', '澳大利亚': 'AU', '澳大利亞': 'AU',
  '新西兰': 'NZ', '新西蘭': 'NZ', '印度': 'IN', '荷兰': 'NL', '荷蘭': 'NL',
  '土耳其': 'TR', '越南': 'VN', '泰国': 'TH', '泰國': 'TH', '马来西亚': 'MY',
  '馬來西亞': 'MY', '印尼': 'ID', '印度尼西亚': 'ID', '菲律宾': 'PH', '菲律賓': 'PH',
  '巴西': 'BR', '阿根廷': 'AR', '墨西哥': 'MX', '阿联酋': 'AE', '阿聯酋': 'AE',
  '以色列': 'IL', '南非': 'ZA', '乌克兰': 'UA', '烏克蘭': 'UA', '波兰': 'PL', '波蘭': 'PL',
  '瑞典': 'SE', '瑞士': 'CH', '意大利': 'IT', '西班牙': 'ES', '葡萄牙': 'PT',
  '爱尔兰': 'IE', '愛爾蘭': 'IE', '奥地利': 'AT', '奧地利': 'AT', '芬兰': 'FI',
  '芬蘭': 'FI', '挪威': 'NO', '丹麦': 'DK', '丹麥': 'DK', '比利时': 'BE', '比利時': 'BE',
  '捷克': 'CZ', '罗马尼亚': 'RO', '羅馬尼亞': 'RO', '匈牙利': 'HU', '希腊': 'GR',
  '希臘': 'GR', '哈萨克斯坦': 'KZ', '哈薩克斯坦': 'KZ', '巴基斯坦': 'PK', '伊朗': 'IR',
  '沙特': 'SA', '沙特阿拉伯': 'SA', '埃及': 'EG', '智利': 'CL', '哥伦比亚': 'CO',
  '哥倫比亞': 'CO', '秘鲁': 'PE', '秘魯': 'PE', '孟加拉': 'BD', '孟加拉国': 'BD',
  '斯里兰卡': 'LK', '斯里蘭卡': 'LK', '缅甸': 'MM', '緬甸': 'MM', '柬埔寨': 'KH',
  '老挝': 'LA', '老撾': 'LA', '蒙古': 'MN', '尼泊尔': 'NP', '尼泊爾': 'NP',
  '卡塔尔': 'QA', '卡塔爾': 'QA', '科威特': 'KW', '巴林': 'BH', '阿曼': 'OM',
  '约旦': 'JO', '約旦': 'JO', '黎巴嫩': 'LB', '伊拉克': 'IQ', '叙利亚': 'SY',
  '敘利亞': 'SY', '格鲁吉亚': 'GE', '格魯吉亞': 'GE', '亚美尼亚': 'AM', '亞美尼亞': 'AM',
  '阿塞拜疆': 'AZ', '白俄罗斯': 'BY', '白俄羅斯': 'BY', '摩尔多瓦': 'MD', '摩爾多瓦': 'MD',
  '保加利亚': 'BG', '保加利亞': 'BG', '塞尔维亚': 'RS', '塞爾維亞': 'RS',
  '克罗地亚': 'HR', '克羅地亞': 'HR', '斯洛文尼亚': 'SI', '斯洛文尼亞': 'SI',
  '斯洛伐克': 'SK', '爱沙尼亚': 'EE', '愛沙尼亞': 'EE', '拉脱维亚': 'LV', '拉脫維亞': 'LV',
  '立陶宛': 'LT', '冰岛': 'IS', '冰島': 'IS', '卢森堡': 'LU', '盧森堡': 'LU',
  '马耳他': 'MT', '馬耳他': 'MT', '塞浦路斯': 'CY', '尼日利亚': 'NG', '尼日利亞': 'NG',
  '肯尼亚': 'KE', '肯尼亞': 'KE', '摩洛哥': 'MA', '突尼斯': 'TN', '阿尔及利亚': 'DZ',
  '阿爾及利亞': 'DZ', '埃塞俄比亚': 'ET', '埃塞俄比亞': 'ET', '加纳': 'GH', '加納': 'GH',
  '坦桑尼亚': 'TZ', '坦桑尼亞': 'TZ', '乌干达': 'UG', '烏干達': 'UG', '委内瑞拉': 'VE',
  '厄瓜多尔': 'EC', '厄瓜多爾': 'EC', '玻利维亚': 'BO', '玻利維亞': 'BO',
  '巴拉圭': 'PY', '乌拉圭': 'UY', '烏拉圭': 'UY', '古巴': 'CU', '巴拿马': 'PA',
  '巴拿馬': 'PA', '哥斯达黎加': 'CR', '哥斯達黎加': 'CR', '危地马拉': 'GT',
  '危地馬拉': 'GT', '洪都拉斯': 'HN', '斐济': 'FJ', '斐濟': 'FJ',
};
