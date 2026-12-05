import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:nexhub/core/debug/crash_log.dart';
import 'package:nexhub/core/debug/pre_crash_log.dart';
import 'package:nexhub/core/utils/app_log.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';

/// path_provider 桩：应用支持目录指向每个用例的临时目录。
class _MockPathProvider extends PathProviderPlatform {
  _MockPathProvider(this.supportPath);

  final String supportPath;

  @override
  Future<String?> getApplicationSupportPath() async => supportPath;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory tempDir;
  late PathProviderPlatform original;

  setUp(() async {
    tempDir = Directory.systemTemp.createTempSync('nexhub_crash_');
    original = PathProviderPlatform.instance;
    PathProviderPlatform.instance = _MockPathProvider(tempDir.path);

    PreCrashLog.debugReset();
    CrashLog.debugReset();
    AppLog.instance.clear();
    await PreCrashLog.debugDrain();
  });

  tearDown(() async {
    await PreCrashLog.debugDrain();
    PathProviderPlatform.instance = original;
    try {
      tempDir.deleteSync(recursive: true);
    } catch (_) {
      // Windows 上偶发句柄未释放，忽略清理失败。
    }
  });

  test('崩溃记录内嵌崩溃前运行日志', () async {
    AppLog.instance.i('[测试] 播放器开始加载 url=a');
    AppLog.instance.i('[测试] 首帧就绪');

    await CrashLog.record('未捕获异常', 'boom-test', stack: StackTrace.current);
    await PreCrashLog.debugDrain();

    final String text = await CrashLog.read();
    expect(text, contains('boom-test'));
    expect(text, contains('--- 崩溃前运行日志'));
    expect(text, contains('播放器开始加载'));
    expect(text, contains('首帧就绪'));
    // 时间线：异常正文在前，崩溃前日志段在后。
    expect(
      text.indexOf('boom-test'),
      lessThan(text.indexOf('--- 崩溃前运行日志')),
    );
    // 崩溃前日志带时间戳前缀。
    expect(
      text,
      matches(RegExp(r'\d{2}:\d{2}:\d{2}  \[I\] \[测试\] 首帧就绪')),
    );
  });

  test('崩溃前日志跳过与正文重复的错误行', () async {
    // 还原 main.dart 的调用顺序：先 AppLog.e，再 CrashLog.record。
    AppLog.instance.i('[测试] 上一步完成');
    AppLog.instance.e('未捕获异常: boom-dup');

    await CrashLog.record('未捕获异常', 'boom-dup');
    await PreCrashLog.debugDrain();

    final String text = await CrashLog.read();
    final int sectionStart = text.indexOf('--- 崩溃前运行日志');
    expect(sectionStart, greaterThan(0));
    expect(text, contains('[测试] 上一步完成'));
    // 段落里不再重复正文已经写过的错误描述。
    expect(text.substring(sectionStart), isNot(contains('boom-dup')));
  });

  test('崩溃前日志按字符预算截断且保留最近一条', () async {
    final String padding = List<String>.filled(260, 'x').join();
    for (int i = 0; i < 300; i++) {
      AppLog.instance.i('[预算] 第 $i 条 $padding');
    }
    await CrashLog.record('未捕获异常', 'boom-budget');
    await PreCrashLog.debugDrain();

    final String text = await CrashLog.read();
    final int sectionStart = text.indexOf('--- 崩溃前运行日志');
    expect(sectionStart, greaterThan(0));
    final String section = text.substring(sectionStart);
    // 24KB 预算下不可能塞进 120 条 260 字的日志。
    expect(RegExp(r'\[预算\] 第 \d+ 条').allMatches(section).length,
        inExclusiveRange(0, 120));
    expect(section, contains('第 299 条'));
    expect(section, contains('更早'));
    expect(section, isNot(contains('第 0 条')));
  });

  test('上次运行末尾日志归档后追加展示', () async {
    // 构造「上一次运行」留下的镜像。
    await PreCrashLog.debugWriteNow(<String>[
      '10:00:00  [I] [上一会话] 打开视频',
      '10:00:01  [I] [上一会话] 原生解码器初始化',
    ]);
    await PreCrashLog.debugDrain();

    // 模拟重启：静态会话状态重置，下次写入前会把旧镜像归档为 .prev。
    PreCrashLog.debugReset();
    CrashLog.debugReset();

    AppLog.instance.i('[本次] 启动完成');
    await PreCrashLog.debugDrain();

    await CrashLog.record('未捕获异常', 'boom-again');
    await PreCrashLog.debugDrain();

    final String text = await CrashLog.read();
    expect(text, contains('===== 上次运行末尾日志'));
    expect(text, contains('[上一会话] 打开视频'));
    expect(text, contains('[上一会话] 原生解码器初始化'));
    // 本次运行日志仍在崩溃条目内，与上次运行日志分区展示。
    expect(text, contains('--- 崩溃前运行日志'));
    expect(text, contains('[本次] 启动完成'));
  });

  test('清空崩溃日志会一并清掉上次运行镜像', () async {
    await PreCrashLog.debugWriteNow(<String>['10:00:00  [I] [上一会话] 残留日志']);
    await PreCrashLog.debugDrain();
    PreCrashLog.debugReset();
    CrashLog.debugReset();

    await CrashLog.record('未捕获异常', 'boom-clear');
    await PreCrashLog.debugDrain();
    expect(await CrashLog.read(), contains('上次运行末尾日志'));

    await CrashLog.clear();
    final String text = await CrashLog.read();
    expect(text, isNot(contains('上次运行末尾日志')));
    expect(text, isNot(contains('boom-clear')));
  });
}
