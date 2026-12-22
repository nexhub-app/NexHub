import 'package:flutter_test/flutter_test.dart';
import 'package:nexhub/features/shuyuan/analyze/js_engine.dart';

/// 预置脚本「首次求值即注入」回归测试。
///
/// 背景：求值入口会在执行脚本前做「补注入 + source 复查」，而注入流程内部
/// 曾用 `_runtime!` 取运行时——首次求值时运行时还不存在，空断言抛出的异常
/// 被 catch 吞掉，`_preludeInjected` 保持为假却消耗了尝试次数。次数耗尽后
/// 预置脚本永不注入，`source` / `java` 全部缺失，书源发现页的 `<js>` 规则
/// 直接报 `ReferenceError: source is not defined`。
///
/// 这里锁定：**没有任何前置调用的全新引擎，第一次 eval 就能拿到 source/java**。
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  bool quickJsAvailable(JsEngine engine) {
    // 宿主未提供 QuickJS 原生库时引擎降级为空串返回（CI 无动态库），
    // 此时跳过语义断言——注入流程本身由 analyze 与真机覆盖。
    return engine.eval('typeof t2s') == 'function';
  }

  group('JsEngine 首次求值即完成预置注入', () {
    test('冷启动第一条 eval 即可读到 source 与 java', () {
      final engine = JsEngine();
      try {
        if (!quickJsAvailable(engine)) return;
        // 顺序很关键：以上一条 `typeof t2s` 已触发过注入，这里用两个全新
        // 引擎分别验证「第一条 eval 就是 source 检查」的路径。
        final probe = JsEngine();
        try {
          expect(probe.eval('typeof source'), 'object');
          expect(probe.eval('typeof java'), 'object');
        } finally {
          probe.dispose();
        }
      } finally {
        engine.dispose();
      }
    });

    test('source 的常用读接口可直接调用（不抛 ReferenceError）', () {
      final engine = JsEngine();
      try {
        if (!quickJsAvailable(engine)) return;
        final fresh = JsEngine();
        try {
          // 只要不抛异常、返回字符串即可：真实取值依赖 __shuyuanCtx 种子。
          expect(fresh.eval('typeof source.getKey'), 'function');
          expect(fresh.eval('typeof source.getVariable'), 'function');
          expect(fresh.eval('typeof source.putVariable'), 'function');
          expect(fresh.eval('String(source.getVariable("k"))'), '');
        } finally {
          fresh.dispose();
        }
      } finally {
        engine.dispose();
      }
    });

    test('jsLib 执行后 source 仍可用（库脚本可能覆盖全局）', () {
      final engine = JsEngine();
      try {
        if (!quickJsAvailable(engine)) return;
        expect(engine.eval('typeof source'), 'object');
        // 模拟疑似抹掉全局的库脚本。
        engine.eval('source = null;');
        expect(engine.eval('typeof source'), 'object');
      } finally {
        engine.dispose();
      }
    });

    test('兜底 source shim 与主预置共用 __syopSeq（审计 §110.3.2）', () {
      final engine = JsEngine();
      try {
        if (!quickJsAvailable(engine)) return;
        engine.eval('source.put("a", "1");');
        engine.eval('source = null;');
        // 下一次 eval 开头自愈注入兜底 source shim。
        engine.eval('source.putVariable("k", "v"); source.put("b", "2");');
        final ns = engine.eval(
            'JSON.stringify(Object.keys(__javaVars || {})'
            '.filter(function(k){return k.indexOf("__syop_")===0;})'
            '.map(function(k){return JSON.parse(__javaVars[k]).n;}))');
        // 3 条 op 序号互不覆盖且递增（修复前 shim 从 1 起会覆盖首条）。
        expect(ns, '[1,2,3]');
      } finally {
        engine.dispose();
      }
    });

    test('ensureGlobals 在全局被抹掉后能立刻恢复（不经求值兜底）', () {
      final engine = JsEngine();
      try {
        if (!quickJsAvailable(engine)) return;
        engine.eval('source = null; java = null;');
        // 直接调用（不经过 eval 的自愈路径）。
        engine.ensureGlobals();
        expect(engine.eval('typeof source'), 'object');
        expect(engine.eval('typeof java'), 'object');
        // 幂等：再调一次不改变结果、不抛错。
        engine.ensureGlobals();
        expect(engine.eval('typeof source.getVariable'), 'function');
      } finally {
        engine.dispose();
      }
    });
  });
}
