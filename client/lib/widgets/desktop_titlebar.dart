import 'dart:io' show Platform;
import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import '../theme.dart';

/// Windows 无边框窗口的自绘标题栏（logo + 标题 + 最小化/关闭）。
///
/// 原生侧（windows/runner/flutter_window.cpp）用 WM_NCCALCSIZE→0 去掉了
/// 标题栏，并挂了 'mirrorspeed/window' 通道：
///   start_drag → 进入系统窗口移动循环（按住原生标题栏的效果）
///   minimize   → SW_MINIMIZE
///   close      → PostMessage(WM_CLOSE) → 收进托盘（与原生 X 一致）
/// 其它平台不渲染（SizedBox.shrink）。
class DesktopTitleBar extends StatelessWidget {
  const DesktopTitleBar({super.key});

  static const _ch = MethodChannel('mirrorspeed/window');
  static final bool supported = !kIsWeb && Platform.isWindows;

  static Future<void> _invoke(String method) async {
    try {
      await _ch.invokeMethod(method);
    } catch (_) {}
  }

  @override
  Widget build(BuildContext context) {
    if (!supported) return const SizedBox.shrink();
    final ms = context.ms;
    // 整条标题栏都是拖拽把手（按钮区的点击仍会命中按钮自身手势）。
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onPanStart: (_) => _invoke('start_drag'),
      child: Container(
      height: 40,
      color: ms.bg,
      child: Row(children: [
        const SizedBox(width: 12),
        ClipRRect(
          borderRadius: BorderRadius.circular(6),
          child: Image.asset('assets/icon/app_icon.png',
              width: 20, height: 20, fit: BoxFit.cover),
        ),
        const SizedBox(width: 8),
        Text('MirrorSpeed VPN',
            style: TextStyle(
                fontSize: 12.5, fontWeight: FontWeight.w700,
                color: ms.textPrimary)),
        const Spacer(),
        _Btn(icon: Icons.remove_rounded,
            onTap: () => _invoke('minimize'), ms: ms),
        _Btn(icon: Icons.close_rounded,
            onTap: () => _invoke('close'), ms: ms, danger: true),
        const SizedBox(width: 6),
      ])),
    );
  }
}

class _Btn extends StatefulWidget {
  final IconData icon;
  final VoidCallback onTap;
  final MsColors ms;
  final bool danger;
  const _Btn({required this.icon, required this.onTap, required this.ms,
    this.danger = false});

  @override State<_Btn> createState() => _BtnState();
}

class _BtnState extends State<_Btn> {
  bool _hover = false;

  @override
  Widget build(BuildContext context) {
    final hot = widget.danger && _hover;
    return MouseRegion(
      onEnter: (_) => setState(() => _hover = true),
      onExit:  (_) => setState(() => _hover = false),
      cursor: SystemMouseCursors.click,
      child: GestureDetector(
        onTap: widget.onTap,
        child: Container(
          width: 36, height: 40, alignment: Alignment.center,
          color: hot ? const Color(0xFFE81123)
              : _hover ? widget.ms.textPrimary.withValues(alpha: 0.08)
              : Colors.transparent,
          child: Icon(widget.icon, size: 17,
              color: hot ? Colors.white : widget.ms.textSecondary),
        ),
      ),
    );
  }
}
