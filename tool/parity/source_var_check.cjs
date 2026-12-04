// 源变量「整段字符串为权威、键值表为兼容层」的语义断言（审计 PE201 拍板）。
// 期望口径：legado BaseSource 只存一段字符串；键读由它派生，键写回写到它。
const fs = require('fs');

new Function(fs.readFileSync('tool/parity/ctx_ext.js', 'utf8'))();

function fresh() {
  global.__shuyuanCtx = {
    sourceId: 's1',
    sourceVars: {},
    sourceMeta: {},
    temporaryVars: {},
    bookVars: {},
    bookInfo: {},
    cookies: {},
    loginInfo: {},
    loginHeader: {},
    cache: {},
    cacheBytes: {},
  };
  global.__javaVars = {};
  return global.source;
}

let fail = 0;
const cases = [];
function eq(name, got, want) {
  cases.push(name);
  if (String(got) !== String(want)) {
    fail++;
    console.log(`FAIL ${name} -> ${JSON.stringify(String(got))} (want ${JSON.stringify(String(want))})`);
  }
}
function json(v) {
  try {
    return JSON.stringify(JSON.parse(v));
  } catch (e) {
    return v;
  }
}

// 1. 整段 JSON 写 → 键读可见
let s = fresh();
s.putVariable('{"a":1,"b":"x"}');
eq('整段写后键读 a', s.getVariable('a'), '1');
eq('整段写后键读 b', s.getVariable('b'), 'x');
eq('整段读原样', s.getVariable(), '{"a":1,"b":"x"}');
eq('镜像同步 a', global.__shuyuanCtx.sourceVars.a, '1');

// 2. 键写 → 无参整段读可见（空串起一个 JSON）
s = fresh();
s.putVariable('x', '9');
eq('键写后无参读是 JSON', json(s.getVariable()), '{"x":"9"}');
eq('键写后键读', s.getVariable('x'), '9');

// 3. 键写合并进已有 JSON
s = fresh();
s.putVariable('{"a":1}');
s.putVariable('b', '2');
eq('键写合并', json(s.getVariable()), '{"a":1,"b":"2"}');

// 4. 删键同时从权威串移除（其余键的原值类型不改写）
s = fresh();
s.putVariable('{"a":1,"b":2}');
s.putVariable('a', null);
eq('删键后整段', json(s.getVariable()), '{"b":2}');
eq('删键后键读', s.getVariable('a'), '');

// 5. 纯文本整段：键读拿不到内容，键写不破坏整段
s = fresh();
s.putVariable('cookie=1; token=2');
eq('纯文本键读空', s.getVariable('token'), '');
eq('纯文本整段保留', s.getVariable(), 'cookie=1; token=2');
s.putVariable('k', 'v');
eq('纯文本下键写不改整段', s.getVariable(), 'cookie=1; token=2');
eq('纯文本下镜像可读', s.getVariable('k'), 'v');

// 6. 整段改为 JSON 时镜像按新键集合重建（旧键被删除）
s = fresh();
s.putVariable('{"a":1,"b":2}');
s.putVariable('{"a":9}');
eq('重建后 a', s.getVariable('a'), '9');
eq('重建后 b 消失', s.getVariable('b'), '');
eq('重建后整段', json(s.getVariable()), '{"a":9}');
eq('重建后镜像无 b', global.__shuyuanCtx.sourceVars.b === undefined, true);

// 7. 删除整段：镜像保留（与 legado 一致：键值属另一层，不随整段删除）
s = fresh();
s.putVariable('{"a":1}');
s.putVariable(null);
eq('删除整段', s.getVariable(), '');
eq('删除整段后镜像仍在', s.getVariable('a'), '1');

// 8. `__v:` 缓存命名空间不参与镜像重建
s = fresh();
global.__shuyuanCtx.sourceVars['__v:token'] = 'keep';
s.putVariable('{"a":1}');
eq('__v 命名空间保留', global.__shuyuanCtx.sourceVars['__v:token'], 'keep');

console.log(`cases=${cases.length} fail=${fail}`);
process.exit(fail ? 1 : 0);
