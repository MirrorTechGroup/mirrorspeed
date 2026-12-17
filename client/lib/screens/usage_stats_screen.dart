import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import '../brand.dart';
import '../theme.dart';
import '../providers/vpn_provider.dart';
import 'sub_page.dart';

/// 近 7 日流量统计。数据为本地累计(隧道 rx+tx 增量，按 UTC 日分桶)，仅本机、不上报。
class UsageStatsScreen extends StatelessWidget {
  const UsageStatsScreen({super.key});

  static String _fmt(int b) {
    if (b <= 0) return '0 MB';
    const kb = 1024.0, mb = kb * 1024, gb = mb * 1024;
    if (b >= gb) return '${(b / gb).toStringAsFixed(2)} GB';
    if (b >= mb) return '${(b / mb).toStringAsFixed(1)} MB';
    return '${(b / kb).toStringAsFixed(0)} KB';
  }

  static String _weekday(String ymd) {
    final d = DateTime.tryParse(ymd);
    if (d == null) return ymd;
    const zh = ['一', '二', '三', '四', '五', '六', '日'];
    const en = ['Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat', 'Sun'];
    final i = (d.weekday - 1).clamp(0, 6);
    return Brand.isZh ? '周${zh[i]}' : en[i];
  }

  @override
  Widget build(BuildContext context) {
    final vpn  = context.watch<VpnProvider>();
    final data = vpn.usageHistory7d();                       // 升序：最早 → 今天
    final total = data.fold<int>(0, (s, e) => s + e.value);
    final peak  = data.fold<int>(1, (m, e) => e.value > m ? e.value : m);  // 防除零

    return SubPage(
      title: tr('流量统计', 'Traffic'),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(20, 20, 20, 28),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          // 7 日合计卡片
          Container(
            width: double.infinity,
            padding: const EdgeInsets.all(18),
            decoration: BoxDecoration(
              color: msNow.card,
              borderRadius: BorderRadius.circular(18),
              border: Border.all(color: msNow.textSecondary.withOpacity(0.05)),
            ),
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(tr('近 7 日合计', 'Last 7 days'),
                  style: TextStyle(fontSize: 12, color: msNow.textSecondary.withOpacity(0.5))),
              const SizedBox(height: 6),
              Text(_fmt(total),
                  style: const TextStyle(fontSize: 28, fontWeight: FontWeight.w700)),
            ]),
          ),
          const SizedBox(height: 20),
          // 柱状图
          Container(
            height: 160,
            padding: const EdgeInsets.fromLTRB(4, 8, 4, 0),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.end,
              children: [
                for (final e in data)
                  Expanded(
                    child: Column(
                      mainAxisAlignment: MainAxisAlignment.end,
                      children: [
                        Text(e.value > 0 ? _fmt(e.value) : '',
                            style: TextStyle(fontSize: 8, color: msNow.textSecondary.withOpacity(0.5))),
                        const SizedBox(height: 4),
                        Container(
                          height: (120 * (e.value / peak)).clamp(2, 120).toDouble(),
                          margin: const EdgeInsets.symmetric(horizontal: 5),
                          decoration: BoxDecoration(
                            color: e == data.last ? msNow.accentOn : msNow.accentOn.withOpacity(0.35),
                            borderRadius: BorderRadius.circular(5),
                          ),
                        ),
                        const SizedBox(height: 6),
                        Text(_weekday(e.key),
                            style: TextStyle(fontSize: 10, color: msNow.textSecondary.withOpacity(0.5))),
                      ],
                    ),
                  ),
              ],
            ),
          ),
          const SizedBox(height: 20),
          // 明细列表
          Container(
            decoration: BoxDecoration(
              color: msNow.card,
              borderRadius: BorderRadius.circular(18),
              border: Border.all(color: msNow.textSecondary.withOpacity(0.05)),
            ),
            child: Column(
              children: [
                for (final e in data.reversed)                 // 今天在最上
                  Container(
                    padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 13),
                    decoration: BoxDecoration(
                      border: Border(bottom: BorderSide(color: msNow.textSecondary.withOpacity(0.04))),
                    ),
                    child: Row(children: [
                      Expanded(child: Text('${e.key}  ·  ${_weekday(e.key)}',
                          style: const TextStyle(fontSize: 13))),
                      Text(_fmt(e.value),
                          style: TextStyle(fontSize: 13, color: msNow.textSecondary.withOpacity(0.7))),
                    ]),
                  ),
              ],
            ),
          ),
          const SizedBox(height: 14),
          Text(tr('数据仅存本机、按 UTC 日分桶，不上报。', 'Stored locally only, bucketed by UTC day; never uploaded.'),
              style: TextStyle(fontSize: 11, color: msNow.textSecondary.withOpacity(0.4))),
        ]),
      ),
    );
  }
}
