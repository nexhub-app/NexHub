/// concurrentRate 限速器（legado ConcurrentRateLimiter 等效，书源侧包装）。
///
/// 格式：`"N"` = 每 N ms 最多 1 次；`"limit/interval"` = interval 毫秒内
/// 最多 limit 次。按源（key=书源 URL）独立计数；AnalyzeUrl 请求前调用
/// [gate]，超限则等待到窗口放行。仅书源链路使用，媒体源零影响。
library;

class ConcurrentRateLimiter {
  ConcurrentRateLimiter._();

  /// 固定窗口计数（legado `ConcurrentRateLimiter` 模型）：每个 key 记录
  /// 窗口起点与窗口内已放行的次数，到 interval 重置。
  ///
  /// 旧实现是滑动窗口（移除 interval 前的命中），比基准更平滑、峰值更低；
  /// 但源的 concurrentRate 是按固定窗口调的（基准在窗口边界允许
  /// 「上一窗末尾 + 下一窗开头」连续 2×limit 次），对齐后与基准行为一致。
  static final Map<String, _RateWindow> _windows = <String, _RateWindow>{};

  /// 运行时覆盖（legado `BaseSource.putConcurrent` → ConcurrentRateLimiter
  /// 共享记录表）：脚本可在运行期调整本源并发率，覆盖源声明值直到进程结束。
  static final Map<String, String> _overrides = <String, String>{};

  /// 丢弃某个源地址的全部限流状态（源被编辑改地址/并发率时调用）。
  static void forget(String key) {
    if (key.isEmpty) return;
    _windows.remove(key);
    _overrides.remove(key);
  }

  /// 写入运行期并发率（对齐 legado `ConcurrentRateLimiter.updateConcurrentRate`
  /// 的 `compute`）：`次数/毫秒` 需两段都按 Kotlin `toInt()` 严格可解析且 `> 0`，
  /// 纯数字需 `> 0`；带空白、无法解析或 `<= 0` 的值解析失败，保留旧记录。
  /// （R76-01：不再先 `trim()`，Kotlin `toInt()` 不接受首尾空白。）
  static void updateConcurrentRate(String key, String rate) {
    if (rate.isEmpty) return;
    final slash = rate.indexOf('/');
    final int? limit;
    final int? interval;
    if (slash > 0) {
      limit = _toIntOrNull(rate.substring(0, slash));
      interval = _toIntOrNull(rate.substring(slash + 1));
    } else {
      limit = 1;
      interval = _toIntOrNull(rate);
    }
    if (limit == null || interval == null || limit <= 0 || interval <= 0) {
      return;
    }
    _overrides[key] = rate;
  }

  /// 生效并发率：运行期覆盖优先，其次源声明值。
  static String? effectiveRate(String? declared, String key) =>
      _overrides[key] ?? declared;

  /// 请求前调用：按 [rate] 规则对 [key]（书源标识）限速，必要时等待。
  ///
  /// 解析口径对齐 legado `fetchStart()`（R76-01）：
  /// - 仅 `null` / 空串 / 字面量 `"0"` 直接放行（不 `trim()`）；
  /// - `次数/毫秒`：`limit = 次数.toIntOrNull() ?: 1`，`interval = 毫秒.toIntOrNull() ?: 0`；
  /// - 纯数字：`limit = 1`，`interval = N.toIntOrNull() ?: 0`；
  /// - `interval <= 0` → 不限速（基准 `now >= time + 0` 永远成立，每次重置放行）；
  /// - `limit <= 0` → 等价于每窗口 1 次：基准新记录直接放行，窗口内
  ///   `frequency(1) < accessLimit(<=0)` 不成立，后续等待到窗口重置。
  static Future<void> gate(String? rate, String key) async {
    if (rate == null || rate.isEmpty || rate == '0') return;
    int limit;
    final int intervalMs;
    final slash = rate.indexOf('/');
    if (slash > 0) {
      limit = _toIntOrNull(rate.substring(0, slash)) ?? 1;
      intervalMs = _toIntOrNull(rate.substring(slash + 1)) ?? 0;
    } else {
      limit = 1;
      intervalMs = _toIntOrNull(rate) ?? 0;
    }
    if (intervalMs <= 0) return;
    if (limit <= 0) limit = 1;
    final interval = Duration(milliseconds: intervalMs);

    // legado `getConcurrentRecord`：判定在 `synchronized(record)` 内完成，
    // 超限只拿到 waitTime，睡醒后**重新判定**。旧实现在 await 之后无条件
    // 重置窗口并计数，多个等待者会在同一时刻一起放行（突发翻倍）。
    // Dart 单 isolate 下同步判定本身即原子，按「判定 → 需要就等 → 再判定」
    // 循环即可复刻基准。
    while (true) {
      final wait = _tryAcquire(key, limit, interval);
      if (wait <= Duration.zero) return;
      await Future<void>.delayed(wait);
    }
  }

  /// Kotlin `String.toIntOrNull()` 等价：可选 `+`/`-` 前缀 + 十进制数字，
  /// 不接受首尾空白，同样按 32 位有符号整数上/下溢返回 `null`。
  /// 复刻基准 `fetchStart()` / `updateConcurrentRate()` 的解析口径（R76-01）。
  static int? _toIntOrNull(String s) {
    if (s.isEmpty) return null;
    var start = 0;
    final first = s.codeUnitAt(0);
    if (first == 0x2B || first == 0x2D) start = 1;
    if (start == s.length) return null;
    for (var i = start; i < s.length; i++) {
      final c = s.codeUnitAt(i);
      if (c < 0x30 || c > 0x39) return null;
    }
    final v = int.tryParse(s);
    if (v == null || v > 0x7FFFFFFF || v < -0x80000000) return null;
    return v;
  }

  /// 同步判定一次：拿到名额返回 [Duration.zero]，否则返回需要等待的时长。
  static Duration _tryAcquire(String key, int limit, Duration interval) {
    final now = DateTime.now();
    // 窗口只按源 key 索引：运行期改并发率时替换 limit/interval，但保留
    // 已有窗口的起点与已放行次数（legado ConcurrentRecord 语义），改率
    // 不会凭空多出 limit 次突发。
    final window = _windows.putIfAbsent(key, () => _RateWindow(now, interval));
    // 每个窗口记住自己的 interval：运行期改并发率或不同源共存时，清理
    // 只能按窗口自身的间隔判定（审计 N29-18）。
    window.interval = interval;
    final elapsed = now.difference(window.start);
    if (elapsed >= interval) {
      // 已经过了限制时间：重置起点，本次计数 1。
      window.start = now;
      window.count = 1;
      _pruneWindows(now);
      return Duration.zero;
    }
    if (window.count < limit) {
      window.count++;
      return Duration.zero;
    }
    return interval - elapsed;
  }

  /// 防泄漏：key 数量过多时清理已过期的窗口。
  ///
  /// 旧实现用**当前请求**的 interval 判定所有 key，短间隔请求会把仍在长
  /// 间隔内的其它源窗口删掉，下一次长间隔请求立即拿到名额形成突发
  /// （审计 N29-18）。这里按每个窗口自身的 interval 判定。
  static void _pruneWindows(DateTime now) {
    if (_windows.length <= 512) return;
    _windows.removeWhere(
        (_, w) => w.interval > Duration.zero && now.difference(w.start) > w.interval * 4);
  }
}

/// 固定窗口计数：起点时间 + 窗口内放行次数。
class _RateWindow {
  _RateWindow(this.start, this.interval);

  DateTime start;
  Duration interval;
  int count = 0;
}
