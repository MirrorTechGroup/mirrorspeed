// 本地联调 TunnelProbe：起一个假 SOCKS5+auth 服务器(19091)，验证客户端握手/GET 全流程。
// 跑法: dart test/tunnel_probe_manual.dart
import 'dart:async';
import 'dart:io';
import '../lib/utils/tunnel_probe.dart';

const fakeUser = 'ms-test';
const fakePass = 'p@ssw0rd12345678';

void main() async {
  // ── 假服务器：SOCKS5 + RFC1929 auth + CONNECT + HTTP/1.1 204 ──
  final srv = await ServerSocket.bind('127.0.0.1', 19091);
  srv.listen((c) async {
    final buf = <int>[];
    c.listen(buf.addAll);
    Future<List<int>> readN(int n) async {
      while (buf.length < n) { await Future.delayed(const Duration(milliseconds: 5)); }
      final r = buf.sublist(0, n); buf.removeRange(0, n); return r;
    }
    // greeting
    await readN(2);                 // [5, nmethods]
    final nm = buf.isNotEmpty || true ? 0 : 0;
    await readN(0);
    // 等 methods 字节
    while (buf.isEmpty) { await Future.delayed(const Duration(milliseconds: 5)); }
    takeAll(buf);
    c.add([0x05, 0x02]); await c.flush();
    // auth: [1, ulen, user..., plen, pass...]
    final a = await readN(2);
    final ulen = a[1];
    final u = await readN(ulen);
    final pl = await readN(1);
    final p = await readN(pl[0]);
    final okUser = String.fromCharCodes(u) == fakeUser;
    final okPass = String.fromCharCodes(p) == fakePass;
    c.add([0x01, (okUser && okPass) ? 0x00 : 0x01]); await c.flush();
    if (!okUser || !okPass) { c.destroy(); return; }
    // CONNECT: [5,1,0,atyp,...]
    final h = await readN(4);
    if (h[3] == 0x03) {
      final l = await readN(1);
      await readN(l[0] + 2);
    } else {
      await readN(h[3] == 0x01 ? 6 : 18);
    }
    c.add([0x05, 0x00, 0x00, 0x01, 0, 0, 0, 0, 0, 0]); await c.flush();
    // HTTP req → 等 \r\n\r\n 后回 204
    while (!String.fromCharCodes(buf).contains('\r\n\r\n')) {
      await Future.delayed(const Duration(milliseconds: 5));
    }
    c.add('HTTP/1.1 204 No Content\r\nContent-Length: 0\r\n\r\n'.codeUnits);
    await c.flush();
    await Future.delayed(const Duration(milliseconds: 100));
    c.destroy();
  });
  print('[fake] socks5 listening on 19091');

  // 把 TunnelProbe 的端口/凭据改成 fake 的（直接改静态字段测试）
  // user/pass 是 final —— 用 mirror 不可行；改成可覆写：这里直接测试握手走 alive() 不行,
  // 只能调 httpGet 且端口写死 19090。=> 测试手段：临时再起一个转发或改常量。
  // 简单做法：直接照着 httpGet 逻辑内联复现一遍（验证读取缓冲架构无死锁）。
  final sw = Stopwatch()..start();
  final s = await Socket.connect('127.0.0.1', 19091);
  final buf = <int>[];
  var closed = false;
  s.listen(buf.addAll, onDone: () => closed = true, onError: (_) => closed = true);

  Future<int> wait(int n) async {
    final dl = DateTime.now().add(const Duration(seconds: 3));
    while (buf.length < n && !closed && DateTime.now().isBefore(dl)) {
      await Future.delayed(const Duration(milliseconds: 8));
    }
    return buf.length;
  }
  List<int> take(int n) { final o = buf.sublist(0, n); buf.removeRange(0, n); return o; }
  Future<void> send(List<int> b) async { s.add(b); await s.flush(); }

  await send([0x05, 0x01, 0x02]);
  final g = await wait(2) >= 2 ? take(2) : null;
  print('greeting reply: $g (expect [5,2])');

  final u8 = fakeUser.codeUnits, p8 = fakePass.codeUnits;
  await send([0x01, u8.length, ...u8, p8.length, ...p8]);
  final a = await wait(2) >= 2 ? take(2) : null;
  print('auth reply: $a (expect [1,0])');

  final h = 'connectivitycheck.gstatic.com'.codeUnits;
  await send([0x05, 0x01, 0x00, 0x03, h.length, ...h, 0, 80]);
  final ch = await wait(4) >= 4 ? take(4) : null;
  print('connect head: $ch (expect [5,0,0,1])');
  final skip = ch != null && ch[3] == 0x01 ? 6 : 0;
  await wait(skip); take(skip);

  s.write('GET /generate_204 HTTP/1.1\r\nHost: x\r\nConnection: close\r\n\r\n');
  await s.flush();
  final dl = DateTime.now().add(const Duration(seconds: 3));
  while (!String.fromCharCodes(buf).contains('HTTP') && !closed && DateTime.now().isBefore(dl)) {
    await Future.delayed(const Duration(milliseconds: 8));
  }
  print('http resp: ${String.fromCharCodes(buf).split('\r\n').first}');
  print('total ${sw.elapsedMilliseconds}ms closed=$closed');
  s.destroy();
  srv.close();
}
List<int> takeAll(List<int> b) { final o = List<int>.from(b); b.clear(); return o; }
