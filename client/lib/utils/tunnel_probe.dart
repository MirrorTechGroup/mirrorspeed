// 隧道内探测：经 sing-box 的本地 mixed inbound(127.0.0.1 SOCKS5+auth)发请求，
// 流量真正走「App→sing-box→节点→目标」数据面 —— 回答「隧道通不通/多快」。
//
// 背景：App 自身被 addDisallowedApplication 排除出 tun 后，普通 http.get 走直连，
// 不能用作隧道健康探测。SOCKS5 入站由 sing-box 内部转发，天然在隧道内；
// 带随机密码认证，防本机其它 App 蹭代理。
//
// 实现注意：dart:io Socket 是单订阅流，全程只允许一个 listen——所有读操作
// 通过共享缓冲 [buf] 轮询取数，不能在任何中间步骤用 await for / 二次 listen。
import 'dart:async';
import 'dart:io';
import 'dart:math';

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

  static int _lastRttMs = 0;
  static int get lastRttMs => _lastRttMs;

  /// 探测隧道数据面：SOCKS5 CONNECT + GET gstatic 204，返回是否通畅。
  static Future<bool> alive({Duration timeout = const Duration(seconds: 5)}) async {
    final r = await httpGet('http://connectivitycheck.gstatic.com/generate_204',
        timeout: timeout);
    return r != null && r.$1 < 400;
  }

  /// 经隧道 GET 一个 URL。返回 (statusCode, body)；任何一步失败返回 null。
  /// RTT(SOCKS 握手起算)记录在 [lastRttMs]。https 目标在 SOCKS CONNECT 通道内
  /// 再套 SecureSocket（若平台不允许包裹已读过的 socket 则返回 null，调用方兜底）。
  static Future<(int, String)?> httpGet(String url,
      {Duration timeout = const Duration(seconds: 6),
       Map<String, String>? headers}) async {
    final u = Uri.tryParse(url);
    if (u == null || (u.scheme != 'http' && u.scheme != 'https')) return null;
    final isTls = u.scheme == 'https';
    final targetPort = u.hasPort ? u.port : (isTls ? 443 : 80);
    final sw = Stopwatch()..start();

    Socket? sock;
    Socket? chan;                  // 最终发 HTTP 的通道（http 时 == sock）
    StreamSubscription<List<int>>? sub;
    try {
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

      // ── 1) greeting: 只报 0x02(用户名密码)方法 ──
      await send([0x05, 0x01, 0x02]);
      if (await wait(2) < 2) return null;
      final g = take(2);
      if (g[0] != 0x05 || g[1] != 0x02) return null;

      // ── 2) RFC1929 认证 ──
      final u8 = user.codeUnits, p8 = pass.codeUnits;
      await send([0x01, u8.length, ...u8, p8.length, ...p8]);
      if (await wait(2) < 2) return null;
      if (take(2)[1] != 0x00) return null;

      // ── 3) CONNECT host:port（域名式 0x03）──
      final h = u.host.codeUnits;
      await send([0x05, 0x01, 0x00, 0x03, h.length, ...h,
                  targetPort >> 8, targetPort & 0xFF]);
      if (await wait(4) < 4) return null;
      final head = take(4);
      if (head[1] != 0x00) return null;          // REP != success
      // 按 ATYP 跳过 BND.ADDR+BND.PORT：1=IPv4(6) 3=域名(1+len+2) 4=IPv6(18)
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
      return (code, body);
    } catch (_) {
      return null;
    } finally {
      sw.stop();
      _lastRttMs = sw.elapsedMilliseconds;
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
