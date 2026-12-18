import 'dart:math' as math;
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import '../brand.dart';
import '../providers/vpn_provider.dart';
import '../theme.dart';

/// 实时流量卡：「下载 / 上传 / 今日」横排 + 64px 火花线（下行琥珀面积、上行绿折线）。
/// 数据取 [VpnProvider] 的 1s EMA 速率滑窗——优质/免费连接统一走引擎累计计数求差。
class TrafficCard extends StatelessWidget {
  const TrafficCard({super.key});

  /// 速率自适应单位：返回 (数值, 单位) 分列渲染（大数字 + 小单位）。输入 bytes/s，显示 bits。
  static (String, String) fmtSpeed(int bps) {
    final bits = bps * 8;
    if (bits >= 1e6) {
      final v = bits / 1e6;
      return (v >= 100 ? v.toStringAsFixed(0) : v.toStringAsFixed(1), 'Mbps');
    }
    if (bits >= 1e3) return ((bits / 1e3).toStringAsFixed(0), 'Kbps');
    return (bits.toStringAsFixed(0), 'bps');
  }

  static String fmtBytes(int v) {
    const units = ['B', 'KB', 'MB', 'GB', 'TB'];
    var n = v.toDouble();
    var i = 0;
    while (n >= 1024 && i < units.length - 1) { n /= 1024; i++; }
    return '${n.toStringAsFixed(n >= 100 ? 0 : 1)} ${units[i]}';
  }

  @override
  Widget build(BuildContext context) {
    final ms = context.ms;
    final vpn = context.watch<VpnProvider>();
    final dn = fmtSpeed(vpn.downBps), up = fmtSpeed(vpn.upBps);
    return Container(
      decoration: ms.cardDeco(r: 22),
      padding: const EdgeInsets.fromLTRB(16, 13, 16, 10),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Row(children: [
          Text(tr('实时流量', 'Traffic'),
              style: TextStyle(fontSize: 13, fontWeight: FontWeight.w700, color: ms.textPrimary)),
          const SizedBox(width: 6),
          Text('TRAFFIC', style: TextStyle(fontSize: 9, letterSpacing: 1.2, color: ms.textSecondary)),
        ]),
        const SizedBox(height: 10),
        Row(children: [
          _tv(tr('下载', 'Down'), dn.$1, dn.$2, const Color(0xFFF5A524), ms),
          const SizedBox(width: 18),
          _tv(tr('上传', 'Up'), up.$1, up.$2, const Color(0xFF34D399), ms),
          const Spacer(),
          Column(crossAxisAlignment: CrossAxisAlignment.end, children: [
            Text(tr('今日', 'Today'), style: TextStyle(fontSize: 11.5, color: ms.textSecondary)),
            Text(fmtBytes(vpn.dailyUsed),
                style: TextStyle(fontSize: 17, fontWeight: FontWeight.w700, color: ms.textPrimary)),
          ]),
        ]),
        SizedBox(
          height: 64, width: double.infinity,
          child: CustomPaint(painter: _SparkPainter(down: vpn.downRateHist, up: vpn.upRateHist)),
        ),
      ]),
    );
  }

  Widget _tv(String label, String num, String unit, Color c, MsColors ms) => Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(label, style: TextStyle(fontSize: 11.5, color: ms.textSecondary)),
          Row(
            crossAxisAlignment: CrossAxisAlignment.baseline,
            textBaseline: TextBaseline.alphabetic,
            children: [
              Text(num, style: TextStyle(fontSize: 22, fontWeight: FontWeight.w700, color: c)),
              const SizedBox(width: 2),
              Text(unit, style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600, color: ms.textSecondary)),
            ],
          ),
        ],
      );
}

/// 火花线画笔：sqrt 缩放（压缩突发尖峰、抬升小值）+ 中点二次贝塞尔平滑。
/// Flutter 直接按物理像素渲染，无需 DPR hack。
class _SparkPainter extends CustomPainter {
  _SparkPainter({required this.down, required this.up});
  final List<double> down, up;
  static const _downColor = Color(0xFFF5A524);
  static const _upColor   = Color(0xFF34D399);

  @override
  void paint(Canvas canvas, Size size) {
    final w = size.width, h = size.height;
    var mx = 1.0;
    for (final v in down) { if (v > mx) mx = v; }
    for (final v in up)   { if (v > mx) mx = v; }
    double sy(double v) => h - 3 - math.sqrt(math.max(0.0, v) / mx) * (h - 8);

    void line(List<double> a, Color c, bool fill) {
      if (a.length < 2) return;
      double px(int i) => i / (a.length - 1) * w;
      final path = Path()..moveTo(px(0), sy(a[0]));
      // 中点二次贝塞尔：折线尖三角 → 连续有机曲线
      for (var i = 1; i < a.length - 1; i++) {
        final xc = (px(i) + px(i + 1)) / 2, yc = (sy(a[i]) + sy(a[i + 1])) / 2;
        path.quadraticBezierTo(px(i), sy(a[i]), xc, yc);
      }
      path.lineTo(px(a.length - 1), sy(a.last));
      if (fill) {
        canvas.drawPath(
          Path.from(path)..lineTo(w, h)..lineTo(0, h)..close(),
          Paint()
            ..shader = LinearGradient(
              begin: Alignment.topCenter, end: Alignment.bottomCenter,
              colors: [c.withOpacity(0.33), c.withOpacity(0)],
            ).createShader(Rect.fromLTWH(0, 0, w, h)),
        );
      }
      canvas.drawPath(path, Paint()
        ..color = c
        ..style = PaintingStyle.stroke
        ..strokeWidth = 2
        ..strokeJoin = StrokeJoin.round
        ..strokeCap = StrokeCap.round);
    }

    line(down, _downColor, true);
    line(up, _upColor, false);
  }

  @override
  bool shouldRepaint(_SparkPainter old) => true; // 1s 数据驱动，随 watch 重建重绘
}
