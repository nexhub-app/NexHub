/// 直播流播放策略：mpv 缓存配方 + 直播协议判定 + 边缘追回判定。
///
/// 点播配方（[DemuxerCacheProfile]）追求「拖动余量与抗波动」，对直播流
/// 恰恰有害：120s 预读 + 80s 缓冲重启迟滞意味着一次缓冲事件后播放位置
/// 会落后直播边缘最多数十秒；`force-seekable=yes` 让用户能对直播流发起
/// 必然卡死的 seek。直播配方反向取值：小缓存快贴边缘、秒级迟滞避免
/// 「停一下缓冲一下」的锯齿，同时禁用强制可拖动。
///
/// 直播流识别：mpv 对直播 HLS（无 `EXT-X-ENDLIST`）/ 裸 TS 流不上报时长，
/// 表现为 `duration` 恒为 0 而位置在推进——播放器侧据此判定；本文件额外
/// 提供 open 前即可判定的协议前缀（rtsp / rtmp 等天生直播协议）。
///
/// 边缘追回：mpv 不会自动追直播边缘——网络一慢播放就落后，落后超出 HLS
/// 分片窗口后旧分片被服务器移除，表现为「越看越卡、看久必断」。且 mpv
/// 的 seek 只落在已缓冲区间内（配方只缓冲数秒），落后到服务器边缘之外
/// 无法靠 seek 追回，**重开（re-open）是唯一可靠的回边手段**。本文件提供
/// 两个追回判定（纯函数便于单测），检测与重开由 PlayerController /
/// 播放器页面协作执行。
library;

/// 直播流播放策略（纯静态，便于单测）。
abstract final class LiveStreamPolicy {
  /// open 前即可认定为直播的协议前缀（小写比较）。
  ///
  /// m3u8 既可能是点播也可能是直播，不在此列，交给播放中探测。
  static const List<String> _liveSchemes = <String>[
    'rtsp://',
    'rtmp://',
    'rtp://',
    'udp://',
    'srt://',
    'mms://',
  ];

  /// 地址是否为天生直播协议（open 前判定；仅 http(s)/file 类地址返回 false）。
  static bool isLiveProtocolUrl(String url) {
    final lower = url.toLowerCase();
    return _liveSchemes.any(lower.startsWith);
  }

  /// 前向缓存秒数上限（mpv `cache-secs`）。流畅优先取 8 秒海绵吸收弱网
  /// 抖动：看电视直播多 4 秒延迟（4s→8s）几乎无感，换来卡顿频次显著
  /// 下降；起播速度不受影响（起播仍是拉到首个分片即放，缓冲深度只是
  /// 允许的预读上限）。
  static const double cacheSecs = 8;

  /// 缓冲重启迟滞（mpv `demuxer-hysteresis-secs`）。点播取 80s 防锯齿；
  /// 直播流码率恒定，迟滞带 [2, 8] 让 demuxer 缓冲落到 2s 水位才重启
  /// 拉流，带宽波动下读流节奏平滑、不至于频繁启停。
  static const double hysteresisSecs = 2;

  /// 前向缓存字节预算（mpv `demuxer-max-bytes`）。8 秒 1080p50 高码率
  /// 赛事（15~25 Mbps）约 15~25MB，16MiB 会被字节上限截断导致秒数海绵
  /// 形同虚设，取 32MiB 与点播标准档对齐（并非预分配，按实到数据计）。
  static const int maxBytes = 32 * 1024 * 1024;

  /// 后向缓存字节预算（mpv `demuxer-max-back-bytes`）。直播不 seek，
  /// 无需保留回看缓冲，只留少量应对短暂回跳。
  static const int maxBackBytes = 4 * 1024 * 1024;

  /// 探测直播的最短观察窗口（秒）：open 后 position 推进且 duration
  /// 仍为 0 持续超过该时长 → 判定为直播。取 3s 平衡误判（慢速点播
  /// 元数据晚到）与起播体验。
  static const Duration detectWindow = Duration(seconds: 3);

  // ─────────────────────── 边缘追回 ───────────────────────

  /// 边缘监控轮询间隔。暂停/恢复与缓冲采样都按此节拍观察，5s 粒度
  /// 足够（判定阈值均为十秒级）且几乎无开销。
  static const Duration edgePollInterval = Duration(seconds: 5);

  /// 暂停多久后恢复播放直接重开回直播边缘（秒）。直播暂停期间 mpv 只
  /// 预读 [cacheSecs] 秒，暂停超过约 60s 后，恢复续播要读的旧分片大概率
  /// 已被服务器移出分片窗口（窗口一般只有 10~20 秒），缓冲耗尽即断流；
  /// 主动重开直接站回直播边缘，免去「播十几秒→卡死→重连」一轮。
  static const double longPauseReseekSecs = 60;

  /// 持续缓冲占比观察窗（采样数，每 [edgePollInterval] 采一次）。
  /// 12 采样 = 60s 窗口。
  static const int bufferingSampleWindow = 12;

  /// 判定「网络持续跟不上码率」的最少观察样本数（不足视为刚起播/刚
  /// 恢复，不给判定）。
  static const int bufferingMinSamples = 6;

  /// 两次追回（重开）之间的最小冷却时长。防止长暂停恢复与持续缓冲
  /// 判定（或异常数据）连续触发重开形成循环；重开失败由重连预算与
  /// 看门狗兜底，不依赖此冷却。
  static const Duration rejoinCooldown = Duration(seconds: 30);

  /// 长暂停恢复是否应重开回直播边缘（纯函数）。
  static bool shouldReseekAfterLongPause(Duration pausedFor) =>
      pausedFor.inSeconds >= longPauseReseekSecs;

  /// 持续缓冲判定（纯函数）：[samples] 为按时间序的缓冲状态采样
  ///（true = 缓冲中），占比过半且样本量达到 [bufferingMinSamples] →
  /// 网络持续跟不上码率，应重开回直播边缘（原地硬拉只会越落后越卡）。
  static bool shouldRejoinLiveEdge(List<bool> samples) {
    if (samples.length < bufferingMinSamples) return false;
    var buffering = 0;
    for (final s in samples) {
      if (s) buffering++;
    }
    return buffering * 2 > samples.length;
  }
}
