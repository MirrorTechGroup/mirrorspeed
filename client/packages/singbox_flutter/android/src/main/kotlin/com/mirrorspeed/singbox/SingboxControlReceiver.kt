package com.mirrorspeed.singbox

import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent

/**
 * :singbox 进程的控制接收器（manifest 显式声明）。
 *
 * 为什么走广播而不是 startService(ACTION_STOP)：
 *   Android 8+ 起应用处于后台时 startService 会被系统拦（BackgroundServiceStart-
 *   NotAllowed），STOP Intent 根本送不到 :singbox ——「有时候断不掉」/僵尸隧道的主因。
 *   而 manifest 声明的接收器收到【显式】广播不受后台限制，必达；且 onReceive 直接
 *   跑在 :singbox 进程里，能同步调到 SingboxVpnService.instance，比走 Intent 更快更稳。
 *
 *   op=stop : instance.stopNow()（服务死了则顺手 stopService 清理登记）
 *   op=stage: 回播 ACTION_STAGE(currentStage)——本进程静态量与服务天然一致；
 *             若 :singbox 进程早已死掉，接收器冷启动后读到默认值 "disconnected"，
 *             恰好就是真实答案（进程亡则 tun 亡）。
 */
class SingboxControlReceiver : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent) {
        when (intent.getStringExtra("op")) {
            "stop" -> {
                android.util.Log.d("singbox", "ctrl: stop via broadcast")
                val inst = SingboxVpnService.instance
                if (inst != null) inst.stopNow()
                else {
                    // instance==null = 服务僵尸：对象已清但进程/box 可能还活着。
                    // stopService 对已标记停止的组件是 no-op（12-19 实踩：广播收到
                    // 但引擎纹丝不动、tun 挂着、全网黑洞）。进程内自灭是唯一能保证
                    // 释放 tun fd + box 的手段。
                    try { context.stopService(Intent(context, SingboxVpnService::class.java)) }
                    catch (_: Throwable) {}
                    android.util.Log.w("singbox", "ctrl: stop with null instance → kill zombie proc")
                    android.os.Process.killProcess(android.os.Process.myPid())
                }
            }
            "kill" -> {
                // Dart 侧兜底强杀：stop 确认失败后的最后手段。
                android.util.Log.w("singbox", "ctrl: force kill")
                android.os.Process.killProcess(android.os.Process.myPid())
            }
            "stage" -> {
                try {
                    context.sendBroadcast(
                        Intent(SingboxVpnService.ACTION_STAGE)
                            .putExtra(SingboxVpnService.EXTRA_STAGE, SingboxVpnService.currentStage)
                            .setPackage(context.packageName))
                } catch (_: Throwable) {}
            }
        }
    }
}
