import 'dart:ui';
import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';
import '../brand.dart';
import '../theme.dart';

/// 主界面 Shell —— 包裹 HomeScreen / ProfileScreen，提供底部导航栏。
/// 登录 / 无订阅 / 启动屏不使用此 Shell。
class MainShell extends StatelessWidget {
  final Widget child;
  const MainShell({required this.child, super.key});

  @override
  Widget build(BuildContext context) {
    final location = GoRouterState.of(context).matchedLocation;
    final selectedIndex = location.startsWith('/servers') ? 1
                        : location.startsWith('/vip')     ? 2
                        : location.startsWith('/profile') ? 3
                        : 0;

    final ms = context.ms;
    return Scaffold(
      backgroundColor: ms.bg,
      body: child,
      extendBody: true,
      bottomNavigationBar: SafeArea(
        top: false,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(12, 0, 12, 14),
          child: ClipRRect(
            borderRadius: BorderRadius.circular(24),
            child: BackdropFilter(
              filter: ImageFilter.blur(sigmaX: 20, sigmaY: 20),
              child: Container(
                height: 66,
                padding: const EdgeInsets.symmetric(horizontal: 6),
                decoration: BoxDecoration(
                  color: ms.navBg,
                  borderRadius: BorderRadius.circular(24),
                  border: Border.all(color: ms.ringTrack),
                  boxShadow: [BoxShadow(color: Colors.black.withOpacity(0.35),
                    blurRadius: 40, offset: const Offset(0, 20), spreadRadius: -20)],
                ),
                child: Row(children: [
                  _NavItem(icon: Icons.bolt_rounded, label: tr('主页', 'Home'),
                    selected: selectedIndex == 0, onTap: () => context.go('/home')),
                  _NavItem(icon: Icons.dns_rounded, label: tr('节点', 'Servers'),
                    selected: selectedIndex == 1, onTap: () => context.go('/servers')),
                  _NavItem(icon: Icons.workspace_premium_rounded, label: tr('会员', 'VIP'),
                    selected: selectedIndex == 2, onTap: () => context.go('/vip'), gold: true),
                  _NavItem(icon: Icons.person_rounded, label: tr('我的', 'Me'),
                    selected: selectedIndex == 3, onTap: () => context.go('/profile')),
                ]),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _NavItem extends StatelessWidget {
  final IconData icon;
  final String   label;
  final bool     selected;
  final bool     gold;   // 会员 tab 选中态用金色
  final VoidCallback onTap;

  const _NavItem({
    required this.icon,
    required this.label,
    required this.selected,
    required this.onTap,
    this.gold = false,
  });

  @override
  Widget build(BuildContext context) {
    final ms = context.ms;
    final accent = gold ? ms.gold : ms.brand;
    final color = selected ? accent : ms.textMuted;
    return Expanded(
      child: GestureDetector(
        onTap: onTap,
        behavior: HitTestBehavior.opaque,
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            // 选中项图标后方的胶囊色块。
            Container(
              width: 44, height: 30,
              alignment: Alignment.center,
              decoration: BoxDecoration(
                color: selected ? accent.withOpacity(0.14) : Colors.transparent,
                borderRadius: BorderRadius.circular(12),
              ),
              child: Icon(icon, color: color, size: 22),
            ),
            const SizedBox(height: 3),
            Text(label,
              style: TextStyle(color: color, fontSize: 10.5,
                fontWeight: selected ? FontWeight.w700 : FontWeight.w500)),
          ],
        ),
      ),
    );
  }
}
