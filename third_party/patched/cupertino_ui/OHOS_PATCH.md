# OHOS 适配补丁说明

- 来源：cupertino_ui-1.1.8（pub.flutter-io.cn 原样拷贝，与官方平台 lock 版本一致）
- 补丁：在每个 `case TargetPlatform.android:` 前插入空 case `case TargetPlatform.ohos:`（以及 switch 表达式 `||` 模式链中的同义插入），使鸿蒙分支沿用 Android（移动端）语义，同时满足枚举穷尽性检查。
- 生成命令（需让 `PUB_CACHE` 指向已下载 1.1.8 的缓存根目录，例如 `%LOCALAPPDATA%\Pub\Cache`）：

  ```powershell
  node tool/patch_target_platform_ohos.js cupertino_ui-1.1.8 third_party/patched/cupertino_ui
  ```

- 本次共处理 11 个 Dart 文件、插入 17 处；脚本会清空目标目录，重跑后需重新写回本说明。
