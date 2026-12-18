// 隧道内探测：经 sing-box 的本地 mixed inbound(127.0.0.1 SOCKS5+auth)发请求，
// 流量真正走「App→sing-box→节点→目标」数据面 —— 回答「隧道通不通/多快」。
//
// 背景：App 自身被 addDisallowedApplication 排除出 tun 后，普通 http.get 走直连，
// 不能用作隧道健康探测。SOCKS5 入站由 sing-box 内部转发，天然在隧道内；
// 带随机密码认证，防本机其它 App 蹭代理。
import 'dart:async';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

class TunnelProbe {
  static const String host = '127.0.0.1';
  static const int    port = 19090;

  /// 会话内随机 SOCKS5 凭据（首次使用时生成；与 sing-box mixed inbound 一致）。
  static final String user = 'ms${_rand.nextInt(0xFFFF)}';
  static final String pass = _genPass();
  static final _rand = Random.secure();

  static String _genPass() {
    const c = 'abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789';
    return List.generate(16, (_) => c[_rand.nextInt(c.length)]).join();
  }

  /// 经隧道 GET 一个 URL（仅 http/https 裸 GET，够 generate_204/小 JSON 用）。
  /// 返回 (statusCode, body)。任何一步失败返回 null；RTT 在 [lastRttMs]。
  static Future<(int, String)?> httpGet(String url,
      {Duration timeout = const Duration(seconds: 6),
       Map<String, String>? headers}) async {
    final u = Uri.tryParse(url);
    if (u == null) return null;
    final isTls = u.scheme == 'https';
    final targetPort = u.hasPort ? u.port : (isTls ? 443 : 80);
    final sw = Stopwatch()..start();

    Socket? sock;
    try {
      sock = await Socket.connect(host, port, timeout: timeout);
      // ── 1) greeting: 只报 0x02(用户名密码)方法 ──
      final r1 = await _xchg(sock, Uint8List.fromList([0x05, 0x01, 0x02]), 2, timeout);
      if (r1 == null || r1[0] != 0x05 || r1[1] != 0x02) return null;
      // ── 2) RFC1929 认证 ──
      final u8 = user.codeUnits, p8 = pass.codeUnits;
      final r2 = await _xchg(sock,
          Uint8List.fromList([0x01, u8.length, ...u8, p8.length, ...p8]), 2, timeout);
      if (r2 == null || r2[1] != 0x00) return null;
      // ── 3) CONNECT host:port（域名式 0x03）──
      final h = u.host.codeUnits;
      final r3 = await _xchg(sock, Uint8List.fromList(
          [0x05, 0x01, 0x00, 0x03, h.length, ...h, targetPort >> 8, targetPort & 0xFF]),
          10, timeout);
      if (r3 == null || r3.length < 2 || r3[1] != 0x00) return null;

      // ── 4) 隧道通道已建立；HTTPS 要在通道内再套一层 TLS ──
      Socket chan = sock;
      if (isTls) {
        chan = await SecureSocket.secure(sock, host: u.host)
            .timeout(timeout);
      }
      final extra = (headers ?? const {})
          .entries.map((e) => '${e.key}: ${e.value}\r\n').join();
      final req = 'GET ${u.path.isEmpty ? '/' : u.path}${u.hasQuery ? '?${u.query}' : ''} '
          'HTTP/1.1\r\nHost: ${u.host}\r\nUser-Agent: ms-probe\r\n'
          '${extra}Connection: close\r\n\r\n';
      chan.write(req);
      await chan.flush();

      // 读响应头（探测只关心 status；body 只在调用方要时读）
      final buf = <int>[];
      await for (final chunk in chan.timeout(timeout)) {
        buf.addAll(chunk);
        if (_headerEnd(buf) >= 0 && buf.length > 64 * 1024) break;
      }
      final head = String.fromCharCodes(buf.take(400));
      final m = RegExp(r'HTTP/\d\.\d (\d{3})').firstMatch(head);
      if (m == null) return null;
      final code = int.parse(m.group(1)!);
      final he = _headerEnd(buf);
      final body = he >= 0 ? String.fromCharCodes(buf.sublist(he)) : '';
      return (code, body);
    } catch (_) {
      return null;
    } finally {
      sw.stop();
      try { sock?.destroy(); } catch (_) {}
      // rttOutMs 目前未用，保留参数位
      _lastRttMs = sw.elapsedMilliseconds;
    }
  }

  static int _lastRttMs = 0;
  static int get lastRttMs => _lastRttMs;

  /// 探测隧道数据面：SOCKS5 CONNECT + GET gstatic 204，返回是否通畅。
  static Future<bool> alive({Duration timeout = const Duration(seconds: 5)}) async {
    final r = await httpGet('http://connectivitycheck.gstatic.com/generate_204',
        timeout: timeout);
    return r != null && r.$1 < 400;
  }

  // 发一段、等回 N 字节（少于预期也接受——取前 2 字节判结果即可）。
  static Future<Uint8List?> _xchg(Socket s, List<int> req, int expect, Duration t) async {
    final buf = <int>[];
    final sub = s.timeout(t).listen(buf.addAll);
    s.add(req);
    await s.flush();
    try {
      final deadline = DateTime.now().add(t);
      while (buf.length < 2 && DateTime.now().isBefore(deadline)) {
        await Future.delayed(const Duration(milliseconds: 8));
      }
      if (buf.length < 2) return null;
      // 短回包（2-10B）多半一次到齐，多等 30ms 收尾
      await Future.delayed(const Duration(milliseconds: 30));
      return Uint8List.fromList(buf.sublist(0, buf.length < expect ? buf.length : expect));
    } finally {
      await sub.cancel();
    }
  }

  static int _headerEnd(List<int> b) {
    for (var i = 0; i + 3 < b.length; i++) {
      if (b[i] == 13 && b[i + 1] == 10 && b[i + 2] == 13 && b[i + 3] == 10) return i + 4;
    }
    return -1;
  }
}
