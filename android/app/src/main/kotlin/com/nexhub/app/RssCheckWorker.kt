package com.nexhub.app

import android.content.Context
import android.util.Log
import androidx.work.CoroutineWorker
import androidx.work.WorkerParameters
import io.flutter.FlutterInjector
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.embedding.engine.dart.DartExecutor
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext

/**
 * RSS 后台检测的系统任务（WorkManager 周期任务到点执行）。
 *
 * 两条路：
 * 1. 主 isolate 还在（应用在前台/后台、后台音频还活着）→ 直接让它检测，
 *    通知沿用通知插件，行为与前台轮询完全一致；
 * 2. 进程已死 → 临时拉起一个无界面引擎跑 `rssBackgroundDispatcher`，
 *    结果交回原生，由 [RssNotifications] 发通知，随后销毁引擎。
 *
 * 检测的时间预算与互斥锁都在 Dart 侧（rss_background.dart / RssCheckLock）。
 * 引擎的创建、执行与销毁统一放在主线程（FlutterEngine 的常规用法）。
 */
class RssCheckWorker(
    appContext: Context,
    params: WorkerParameters,
) : CoroutineWorker(appContext, params) {

    override suspend fun doWork(): Result {
        val context = applicationContext
        val result: Map<String, Any?>? =
            withContext(Dispatchers.Main) { runCheck(context) }
        if (result == null) {
            // 引擎起不来 / 检测超时：少量重试后放弃，等下个周期。
            return if (runAttemptCount < 2) Result.retry() else Result.success()
        }
        RssNotifications.maybePost(context, result)
        return Result.success()
    }

    private suspend fun runCheck(context: Context): Map<String, Any?>? {
        val mainEngine = RssBackgroundBridge.findMainEngine()
        if (mainEngine != null) {
            Log.i(TAG, "check delegated to main isolate")
            val result = RssBackgroundBridge.invokeCheck(
                mainEngine.dartExecutor.binaryMessenger,
                RssBackgroundBridge.MAIN_CHECK_TIMEOUT_MS,
            )
            if (result != null) return result
            // 主 isolate 没回话：可能被系统冷冻（缓存应用冷冻）或正卡在别的
            // 重活上。这一轮不能就这么算了——再起一个无界面引擎跑同一份检测；
            // 若主 isolate 其实在检测，它会持有互斥锁，后者会自己让路。
            Log.i(TAG, "main isolate silent, fallback to headless engine")
        }
        return runOnHeadlessEngine(context)
    }

    private suspend fun runOnHeadlessEngine(context: Context): Map<String, Any?>? {
        var engine: FlutterEngine? = null
        return try {
            Log.i(TAG, "check on headless engine")
            val appBundlePath =
                FlutterInjector.instance().flutterLoader().findAppBundlePath()
            engine = FlutterEngine(context)
            RssBackgroundBridge.bindHeadlessEngine(engine, context)
            engine.dartExecutor.executeDartEntrypoint(
                DartExecutor.DartEntrypoint(appBundlePath, "rssBackgroundDispatcher"),
            )
            RssBackgroundBridge.invokeCheck(
                engine.dartExecutor.binaryMessenger,
                RssBackgroundBridge.HEADLESS_CHECK_TIMEOUT_MS,
            )
        } catch (e: Exception) {
            Log.w(TAG, "headless rss check failed", e)
            null
        } finally {
            try {
                engine?.destroy()
            } catch (_: Exception) {
                // 引擎可能已自行销毁：忽略。
            }
        }
    }

    private companion object {
        const val TAG = "NexHubRssWorker"
    }
}
