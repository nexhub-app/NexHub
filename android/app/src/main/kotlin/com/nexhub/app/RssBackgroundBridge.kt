package com.nexhub.app

import android.content.Context
import android.os.SystemClock
import android.util.Log
import androidx.work.Constraints
import androidx.work.ExistingPeriodicWorkPolicy
import androidx.work.NetworkType
import androidx.work.PeriodicWorkRequestBuilder
import androidx.work.WorkInfo
import androidx.work.WorkManager
import com.ryanheise.audioservice.AudioServicePlugin
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.embedding.engine.FlutterEngineCache
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.lang.ref.WeakReference
import java.util.concurrent.TimeUnit
import java.util.concurrent.locks.ReentrantLock
import kotlinx.coroutines.suspendCancellableCoroutine
import kotlinx.coroutines.withTimeoutOrNull

/**
 * RSS 后台检测的安卓侧调度（系统级 WorkManager）。
 *
 * 应用没打开时，系统按用户选的间隔唤醒 [RssCheckWorker]；Worker 优先把检测
 * 交给仍在运行的主 isolate（Dart 侧就是普通的一次检测，通知仍由通知插件发），
 * 进程已死时才临时拉起一个无界面引擎执行 `rssBackgroundDispatcher`。
 *
 * 与 Dart 的约定见 lib/core/rss/rss_background.dart：
 * - `schedule` / `cancel` / `status`：登记、取消、查询定时任务；
 * - `lock` / `unlock`：进程级检测互斥锁（冷启动撞上后台检测时单写盘）。
 */
object RssBackgroundBridge {
    private const val TAG = "NexHubRssBackground"

    /** 主 isolate 的通道：登记调度、查询状态、互斥锁。 */
    const val CHANNEL = "nexhub/rss_background"

    /** 原生 → Dart 的任务通道：下发 `runCheck`。 */
    const val TASK_CHANNEL = "nexhub/rss_background_task"

    private const val WORK_NAME = "nexhub_rss_check"

    /** WorkManager 周期任务的最短间隔。 */
    private const val MIN_INTERVAL_MINUTES = 15L

    /** 本次检测给 Dart 的时间预算：到点后不再开始抓新的订阅源。 */
    const val CHECK_BUDGET_MS = 4 * 60 * 1000L

    /** 主 isolate 处理检测的最长等待（检测本身另有预算）。 */
    const val MAIN_CHECK_TIMEOUT_MS = 6 * 60 * 1000L

    /** 无界面引擎从创建到出结果的最长等待（含引擎启动）。 */
    const val HEADLESS_CHECK_TIMEOUT_MS = 7 * 60 * 1000L

    @Volatile
    private var mainEngineRef: WeakReference<FlutterEngine>? = null

    /** 主 isolate 引擎挂上来时登记（MainActivity.configureFlutterEngine）。 */
    fun register(engine: FlutterEngine, context: Context) {
        mainEngineRef = WeakReference(engine)
        bindChannel(engine, context.applicationContext)
    }

    /** 无界面引擎：只挂通道，不影响「主引擎是谁」的判断。 */
    fun bindHeadlessEngine(engine: FlutterEngine, context: Context) {
        bindChannel(engine, context.applicationContext)
    }

    private fun bindChannel(engine: FlutterEngine, context: Context) {
        MethodChannel(engine.dartExecutor.binaryMessenger, CHANNEL)
            .setMethodCallHandler { call, result -> onCall(context, call, result) }
    }

    /**
     * 找到仍在运行的主 isolate 引擎；没有则返回 null（需要临时拉起后台引擎）。
     *
     * 两个来源：Activity 挂上来的引擎；audio_service 常驻缓存里的引擎
     * （应用被杀但后台音频还活着时，主 isolate 仍在跑）。
     */
    fun findMainEngine(): FlutterEngine? {
        val own = mainEngineRef?.get()
        if (own != null && own.dartExecutor.isExecutingDart) return own
        val cached = FlutterEngineCache.getInstance()
            .get(AudioServicePlugin.getFlutterEngineId())
        if (cached != null && cached.dartExecutor.isExecutingDart) {
            mainEngineRef = WeakReference(cached)
            return cached
        }
        return null
    }

    /** 向某个引擎下发一次检测，返回 Dart 交回的结果；超时返回 null。 */
    suspend fun invokeCheck(
        messenger: BinaryMessenger,
        timeoutMs: Long,
    ): Map<String, Any?>? = withTimeoutOrNull(timeoutMs) {
        suspendCancellableCoroutine { cont ->
            MethodChannel(messenger, TASK_CHANNEL).invokeMethod(
                "runCheck",
                mapOf("budgetMs" to CHECK_BUDGET_MS, "reason" to "periodic"),
                object : MethodChannel.Result {
                    override fun success(result: Any?) {
                        @Suppress("UNCHECKED_CAST")
                        cont.resumeWith(kotlin.Result.success(result as? Map<String, Any?>))
                    }

                    override fun error(code: String, message: String?, details: Any?) {
                        Log.w(TAG, "runCheck error: $code $message")
                        cont.resumeWith(kotlin.Result.success(null))
                    }

                    override fun notImplemented() {
                        Log.w(TAG, "runCheck not implemented (old build?)")
                        cont.resumeWith(kotlin.Result.success(null))
                    }
                },
            )
        }
    }

    // ── 通道处理 ────────────────────────────────────────────────────

    private fun onCall(context: Context, call: MethodCall, result: MethodChannel.Result) {
        when (call.method) {
            "schedule" -> {
                val minutes = (call.argument<Number>("intervalMinutes")?.toInt() ?: 60)
                schedulePeriodic(context, minutes)
                result.success(null)
            }
            "cancel" -> {
                WorkManager.getInstance(context).cancelUniqueWork(WORK_NAME)
                result.success(null)
            }
            "status" -> queryStatus(context, result)
            "lock" -> {
                val token = call.argument<String>("token")
                val timeout = call.argument<Number>("timeoutMs")?.toLong() ?: 0L
                if (token == null) {
                    result.success(false)
                } else {
                    result.success(RssCheckLock.acquire(token, timeout))
                }
            }
            "unlock" -> {
                val token = call.argument<String>("token")
                if (token != null) RssCheckLock.release(token)
                result.success(null)
            }
            else -> result.notImplemented()
        }
    }

    private fun schedulePeriodic(context: Context, intervalMinutes: Int) {
        val minutes = intervalMinutes.toLong().coerceAtLeast(MIN_INTERVAL_MINUTES)
        // 弹性窗口 5 分钟：系统可在窗口内择机执行，省电且内容仍够新。
        val request = PeriodicWorkRequestBuilder<RssCheckWorker>(
            minutes,
            TimeUnit.MINUTES,
            5L,
            TimeUnit.MINUTES,
        )
            .setConstraints(
                Constraints.Builder()
                    .setRequiredNetworkType(NetworkType.CONNECTED)
                    .build(),
            )
            .build()
        WorkManager.getInstance(context.applicationContext).enqueueUniquePeriodicWork(
            WORK_NAME,
            ExistingPeriodicWorkPolicy.UPDATE,
            request,
        )
        Log.i(TAG, "rss check scheduled every $minutes min")
    }

    /** 查询调度状态；WorkManager 查询是异步的，放后台线程避免卡主线程。 */
    private fun queryStatus(context: Context, result: MethodChannel.Result) {
        val workManager = WorkManager.getInstance(context.applicationContext)
        Thread {
            val map: Map<String, Any?> = try {
                val infos = workManager.getWorkInfosForUniqueWork(WORK_NAME)
                    .get(2, TimeUnit.SECONDS)
                val info: WorkInfo? = infos.firstOrNull()
                val state = info?.state
                val scheduled = state == WorkInfo.State.ENQUEUED ||
                    state == WorkInfo.State.RUNNING ||
                    state == WorkInfo.State.BLOCKED
                val minutes = info?.periodicityInfo?.repeatIntervalMillis
                    ?.let { (it / 60_000L).toInt() }
                mapOf(
                    "scheduled" to scheduled,
                    "intervalMinutes" to minutes,
                    "state" to state?.name,
                )
            } catch (e: Exception) {
                Log.w(TAG, "query status failed", e)
                mapOf("scheduled" to false, "error" to e.message)
            }
            result.success(map)
        }.start()
    }
}

/**
 * 进程级检测互斥锁：主 isolate 与后台引擎在同一进程内，静态对象天然共享。
 *
 * 语义：同一时刻只允许一个持有者；持有者卡死超过 5 分钟视为失效（防泄漏），
 * 由后来者抢占。跨进程（理论上 WorkManager 配置到别的进程）时退化为各自为政，
 * 与没有锁时一致。
 */
object RssCheckLock {
    private const val STALE_MS = 5 * 60 * 1000L

    private val lock = ReentrantLock()
    private val changed = lock.newCondition()
    private var holder: String? = null
    private var heldAt = 0L

    fun acquire(token: String, timeoutMs: Long): Boolean {
        val deadline = SystemClock.elapsedRealtime() + timeoutMs.coerceIn(0L, 120_000L)
        lock.lock()
        try {
            while (true) {
                val current = holder
                val now = SystemClock.elapsedRealtime()
                if (current == null || current == token || now - heldAt > STALE_MS) {
                    holder = token
                    heldAt = now
                    return true
                }
                val remaining = deadline - now
                if (remaining <= 0) return false
                try {
                    changed.await(remaining, TimeUnit.MILLISECONDS)
                } catch (_: InterruptedException) {
                    Thread.currentThread().interrupt()
                    return false
                }
            }
        } finally {
            lock.unlock()
        }
    }

    fun release(token: String) {
        lock.lock()
        try {
            if (holder == token) {
                holder = null
                changed.signalAll()
            }
        } finally {
            lock.unlock()
        }
    }
}
