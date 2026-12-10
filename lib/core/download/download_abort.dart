/// 下载任务的「中止探针」作用域（审计 U32 延伸）。
///
/// 下载暂停/取消此前只能在下一次章节循环时才被检查到：正在飞的 HTTP 请求
/// 仍会跑完（上百章的书要几十秒才真正停下，进度看起来也像没暂停）。
///
/// 这里把探针挂在 **Zone** 上而不是全局：只有本次下载执行体内发起的书源
/// 请求看得到它，用户同时浏览其它页面不会被误伤。
library;

import 'dart:async';

class DownloadAbort {
  DownloadAbort._();

  static const Object _zoneKey = #downloadAbortProbe;

  /// 在「可被中止」的作用域里执行下载。
  static R run<R>(bool Function() probe, R Function() body) =>
      runZoned(body, zoneValues: <Object, Object>{_zoneKey: probe});

  /// 当前作用域是否有中止请求（无作用域 = 非下载链路，恒 false）。
  static bool requestedHere() {
    final p = Zone.current[_zoneKey];
    if (p is! bool Function()) return false;
    return p();
  }

  /// 当前是否处于下载作用域（用于跳过不必要的轮询定时器）。
  static bool hasProbeHere() => Zone.current[_zoneKey] is bool Function();
}
