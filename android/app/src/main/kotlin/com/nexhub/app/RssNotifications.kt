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
 * `notificationShown=false`）。此时由原生按 Dart 组装好的同一份文案发布，
 * 保证「有新内容」一定看得见。
 *
 * 文案（标题 / 逐行条目 / 汇总 / 跳转目标）全部来自 Dart，原生不参与本地化；
 * 通知渠道与前台插件共用 `rss_updates`，保证用户看到的还是一个通知渠道。
 */
object RssNotifications {
    private const val TAG = "NexHubRssNotify"

    /** 与通知插件的渠道 id 一致：前台/后台发出的通知归入同一渠道。 */
    const val CHANNEL_ID = "rss_updates"

    /** 与通知插件的通知 id 一致：每轮检测覆盖上一条，不在通知栏堆积。 */
    private const val NOTIFICATION_ID = 1001

    /** 按 Dart 交回的结果发通知（没有新内容/已由插件发出时跳过）。 */
    fun maybePost(context: Context, result: Map<String, Any?>) {
        val count = (result["newCount"] as? Number)?.toInt() ?: 0
        if (count <= 0) return
        if (result["notificationShown"] == true) return
        @Suppress("UNCHECKED_CAST")
        val content = result["notification"] as? Map<String, Any?> ?: return
        try {
            post(context, content)
        } catch (e: Exception) {
            Log.w(TAG, "post rss notification failed", e)
        }
    }

    private fun post(context: Context, content: Map<String, Any?>) {
        val title = content["title"] as? String ?: return
        val body = content["body"] as? String ?: ""
        val summary = content["summaryText"] as? String ?: body
        @Suppress("UNCHECKED_CAST")
        val lines = (content["lines"] as? List<Any?>)
            ?.mapNotNull { it as? String }
            .orEmpty()
        val route = content["route"] as? String ?: "rss"
        val channelName = content["channelName"] as? String ?: "RSS"
        val channelDesc = content["channelDescription"] as? String ?: ""

        val manager = NotificationManagerCompat.from(context)
        // Android 13+ 未授予通知权限时发不出去：静默跳过，应用内未读数照常。
        if (!manager.areNotificationsEnabled()) {
            Log.i(TAG, "notifications disabled, skip")
            return
        }
        ensureChannel(context, channelName, channelDesc)

        // 点击通知：走桌面卡片同一条通道（Intent extra → HomeWidgetBridge），
        // Dart 侧按 `rss` / `rss:<feedId>` 打开订阅页。
        val intent = Intent(context, MainActivity::class.java).apply {
            flags = Intent.FLAG_ACTIVITY_SINGLE_TOP or Intent.FLAG_ACTIVITY_CLEAR_TOP
            putExtra(HomeWidgetBridge.EXTRA_ROUTE, route)
        }
        val pending = PendingIntent.getActivity(
            context,
            NOTIFICATION_ID,
            intent,
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
        )

        val style = NotificationCompat.InboxStyle().setBigContentTitle(summary)
        for (line in lines) {
            style.addLine(line)
        }
        val builder = NotificationCompat.Builder(context, CHANNEL_ID)
            .setSmallIcon(R.drawable.ic_stat_rss)
            .setContentTitle(title)
            .setContentText(body.lineSequence().firstOrNull() ?: summary)
            .setStyle(style)
            .setContentIntent(pending)
            .setAutoCancel(true)
            .setCategory(NotificationCompat.CATEGORY_RECOMMENDATION)
            .setPriority(NotificationCompat.PRIORITY_DEFAULT)
        manager.notify(NOTIFICATION_ID, builder.build())
        Log.i(TAG, "rss notification posted (${lines.size} lines)")
    }

    /** 渠道只在缺失时创建：已存在时名字/描述由前台插件按当前语言维护。 */
    private fun ensureChannel(context: Context, name: String, description: String) {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.O) return
        val nm = context.getSystemService(NotificationManager::class.java) ?: return
        if (nm.getNotificationChannel(CHANNEL_ID) != null) return
        val channel = NotificationChannel(
            CHANNEL_ID,
            name,
            NotificationManager.IMPORTANCE_DEFAULT,
        ).apply {
            this.description = description
        }
        nm.createNotificationChannel(channel)
    }
}
