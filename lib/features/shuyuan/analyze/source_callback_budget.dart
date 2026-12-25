/// 事件回调（`callBackJs`）的时限分档。
///
/// 基准 `SourceCallBack` 的三个入口各有自己的 `withTimeout`，原实现被统一
/// route 抹平成「每次求值 30 秒」：
///
/// | 入口 | 基准时限 | 绑定 |
/// |---|---|---|
/// | `callBackBtn`（详情/阅读页按钮与点击事件） | 无 | book + chapter |
/// | `callBackBook`（书架与阅读进度事件） | 60s | book + chapter |
/// | `callBackSource`（源级事件） | 30s | book/chapter 为 null |
///
/// 本文件只负责「时限」这一层：按钮事件维持沙箱既有兜底预算（主 isolate
/// 求值不能真的不限时），书籍事件与源级事件按基准给绝对截止时间。binding
/// 语义另开项，不在本轮范围内。
library;

/// 书籍 / 书架 / 阅读进度事件（基准 `callBackBook`，60 秒）。
const Set<String> kShuyuanBookCallbackEvents = <String>{
  'addBookShelf',
  'delBookShelf',
  'startRead',
  'saveRead',
  'endRead',
  'startShelfRefresh',
  'endShelfRefresh',
};

/// 源级事件（基准 `callBackSource`，30 秒；无书无章）。
const Set<String> kShuyuanSourceCallbackEvents = <String>{
  'addBookSource',
  'delBookSource',
  'updateBookSource',
};

/// 书籍事件总时限（基准 `withTimeout(60000L)`）。
const Duration kShuyuanBookCallbackBudget = Duration(seconds: 60);

/// 源级事件总时限（基准 `withTimeout(30000L)`）。
const Duration kShuyuanSourceCallbackBudget = Duration(seconds: 30);

/// 该事件本次求值的**绝对**截止时间；null = 沿用引擎默认预算。
///
/// 用绝对时间而不是时长：一次回调可能跨多轮重放与嵌套规则桥，按「每次
/// 求值」计时的预算会随轮次重置，而基准的 `withTimeout` 是整次回调的总
/// 时限。按钮类事件（`click*`）基准不设上限，这里返回 null，由引擎的
/// `evalBudget` 兜底。
DateTime? shuyuanCallbackDeadline(String event, {DateTime? now}) {
  final DateTime start = now ?? DateTime.now();
  if (kShuyuanBookCallbackEvents.contains(event)) {
    return start.add(kShuyuanBookCallbackBudget);
  }
  if (kShuyuanSourceCallbackEvents.contains(event)) {
    return start.add(kShuyuanSourceCallbackBudget);
  }
  return null;
}
