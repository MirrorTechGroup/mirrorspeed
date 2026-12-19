package com.mirrorspeed.singbox

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.content.Intent
import android.net.ConnectivityManager
import android.net.LinkProperties
import android.net.Network
import android.net.NetworkCapabilities
import android.net.NetworkRequest
import android.net.VpnService
import android.os.Build
import io.nekohasekai.libbox.CommandServer
import io.nekohasekai.libbox.CommandServerHandler
import io.nekohasekai.libbox.InterfaceUpdateListener
import io.nekohasekai.libbox.Libbox
import io.nekohasekai.libbox.Notification as LibboxNotification
import io.nekohasekai.libbox.NetworkInterface as LibboxNetworkInterface
import io.nekohasekai.libbox.NetworkInterfaceIterator
import io.nekohasekai.libbox.OverrideOptions
import io.nekohasekai.libbox.PlatformInterface
import io.nekohasekai.libbox.SetupOptions
import io.nekohasekai.libbox.StringIterator
import io.nekohasekai.libbox.SystemProxyStatus
import io.nekohasekai.libbox.TunOptions
import io.nekohasekai.libbox.WIFIState

/**
 * sing-box 隧道服务。基于新版 libbox 的 CommandServer 架构（无独立 BoxService）：
 *   Libbox.setup(SetupOptions) → CommandServer(handler, platform).start()
 *   → startOrReloadService(config, OverrideOptions)
 * 运行期 libbox 回调本类（PlatformInterface）：openTun 建隧道、autoDetectInterfaceControl
 * 保护出站 socket、startDefaultInterfaceMonitor 感知底层网络。
 */
class SingboxVpnService : VpnService(), PlatformInterface, CommandServerHandler {

    companion object {
        const val ACTION_START = "com.mirrorspeed.singbox.START"
        const val ACTION_STOP  = "com.mirrorspeed.singbox.STOP"
        const val EXTRA_CONFIG = "config"
        // 跨进程：服务(:singbox 进程)→ 插件(主进程)的状态广播。
        const val ACTION_STAGE = "com.mirrorspeed.singbox.STAGE"
        const val EXTRA_STAGE  = "stage"
        // 控制广播（主进程 → :singbox 的 SingboxControlReceiver）：op=stop|stage。
        const val ACTION_CTRL  = "com.mirrorspeed.singbox.CTRL"

        private const val CHANNEL_ID = "mirrorspeed_singbox"
        private const val NOTI_ID = 0x51B1

        // Go net.Flags 位（sing-box linkFlags 按这些位解析）
        private const val FLAG_UP = 1
        private const val FLAG_BROADCAST = 2
        private const val FLAG_LOOPBACK = 4
        private const val FLAG_POINTTOPOINT = 8
        private const val FLAG_MULTICAST = 16
        private const val FLAG_RUNNING = 32

        @Volatile private var didSetup = false

        @Volatile var currentStage: String = "disconnected"
            private set

        // 当前运行的服务实例，供插件直接同步停止（避免 startService 异步导致停不干净）。
        @Volatile var instance: SingboxVpnService? = null

        // TODO: 用量计量需经 CommandClient 读 StatusMessage；首版不计量。
        fun transferRxTx(): List<Long> = listOf(-1L, -1L)
    }

    override fun onCreate() { super.onCreate(); instance = this }

    // instance 也要在每次 onStartCommand 复位：stopBox() 中途会把 instance 清 null，
    // 若服务实例未被系统销毁（stopSelf 与后续 START 竞争）而 box 还活着，此后所有
    // ctrl:stop 广播会因 instance==null 变 no-op → 孤儿引擎杀不掉（12-19 实踩）。
    // 每次生命周期入口都重新登记，杜绝该窗口。

    /// 供插件调用：在后台线程拆除，绝不阻塞主线程。主线程一旦被 libbox 拆除阻塞，
    /// 系统在引擎切换时无法派发 VPN 接口变更广播 → "can't deliver broadcast" → 强杀 App。
    fun stopNow() {
        if (stopping) return
        Thread { stopBox() }.start()
    }

    private var server: CommandServer? = null
    private var tunFd: android.os.ParcelFileDescriptor? = null

    // 默认网络监控
    private var connectivity: ConnectivityManager? = null
    private var netCallback: ConnectivityManager.NetworkCallback? = null
    private var ifaceListener: InterfaceUpdateListener? = null

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        instance = this   // 复位上注：stopBox 清 null 后若服务幸存，控制通道不能哑
        android.util.Log.d("singbox", "onStartCommand action=${intent?.action} (svc proc)")
        when (intent?.action) {
            ACTION_STOP -> { stopNow(); return START_NOT_STICKY }
            ACTION_START -> intent.getStringExtra(EXTRA_CONFIG)?.let { startBox(it) }
        }
        // 不用 START_STICKY：避免连接失败后系统把残留的 tun 服务拉活导致全局断网
        return START_NOT_STICKY
    }

    private fun setStage(s: String) {
        android.util.Log.d("singbox", "stage -> $s")
        currentStage = s
        // 跨进程广播给主进程的插件（本服务在 :singbox 独立进程，静态变量共享不到主进程）。
        try {
            sendBroadcast(Intent(ACTION_STAGE).putExtra(EXTRA_STAGE, s).setPackage(packageName))
        } catch (_: Throwable) {}
    }

    private fun startBox(config: String) {
        // 热重载(切换节点)：已有运行中的实例时,直接 reload 新配置,不拆 tun、不新建 CommandServer。
        // 避免"先 stop 旧再 start 新"的时序竞争——旧 stopBox(后台线程)在新 start 之后才执行会把
        // 新 tun 关掉,表现为"切换后显示已连接、过会儿又断开"。reload 由 libbox 原地换 outbound/路由。
        val existing = server
        if (existing != null && !stopping) {
            try {
                Libbox.checkConfig(config)
                existing.startOrReloadService(config, OverrideOptions())
                setStage("connected reload=1")
                return
            } catch (e: Exception) {
                android.util.Log.e("singbox", "reload failed, fall back to full restart", e)
                // 落到下面全量重启
            }
        }
        // 复位停止闸：切换节点是「先 stop 再 start」复用同一 service 实例。上一次
        // stopBox 置 stopping=true 后，若服务没真正销毁（stopSelf 被随后的 START 顶掉，
        // onDestroy 未跑），本实例 stopping 会一直是 true → 之后所有 stopBox 幂等 return
        // → 永远断不掉（真机日志实证：disconnecting 后无 disconnected，同 pid 复连，
        // 下一次 STOP 变 no-op）。新连接开始即视为服务重新活跃，必须清掉这个闸。
        stopping = false
        setStage("connecting")
        startForeground(NOTI_ID, buildNotification())
        try {
            val t0 = System.currentTimeMillis()
            if (!didSetup) {
                val base = filesDir.absolutePath
                Libbox.setup(SetupOptions().apply {
                    basePath = base
                    workingPath = "$base/work"
                    tempPath = "$base/temp"
                    fixAndroidStack = false
                })
                didSetup = true
            }
            val tSetup = System.currentTimeMillis()
            // 先校验配置，schema/字段错误在这里就能拿到明确报错
            Libbox.checkConfig(config)
            val tCheck = System.currentTimeMillis()
            val srv = CommandServer(this, this)
            srv.start()
            val tCmd = System.currentTimeMillis()
            srv.startOrReloadService(config, OverrideOptions())
            val tReload = System.currentTimeMillis()
            server = srv
            // 分步计时随 connected 一起上报(Dart 解析显示),定位起隧道 6.5s 卡在哪步。
            setStage("connected setup=${tSetup - t0} check=${tCheck - tSetup} cmd=${tCmd - tCheck} reload=${tReload - tCmd}")
        } catch (e: Exception) {
            android.util.Log.e("singbox", "start failed", e)
            try {
                sendBroadcast(Intent(ACTION_STAGE).putExtra(EXTRA_STAGE, "error: ${e.message}").setPackage(packageName))
            } catch (_: Throwable) {}
            setStage("disconnected")
            stopBox()
        }
    }

    @Volatile private var stopping = false

    private fun stopBox() {
        android.util.Log.d("singbox", "stopBox called (stopping=$stopping)")
        if (stopping) return   // 幂等：避免 disconnect + onRevoke + onDestroy 多次触发导致 double-free 崩溃
        stopping = true
        setStage("disconnecting")
        // 1) 先停默认网络监控，切断喂给 libbox 的回调（顺序很重要，反了会让 libbox 的
        //    goroutine 碰到已关闭的 fd 而崩溃）。
        stopDefaultInterfaceMonitorInternal()
        // 2) 立刻关掉 tun fd —— libbox 用的就是这个 fd（openTun 直接返回 pfd.fd，未 dup）。
        //    关掉它系统会马上拆除 tun 接口、状态栏 VPN 图标随即消失；libbox 的 tun 读协程
        //    也会因 fd 关闭而返回，从而更快收尾。放在 closeService/close 之前，是为了不必
        //    先等 libbox 优雅关闭（在 gvisor 上可能耗时数秒 → 图标“过数秒才消失”的元凶）。
        try { tunFd?.close() } catch (_: Throwable) {}
        tunFd = null
        instance = null
        // 3) 立即停服务：tun fd 已关 = VPN 已释放，不能再等 libbox 优雅关闭。
        //    之前把 stopSelf 放在 closeService/close 之后，libbox 这个 close 偶发卡住/耗时
        //    数秒(三星上概率复现)时，服务迟迟不销毁 → 状态栏图标滞留、界面显示已断开但
        //    系统仍连。现在先 stopSelf(触发 onDestroy 发 "disconnected" + 释放 VPN)，
        //    libbox 收尾丢后台 best-effort，进程随服务结束也无妨。
        android.os.Handler(android.os.Looper.getMainLooper()).post {
            try { stopForeground(STOP_FOREGROUND_REMOVE) } catch (_: Throwable) {}
            try { stopSelf() } catch (_: Throwable) {}
        }
        val srv = server
        server = null
        Thread {
            try { srv?.closeService() } catch (_: Throwable) {}
            try { srv?.close() } catch (_: Throwable) {}
        }.start()
    }

    override fun onDestroy() {
        instance = null
        if (!stopping) Thread { stopBox() }.start()
        setStage("disconnected")   // 服务真正销毁 = 系统已释放 VPN，Dart 侧据此再启另一条隧道
        super.onDestroy()
    }
    override fun onRevoke() { instance = null; Thread { stopBox() }.start(); super.onRevoke() }

    // ── CommandServerHandler ───────────────────────────────────────────────
    override fun getSystemProxyStatus(): SystemProxyStatus =
        SystemProxyStatus().apply { available = false; enabled = false }
    override fun serviceReload() { /* 由 startOrReloadService 触发，交给 libbox 内部处理 */ }
    override fun serviceStop() { stopBox() }
    override fun setSystemProxyEnabled(isEnabled: Boolean) {}
    override fun writeDebugMessage(message: String?) { message?.let { android.util.Log.d("singbox", it) } }

    // ── PlatformInterface：建隧道 ──────────────────────────────────────────
    override fun openTun(options: TunOptions): Int {
        val builder = Builder().setSession("MirrorSpeed").setMtu(options.mtu)

        val a4 = options.inet4Address
        while (a4.hasNext()) { val p = a4.next(); builder.addAddress(p.address(), p.prefix()) }
        val a6 = options.inet6Address
        while (a6.hasNext()) { val p = a6.next(); builder.addAddress(p.address(), p.prefix()) }

        if (options.autoRoute) {
            val r4 = options.inet4RouteAddress
            if (r4.hasNext()) { while (r4.hasNext()) { val r = r4.next(); builder.addRoute(r.address(), r.prefix()) } }
            else builder.addRoute("0.0.0.0", 0)
            val r6 = options.inet6RouteAddress
            if (r6.hasNext()) { while (r6.hasNext()) { val r = r6.next(); builder.addRoute(r.address(), r.prefix()) } }

            try {
                val dns = options.dnsServerAddress?.value
                if (!dns.isNullOrEmpty()) builder.addDnsServer(dns)
            } catch (_: Exception) {}
        }

        // 分应用（黑白名单）：sing-box 把 config 的 include_package/exclude_package
        // 通过 TunOptions 传进来，由我们在这里落到 VpnService.Builder。之前漏了这段，
        // 导致免费节点的黑白名单不生效。未安装的包会抛异常，逐个 try/catch 跳过。
        var hasAllowedList = false
        try {
            val inc = options.includePackage
            while (inc.hasNext()) {
                try { builder.addAllowedApplication(inc.next()); hasAllowedList = true }
                catch (_: Throwable) {}
            }
        } catch (_: Throwable) {}
        try {
            val exc = options.excludePackage
            while (exc.hasNext()) {
                try { builder.addDisallowedApplication(exc.next()) } catch (_: Throwable) {}
            }
        } catch (_: Throwable) {}

        // 控制面永远直连：无条件把本 App 排除出 tun。App 自己的请求（ensure-peer/
        // configs/cms 忙闲分）不走隧道——隧道半死(服务活着但数据面不通,典型于
        // 休眠唤醒后)时不会把控制面一起拖进黑洞,自愈/重连通道保持可达。
        // 例外：白名单模式下 allowed 非空、本 App 本就不在名单里(已隐式直连)，
        // 再调 addDisallowedApplication 会抛 IllegalStateException，跳过即可。
        if (!hasAllowedList) {
            try { builder.addDisallowedApplication(packageName) } catch (t: Throwable) {
                android.util.Log.w("singbox", "self-exclusion failed: $t")
            }
        }

        val pfd = builder.establish() ?: throw IllegalStateException("VpnService.establish() 返回 null")
        tunFd = pfd    // 持有；停止时主动 close 以真正拆掉 tun 接口(否则 VPN 一直挂着、网络死锁)
        return pfd.fd
    }

    // ── PlatformInterface：socket 保护 + 默认网络监控 ──────────────────────
    override fun usePlatformAutoDetectInterfaceControl(): Boolean = true
    override fun autoDetectInterfaceControl(fd: Int) { protect(fd) }

    // 默认网络监控：sing-box 的 auto_detect_interface 依赖它，否则出站会报
    // "no available network interface"（DNS/代理全失败）。之前疑似它崩溃，真凶是
    // findConnectionOwner 返回 null（已修）；这里恢复正常实现。
    override fun startDefaultInterfaceMonitor(listener: InterfaceUpdateListener?) {
        ifaceListener = listener
        val cm = getSystemService(ConnectivityManager::class.java) ?: return
        connectivity = cm
        val cb = object : ConnectivityManager.NetworkCallback() {
            override fun onAvailable(network: Network) = pushDefault(network)
            override fun onLinkPropertiesChanged(network: Network, lp: LinkProperties) = pushDefault(network, lp)
            override fun onCapabilitiesChanged(network: Network, caps: NetworkCapabilities) = pushDefault(network, caps = caps)
            override fun onLost(network: Network) {
                try { ifaceListener?.updateDefaultInterface("", -1, false, false) } catch (_: Throwable) {}
            }
        }
        netCallback = cb
        // 关键：只跟踪「有网 + 非 VPN」的底层网络，绝不把我们自己的 tun 当默认网卡喂给
        // sing-box（否则出站绑到 tun → no available network interface / 自环）。
        val request = NetworkRequest.Builder()
            .addCapability(NetworkCapabilities.NET_CAPABILITY_INTERNET)
            .addCapability(NetworkCapabilities.NET_CAPABILITY_NOT_VPN)
            .build()
        try {
            val h = android.os.Handler(android.os.Looper.getMainLooper())
            cm.registerBestMatchingNetworkCallback(request, cb, h)
        } catch (_: Throwable) {
            // 兜底：老 API
            try { cm.registerNetworkCallback(request, cb) } catch (_: Exception) {}
        }
    }

    override fun closeDefaultInterfaceMonitor(listener: InterfaceUpdateListener?) {
        stopDefaultInterfaceMonitorInternal()
    }

    private fun stopDefaultInterfaceMonitorInternal() {
        val cb = netCallback ?: return
        try { connectivity?.unregisterNetworkCallback(cb) } catch (_: Exception) {}
        netCallback = null
        ifaceListener = null
    }

    private fun pushDefault(
        network: Network,
        lp: LinkProperties? = null,
        caps: NetworkCapabilities? = null,
    ) {
        val listener = ifaceListener ?: return
        val cm = connectivity ?: return
        val name = (lp ?: cm.getLinkProperties(network))?.interfaceName ?: return
        val c = caps ?: cm.getNetworkCapabilities(network)
        val metered = c?.hasCapability(NetworkCapabilities.NET_CAPABILITY_NOT_METERED) == false
        val index = try { java.net.NetworkInterface.getByName(name)?.index ?: 0 } catch (_: Exception) { 0 }
        try { listener.updateDefaultInterface(name, index, metered, false) } catch (_: Throwable) {}
    }

    // ── PlatformInterface：其余（安全默认 / 最小实现）──────────────────────
    override fun useProcFS(): Boolean = false
    override fun underNetworkExtension(): Boolean = false
    override fun includeAllNetworks(): Boolean = false
    override fun clearDNSCache() {}
    override fun readWIFIState(): WIFIState? = null
    override fun localDNSTransport(): io.nekohasekai.libbox.LocalDNSTransport? = null
    override fun systemCertificates(): StringIterator? = null
    override fun sendNotification(notification: LibboxNotification?) {}
    // sing-box 每条连接 PreMatch 时会调此方法查进程归属。绝不能返回 null——
    // libbox 的 Go 包装层会直接读 owner.UserId，null 会 nil deref 崩溃(service.go:218)。
    // 我们不做按应用分流，返回 userId=-1 的空归属即可（表示未知，不影响路由）。
    override fun findConnectionOwner(
        ipProtocol: Int, sourceAddress: String?, sourcePort: Int,
        destinationAddress: String?, destinationPort: Int,
    ): io.nekohasekai.libbox.ConnectionOwner =
        io.nekohasekai.libbox.ConnectionOwner().apply {
            userId = -1
            userName = ""
            processPath = ""
            setAndroidPackageNames(StringArrayIterator(emptyList()))
        }

    // sing-box(NetworkManager.UpdateInterfaces)会调此方法枚举网卡。addresses 必须是
    // CIDR（如 10.0.2.15/24），裸 IP 会让 sing-box ParsePrefix 失败→nil deref 崩溃。
    // flags 也要按 Go net.Flags 位给对，否则网卡被当成 down。
    override fun getInterfaces(): NetworkInterfaceIterator {
        val list = try {
            java.net.NetworkInterface.getNetworkInterfaces()?.toList() ?: emptyList()
        } catch (_: Throwable) { emptyList() }
        val boxed = ArrayList<LibboxNetworkInterface>()
        for (ni in list) {
            try {
                val cidrs = ni.interfaceAddresses.mapNotNull { ia ->
                    val a = ia.address ?: return@mapNotNull null
                    val host = a.hostAddress?.substringBefore('%') ?: return@mapNotNull null
                    "$host/${ia.networkPrefixLength}"
                }
                var f = 0
                if (ni.isUp) f = f or FLAG_UP or FLAG_RUNNING
                if (ni.isLoopback) f = f or FLAG_LOOPBACK else f = f or FLAG_BROADCAST
                if (ni.isPointToPoint) f = f or FLAG_POINTTOPOINT
                if (ni.supportsMulticast()) f = f or FLAG_MULTICAST
                boxed.add(LibboxNetworkInterface().apply {
                    name = ni.name
                    index = try { ni.index } catch (_: Throwable) { 0 }
                    mtu = try { ni.mtu } catch (_: Throwable) { 0 }
                    addresses = StringArrayIterator(cidrs)
                    flags = f
                    type = 0
                    dnsServer = StringArrayIterator(emptyList())
                    metered = false
                })
            } catch (_: Throwable) { /* 跳过有问题的网卡 */ }
        }
        return NetworkInterfaceArrayIterator(boxed)
    }

    // ── 前台通知 ───────────────────────────────────────────────────────────
    private fun buildNotification(): Notification {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            val nm = getSystemService(NotificationManager::class.java)
            if (nm.getNotificationChannel(CHANNEL_ID) == null) {
                nm.createNotificationChannel(
                    NotificationChannel(CHANNEL_ID, "MirrorSpeed", NotificationManager.IMPORTANCE_LOW))
            }
        }
        return Notification.Builder(this, CHANNEL_ID)
            .setContentTitle("MirrorSpeed")
            .setContentText("共享节点已连接")
            .setSmallIcon(android.R.drawable.ic_lock_lock)
            .setOngoing(true)
            .build()
    }
}

/** libbox StringIterator 的简单实现（从 Kotlin List 提供）。 */
private class StringArrayIterator(items: List<String>) : StringIterator {
    private val it = items.iterator()
    private val size = items.size
    override fun hasNext(): Boolean = it.hasNext()
    override fun next(): String = it.next()
    override fun len(): Int = size
}

/** libbox NetworkInterfaceIterator 的简单实现。 */
private class NetworkInterfaceArrayIterator(items: List<io.nekohasekai.libbox.NetworkInterface>) : NetworkInterfaceIterator {
    private val it = items.iterator()
    override fun hasNext(): Boolean = it.hasNext()
    override fun next(): io.nekohasekai.libbox.NetworkInterface = it.next()
}
