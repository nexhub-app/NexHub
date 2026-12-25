package com.nexhub.app

import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.content.Context
import android.content.Intent
import android.os.Build
import android.util.Log
import androidx.core.app.NotificationCompat
import androidx.core.app.NotificationManagerCompat

/**
 * RSS 更新通知的原生兜底发送。
 *
 * 什么时候用：应用未运行（系统定时任务临时拉起无界面引擎）时，通知插件在
 * 没有界面的后台 isolate 里不可靠；或者通知插件自己报错（结果里的
 * `notificationShown=false`）。此时由原生按 Dart 组装好的同一份内容发布，
 * 保证「有新内容」一定看得见。
 *
 * 一条通知 = 一篇文章（每篇各自的通知 id 与点击目标）；隐私模式或超出单轮
 * 上限时，Dart 会只给一条汇总。文案（标题 / 正文 / 跳转目标）全部来自 Dart，
 * 原生不参与本地化；通知渠道与前台插件共用 `rss_updates`。
 */
object RssNotifications {
    private const val TAG = "NexHubRssNotify"

    /** 与通知插件的渠道 id 一致：前台/后台发出的通知归入同一渠道。 */
    const val CHANNEL_ID = "rss_updates"

    /** 渠道缺省名（只在渠道不存在时用；已存在时由前台插件按当前语言维护）。 */
    private const val CHANNEL_NAME = "RSS"

    /** Dart 没给 id 时的兜底（正常不会走到）。 */
    private const val FALLBACK_NOTIFICATION_ID = 1001

    /** 按 Dart 交回的结果逐条发通知（没有新内容/已由插件发出时跳过）。 */
    fun maybePost(context: Context, result: Map<String, Any?>) {
        val count = (result["newCount"] as? Number)?.toInt() ?: 0
        if (count <= 0) return
        if (result["notificationShown"] == true) return
        val raw = result["notifications"] as? List<*> ?: return
        if (raw.isEmpty()) return

        // Android 13+ 未授予通知权限时发不出去：静默跳过，应用内未读数照常。
        if (!NotificationManagerCompat.from(context).areNotificationsEnabled()) {
            Log.i(TAG, "notifications disabled, skip")
            return
        }
        ensureChannel(context)

        var posted = 0
        for (item in raw) {
            val content = item as? Map<*, *> ?: continue
            try {
                if (post(context, content)) posted++
            } catch (e: Exception) {
                Log.w(TAG, "post rss notification failed", e)
            }
        }
        Log.i(TAG, "rss notifications posted: $posted/${raw.size}")
    }

    private fun post(context: Context, content: Map<*, *>): Boolean {
        val title = content["title"] as? String ?: return false
        val body = content["body"] as? String ?: ""
        val route = content["route"] as? String ?: "rss"
        // 每篇文章一个稳定的 id：各占一行，重复检测覆盖自己那条。
        val id = (content["id"] as? Number)?.toInt() ?: FALLBACK_NOTIFICATION_ID

        // 点击通知：走桌面卡片同一条通道（Intent extra → HomeWidgetBridge），
        // Dart 侧按 `rss` / `rss:<feedId>` / `rss-item:<feedId>|<url>` 跳转。
        val intent = Intent(context, MainActivity::class.java).apply {
            flags = Intent.FLAG_ACTIVITY_SINGLE_TOP or Intent.FLAG_ACTIVITY_CLEAR_TOP
            putExtra(HomeWidgetBridge.EXTRA_ROUTE, route)
        }
        // requestCode 必须按 id 区分：共用一个的话，点任意一条都跳到最后一篇。
        val pending = PendingIntent.getActivity(
            context,
            id,
            intent,
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
        )

        val builder = NotificationCompat.Builder(context, CHANNEL_ID)
            .setSmallIcon(R.drawable.ic_stat_rss)
            .setContentTitle(title)
            .setContentText(body.lineSequence().firstOrNull() ?: body)
            // 单条通知：长标题/正文可展开看全。
            .setStyle(NotificationCompat.BigTextStyle().bigText(body))
            .setContentIntent(pending)
            .setAutoCancel(true)
            .setCategory(NotificationCompat.CATEGORY_RECOMMENDATION)
            .setPriority(NotificationCompat.PRIORITY_DEFAULT)
        NotificationManagerCompat.from(context).notify(id, builder.build())
        return true
    }

    /** 渠道只在缺失时创建：已存在时名字/描述由前台插件按当前语言维护。 */
    private fun ensureChannel(context: Context) {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.O) return
        val nm = context.getSystemService(NotificationManager::class.java) ?: return
        if (nm.getNotificationChannel(CHANNEL_ID) != null) return
        val channel = NotificationChannel(
            CHANNEL_ID,
            CHANNEL_NAME,
            NotificationManager.IMPORTANCE_DEFAULT,
        )
        nm.createNotificationChannel(channel)
    }
}
