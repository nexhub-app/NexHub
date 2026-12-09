/// 书源批量加载的协作取消（审计 U32 残余）。
///
/// 场景：用户点开一本书触发目录加载，70+ 页串行/并发抓取要跑几十秒；用户
/// 中途退出详情页，后台仍在继续请求——流量白花，还会占着同 host 的并发闸门
/// 让下次打开变慢。
///
/// 这里用一个「按 (源, 书) 分键的代际号」实现协作取消：
/// - 开始加载时 `begin(key)` 让代际号 +1，加载方拿快照；
/// - 退出页面时 `cancel(key)` 再 +1；
/// - 分页循环在每页前比较「当前代际 == 自己的快照」，不等即停。
///
/// 代际号而不是布尔标记：旧布尔标记在「取消后再次打开」时会被新加载读到，
/// 导致新加载一上来就被判定取消；代际号天然区分「这次加载」与「上一次」。
library;

class ShuyuanLoadCancel {
  ShuyuanLoadCancel._();

  static final Map<String, int> _generation = <String, int>{};

  /// 加载键：(源, 书) 唯一。书 URL 可能很长，用整体字符串做键即可
  /// （同源同书才会互相影响）。
  static String keyFor(String sourceId, String bookUrl) =>
      '$sourceId\u0000$bookUrl';

  /// 开始一次加载：代际 +1 并返回快照，后续用它判断是否被取消。
  static int begin(String key) {
    final int next = (_generation[key] ?? 0) + 1;
    _generation[key] = next;
    return next;
  }

  /// 取消（页面退出 / 用户主动停止）：代际 +1，正在跑的加载随即停止。
  static void cancel(String key) {
    _generation[key] = (_generation[key] ?? 0) + 1;
  }

  /// 该加载是否已被取消（当前代际已不是自己的快照）。
  static bool isCancelled(String key, int snapshot) =>
      (_generation[key] ?? 0) != snapshot;

  /// 测试隔离用。
  static void resetForTest() => _generation.clear();
}
