/// 并发闸门：限制同一时刻在跑的异步任务数量，其余按提交顺序排队。
///
/// 跨源搜索会为每个源各起一条独立解析链——脚本源每次解析都要新建 JS 运行时
/// （引擎初始化 + 预置脚本求值），声明式源可能还要起 WebView，网络侧同时
/// 摊开十几路请求。源一多，一次性全量并发会把 CPU/内存压满、主 isolate 掉帧，
/// 表现就是「勾的源越多，搜索越卡」。
///
/// 闸门只做一件事：把并行度压到可控上限，队列顺序即提交顺序，任务完成仍逐源
/// 到达（先完成先并入结果），不影响「边搜边显示」的交互。
///
/// ```dart
/// final gate = ConcurrencyLimiter(4);
/// await Future.wait([for (final s in sources) gate.run(() => search(s))]);
/// ```
library;

import 'dart:async';
import 'dart:collection';

class ConcurrencyLimiter {
  ConcurrencyLimiter(this.maxConcurrent)
      : assert(maxConcurrent > 0, '并发上限必须为正数');

  /// 同时允许在跑的任务数上限。
  final int maxConcurrent;

  int _active = 0;
  final Queue<Completer<void>> _waiting = Queue<Completer<void>>();

  /// 当前在跑的任务数。
  int get active => _active;

  /// 当前排队中的任务数。
  int get pending => _waiting.length;

  /// 在闸门内执行 [task]：名额满时先排队，轮到后再执行。
  ///
  /// [task] 抛错不影响名额回收（`finally` 释放），错误原样上抛给调用方。
  Future<T> run<T>(Future<T> Function() task) async {
    await _acquire();
    try {
      return await task();
    } finally {
      _release();
    }
  }

  Future<void> _acquire() {
    if (_active < maxConcurrent) {
      _active++;
      return Future<void>.value();
    }
    final Completer<void> completer = Completer<void>();
    _waiting.add(completer);
    return completer.future;
  }

  void _release() {
    if (_waiting.isNotEmpty) {
      // 名额直接移交给队首：_active 不变，避免「先减后加」的瞬时超额。
      _waiting.removeFirst().complete();
      return;
    }
    if (_active > 0) _active--;
  }
}
