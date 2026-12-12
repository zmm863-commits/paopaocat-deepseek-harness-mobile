package com.dshmobile.dsh_mobile

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.content.Context
import android.content.Intent
import android.os.Build
import android.util.Log

/**
 * 「这一轮回答好了」这类**一次性**提醒。
 *
 * 与 `DshSchedulerService` 的分工（不要混用）：
 *  - 那边是**常驻**前台服务通知（IMPORTANCE_LOW、ongoing、用来把进程留住），
 *    用户划不掉、也不会响；
 *  - 这里是**一次**能划掉的提醒（IMPORTANCE_DEFAULT、会响/会横幅），
 *    只在"用户在别的 App 里、会话跑完了"时发。
 *
 * 为什么值得做：App 有前台保活，会话切后台照样在跑；跑完了却只有回到 App
 * 才看得见结果 —— 用户守着一个不知道什么时候结束的等待。提醒是这件事的唯一出口。
 *
 * 如实说明的边界：
 *  - Android 13+ 需要 POST_NOTIFICATIONS 权限；没授权时这里**静默失败**并记日志，
 *    界面侧会如实提示（见 Dart 侧 `notificationsAllowed`）。
 *  - 用户把 App 划掉 / ROM 杀掉时不会发 —— 那时 Dart 侧已经不在了，没有触发者。
 */
object DshSessionNotify {

    private const val TAG = "DshLocal"
    private const val CHANNEL_ID = "dsh_session_done"

    /** 点击通知要跳到的会话 id 的 Intent extra 键（MainActivity 认同一个名字）。 */
    const val EXTRA_SESSION_ID = "dsh_session_id"

    /** 每条提醒用一个独立 id，避免"后一条把前一条顶掉"。 */
    private fun idFor(tag: String): Int = 4800 + (tag.hashCode() and 0xFF)

    fun notify(context: Context, title: String, body: String, tag: String): Boolean {
        return try {
            val nm = context.getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager
            ensureChannel(context, nm)

            val open = PendingIntent.getActivity(
                context,
                idFor(tag),
                Intent(context, MainActivity::class.java).apply {
                    flags = Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_CLEAR_TOP
                    // 0.88（2026-12-12）：点击通知不再只落到首页 —— 带上会话 id，
                    // MainActivity 转发给 Dart，壳层直接路由到对应会话。
                    // tag 本来就是会话 id（Dart 侧 _notifyTurnDone 传的 sessionId）。
                    action = "com.dshmobile.dsh_mobile.OPEN_SESSION"
                    putExtra(EXTRA_SESSION_ID, tag)
                },
                PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE
            )

            val builder = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                Notification.Builder(context, CHANNEL_ID)
            } else {
                @Suppress("DEPRECATION")
                Notification.Builder(context)
            }
            val n: Notification = builder
                .setContentTitle(title)
                .setContentText(body)
                .setSmallIcon(android.R.drawable.ic_dialog_info)
                .setAutoCancel(true)
                .setOnlyAlertOnce(false)
                .setContentIntent(open)
                .build()

            nm.notify(idFor(tag), n)
            true
        } catch (e: Throwable) {
            // 没授权 / ROM 限制 —— 是环境，不是崩溃点。
            Log.w(TAG, "会话提醒发送失败: ${e.message}")
            false
        }
    }

    private fun ensureChannel(context: Context, nm: NotificationManager) {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.O) return
        if (nm.getNotificationChannel(CHANNEL_ID) != null) return
        val channel = NotificationChannel(
            CHANNEL_ID,
            "会话完成提醒",
            // DEFAULT：会响、会横幅 —— 用户切出去就是在等这一下。
            NotificationManager.IMPORTANCE_DEFAULT
        ).apply {
            description = "会话在后台跑完时提醒一次；关掉就不会再响"
            setShowBadge(true)
        }
        nm.createNotificationChannel(channel)
    }
}
