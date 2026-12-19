// 隧道内探测：经 sing-box 的本地 mixed inbound(127.0.0.1 SOCKS5+auth)发请求，
// 流量真正走「App→sing-box→节点→目标」数据面 —— 回答「隧道通不通/多快」。
//
// 背景：App 自身被 addDisallowedApplication 排除出 tun 后，普通 http.get 走直连，
// 不能用作隧道健康探测。SOCKS5 入站由 sing-box 内部转发，天然在隧道内；
// 带随机密码认证，防本机其它 App 蹭代理。
//
// 实现注意：dart:io Socket 是单订阅流，全程只允许一个 listen——所有读操作
// 通过共享缓冲轮询取数，不能在任何中间步骤用 await for / 二次 listen。
//
// 失败语义分两档（关键，防误杀健康隧道）：
//   channel 不可用（连不上 19090 / greeting·auth 被拒）→ alive() 返回 null，
//       调用方退回直连探测（旧行为），绝不判死；
//   上游失败（CONNECT 被拒 / HTTP 超时）→ alive() 返回 false，隧道数据面真死。
import 'dart:async';
import 'dart:io';
import 'dart:math';

import 'package:flutter/foundation.dart' show debugPrint;
import 'package:shared_preferences/shared_preferences.dart';

class TunnelProbe {
  static const String host = '127.0.0.1';
  static const int    port = 19090;

  /// SOCKS5 凭据：**安装级持久化**（SharedPreferences），而非会话随机。
  /// 会话随机凭证曾在 App 重启后与新会话不一致 → 残留引擎的 inbound 拒认
  /// (auth fail) → alive() 被判「通道不可用」→ 健康检查退回直连、假显示已连接。
  /// 持久化后 auth fail 只剩一种含义：引擎配置与我不符 = 孤儿/陈旧隧道。
  static String user = _genUser();
  static String pass = _genPass();
  static bool _inited = false;

  static String _genUser() => 'ms${_rand.nextInt(0xFFFF)}';

  /// 从本地恢复凭据（无则生成并落盘）。幂等廉价；在任何配置构建/探测前调用。
  static Future<void> ensureInit() async {
    if (_inited) return;
    _inited = true;
    try {
      final p = await SharedPreferences.getInstance();
      final u = p.getString('tun_probe_user');
      final w = p.getString('tun_probe_pass');
      if (u != null && w != null) { user = u; pass = w; return; }
      await p.setString('tun_probe_user', user);
      await p.setString('tun_probe_pass', pass);
    } catch (_) {}
  }
  static final _rand = Random.secure();

  static String _genPass() {
    const c = 'abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789';
    return List.generate(16, (_) => c[_rand.nextInt(c.length)]).join();
  }

  static int _lastRttMs = 0;
  static int get lastRttMs => _lastRttMs;

  /// 最近一次失败的阶段（诊断用）：sock/greeting/auth/conn_reply/conn_refused/http。
  static String? lastFailStep;

  /// 探测隧道数据面：SOCKS5 → GET gstatic 204。
  ///   true  = 通；false = 隧道数据面死/孤儿隧道(auth 拒认)；null = 探测通道不可用。
  /// 注意：凭据持久化后，'auth' 失败只有一种解释——跑着的引擎配置与我不一致
  /// （App 重启/升级后的残留引擎）→ 算"死"而不是"通道不可用"，让看门狗能
  /// 清理孤儿隧道（此前归入豁免档导致残留隧道假显示已连接，12-19 实踩）。
  static Future<bool?> alive({Duration timeout = const Duration(seconds: 5)}) async {
    await ensureInit();
    lastFailStep = null;
    final r = await httpGet('http://connectivitycheck.gstatic.com/generate_204',
        timeout: timeout);
    if (r != null) return r.$1 < 400;
    const channelSteps = {'sock', 'greeting'};   // 'auth' 已移出：凭据失配=孤儿隧道=判死
    if (channelSteps.contains(lastFailStep)) return null;
    return false;
  }

  /// 经隧道 GET 一个 URL。返回 (statusCode, body)；失败返回 null（原因在 lastFailStep）。
  /// 先 ensureInit() 确保与引擎配置同一份持久化凭据。
  /// RTT(SOCKS 握手起算)记录在 [lastRttMs]。https 目标在 SOCKS CONNECT 通道内
  /// 再套 SecureSocket（若平台不允许包裹已读过的 socket 则返回 null，调用方兜底）。
  static Future<(int, String)?> httpGet(String url,
      {Duration timeout = const Duration(seconds: 6),
       Map<String, String>? headers}) async {
    await ensureInit();
    final u = Uri.tryParse(url);
    if (u == null || (u.scheme != 'http' && u.scheme != 'https')) return null;
    final isTls = u.scheme == 'https';
    final targetPort = u.hasPort ? u.port : (isTls ? 443 : 80);
    final sw = Stopwatch()..start();
    String? failStep;                    // 成功返回前置 null；否则=失败阶段

    Socket? sock;
    Socket? chan;                  // 最终发 HTTP 的通道（http 时 == sock）
    StreamSubscription<List<int>>? sub;
    try {
      failStep = 'sock';
      final s = await Socket.connect(host, port, timeout: timeout);
      sock = s;
      final buf = <int>[];
      var closed = false;
      sub = s.listen(buf.addAll,
          onDone: () => closed = true, onError: (_) => closed = true);

      // 等到至少 n 字节或超时/关闭；返回实际可读字节数。
      Future<int> wait(int n) async {
        final dl = DateTime.now().add(timeout);
        while (buf.length < n && !closed && DateTime.now().isBefore(dl)) {
          await Future.delayed(const Duration(milliseconds: 8));
        }
        return buf.length;
      }

      // 从缓冲头部取出 n 字节。
      List<int> take(int n) {
        final out = buf.sublist(0, n);
        buf.removeRange(0, n);
        return out;
      }

      Future<void> send(List<int> b) async { s.add(b); await s.flush(); }

      // ── 1) greeting: 同时报 0x00(免认证)+0x02(用户密码)，兼容两种服务端配置 ──
      failStep = 'greeting';
      await send([0x05, 0x02, 0x00, 0x02]);
      if (await wait(2) < 2) return null;
      final g = take(2);
      if (g[0] != 0x05 || g[1] == 0xFF) return null;
      if (g[1] == 0x02) {
        // ── 2) RFC1929 认证 ──
        failStep = 'auth';
        final u8 = user.codeUnits, p8 = pass.codeUnits;
        await send([0x01, u8.length, ...u8, p8.length, ...p8]);
        if (await wait(2) < 2) return null;
        if (take(2)[1] != 0x00) return null;
      }

      // ── 3) CONNECT host:port（域名式 0x03）──
      failStep = 'conn_reply';
      final h = u.host.codeUnits;
      await send([0x05, 0x01, 0x00, 0x03, h.length, ...h,
                  targetPort >> 8, targetPort & 0xFF]);
      if (await wait(4) < 4) return null;
      final head = take(4);
      failStep = 'conn_refused';
      if (head[1] != 0x00) return null;          // REP != success
      // 按 ATYP 跳过 BND.ADDR+BND.PORT：1=IPv4(6) 3=域名(1+len+2) 4=IPv6(18)
      failStep = 'conn_reply';
      int skip;
      if (head[3] == 0x01)      skip = 6;
      else if (head[3] == 0x04) skip = 18;
      else {
        if (await wait(1) < 1) return null;
        skip = take(1)[0] + 2;
      }
      if (await wait(skip) < skip) return null;
      take(skip);

      // ── 4) 通道已建；https 在其上再握手 TLS ──
      failStep = 'http';
      if (isTls) {
        await sub.cancel();                    // 交出 socket 所有权
        sub = null;
        try {
          chan = await SecureSocket.secure(s, host: u.host).timeout(timeout);
        } catch (_) {
          return null;                          // 平台不许包裹已读 socket → 调用方兜底
        }
        chan.listen(buf.addAll,
            onDone: () => closed = true, onError: (_) => closed = true);
        chan.write(_httpReq(u, headers));
        await chan.flush();
      } else {
        chan = s;
        s.write(_httpReq(u, headers));
        await s.flush();
      }

      // ── 5) 收响应头（>64KB 即截；探测只看 status，body 顺带）──
      final dl = DateTime.now().add(timeout);
      while (_headerEnd(buf) < 0 && !closed && DateTime.now().isBefore(dl)) {
        await Future.delayed(const Duration(milliseconds: 8));
        if (buf.length > 64 * 1024) break;
      }
      if (_headerEnd(buf) < 0) return null;
      final resp = String.fromCharCodes(buf);
      final m = RegExp(r'HTTP/\d\.\d (\d{3})').firstMatch(resp);
      if (m == null) return null;
      final code = int.parse(m.group(1)!);
      final he = _headerEnd(buf);
      final body = he >= 0 ? resp.substring(he.clamp(0, resp.length)) : '';
      failStep = null;
      return (code, body);
    } catch (_) {
      return null;
    } finally {
      lastFailStep = failStep;
      sw.stop();
      _lastRttMs = sw.elapsedMilliseconds;
      if (lastFailStep != null) {
        debugPrint('[TunnelProbe] fail at $lastFailStep url=$url');
      }
      try { await sub?.cancel(); } catch (_) {}
      try { chan?.destroy(); } catch (_) {}
      if (chan != sock) { try { sock?.destroy(); } catch (_) {} }
    }
  }

  static String _httpReq(Uri u, Map<String, String>? headers) {
    final extra = (headers ?? const {})
        .entries.map((e) => '${e.key}: ${e.value}\r\n').join();
    return 'GET ${u.path.isEmpty ? '/' : u.path}${u.hasQuery ? '?${u.query}' : ''} '
        'HTTP/1.1\r\nHost: ${u.host}\r\nUser-Agent: ms-probe\r\n'
        '${extra}Connection: close\r\n\r\n';
  }

  static int _headerEnd(List<int> b) {
    for (var i = 0; i + 3 < b.length; i++) {
      if (b[i] == 13 && b[i + 1] == 10 && b[i + 2] == 13 && b[i + 3] == 10) {
        return i + 4;
      }
    }
    return -1;
  }
}
