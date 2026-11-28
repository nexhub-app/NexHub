// live_stream_policy_test：直播流协议判定 + 直播缓存配方数值合法性
// + 边缘追回判定。
//
// 直播判定在播放中依赖 mpv 状态轮询（测试环境无原生 libmpv，不可单测），
// open 前的协议判定、配方常量与追回判定是纯 Dart，抽出单测防止回归。
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:nexhub/core/player/live_stream_policy.dart';

void main() {
  group('LiveStreamPolicy.isLiveProtocolUrl', () {
    test('天生直播协议前缀判定为直播', () {
      expect(LiveStreamPolicy.isLiveProtocolUrl('rtsp://cam.local/stream'),
          isTrue);
      expect(
          LiveStreamPolicy.isLiveProtocolUrl('rtmp://live.example.com/app'),
          isTrue);
      expect(LiveStreamPolicy.isLiveProtocolUrl('rtp://239.1.1.1:5000'),
          isTrue);
      expect(LiveStreamPolicy.isLiveProtocolUrl('udp://@239.1.1.1:5000'),
          isTrue);
      expect(LiveStreamPolicy.isLiveProtocolUrl('srt://host:9000'), isTrue);
      expect(LiveStreamPolicy.isLiveProtocolUrl('mms://host/stream'), isTrue);
    });

    test('大小写不敏感', () {
      expect(LiveStreamPolicy.isLiveProtocolUrl('RTSP://CAM/STREAM'), isTrue);
      expect(LiveStreamPolicy.isLiveProtocolUrl('Rtmp://Live/App'), isTrue);
    });

    test('http(s) 与本地地址不是天生直播协议（交给播放中探测）', () {
      expect(
          LiveStreamPolicy.isLiveProtocolUrl(
              'https://cdn.example.com/live/master.m3u8'),
          isFalse);
      expect(
          LiveStreamPolicy.isLiveProtocolUrl(
              'http://media.example.com/video.mp4'),
          isFalse);
      expect(LiveStreamPolicy.isLiveProtocolUrl('/storage/emulated/0/a.mp4'),
          isFalse);
      expect(LiveStreamPolicy.isLiveProtocolUrl('file:///tmp/a.mp4'), isFalse);
      expect(LiveStreamPolicy.isLiveProtocolUrl(''), isFalse);
    });

    test('前缀之外的同名子串不误判', () {
      // 'partsp://' / 'extra://rtsp://x' 等不是直播协议前缀。
      expect(LiveStreamPolicy.isLiveProtocolUrl('artsp://x'), isFalse);
      expect(LiveStreamPolicy.isLiveProtocolUrl('https://x/rtsp://y'),
          isFalse);
    });
  });

  group('LiveStreamPolicy 直播配方', () {
    test('迟滞小于前向缓存秒数（避免 demuxer 水位倒挂）', () {
      expect(LiveStreamPolicy.hysteresisSecs,
          lessThan(LiveStreamPolicy.cacheSecs));
    });

    test('流畅优先：8s 海绵显著小于点播标准档，字节预算对齐标准档', () {
      // 点播标准档 cache-secs=120s；直播取 8s（起播速度不受影响，仅持续
      // 延迟 +4s，换取弱网卡顿频次下降）。
      expect(LiveStreamPolicy.cacheSecs, inInclusiveRange(6, 15));
      expect(LiveStreamPolicy.hysteresisSecs, greaterThanOrEqualTo(1));
      // 8s 高码率赛事（15~25Mbps）约 15~25MB，字节预算须能装下秒数海绵，
      // 过小会被字节上限截断。
      expect(LiveStreamPolicy.maxBytes,
          greaterThanOrEqualTo(24 * 1024 * 1024));
      expect(LiveStreamPolicy.maxBackBytes,
          lessThan(LiveStreamPolicy.maxBytes));
    });

    test('探测窗口合理（≥2s 防误判，≤10s 不拖慢就绪判定）', () {
      expect(LiveStreamPolicy.detectWindow.inSeconds, inInclusiveRange(2, 10));
    });
  });

  group('LiveStreamPolicy 边缘追回', () {
    test('长暂停恢复：达到阈值判定追回，未达到不追', () {
      expect(LiveStreamPolicy.shouldReseekAfterLongPause(
          const Duration(seconds: 59)), isFalse);
      expect(LiveStreamPolicy.shouldReseekAfterLongPause(
          const Duration(seconds: 60)), isTrue);
      expect(LiveStreamPolicy.shouldReseekAfterLongPause(
          const Duration(minutes: 5)), isTrue);
    });

    test('持续缓冲判定：样本不足不给判定（刚起播/刚恢复）', () {
      expect(LiveStreamPolicy.shouldRejoinLiveEdge(
          <bool>[true, true, true, true, true]), isFalse);
      expect(LiveStreamPolicy.shouldRejoinLiveEdge(<bool>[]), isFalse);
    });

    test('持续缓冲判定：占比过半且样本足够才追回', () {
      // 6/12 = 50%，未严格过半 → 不追。
      expect(LiveStreamPolicy.shouldRejoinLiveEdge(
          <bool>[true, true, true, true, true, true,
            false, false, false, false, false, false]), isFalse);
      // 7/12 > 50% → 追回。
      expect(LiveStreamPolicy.shouldRejoinLiveEdge(
          <bool>[true, true, true, true, true, true, true,
            false, false, false, false, false]), isTrue);
      // 全部缓冲（连续缓冲场景，看门狗 12s 先触发，此处同样判定成立）。
      expect(LiveStreamPolicy.shouldRejoinLiveEdge(
          List<bool>.filled(12, true)), isTrue);
      // 全程不缓冲。
      expect(LiveStreamPolicy.shouldRejoinLiveEdge(
          List<bool>.filled(12, false)), isFalse);
    });

    test('追回阈值与冷却配置合理', () {
      // 长暂停阈值应覆盖典型 HLS 分片窗口（10~20s）+ 缓冲海绵（8s）。
      expect(LiveStreamPolicy.longPauseReseekSecs, greaterThanOrEqualTo(45));
      // 冷却期防连续重开循环，应明显大于监控轮询间隔。
      expect(
          LiveStreamPolicy.rejoinCooldown,
          greaterThan(
              LiveStreamPolicy.edgePollInterval * 3));
      // 采样窗 × 轮询间隔 = 60s 观察窗。
      expect(LiveStreamPolicy.bufferingSampleWindow *
          LiveStreamPolicy.edgePollInterval.inSeconds,
          inInclusiveRange(45, 90));
    });
  });
}
