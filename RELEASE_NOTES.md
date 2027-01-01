# NexHub v4.0.0-beta.11

> 四合一媒体聚合客户端（动漫 / 漫画 / 小说 / 影视）—— 源即插件 · 共创社区。

这是 NexHub 的四合一媒体聚合客户端（动漫 / 漫画 / 小说 / 影视）。NexHub **不内置任何内容源**，所有内容都来自你自行导入的「源」。

> 🎊 **新年快乐 2027**。一年到头，谢谢你们还在用、还在挑毛病——新的一年继续把 NexHub 做好用一点。
>
> ⚠️ **这是 4.0.0 的第十一个测试版（2027 年第一版）**：相对 v4.0.0-beta.10 共 68 个提交——界面整体升级 Material 3 Expressive（自定义主页小组件、悬浮底栏、分段与弹簧动效）、界面外壳样式（实色 / 毛玻璃 / 液态玻璃）与背景样式（纯色 / 流动 / 自定义背景图）、翻译管线大升级、播放器横竖屏与横屏弹层优化、桌面端自定义快捷键、源管理列表性能修复、源公告与一批界面问题修复。**基础功能完整、可安全升级**。
>
> - **数据兼容**：经代码核查，**无破坏性数据变更**——书架、收藏、进度、书签、历史、分组、设置直接沿用（旧存档自动迁移到新默认）；旧源 JSON 无需修改、无需重新导入；沿用同一签名密钥可直接覆盖安装。
> - **平台产物**：Android / Windows / Linux / macOS / iOS / 鸿蒙 HAP 统一发布在同一个预发布 Release；鸿蒙 HAP 不带签名，需自行签名后侧载。
> - **建议**：这是 beta，界面观感与动效改动较大，若遇显示异常请附应用内「运行日志」与机型 / 系统版本反馈。

## ✨ 核心特性

- **四合一聚合**：动漫、漫画、小说、影视在一个应用里统一管理、浏览、搜索、阅读与观看。
- **源即插件 · 共创模式**：解析能力完全由可导入的源 JSON 驱动，应用只提供「引擎」，不写死任何站点。
- **多引擎解析**：声明式（XPath / JSONPath / CSS）+ 脚本式（内置 JS 沙箱）自动调度。
- **首页多板块与动态筛选**：标签 / 分类「所见即所得」，自动按源结构生成。
- **本地内容导入**（v1.1.0 起）：小说支持 TXT / EPUB，漫画支持 PDF / CBR / RAR / 7Z / ZIP / CBZ 等归档与整文件夹导入（Android 支持 SAF 文件夹）；书架一键导入，离线也能看。
- **漫画阅读器**：双页 / 单页、翻页手势、缩放与滤镜、阅读进度持久化，并针对常见痛点做过专项修复。
- **小说阅读器**：字体、字号、行距、边距、主题、亮度等样式自定义，设置即时生效并持久化。
- **影视播放器**：基于 media_kit（libmpv）单一内核，配合 canvas_danmaku 弹幕渲染。
- **Bangumi 同步**（v0.4.0 新增）：收藏状态、已看集数 / 阅读进度、评分与短评同步到 Bangumi，支持 OAuth 授权登录。
- **网络配置**（v0.4.0 新增）：全局与源级的代理 / DNS（DoH、DoT）/ Hosts 配置，应对连不上与解析污染。
- **收藏分组与评论**（v0.4.0 新增）：多分组标签式管理、本地评分短评；详情页源站评论与 Bangumi 吐槽。
- **桌面卡片**（v3.4.0 新增）：Android 小组件与鸿蒙服务卡片，继续观看 / 追更 / 下载 / 统计 / 热力图 / 大数字 / 分模块 / 连续打卡 8 类，显示真实进度与当月打卡，深浅色跟随系统。
- **宽屏双栏**（v3.5.0 新增）：宽窗口下一屏同看列表与详情，宽度可拖拽、可开关；鸿蒙平板原生全屏，漫画支持宽屏自动双页。
- **小说连排与朗读**（v3.6.0 新增）：滚动章末无缝接续下一章、朗读位置单独记忆、章末续读默认开启；播放器支持跟随视频自动横竖屏与竖屏页。
- **书源兼容层**（v4.0.0-beta.1 新增）：Legado 风格书源导入保真、`java.*` 规则桥与加密/字体/网络能力、动态规则重放、发现页选项栏与多类型分发。
- **RSS 订阅**（v4.0.0-beta.* 增强）：后台定时检测（安卓系统任务 / 鸿蒙延迟任务）、通知按文章拆分并可点击直达、文章左右/上下滑动切篇、逐页翻页、长标题循环滚动、RSSHub 路由订阅与换实例迁移；自动抓全文并即时回显。
- **本地自动备份**（v4.0.0-beta.9 新增）：按间隔备份全部数据到应用目录，只留最近若干份、失败自动重试；可从本地备份列表恢复。
- **下载管理 / 历史与更新追踪 / Material 3 动态配色 / 多语言 / 跨平台**。

## 📌 通用升级说明

除各版本「特别说明」外，**所有版本均无破坏性数据变更**：收藏 / 进度 / 书签 / 历史 / 分组 / 评分 / 短评可直接沿用，旧源 JSON 无需修改、无需重新导入。

**签名密钥**：自 v0.3.0 起使用同一固定签名密钥（经 CI Secret 注入，不入库），可直接覆盖安装；更早的随机签名旧包需先卸载一次再装。v0.2.12 曾引入固定签名，v0.3.1 起改为 CI 注入（密钥本体一致）。

## 📝 更新日志（倒序 · 最新在前）

### 📝 更新日志（v4.0.0-beta.10 → v4.0.0-beta.11）

> 🧪 **预发布测试版**。68 个提交，2027 年第一版。界面全面升级 Material 3 Expressive，新增外壳样式与背景样式、悬浮底栏、可自定义主页小组件，翻译管线升级，播放器横竖屏与横屏弹层优化，桌面端自定义快捷键，源管理列表性能修复。无破坏性数据变更，旧设置自动迁移。

**界面 · Material 3 Expressive**
- `6d633200` / `77b4da2b` / `d7d71ef4` / `e1e528bd` / `9b75f5ec`：新增 Expressive 形状与间距令牌、主题解析器与场景作用域（`NexM3E` / `NexExpressiveTheme` / `NexSurfaceScope`，Focus 场景保持回退样式）；共享组件（药丸筛选芯片 `AppFilterChip`、流动氛围背景、导航 / 标签 / 卡片 / 列表 / 弹层 / 状态页 / 输入）按场景切换 Expressive 造型；设置分段折叠、弹簧动效参数与分段卡片统一，设置过渡与弹层单调化。
- `4b720c53` / `5237e64f` / `d5f35d08`：新增外壳档位（实色 / 毛玻璃 / 液态玻璃）与主界面背景偏好（背景图、压暗、模糊、取色参数及兼容迁移）；`AppChrome` / `AppTopBar` 统一解析外壳玻璃层（按档位、场景边界、平台能力与低性能回退），`AppGlassBar` 接入；自定义背景图图层与取色。
- `e47f0803` / `5366d750` / `66206958` / `e44e5e20` / `74e6238c` / `bf8fd01b` / `73f9ea8c` / `c3481dd1` / `a7ca7797` / `07e4edc6`：设置页与子页、主页与浏览入口（Expressive Hero 与入口卡片，移除静态渐变）、阅读器与播放页、RSS / 媒体服务器 / 引导页全面换装；设置主页接入页面过渡与搜索弹层；共享组件格式化整理。
- `64fd60f8` / `a43726f1` / `39069ef2`：补 M3E 场景、外观与设置分段 / 弹簧过渡回归测试；合并界面迭代分支到主分支。

**外观 · 玻璃与背景**
- `b1104808` / `b265aada` / `349c75f8` / `135dfdfd`：背景样式三选一（纯色跟随莫奈取色 / 流动主题色光晕 / 自定义背景图），背景图相关项仅在对应模式显示，旧数据兼容迁移；背景图取色优先于系统莫奈；设置页等推入页面正常显示背景图；中英文案与多语言生成。
- `077b317e` / `724d14e0` / `873b795e` / `146338c8` / `3e5658e9` / `0d810b81` / `e7b8f282`：主页顶栏接入玻璃模糊与 M3E；顶栏常显毛玻璃开关、独立不透明度（默认 0.55）与独立模糊强度（0–40），透传参数补齐；重写外观玻璃说明，顶栏设置自动启用毛玻璃；顶栏玻璃在设置页 / 主页 / 普通页面统一可见；去掉装饰色雾改真实 `BackdropFilter`；`pageInset` 自动叠加顶栏高度修复设置页首项被压住，新增 `contentPageInset`。
- `798d18b7`：悬浮底栏开关（`floatingBottomNav`，默认关闭）与滚动收起 / 弹簧弹出动效。
- `5687dd8d`：主页改可自定义小组件（最近阅读 / 总览 / 活跃 / 平均节奏 / 趋势 / 工具栏，可开关与拖动排序），统计三模块叠加，工具栏重设计。
- `6c2fa294` / `910a419e` / `7aff87be`：主页、详情、源管理、在线浏览页签样式恢复并与顶栏毛玻璃统一。
- `782961f3` / `dbd84fa0`：云同步设置页补提供栏导入；全局 RSS 订阅页顶部多余空白修复。

**搜索 · 列表 · 详情 · 设置细节**
- `18450771` / `0850337d` / `966b85ec` / `01b8aacf`：搜索页源选择改分类旁下拉弹层、分类行横向滚动并与下拉一起移动；源选择 / 分类 / 失败原因条随滚动收起显现（向下收起、向上显现，320ms 缓动，新搜索与清空强制显示）；新增「搜索条件显示」设置（跟随滑动 / 自动隐显）。
- `720ecae7` / `08af2dc2` / `9b3db2db` / `b873db31`：列表页移除限宽撑满视口；搜索框与并排按钮尺寸统一、搜索框改纯填充药丸；封面统一尺寸并按行最高标题行数占位。
- `38075e6d`：详情页元信息与标签组前展示类别并对齐胶囊。
- `6c106226`：主页统计卡补左右边距，修复手机端贴边。
- `adc3ad31` / `b58aebfb`：自动连播倒计时改左下紧凑胶囊（等宽数字 + 淡入滑入）；条件设置展开保留在控制分段内，弹簧折叠不再挤动后续行；对齐连播计时文案与展开顺序。
- `f54d1ad2`：章节列表滑动改 M3E 弹簧回弹并固定动作按钮尺寸。

**视频播放器**
- `0cad2188` / `70b4f26d` / `e12a0b70`：跟随视频自动横竖屏修复——`PlayerSettings` 存档升 schema v2 / v3，旧 `landscape` 与缺省回退的 `auto` 迁移为跟随视频（之后主动选择以 v3 写回保留）；尺寸获取增订 `videoParams`（同分辨率切集不重发、`dw/dh` 回落 `w/h`、旋转修正）与 mpv `queryVideoSize` 轮询兜底；等首帧渲染 / 起播且有尺寸再判定方向（首帧等待 12s 兜底）；鸿蒙改下发单个 `landscapeLeft` 并先发过渡策略，平台通道调用加超时；全屏切换并行下发并超时兜底；未拿到尺寸前优先横屏、进入即锁横屏、竖屏视频到手再转；新增 `[播放方向]` 诊断日志；测试补 `platformOrientations` 与 v2 / v3 迁移用例。
- `cc23782d` / `bfa8def6`：横屏弹层统一从右侧滑出；倍速改控制栏上方竖向直选并带展开动画；字幕 / 弹幕面板标题随内容滚动；选集改 M3E 列表、线路横向标签切换；缓冲加载动画与中央播放按钮同心，网速文字绝对定位不再推挤圆心。

**阅读器 · 快捷键**
- `e9e546a4`：小说 / 漫画阅读器设置面板与播放器竖屏底部弹窗统一使用 M3E 短横条（`NexSheetHeightDragHandle` / `NexSheetDragHandle` 抽入 `nex_surface_scope.dart`），上下拖动调高度并按界面分别记忆。
- `cb156418`：自定义快捷键——`shortcut_settings.dart`（动作 / 键位模型、默认键位、`shortcut_settings_v1` 持久化、同页冲突检测、单条 / 全部恢复默认）；播放器 7 项、漫画 10 项改可配置，小说阅读器新增键盘快捷键（翻页 / 切章 / 显隐菜单）；设置 → 播放与阅读新增「快捷键」入口（仅桌面端）并接入设置搜索。

**翻译管线**
- `57c42439` / `7c69d55c`：翻译 / 润色 / 审校提示词前缀缓存排布（恒定 system + 按全书→章节→批次稳定度排布的 user，术语表 ≤80 条保序、新别名末尾追加）；新增 `token_budget.dart`、`ruby_text_helper.dart`（滚动上下文 512 token 裁剪、分块双上限、纯符号段直通、日文 ruby 注音提示与回写清理）；全书预扫描拆 `bookOverview` / `chapterDigest` / `styleGuide`，术语补 reading / gender / type 并过滤临时词与误判；精译草稿去重、邻段重复拦截、审校完成回执 + 自适应二分恢复 + 修订引号护栏、本地审查词边界匹配、章节标题专用翻译、ISO 639 保留、`LlmJson` 修复分级与 retry-after-ms / 409 / truncated 支持；修复 `AiEndpointRouter` 熔断后同次调用仍多打一次，以及导出译文附录固定按 zh 查缓存导致中文译文漏出。

**源管理与源公告**
- `401d2555` / `0dd091f4`：源管理列表卡顿修复——`SourceRepository` 新增 `structureVersion` 与按源 `rowStateOf`，页面不再整库 watch，行按源精确订阅并以缓存实例短路；分组视图按滑块拆段懒建，新增 `SliverCardSlab` 低配连续圆角卡底；100 源实测：切开关帧 221→6.5ms、进页构建行数 100→11、进页增量 762→134ms；低配分组卡底色块内缩恢复左右边界。
- `9c2c1528` / `6cf37b86`：源公告「以后再不显示」重启后仍弹出修复（等集合从磁盘加载后再判定，多个调用共享同一 Future；选择先落盘再关弹窗）；developer-guide / features / 差异对照中英同步弹窗口径（进入 / 切换源弹窗、同会话只弹一次、取消仅本次关闭、以后再不显示按源 id@updatedAt 持久跳过、改 updatedAt / 标题重弹）。

**构建与依赖**
- `4aacd761`：鸿蒙补丁包同步 material_ui 1.14.0 / cupertino_ui 1.1.8，官方 analyze 排除 `third_party` fork 包。
- `73bf1a7c`：新增 pdfx / media_kit 的 Windows CMake 补丁、`tool/apply_windows_deps_patch.ps1` 与可离线复用的 mpv / ANGLE 归档。
- `bb86b510`：还原界面迭代中误提交到共享代码的鸿蒙专属画中画参数（恢复官方 `ImmediatePiP` 调用），官方依赖集构建复通；鸿蒙构建仍由 `tool/ohos/ohos_src.patch` 在构建前替换。

### 📝 更新日志（v4.0.0-beta.9 → v4.0.0-beta.10）

> 🧪 **预发布测试版**。39 个提交，**书源兼容分支本版已合并进主分支**。主线是书源解析兼容面的继续收口与性能修复（目录解析卡顿、JSON 正文图源图片加载），小说与漫画阅读器新增跟随系统亮度，仓库新增与 Legado 的差异对照文档。无破坏性数据变更。

**阅读器**
- `0ff7b7b4`：小说与漫画阅读器支持「跟随系统亮度」——阅读器内嵌设置与全局阅读设置均新增开关（`readerBrightnessFollowSystem` / `novelBrightnessFollowSystem` / `comicReaderBrightnessFollowSystem`，默认关闭）；开启后忽略阅读器独立亮度、直接使用系统屏幕亮度（含自动亮度），桌面端亮度兼容层补回落。

**目录、详情与正文**
- `2de271f3`：补 jsoup `parentNode()` 别名与沙箱 DOM 同名方法；超长页面改用局部根保留父链（至少 5 级、可扩到 8 级，局部根上限 2MB）；元素 DOM 根按 id 缓存、子节点文本 / HTML 懒计算；目录逐章解析每 8 章或单片超一帧时等界面绘制一帧再继续（`chapterYieldEvery` 默认与旧值迁移均改 8，16ms 时间预算 + 取消探针）。
- `a2138f66`：同源同书详情抓取冷启动单飞——飞行中复用同一 Future，detail 命中缓存或 in-flight 直接返回，不再排队等目录补抓后重抓。
- `102edad1`：JS `book` 绑定补 `useReplaceRule` 属性与 `setUseReplaceRule/getUseReplaceRule`；`absoluteUrl` 还原 JSON 转义斜杠 `\/` 并折叠 scheme 后多余斜杠，修复 JSON 正文图源图片无 host。
- `6b04ca09`：QuickJS 预置脚本提供单例 `java.lang.System.getProperties` 与同步互斥的 `Properties.compute`。

**选择器与规则求值**
- `53ff1058` / `79a8952e` / `d71b86fb` / `f3ec4e28` / `fe3b1737` / `3b4bb231` / `8830b033` / `b9966dde` / `31ca2912`：CSS `:has()` 多段相对链、逗号分组按文档序去重、`data()` 收注释、属性选择器口径、`:empty`、Java 正则；XPath 并集去重与文档序、`text()` 只取直系文本、位置谓词与相对路径谓词、引号内字面量保护；JSoup DOM shim 实体 / 注释 / rawtext；正文跨行插图、卷章空正文、插图选项空白与 `rawParam` 回填、渲染回灌分页跟随 `nextContentUrl`；根级 text 取 `<html>` 整树、简介首部按 Java `trimStart` 裁剪；WebView 分支缓存守卫、页面预置 31 个宿主回取方法与 `source.login()`、分层 `cache`（内存层 / 持久层）与持久 cache 补种进同步脚本上下文、文件运算显式字符集与 `UnsupportedEncodingException`、虚拟文件表跨回取等规则求值细节。
- `6b2cacb7` / `f571f228` / `a57fabf1` / `1a76f5be` / `2562eab0`：JSONPath 缺失哨兵比较与空结果续扫、`replaceRegex` 整串 `@js:` 跨行；JS 求值保留字符串 `"null"` / `"undefined"`；裸正则整章替换保留逐行锚点；正文图片选项随标签进入 `replaceRegex` 并按出现顺序回填、`URLEncoder/URLDecoder` 真实字符集与 `%` 截断语义、`TextUtils.equals` null 语义、URL method 值不 trim、阶段缓存键纳入请求形态；并发率字符串按 `toIntOrNull` 严格解析。
- `7a4271d4` / `ce1fa7a3` / `90b5f6b5` / `b20a39b7`：规则桥按脚本调用顺序回放 `java.put`、推测轮写入回滚宿主、嵌套 `_evalJs` 变量隔离；交互桥重试拆键并按脚本顺序结算；`sleep` 等待随桥 op 透传并在调用点落地、同参 WebView 调用拆键。
- `27fe65a6` / `000ce641` / `3d9fde0c`：XPath 末步降级谓词按父节点分组与 `last()±N`、JSoup 逗号分组文档序、登录信息按 `loginUi` 默认值惰性自举 / 行动作重建表单 / `upLoginData(null)` 重置 / 标题脚本绑定已保存登录值；重试与 401 / 412 异常逐跳落库 Cookie 并按最终地址归属、每次重试重建 Cookie 头；发现筛选标题按原文键、回灌详情缓存与 `exploreUrl` JSON 判定、action `infoMap` 回写与空脚本缓存修复。

**网络、Cookie 与请求头**
- `ea1d2244` / `7ad4a92c` / `8b5668f9` / `54521026` / `2cd6befe` / `466eeb9f`：URL 选项严格类型与 Gson 数值口径、Cookie 整域语义、WebView 预取 POST 的 Content-Type 与渲染请求头快照、`setCookie` 全域覆盖、`cookie.clear` 作用域、`putBigVariable` 清同名小变量；缺省 UA 实时解析、headers 嵌套值 Java 文本化；`resolveRequestHeaders` 补默认 UA / Accept / Accept-Language；空 UA 保留、空登录头可覆盖、空 Content-Type 视为未声明；图片头快路径按 `paramPattern` 判 URL 选项；XML Content-Type 整串匹配；响应 gb18030 四字节解码与 `data:` URL 容错解码。

**登录、发现与导入**
- `7b17e44d` / `8dfdb249` / `a9030c85` / `15e3f9bc` / `bd1ee7af` / `c4ffbfa6`：发现页 `exploreKinds` 对齐（无 `::` 段落仅标题、`infoMap` 写空抛错、`exploreUrl` 非对象整条失败、清理泄漏的全局变量）、`viewName` 空 / 异常回退与空标题 kind 保留、探索选项栏缓存迁移门闩 / clear 与保存串行 / `viewName` 副作用回写；`sourceUrls` 订阅包装导入（含 `#requestWithoutUA`，源库页导入与可用性探测同走异步导入）、多源 XML 全量导入、NDJSON 逐行容错、书源库按清单顺序合并并发结果；`ruleBookInfo` 为 JSON 字符串时先解码再合并 `tocUrl`；`bodyJs` 里 `java.initUrl()` 重算 URL 并重放；`reGetBook` 严格匹配书名与作者；重定向上限与源导入提示。

**文档**
- `4d8a4d3a`：新增 `docs/NEXHUB_VS_LEGADO.md`（与 Legado 的功能差异对照，用户版 + 开发者版 + 更好的部分 + 各有取舍），`.gitignore` 白名单放行、README 文档导航加入口。

### 📝 更新日志（v4.0.0-beta.8 → v4.0.0-beta.9）

> 🧪 **预发布测试版**。25 个提交，仍来自 `feature/legado-booksource-compat` 分支。书源解析兼容面的大批对齐为本版主线，辅以备份、RSS 与阅读体验。无破坏性数据变更；RSS / 播放设置迁独立文件存储并自动迁移。

**备份与同步**
- `c1fbcde1`：云同步页「备份内容」收成一张卡（数据分类 + 划线/小说导出勾选 + 状态摘要），删独立上传开关与状态卡；划线笔记开关落盘 `syncHighlights`（默认开）。新增 `LocalAutoBackupService`（间隔备份到应用支持目录、临时文件改名、只留最近 N 份、失败 5 分钟重试），调度挂 `AutoSyncScheduler`（启动 20s 补做一次 + 每分钟 tick）；导入/导出页新增自动备份设置组与恢复列表。修自动同步不触发：从未上传过时按立即到点处理、失败 5 分钟重试、开关/频率变更即刻检查。新增 3 个测试文件、57 项全过。

**RSS 订阅**
- `afe55309`：自动抓全文从「跳转后抓一次不回显」改为「新文章检测后补抓并即时显示」——检测判定为新条目且开关开着时挂待抓标记（落盘），主 isolate 每轮检测收尾补抓，后台 isolate 只标记不抓；每篇只自动抓一次。阅读页新增 `autoFetchFullText`（本地无正文时自己抓、抓到即替换显示，顶部细进度条最多 15s），订阅详情页/搜索/通知直达三入口接入；订阅详情页监听检测自动跟上列表。修 `RssManager.fetchFeed` 校验值被旧快照冲回、304 且缓存空时一直 304 列表空的问题。无人值守补抓前过 `isSafeRequestUrl`（只放行 http/https，拒绝本机/内网/保留地址）。RSS 相关 116 例全过。
- `0d794773`：RSS 订阅/分组、文章缓存与已读、按剧集播放器设置与线路记忆改用 `FilePrefsBackend`（独立 JSON + 原子写 + 备份回退），与收藏/下载/历史同方案；新增 `legacy_prefs_migration` 首次读取自动搬迁旧偏好。备份分类补 `episode_player_settings_v1` / `episode_line_selection_v1`（随「进度」迁移）。

**小说阅读**
- `a29103c1`：首行缩进改由阅读设置控制（默认开，每段两个全角空格），阅读器内嵌与全局阅读设置均可调；缩进从解析层移到渲染层，本地导入（TXT/EPUB/PDF）与在线书源共用开关；TTS 与译文对照剥离段首空格；修繁简转换后章节标题块丢标题标志。

**书源兼容与解析（主线）**
- `7d28586b`：镜像切换后多处入口改走激活镜像——播放页/下载嗅探地址、`BuiltinResolver` 缺省基址、打开源站网站、阅读器应用内浏览器、登录 WebView UA/Cookie host、验证页源反查、网络收藏地址与 Referer、采集 API 详情、Bearer 令牌 Cookie 查找回退；新增契约测试。
- `c20d3ff4` / `cb59cf03`：列表条目保留全量 `latestChapterTitle`（整页回退截 200），列表规则 `@put` 贯通条目与回退；`loginCheckJs`、源 header `@js:`、发现脚本的 `java.put/get` 按基准落对应变量；`preUpdateJs` 不映射 `fromBookInfo`；并发目录按输入顺序释放 `onBatch`；取图/解码同步上下文补齐持久源变量（`ShuyuanVariableStore.peek`）。
- `07c44b7a` / `13730087`：变量合并以书对象新值为准、详情暂存变量请求前注入不覆盖；重定向中间跳 `Set-Cookie` 按跳落库、Cookie 合并移到并发闸门后；仅透明模式补 `Accept-Encoding` 并解压；HEAD 保留原始 query；源 header `proxy` 提取、`Content-Type` 参与 POST 判定；正文装配用绝对章节地址；选项串截断吞多余空白；`jsLib` 同名全局还原；AES 先解码密文再校验 IV；重定向基址守卫、JSONPath 内嵌占位回调、过滤器存在性判定。
- `5b348571` / `62d7aefc`：WebFile 文件名按百分号解码后取末段、`filename*` 用统一字符集注册表（Big5/Shift_JIS/EUC-KR/GB18030）、先剥 URL 选项串；抽出共享 `ShuyuanCharset.detectEncoding`，文件文本无 charset 时识别 Big5/GBK。
- `15123c7d` / `2dc9ce6a` / `2c251484` / `db0b6a77` / `f24cff1d` / `5e9a9d32`：WebJS 页面别名与加密串解码对齐、字节转文本非法 UTF-8 写 U+FFFD、JS 宿主操作序号统一、`@webjs` 预算收紧 10s、DOM abs 保留 base 路径；Jsoup.connect 表单头/GET 编码/data 空值校验；相对 `?query`/`#frag` 绝对化、GET query 按 UTF-16 码元编码、JSONPath 文本紧凑化、标题空白不覆盖；formatJs 的 gInt 跨章累计、XPath getString 多段按字符串判空。
- `6476cc92` / `c311b086` / `8a9bd402` / `c58be779` / `7e3116a7` / `7d3b1b29` / `94526894` / `71a700fb`：JSONPath 过滤器分组/路径比较/集合/正则、反向切片、空值判定、操作符扫描；Jsoup 快捷方法与 gzip 多成员解压；Gson 返回对象补 Map 方法面；Cipher 的 IV 生成与 init 校验；org.json 空值哨兵与 hutool 解码返回类型；字符串字节构造与数组复制口径；Java 值语义、Cookie 域隔离（host+path+name）与交互结算逐键处理。

### 📝 更新日志（v4.0.0-beta.7 → v4.0.0-beta.8）

> 🧪 **预发布测试版**。24 个提交，仍来自 `feature/legado-booksource-compat` 分支。主线是 RSS 订阅的后台化与阅读交互，辅以书源兼容与解析加固。无破坏性数据变更。

**RSS 订阅 · 后台定时检测（安卓 / 鸿蒙）**
- `ba927c85`：此前 RSS 更新检测只有应用内前台定时器，进程冻结 / 杀掉即停，系统级后台检测从未落地。本次为两端补上系统定时唤醒（安卓 WorkManager 周期任务最短 15 分钟、UPDATE 策略；鸿蒙 workScheduler 延迟任务，repeatCycleTime 最短 2 小时、受系统每日配额），并把通知从「N 条新内容」改为列出具体文章、点击可跳转。新增 `rss_last_check_v1` 记录；后台调度仅在「更新检测 + 系统通知」都开启且有订阅时登记。修复 `RssArticleStore` 未加载即落盘会用空壳覆盖整份状态的问题（所有写方法先 `await init()`）。新增 21 项测试。
- `27e94203`：修后台检测在 Dart 通道就绪前下发导致静默失败——原生无界面引擎拉起后立即 `runCheck`，handler 未注册时 `notImplemented` 被当成结果，进程回收后的检测永远拿不到结果。改为未就绪每 250ms 重试、最多 45s；安卓主 isolate 等待上限 6 分钟收到 2 分钟并加无界面兜底，鸿蒙上限压进系统单次执行时长内；记住上次请求间隔，设置未变且仍在调度时不重复登记（避免把系统下次执行一直后推）；补 `OhosInitializationSettings` 与通知授权、服务提醒槽位。

**RSS 订阅 · 通知按文章拆分**
- `7feccabe`：一条通知对应一篇文章（标题=文章、正文=订阅名），点击直达文章详情；通知 ID 由 `feedId + 条目稳定键` 逐字节算出并压到 1..99999——不用 `String.hashCode`（前后台两个 isolate 运行时哈希不一致会冒重复通知）。隐私模式合并为一条中性通知，单轮 >10 篇折叠「另有 N 条」。新路由 `rss-item:<feedId>|<url>` 三级回退（缓存列表 → 文章记录 → 订阅列表），原生两端 `requestCode` 按通知 id 区分（否则点任意一条都跳最后一篇）。

**RSS 文章阅读交互**
- `8bab5cdd`：删底部「上一篇 / 下一篇」栏改滑动切换，`navAxis` 持久化（0=左右 / 1=上下），按列表下标定位；顶栏重排（阅读全文入 AppBar，解析/分享/复制链接收进更多操作），长标题往返滚动；头部随列表滚动；新增文章阅读设置页。
- `2196fce0`：切篇加滑入转场（方向相关、260ms 缓出），标题改循环滚动，阅读设置入口移到「设置 → 播放与阅读」模块列表（不再塞进漫画/小说阅读器设置页）。
- `592ddc57`：文章页改 `PageView.builder` 逐页翻页，横向相邻页同屏并预建邻页，纵向越界拖动触发切页；每页 `ColoredBox` 铺底 + `PageStorageKey` 独立滚动位置；进入即标已读、翻页两篇都标。
- `2abc3fde` / `dee2763e` / `13ad2b6c` / `dcd0af41`：修复标题消失与布局断言（弃 `OverflowBox + Transform` 回退 `SingleChildScrollView`）、切篇沿用旧偏移（加按 URL 的 key、`keepScrollOffset:false`）、跟手在 layout 阶段改状态触发断言（挪到 postFrame）、首屏加载标题抖动（静置 2.5s 再滚）；RSSHub 换实例时把旧实例订阅整体迁移并清 etag/lastModified；更多操作菜单项改 `Row` 避免 ListTile 松散约束报错。
- `e0068ed3` / `399a1b0f`：修订阅列表用 `widget.feed` 快照导致自动抓全文勾选改不了（改 State 内可变副本）；RSSHub 非 http(s) 地址取 `Uri.origin` 崩溃导致订阅列表整页报错（按 siteUrl→url 依次取、跳过非 http）；阅读设置搬进设置页共享面板；列表顶栏收敛。
- `69ffd5fe`：订阅标题兜底（空或等于地址时取末段），`discoverAndUpdate` 解析标题为空时保留原标题。

**书源兼容与解析加固**
- `da86df3c`：书源声明 SOCKS4/4a/5 代理时真正经代理建连（账号密码、域名远端解析），失败不回落直连；`@webjs` 规则可同步调用 `java.ajax`/`get`/`post`（prompt 桥）；字体反爬字形键改轮廓坐标串。连带修全局网络设置与源「网络覆盖」的 SOCKS5（拨号器挪到 `core/network/runtime`，`NetworkClientBuilder` 改写 SOCKS 决策为 DIRECT）。新增 31 项测试。
- `6c62f3d6`：渲染 / 静默直连 / 可见验证页 / 视频嗅探链路补齐源请求头聚合（防盗链 → 站点 → 路由），脚本源渲染头为「源聚合头 + 脚本声明头」，修「列表能进、播放页空白」。
- `dcbeb26a`：文件 / 归档运算登记重放序号进入分段结算；图片点击脚本按序结算全部待办；片段解析按 jsoup 语义；无头渲染崩溃后不回传半截 DOM；验签块解填充校验、数组越界按 Java 口径抛异常。
- `8fde4a0d`：发现请求把模块参数同时以键值 + JSON 整串写入临时层（`source.getVariable()` 可直接 `JSON.parse` 本次参数，退出即恢复、不写回持久层）；「检测可用性」接入 `ruleSearch.checkKeyWord`。
- `e4d66895`：XPath 谓词无法求值时不再剥离全部谓词重查（会把条件表达式退化成全量命中），谓词白名单移除 `ends-with`，新增自检脚本与边界单测。
- `cae71510` / `508991dc`：Cookie 归一（全量枚举只收目标 host 或祖先域）、Base64 编解码器对齐 Java 语义、`SimpleDateFormat` 字段宽度与 EC 显式曲线参数（`SpecifiedECDomain`，拒绝隐式曲线与特征 2 域）。
- `540704c9`：安全存储降级不再永久生效——失败后置回未探测状态、下次读写重试，成功即回加密路径并清明文副本，降级告警每进程一条。

**社区文档**
- `0d35ff3d` / `cb149864`：新增行为准则、贡献指南与安全策略（含英文版与 README 导航），修正贡献指南措辞与路径表述；安全渠道为 GitHub 私密漏洞报告。

### 📝 更新日志（v4.0.0-beta.6 → v4.0.0-beta.7）

> 🧪 **预发布测试版**。63 个提交，仍是 `feature/legado-booksource-compat` 分支；稳定性、取消语义、本地内容与备份为主。无破坏性数据变更；源状态/发现缓存改分键存储，首次读取自动迁移。

- **发现页**：`<useweb>` 整页 HTML 布局支持；唯一分类错误提升为真实错误态；错误文案自带诊断；分类缓存损坏自愈；命中缓存补日志；全链路轨迹日志。
- **预置脚本**：求值前复查并补注入 `source` / `java`，修复首次求值或重启后「source 未定义」导致整页空白；页面桥先落桩再升级；`b1a3067d` 锁定首次求值即注入。
- **目录 / 搜索取消**：`ShuyuanLoadCancel` 以（源, 书）代际号取消（非布尔标记，重开不被上次误伤）；`WebBook.getChapterList(cancelKey:)` 串行/并发两处停止点；详情页 dispose 即取消；分页按阶段预算停止并保留已解析页；目录截断经 `onTruncated` 显示提示条；搜索用 `cancelProbe` + `vars['__cancelToken']`，换词/退出即取消在飞请求。
- **下载**：暂停中断在飞请求、进度不回写、继续续传；`AnalyzeUrl.downloadToFile` 用 `dio.download` 流式写 `.part` + 原子改名 + 失败清理；`webFileDownload` 有 `savePath` 走流式；归档同样先 `.part` 再解压删除。
- **本地内容**：`NovelArchiveEntry` 归档身份（归档路径 + 归档内相对路径 + 显示名）；`LocalContentEntry` 增 `archivePath/archiveEntryPath/fromArchive` 与 `sizeBytes/modifiedAt`；同路径重导入刷新记录；`classifyLocalFile` 统一判型（名 → 路径 → MIME）；`RemoteBookUpdater` 支持从来源刷新（归档按条目路径替换）；归档解压目录按内容版本命名、失败整目录回滚、清理保留已登记条目。
- **备份**：`backup_archive` 支持 ZIP 魔数识别与云端结构转换（`isZipBytes` / `bundleFromArchive` / `decodeBackupBytes`）；`file_prefs` 段纳入收藏/历史/下载任务；云 ZIP 增 `file_prefs.json` 与 `prefs_by_category.json`；`syncNow` 改整包快照；`previewConflicts` 覆盖文件型偏好；恢复后 `refreshAfterBackupRestore` 刷新 Source/RSS/Favorites/History/Download 内存；默认六类覆盖全部 32 个 box。
- **选择器**：jsoup 补 `:containsData` / `:containsWholeOwnText` / `:matchesWholeText` / `:matchesWholeOwnText`；`[^prefix]`、`[attr~=正则]`、`pre/plaintext/textarea` 保留空白；`:contains` 搜索词折叠空白（含 NBSP、去零宽）；`:header` / `:first` / `:last` / `@abs:` 两路径统一；解析失败选择器改为恒不命中。
- **页码判定**：`supportsPageSelectionRuleUrl` 抽到 `core/utils/page_selection_rule.dart`；`_maskRuleJs` 增补正则字面量掩码（区分除号），修复 `/page/` 误判。
- **正则方言**：中途 `i` / `s` / `m` / `d` 标志展开；`\Q..\E` 与占有量词顺序、字符类首 `]`、`\uXXXX` 跳过。
- **请求与超时**：`httpCallBudget`（90s）跨重试总截止 + 每次调用 `CancelToken`/`Timer`；转发代理 flush 上界 15s；超时不再重发 POST；`sendTimeout` 与取消句柄。
- **源状态分键**：`source_prefs_shard.dart` 把变量 / 发现选项 / 发现缓存 / Cookie / 页面缓存改「一源一键」（`..._v2`），`migrateLegacy` 一次性拆分，旧键仅作迁移常量。
- **其它规则项**：`__webview` 与批量 `__fetchUrls` 明确互斥；meta 缺 `__processor` 立即收口、预取命中验证墙 rethrow；内置源视频缓存请求头重算、`resolveFromHtml(pageUrl:)` 回灌补 `detailUrl`；无书回调绑定 null；书源导入即合并 `customOrder`。
- **文档**：developer-guide 中英补「书源规则选择器能力速查」；平台支持与 ECH 说明按实际产物修正（Android/鸿蒙/Windows 带 ECH 原生库，macOS/Linux 无随包产物，iOS 回落直连）。
- **测试**：对拍 70 条选择器 + 23 条 JS 语义 + 20 条源变量 + 27 条页码判定；新增备份 ZIP、归档身份、分键存储、目录取消等单测；官方依赖集 `dart analyze lib` 0 error。

### 📝 更新日志（v4.0.0-beta.5 → v4.0.0-beta.6）

> 🧪 **预发布测试版**。60 个提交，仍是 `feature/legado-booksource-compat` 分支；搜索重做 + 源可用性检测 + 引擎最后一批对齐。无破坏性数据变更。

- **搜索重做**：新增 `ConcurrencyLimiter`（移动 4 / 桌面 6 路，队列按提交顺序、名额移交队首）与 120ms 合并节流（`_scheduleResultsFlush`）；`SearchResultMerger` 跨页跨源按 id 去重并合并来源，分值分档（作品 1000/900/800、作者 700/650/600、标签 500/400，选中字段 +2000），1000 条上限按分值→来源数→并入时间淘汰，本地条目免淘汰；`sourceSupportsSearchPaging` 按搜索路由 `{page}` 或书源 `{{page}}` 模板判定翻页，追加页全重复时移出可翻页集。
- **源可用性检测**：新增 `SourceProbeService`（按分类逐个真实搜索、25s 超时、三态 ok/empty/failed、并发 4、`SourceProbeCancellation` 取消句柄）与 `SourceProbeStore`（SharedPreferences `source_probe_v1`，跨重启保留）；报告面板按原因分组、组头三态复选、批量禁用 / 删除（二次确认 + `forget`）；源行加 `extraBadge` 与「检测可用性」菜单，单源订阅避免整页重建。
- **字符集**：新增 `jis0208`（Windows-31J / EUC-JP）与 `cp949_codec`（EUC-KR / CP949）纯 Dart 编解码；别名按 Java 补齐（sjis/ms932/cp932/eucjp/ksc5601/ms949/x-windows-949）；编码逐码点校验、不可映射写 `?`，解码坏字节替换 U+FFFD 继续。
- **jsoup 与 DOM**：shim 补 `:containsOwn/:matchesOwn/:containsWholeText/:containsWholeNormalizedText/:hasText/:matchText` + `wholeTextOf`，`:empty` 改「无任何子节点」；解析补 `html/body` 外壳、游离 td/tr/th 打散；HTML5 无分号实体与 `&nbsp;` 对齐，空元素不再输出闭合标签；元素写操作（text/tagName/removeAttr/clearAttributes/empty/replaceWith/wrap/unwrap/clone）落到真实节点并刷新字面量与节点缓存。
- **ECDSA**：新增宿主 EC 签名（PKCS#8/SEC1 私钥、X.509 SPKI 公钥、DER 编解码），支持 prime256v1/secp384r1/secp521r1/secp256k1/prime192v1 与 SHA-1/224/256/384/512withECDSA；未知曲线或算法显式抛错。
- **重放顺序**：op 记录带序号（`__syopSeq`），宿主 `replayOrder` + `replaySegments()` 按「同类相邻段」结算（ajax / webview / interactive），`settleShuyuanReplay` 统一编排；`initUrl` 前请求保留并先结算；重放期冻结 `Date.now()`（`replayAnchorMs`），带时间戳签名的源收敛；未结算占位符记 warning。
- **变量与登录**：源变量以整段字符串为权威（`source_variable_map.dart` 归一 + 镜像读写）；书级大变量 10000 字符阈值分流（`bigVariableMap` / `putBigVariable`）；登录信息 Map 补 `size/clear/putAll/keySet/values/containsValue/getOrDefault/entrySet`；事件回调按入口分档时限（书籍/进度 60s、源级 30s）。
- **网络与缓存**：`get/post/head` 对 `code>=400` 抛 `HttpStatusException`；HEAD 探测继承已解析请求身份（`headProbe()`）；Cookie 的 Secure/Path/过期与会话分层；脚本缓存单源 256 条 / 1MiB 上界淘汰最旧；图片缓存键按书/章隔离，图片解码走结构化字节通道。
- **内嵌页与 UI**：源内嵌页 JS 桥（`evalSourceScript` + `window.run/qmRun` + `java/source/cache` 代理，优先 `prompt` 同步桥）；鸿蒙内嵌页 `layoutMode=NONE` 与 `metaViewport` 补丁，面板高度/圆角读源声明；设置面板作用域提示；选区工具条横滑隔离层外移、段评入口前移；源失败展示统一（`SourceFailure` 系列组件）；源年龄分级改色点；桌面卡片去重与年龄过滤。
- **其它修复**：源列表搜索框不再收键盘；检测停止即时生效；本地条目删除区分记录/文件；渐进目录批次按章节地址合并；主播放列表不再把变体地址当正文；崩溃日志附前序运行日志。
- **测试**：新增搜索合并/并发闸门/检测/重放顺序/字符集/解析对拍/JS 语义断言等测试（`tool/parity/` 语料与脚本入库）；`dart analyze lib` 0 error。
- **内部**：官方 SDK 构建复通——通知初始化、画中画调用与内嵌页布局字段中的鸿蒙专属 API 全部移入鸿蒙构建补丁，主线代码只依赖官方 SDK；官方依赖下 `dart analyze lib` 0 error。

### 📝 更新日志（v4.0.0-beta.4 → v4.0.0-beta.5）

> 🧪 **预发布测试版**。29 个提交，仍是 `feature/legado-booksource-compat` 分支；源管理 + 书源引擎对齐 + 直播体验。无破坏性数据变更。

- **源分组**：`SourceGroupStore`（source_groups_v1）按源 id 打分组标签；管理页 / 在线列表按组渲染圆角卡，折叠状态持久化；搜索时拍平；组内长按拖拽落点合并回全表槽位；单组 >100 行截断并提供「显示全部」；`UnifiedSourceTile` 新增「移动到分组」与分组面板 / 命名 / 分配对话框。
- **排序与导入**：可见子集排序只重排原全表槽位；`customOrder` 加载时并入初始顺序；`parseMixedSourcesDetailed` 返回 configs + issues，结构错 / 缺 baseUrl / 缺 name 整批取消；导入预览标注新增 / 更新 / 跳过，更新保留启用 / 隐藏覆盖。
- **源导出与搜索可见性**：共享 `source_export_sheet`（全部 / 仅启用 / 选择源，选择面板带搜索与过滤后全选）；`_fetchSourcePage` 非验证错误 rethrow 交 `_runSourceSearch` 留痕；失败详情弹层列 id / 名称 / 最多 300 字原因（SelectableText 可复制），空态加「查看详情」。
- **配置保真**：`PluginConfig.copyWith` 保留 `cdn` / `imageTransform` / `mediaHostRewrite`；`setVisibleSourceOrder` 按可见 id 重排；`SourceRepository.replaceSource` 走保存快照 → `lastUpdateTime` → 按 jsLib / 地址 / 并发率差异失效运行时、发现选项与限流。
- **凭据与宽松解析**：登录信息 / 头改存 FlutterSecureStorage（旧明文迁移并删除，异常退回明文 + 日志）；新增 `json_lenient.dart`，书 / 章 / SearchBook / 书源 / 四类规则统一宽松转换；对称加密按 JCE 口径抛错，构造期短密钥仍按原行为。
- **字符集与正则**：`Gb18030Codec`（206 段压缩表）支持四字节区与补充平面；UTF-16 通用别名 BE+BOM、无 BOM 默认 BE，非法字节 U+FFFD；正则属性表 ~110 项（Han 扩展 A–H），`(?x)` 注释剥离、`(?u)` 条件抛错、可空占有量词抛错；`java.timeFormatUTC` 按 JDK 实现。
- **请求构造**：Jsoup `method(M)` 任意方法写 `opts.method`，非 POST 的 `data()` 走 body；`postDataCharset` 交宿主按字符集编码；`maxBodySize` 按 UTF-8 字节；未显式 timeout 统一 30s；okhttp 头容器大小写归一、multipart 保留 part 头与二进制（`_syBodyB64`）。
- **响应元数据**：成功 ajax 写 `lastCallTimeMs`；WebView 分支写 200/OK/空头/耗时；`loginCheck` 可替换 message / callTime；WebView 设 `domStorageEnabled/databaseEnabled/mixedContentMode=ALWAYS_ALLOW`、非嗅探 `blockNetworkImage`。
- **缓存与状态归属**：详情 / 搜索 / 章节缓存键带 `origin`（`origin\0url` 等），无来源身份不读写；`tocUrl != baseUrl` 时清 `tocHtml`；`isRedirect` 改独立事实位；限流窗口按自身 interval prune；发现 kinds 按源单飞 + 身份检查。
- **求值绑定**：无书上下文发布 `book = null`（`__syBookPresent`）；列表项 / 整页回退在求值前播种 origin 与 URL 变量；`_resetStaleBindings` 清残留；jsLib 失败不缓存 applied、重试前重建运行时；`refreshJSLib` 清远程库缓存。
- **其它书源项**：`java.getCookie(tag[,key])` 补齐；`getString` 重载 / `List.get` 越界 / JSONPath 缺失哨兵 / HEAD query 编码 / 限流窗口等契约对齐；字符集主机桥 `__cs*`；`copyText` 多次按序提交；`dnsIp` 多地址逐个尝试。
- **直播与界面**：直播「流畅优先」配方 + HLS 兼容 + 边缘追回重开 + 看门狗分级；关于页赞助卡与保存；赞助说明并入滑动首页第 0 页，桌面拖动切换与箭头导航；Star 温和提醒（前台满 1 小时、最多 3 次、可永久静默、仅主页空闲 8 秒后），判定快照写 `[Star提醒]` 日志。
- **测试**：新增 GB18030 / 正则 / 宽松标量 / 源导入排序 / 配置往返 / JSONPath null / 目录去重等测试；`dart analyze lib` 0 error。

### 📝 更新日志（v4.0.0-beta.3 → v4.0.0-beta.4）

> 🧪 **预发布测试版**。6 个提交，仍是 `feature/legado-booksource-compat` 分支；鸿蒙启动修复 + 书源并发 / 限流 / 网络语义收口。无破坏性数据变更。

- **鸿蒙启动**：`tool/ohos/prepare_ohos.sh` 原以全文件字符串匹配判断依赖是否已存在，而 `pubspec.yaml` 注释里同样出现 `media_kit_libs_ohos` / `flutter_secure_storage_ohos`，判断恒为「已存在」→ 两个依赖从未写入 → `GeneratedPluginRegistrant` 缺 `FlutterSecureStorageOhosPlugin` → 启动时 `CloudSyncConfigStore.loadPassword` 抛 `MissingPluginException`，停在闪屏无法进入主界面。改为按依赖行正则判断（`^  <pkg>:` + 多行模式）。
- **限流**：`ConcurrentRateLimiter.gate` 拆出同步判定 `_tryAcquire`——命中窗口直接放行，超限只返回等待时长，睡醒后重新判定；窗口期满重置时计数直接置 1，避免「先置 0 再 ++」的一拍空隙。旧实现在 await 之后无条件重置并计数，多个等待者同一时刻一起放行，实际并发可达声明值的数倍。
- **发现页分类**：`resolveExploreKinds` 按 `source.id` 复用同一在飞 Future；refresh 先等在飞请求结束再强制重抓，避免旧结果覆盖新值。
- **正文分页**：`nextContentUrl` 回到页级 `AnalyzeRule` 求值（与 content 同实例、异常不再吞成空），并发页不提取下一页；`mapOrderedPool` 在首个失败后停止派发后续任务；WebView 页内 JS 空结果按每秒重试（上限 30 次、30 秒总预算），耗尽后保留 HTML 回退；`wordCountFormat` 复刻 `DecimalFormat("#.#")` 的 HALF_EVEN 与 float32 精度。
- **批量请求**：`java.ajax(List)` 取首元素；`ajaxAll` 任一项失败整批抛错，不再把部分成功当完整成功；新增 `ajaxTestAll(urls, timeout, skipRateLimit)`，逐项 `callTimeout` + isTest 负 callTime（-1..-7）；批次按调用编号登记，两次批量调用不再合并成一个并发窗口。
- **网络与模型**：`Jsoup.connect` 消费 timeout / followRedirects / maxBodySize（0=不限）/ ignoreHttpErrors，表单 data 按 URLEncoder 编码，HTTP 错误与连接失败按 jsoup 口径抛错；替换模板按 Java Matcher 展开（越界组号、未知命名分组、非法 `$` 抛错后整条回退字面量）；`Book` / `BookChapter` 序列化前对齐 `variable` 与 `variableMap`，直接改 map 的写入不再在往返时丢失；发现页 `viewName` 与 action 共用 live `InfoMap`，脚本写入回写宿主并随既有流程落盘。
- **规则与归档**：规则切尾、占有量词、XML 解析、JSONPath 取值、自动密钥、多格式归档、目录回灌、临时源变量等边界按基准口径对齐。
- **验证**：`dart analyze lib` 0 error；测试结果与改动前逐条一致，无新增回归。

### 📝 更新日志（v4.0.0-beta.2 → v4.0.0-beta.3）

> 🧪 **预发布测试版**。42 个提交，仍是 `feature/legado-booksource-compat` 分支；书源引擎逐条对齐 + 段评 + 收藏 / 下载封面 / 目录 / 日志修复。无破坏性数据变更。

- **段评与内嵌图标**：书源正文支持段落评论（面板内查看 / 加载 / 翻页），正文内嵌图标按规则位置渲染并可打开对应讨论；求值走书源规则链。
- **收藏防丢**：`FilePrefsBackend` 覆盖前备份旧文件、读失败回退 `.json.bak`、双失败抛异常；`FavoritesManager` 记录 `_loadFailed` 并**拒绝写盘**；历史加载加启动兜底；四处收藏入口 `toggleFavorite` 加 try/catch 与 `favoriteSaveFailed` 提示。
- **下载封面**：`_saveCoverImage` 改传源级 `effectiveFor(source)` 网络档案；`_normalizeRemoteCoverUrl` 兜底协议相对地址；`AppCoverImage` 统一 `//` 开头归一；coverKey 分隔符改 `_`；0 字节残留判空删除重下；本地分组封面按批次回退取首个非空。
- **目录定位**：`chapter_list_sheet` 改用 `scrollable_positioned_list` 按条目下标定位（首帧精确对位、定位当前章 jumpTo、筛选先清再定位、置顶置底同走下标、筛选变化重建列表）。
- **日志导出**：新增 `core/debug/log_export.dart`（日志 + 环境头写临时文件；鸿蒙走 FileExporter 另存为，其余走 share_plus）；运行日志正文改单块 `SelectableText`，修复只能复制一行；两页 AppBar 加「导出日志文件」。
- **书源 · 规则求值**：上行规则参数按逆序求值、结果按原索引回填；`@put` 无括号、`@js:` 内嵌、选择器分组切分、XPath 未知谓词返回 false、`AnalyzeJson` 内层规则平衡扫描等一批边界收口。
- **书源 · 变量**：源 / 书 / 章节三级 put null 即删除、整段替换先删后加、跨轮回写与 `bookVarsDeleted` / `chapter.__syDeleted` 对齐；大变量按 10000 阈值分流；`getVariable` 走普通表 → 大变量 → 空串。
- **书源 · 目录与分页**：空首页仍求 nextTocUrl、目录页上限 200→2000 并告警、`nextChapterUrl` 统一走缓存兜底、列表与详情多页变量贯通、失败即失败。
- **书源 · 网络与编码**：新增 `charset_registry`（Java charset 别名 + GBK/GB18030/Big5 等）；PUT/DELETE/PATCH 与二进制 `_syBodyB64`；缓存键纳入 body / webJs / charset / proxy 等；限流改固定窗口并保留窗口进度；Dio 超时 15s/60s；`filename*` 按 RFC 5987 解码。
- **书源 · jsoup / WebView / 登录**：补齐 `Elements`/`Element` 集合与遍历、`abs:` 按 baseUri、兄弟集合不含自身；WebView POST 预取（`_postPrefetchForWebView`）；`loginCheck` 整体替换响应（url/headers）并逐轮推进；源 header 的 `@js:` 宿主求值回填；`initUrl` / 测速 / 缓存键等一批修正。
- **稳定性**：修复预置脚本 `source` 字段重复 `defineProperty` 导致整段脚本中断（`java.ajax` / 全局对象全失效），书源测试 719→844 通过；`cache` 段跨 IIFE 调用改走 `global.__syB64FromBytes`。
- **测试**：书源全集 857 通过 / 23 失败（与基线逐条一致）；新增段评、变量删除、二进制缓存、charset、JS 预置脚本断言等；`dart analyze lib` 0 error。
- **已知限制**：未知 charset 仍按 UTF-8 容错；`unrar` / `un7z` 仍只解析 zip；`JavaMap` 键统一 String 化；WebView 路径需真机验证。

### 📝 更新日志（v4.0.0-beta.1 → v4.0.0-beta.2）

> 🧪 **预发布测试版**。46 个提交，仍是 `feature/legado-booksource-compat` 分支；新增音频播放与直播流，书源兼容继续补齐。无破坏性数据变更。

- **音频播放**：新增三页音频界面（封面 / 章节列表 / 歌词）与单行空间感控制栏；列表与歌词按距中线距离缩放，停手约 3 秒自动回中（首尾项同样可居中）；底栏仅封面页常驻并支持封面取色；倍速弹层选中行改主题色；书源音频源的内嵌歌词接入播放器。
- **直播流**：新增 `LiveStreamPolicy` 与协议判定（duration 恒 0 且位置推进约 3 秒 / rtsp、rtmp 前缀）；直播缓存配方（cache-secs=4 / 迟滞 1s / 16MiB / 禁用强制可拖动）；点播链路对直播的三处误伤修复（就绪判定、恢复 seek、重连 seek）；30s 连续缓冲看门狗 + 底层错误订阅 + 90s 稳定后重置重连预算；直播底栏红点徽标、键盘左右键守卫。
- **文件类书源**：支持下载链接与本地导入；详情页目录改源文件列表（未下载先下载、已下载直接打开），进度卡读本地进度与浏览历史；`LocalContentManager` 插入 / 去重 / 补封面保留作者与绑定字段。
- **书源求值**：RSA 改宿主导出并补齐 OAEP / 严格语义；AES-GCM；随机源按内容定种子（重放收敛）；重放占位符不落缓存、hex 严格解码；`java` 对象双语义与正文标题规则贯通阅读器；`data:` 章节地址与 `type` 选项字节 hex；JS 组合列表规则与数组分页修复。
- **发现页**：纯 JS `org.jsoup.Jsoup.parse` + 最小 DOM / CSS 选择器；脚本异常可见错误态；分类列表按源持久缓存、exploreUrl 变更失效、刷新强制重抓；`viewName`/`action` 共享 infoMap 的 Java Map 方法面；补齐 source/cache/infoMap 语义与 AES-GCM。
- **会话与鉴权**：HTTP 412 从站点根域取会话 Cookie 重试；Cookie 合并显式值优先；`callBackJs` 事件回调与事件位；章节购买 `payAction`；取图期求值脚本式 header 与登录 Cookie 覆盖层；`loginCheckJs` 的 AnalyzeUrl 门面与响应重取。
- **书源身份与列表**：身份对齐 `bookSourceUrl` 主键，修复在线列表缺源；书源列表与在线源列表新增搜索、搜索框随列表滚动；移除在线列表发现页展开箭头。
- **图片与漫画**：漫画取图头对齐 legado 并补齐重放等待上界；修复漫画源章节图片解析失败；图片下载加正文闸门并在失败时逐出坏缓存。
- **鸿蒙**：书源 WebView 交互与取源在鸿蒙启用；桥错误文案补定位，修复 jsLib 兼容改写不触发。
- **源管理**：放行文件类书源导入；修复网络导入卡态与多源列表崩溃；多源导入批量入库 + 后台解析，缓解卡顿卡退；移除「一键启用推荐源」，只保留逐源开关。
- **引导页**：末尾新增免责声明页（5 条要点 + 必须勾选同意才能开始使用）。
- **致谢与工程**：新增 Legado with MD3 致谢（README 中英 / 应用内致谢页 / 发布说明）；发布流水线拼接中英双语 Release 正文（中文在前、`## English` 分隔），发布文档同步增加英文版。
- **测试**：书源兼容套件与新增单测（直播配方、桥 / 上下文 / 正则兼容层）通过；`dart analyze lib` 0 error。

### 📝 更新日志（v3.6.0 → v4.0.0-beta.1）

> 🧪 **预发布测试版**。42 个提交，来自尚未合并的 `feature/legado-booksource-compat` 分支；主线是 Legado 书源兼容层。现有源与用户数据无破坏性变更。

- **导入保真**：`ruleData` / `jsLib` 等书源字段不再在导入时丢失；源变量并入源管理并持久化（重启保留），脚本 `source.putVariable` 落盘。
- **规则语法**：对齐 ElementsSingle（下标 / 排除 / 区间步长 / 负索引 / `tag.` `class.` `id.` `text.` `children.` 前缀，CSS 仅 `@css:` 时使用）、XPath（td/tr 补壳 / 谓词 / 并集 / 复合）、JSONPath 全集、`textNodes` 逐节点语义、`replaceRegex` 多形态、`@js:` 内嵌规则、`@put` 无括号、`bookUrlPattern`；RegexCompat 翻译内联标志 / `\Q..\E` / 占有量词 / 原子分组 / `\p{In…}`；allInOne 正则不再默认 dotAll。
- **java.* 桥 · 互操作**：纯 JS 实现 `Packages` / `JavaImporter`，按语料补齐 Cipher / Base64 / Arrays / String / hutool / GZIP / okhttp3 / Jsoup connect / RSA 签名等高频类；未注册类保留 TypeError。
- **java.* 桥 · 加密**：`createAsymmetricCrypto('RSA')`（SPKI/PKCS#8/裸 PKCS#1、PKCS#1 v1.5 type1/type2 与 NoPadding、按密钥长度分块、自带 2^16 limb + Montgomery 模幂）；AES ECB/CBC + PKCS5/7、DES/3DES、SHA/HMAC、变量链；OAEP/EC/CTR/GCM/CFB/OFB 明确返回空。
- **java.* 桥 · 字体与元素**：`queryTTF`/`replaceFont` 纯 JS 解析 sfnt（cmap format 4/12、loca/glyf）还原混淆字符；`getElements`/`getElement`/`getStringList` 宿主内联求值 + jsoup 风格包装；`timeFormat` 对齐 legado。
- **java.* 桥 · 网络族**：`java.ajax/get/post/head` 支持 headers 合入与 `followRedirects:false`；`StrResponse` 超集（body/code/statusCode/headers/header/cookies/url/isSuccessful/bodyAsBytes/raw）；AnalyzeUrl 暴露 lastStatusCode/lastResponseHeaders/lastFinalUrl；`syResp` 与 `String(body)` 语义。
- **动态规则重放**：`java.*` 由「记录调用 → 宿主求值 → 回填缓存 → 重跑」确定性协议支撑（≤4 轮）；settle 上限 4 → 16 轮 / 120s / 零新抓取即停，ajax 与 webview 并入同一轮调度；重放缓存增量推送 JS 全局，长目录不再整表重灌。
- **发现页**：ExploreKind 结构化解析（type/action/chars/default/viewName/style）与 6 类内嵌选项栏（url/text/button/toggle/select），值按源持久化；动态分类占位符宿主抓取后重放，跨页去重、空页自动连翻、首个分类失效兜底；GSON 宽松 kinds JSON 解析修复 29 源分类缺失。
- **书源类型分发**：`bookSourceType=2` → mangaSource + `images` 适配（正文管线收图片 URL，纯 URL 行兜底，Episode.id 存章节 URL）；type=1/4 → 媒体栏 + 小说阅读器媒体章节播放卡片，直链确定性解析优先；`bookSourceType` 从 selectors 读取。
- **登录与 WebView**：`loginCheckJs` / `loginUi` / WebView 登录三件套，登录作用域内表单值可读；无头 WebView 取源器（`java.webView`、`webView:true` 选项），`webJs` 在 WebView 内执行后回灌；登录态不再在分类解析中丢失。
- **上下文与隔离**：`run()` 改 Zone 传递，修复 async 首帧出栈导致 await 后上下文为 null 与多源并发串上下文；cookie domain-match 收紧；按源 JS 引擎池化（上限 8，淘汰释放）；删除源清理 cookie / 变量与池化引擎。
- **请求头与 Cookie**：响应 Set-Cookie 按源落库自动回放；默认与图片请求不再兜底注入 baseUrl Referer（对齐 legado 只补 UA），存量 Referer 迁移；带 `##` 后缀源全链路请求修复；java.get 按参数个数双语义分派。
- **规则细节修复**：列表 / 详情 / 目录规则语义、简介缺失、目录错序、发现 URL 编码与选项消费、baseUrl 分工与后处理时序、`source.key` 返回书源 URL、discover 限定与去重等一批对齐修复。
- **测试与工程**：shuyuan 套件 84/84；桥 / 上下文 / 正则兼容层测试与独立校验脚本；本地化补音频 / 视频章节文案；提交信息中的内部代号已中性化；未覆盖的 Java API 约 2.6% 调用 / 3% 源，明确降级不伪造结果。

### 📝 更新日志（v3.5.0 → v3.6.0）

> 🎉 **正式版**。相对 v3.5.0 共 16 个提交，核心是**小说滚动连排与朗读链路大修**（章末无缝接续、朗读位置独立存储、章末续读默认开启与存档迁移、进度坐标 / 高亮 / 暂停 / 丢音一串修复）、**播放器方向适配**（跟随视频自动横竖屏、竖屏页、横竖屏共用底栏）、**源库分类页签 + 三源阶梯兜底**，另补全局 MD3 触感反馈与若干 UI 修复。无破坏性数据变更，可直接覆盖安装。

- **小说 · 连排**：新增 `scrollAutoNextChapter`（默认开，设置 → 排版可关）；`_NovelScrollSegment` 按章分段拼接正文，距底半屏追加下一章（落在预构建范围），失败 10s 退避 + footer 重试；`ScrollEndNotification` 结算主导章，`_scrollSegStarts` 扁平前缀定位；关闭时按章内比例原地收回，不写脏存档。
- **小说 · 朗读**：`ttsAutoNext` 默认改 true 并引入 `kNovelPrefsSchema = 2`（旧存档的 false 视为历史默认值，用户后续选择以 v2 写回）；新增 `novel_tts_pos_<id>` 独立存储朗读段落，与阅读进度隔离，配套「记住朗读位置」开关；在线链路回传 `currentIndex`（段落索引）修复高亮不动 / 恢复跳章首；`MediaKitTtsPlaybackControl` 提供句级 pause / resume / stop，系统引擎改为 stop + 记位置重读。
- **小说 · 进度**：段首位置由「屏幕 y + 滚动偏移」改为 `RenderAbstractViewport.getOffsetToReveal` 的内容坐标（消除常量偏移导致主导章恒 null）；每帧刷新段首缓存、第一段按内容起点兜底；段高 10% 死区；防回退只吸收 5% 内抖动，跨章 / 追加放行；`>= 0.985` 归 1.0，滚到底直接计满。
- **小说 · 丢音**：在线链路 `writeAsBytes(flush: true)` + 静音预热 200ms 后 `seek(0)` 恢复音量（用户确认已修好）；分句器修正「冒号前 ≤12 字一律当角色名吞掉」的缺陷；系统链路合并同角色连续句、仅在配置多音色时 `setVoice`、句间 80ms + 前导顿号。**flutter_tts 起转期丢音未根治**，属系统引擎限制。
- **播放器 · 方向**：锁定方向新增「跟随视频」并设为默认，首个宽高事件后判定（未就绪不锁、正方形按横屏、切集重判）；手机底栏新增手动旋转，会话内覆盖自动判定；全屏进出应用当前有效方向。
- **播放器 · 布局**：横竖屏共用底栏（上一集 / 播放 / 下一集 | 弹幕 … 倍速 / 比例 / 旋转 / 选集），时间移到进度条两端；按钮 40dp、窄屏两组同系数缩小；进度条 6dp 水平 padding 铺满宽度；边缘锁定 / 截图仅控制层可见；锁定方向设置四段化支持窄屏横滚。
- **源库 · 页签**：`AppTabBar.compact`（纯文字、48 高、指示器按标签收缩）；源库查看页由分组标题改为「小说 / 媒体 / 漫画 /（其它）」动态页签 + `TabBarView`，`TickerProviderStateMixin` 支持控制器重建，`_lastTabIndex` 重载后恢复，勾选跨页签保留。
- **源库 · 多源兜底**：新增 `CdnMirror`（jsDelivr → raw.githubusercontent.com → ghfast.top 反代，600ms 阶梯竞速、4s 连接 / 8s 接收 / 12s 硬上限），连接池走 `NetworkConfigService.instance.globalProfile` 以继承代理 / DoH / Hosts；manifest 与 rawUrl 统一经 `CdnMirror.fetch(text, url)`，相对路径按实际可用地址解析；`_load` 单飞防重入。
- **网络 · 错误可诊断**：`HttpFetcher.onError` 在 `e.message` 为空时回落 `e.error.toString()`；新增 `libraryFetchFailed`，失败提示不再暴露内部异常串。
- **全局 · 触感**：页签 / 开关 / 滑块 / 长按菜单 / 拖拽排序 / 收藏·书签·点赞·已读按 MD3 haptic 语义映射 tick / toggle / thunk / light；鸿蒙声明 `ohos.permission.VIBRATE` 且整体降一档。
- **UI · 其它**：Bangumi 收藏状态五 chip 由 `Wrap` 改 `DesktopHorizontalScroll + Row`（条目类型保持 Wrap）；漫画动态效果开关新增常驻 `_DevStageBanner`（`AppStatusColors.warn`，三处共用组件一次生效），`motionEffectDevWarning` 中英 l10n。
- **文档**：补齐加密通道引擎行为、脚本异步约定、预取响应头边界、Cookie 合并规则、媒体域名改写作用域，仓库开发文档与官网教程中英同步。
- **内部**：阅读器偏好 schema 迁移；本地化文案补齐中英两套；Linux 发布构建关闭生成工程对 pub 插件施加的 `-Werror`（新版 clang 会把旧版 JSON 头文件的字面量运算符判为错误），保留 `-Wall` 警告输出；`dart analyze lib` 0 error；无破坏性依赖变更。

### 📝 更新日志（v3.4.0 → v3.5.0）

> 🎉 **正式版**。相对 v3.4.0 共 30 个提交，核心是**宽屏 / 平板双栏详情**（含设置开关、拖拽调宽、推入式页面承载与鸿蒙平板设备类型）、**小说正文净化全局规则包**（内置 12 条 / 旧规则自动迁移）、**网络与加密通道加固**（源级媒体域名改写、ECH retry 与直连多 IP、图片通道统一），以及 Bangumi 授权、跨平台备份、公告加载等一批修复。无破坏性数据变更，可直接覆盖安装。

- **宽屏 · 双栏详情**：新增 `TwoPaneDetailController` 全局单例与右栏容器；`AppNavigator.openContentDetail` 成为统一入口（仅根路由 + 窗口 ≥1120 时由双栏承接，13 处直推调用点迁移过来）；`ContentDetailScreen` 增 embedded/onClose 内嵌模式，`TabbedShell` 透传 onBack；`AppTokens.twoPaneBreakpoint = 1120`；窗口拉窄自动收起并回退整页路由。
- **宽屏 · 推入式页面**：`TwoPaneDetailHost` 包裹搜索 / 在线列表 / 真实网址浏览 / 下载页 body，判定改为「祖先链有宿主作用域」；窄窗口行为不变。
- **宽屏 · 交互**：设置「详情页外观」新增「双栏详情」开关（默认开）；分隔条拖拽调宽（`ValueNotifier` 只重建栏区），钳制 [400, 窗口-520]，会话内保留。
- **平板 · 鸿蒙**：`module.json5` deviceTypes 增 tablet；`PlatformService.isOHOSTablet`；新增 `core/widgets/responsive.dart` 宽度分档；漫画阅读器新增「宽屏自动双页」（横屏且 ≥840，竖排 / 长条不参与）；宽屏内容排版沿用桌面版式。
- **小说 · 正文净化**：规则改全局存储（`novel_replace_rules_global_v1`），首启从 `assets/novel/replace_rules.json` 播种 12 条内置规则（10 条默认开）；规则新增 `applyTo`（全部 / 仅本书 / 仅本源）与 `isBuiltIn`；旧 `novel_replace_rules_v1::<bookId>` 首次打开该书时迁移为仅本书规则（带迁移标记防重复）；每书保留单一总开关；页面改用设置体系组件并全量走 l10n（40 个新键），支持长按拖动排序与恢复内置规则。
- **网络 · 源级媒体域名改写**：`PluginConfig.mediaHostRewrite`（`{原host: 目标host}`，精确匹配、大小写不敏感）；`_absoluteCoverUrl` 走 `_rewriteMediaHost`，列表与详情封面两个出口全覆盖；ECH 接管范围纳入改写目标域，封面与页面共用同一通道；`antiHotlinking` 保持可选覆盖。
- **网络 · 图片通道**：图片缓存服务按源取有效网络档案（此前固定全局档案，源级 ECH / 代理不生效）；`SourceImage.buildHeaders` 的 Accept 无条件为图片形态、删除 Referer 兜底注入（签名 CDN 无 Referer 才放行，防盗链由 `antiHotlinking.referer` 显式声明）；资产请求补 `Sec-Fetch-Site`，不再发送浏览器不会产生的残缺头组合；桌面「跟随系统代理」读 Windows 注册表代理项。
- **网络 · 加密通道**：DoH 引导失败经纯加密 DNS 兜底解析目标域；服务端拒绝配置时按其下发的 retry 配置重连，并按域缓存实测可用配置；ECH 与直连统一 fd 模式（`SSL_set_fd` + 阻塞握手），规避 BIO pair 下的异常判定；直连改多 IP 逐个 `connect_timeout` 尝试并存缓存；补 ALPN `http/1.1`、请求头规范化（Host 置首、头名 Title-Case、`Connection: close`）；并发上限 32→64。
- **源解析 · 动态分类**：`routes.categories` 通道（script / builtin 皆可）返回分类集合，UI 优先使用、失败回落 `categoryEntries`。
- **源解析 · 预取响应头**：单条 JSON / 文本预取改用 `getJsonWithHeaders` / `postJsonWithHeaders` / `postTextWithHeaders`，响应头作为处理器第二参数（多参形态为数组 `[body, headers]`，单参处理器零影响）。
- **源解析 · 其它**：详情接口 `episodeCount` 补映射；JS 沙箱异步入口按 Dart-Future 形态落到统一 `handlePromise`；显式 Cookie 头与会话 jar 按名合并，不再被回带顶掉；空 id 条目 Hero 标签用稳定哈希兜底。
- **公告**：页面改为 `loadLocal()` 立即渲染（内存 → prefs 缓存 → 打包资源），再后台 `_refresh(silent)`；三源阶梯并发（600ms 一档）+ 单飞 `_pullRemote` + 8s `Timer` 硬上限 + 共享静态 Dio；空列表判失败。
- **Bangumi**：令牌端点按「配置基址 → 官方 bgm.tv」兜底；`sessionExpired` / `lastAuthError` 与失效提示；12h 提前预续期（`onBeforeRequest`）；`sanitizeToken()` 净化零宽 / 引号 / `Bearer ` 前缀并在 `init()` 自愈；`tokenFingerprint` 便于定位；401 统一显示「登录已过期」。
- **跨平台备份**：新增 `platform_path_compat.dart`（按 scheme 判定路径归属 + 导入过滤 + 启动自修复）；`backup_archive` / `cloud_sync_service` 写入前过滤；splash 逐箱 `_openBoxResilient`（损坏留档隔离）与 `downloadManager.init()` 失败重建；孤立下载记录恢复改为尽力而为。
- **其它修复**：`AppCard` 改为 `Material(child: InkWell(...))`，修列表内点击崩溃并改善涟漪裁切；详情页标签类混排文本按 `label` 模式判定（`hasTranslatableLatinWord`），回显不写缓存。
- **文档**：源编写教程按 22 节分级重组并与官网同步；`docs/OHOS_INSTALL_GUIDE.md` 新增、README 安装段改双路径；`developer-guide`（zh/en）字段表补媒体域名改写与动态分类。
- **内部**：本地化文案补中英两套（正文净化 40 键、宽屏与设置若干）；无破坏性依赖变更。

### 📝 更新日志（v3.3.0 → v3.4.0）

> 🎉 **正式版**。相对 v3.3.0 共 7 个提交，核心是**桌面卡片（小组件）**：Android 8 类小组件与鸿蒙 10 张服务卡片上线，继续观看显示真实进度与封面，统计类卡片与 App 统计页同源，深浅色跟随系统；另修入场动画断言刷屏、中英混排漏译、统计走漏隐藏源三类问题，并恢复 Windows 端在 CMake 4.x 下的构建。无破坏性数据变更，可直接覆盖安装。

- **桌面卡片 · 数据层**：`HomeWidgetService` 单例聚合历史 / 下载 / 统计，启动首帧、前后台切换、播放进度与下载变化节流推送；快照统一以字符串下发（Android SharedPreferences 与鸿蒙 preferences 的数值类型不一致）；主题快照升级为整份 `ColorScheme`，并为另一亮度用主种子色重生成一套兜底。
- **桌面卡片 · Android**：主 provider 按 `OPTION_APPWIDGET_MIN_WIDTH/HEIGHT` 选小 / 中 / 大布局，另设追更、下载、统计、热力图、大数字、分模块、连续打卡 7 个独立 provider；封面 BitmapFactory 降采样 + RGB_565 规避 TransactionTooLarge；PendingIntent 按卡片区分 action 与 requestCode（`filterEquals` 忽略 extras，早前四卡会互相覆盖）；统计卡重排为 2×4 三指标 + 月历缩略；统一 16dp 圆角与字体层级。
- **桌面卡片 · 鸿蒙**：FormExtensionAbility + 10 张 ArkTS 卡片（`supportDimensions` 两档 + `resizable`）；快照键表是读写双重过滤器，新增键必须同步；跨进程 preferences 用 `flushSync()` 落盘；卡片背景与文字走 `app.color.*` 资源 + `resources/dark/` 覆盖深浅色；`formId` 列表只保留最近 32 个，避免反复重装后全量无效推送。
- **桌面卡片 · 渲染**：背景与月历热力图由 Flutter 预渲染 PNG（背景 512²，参数指纹相同直接复用）；鸿蒙封面走 Base64 data URI（卡片 `Image` 只认 `$r()` / `$rawfile()` / Base64）；热力图重做为当月 7 列月历（表头、月首偏移、格内日期、今天描边、「少→多」图例），cell 88px 保证 3x 屏清晰。
- **桌面卡片 · 设置**：新增「外观与语言 → 桌面卡片」，背景来源（封面 / 主题 / 纯色）、模糊强度、不透明度、继续观看条数（3–8），改动即时保存并触发重算（`HomeWidgetSettingsStore` 为 ChangeNotifier）；新增 17 条 l10n 键（中英对齐）。
- **公告与联系**：新增「关于 → 软件公告」页（历史倒序 / 手动刷新 / 打开即标记已读），服务层补 `loaded / all / isSeen / refresh()`；关于页拆出「联系我们」分组（GitHub 仓库 + 官方 QQ 群，外部打开）；设置搜索注册表同步收录公告与 QQ 群条目并补关键词。
- **修复 · 入场动画**：`Entrance` 交错偏移直接取 `index * 0.08`，第 13 条起 `animStart > 1.0`，触发 `Interval.transformInternal` 的 `begin <= 1.0` 断言且每帧抛出；改为 `staggerIndex = index.clamp(0, 5)`、起点封顶 0.4、时长不再随 index 线性膨胀，并补「40 条大 index + 重播」回归用例。
- **修复 · 混排翻译**：`shouldTranslate` 改按主导脚本判定（新增 `isMixedLanguage` / `foreignSourceCode`），中英混排仍翻译、纯中文与零散英文型号名不误翻；翻译端点对混排的原样回显改为显式指定外文源语言重译并折叠紧邻重复片段；UI 文本的混排回显不写缓存，交 AI 兜底。
- **修复 · 统计口径**：统计总览按源可见性（`isHidden` / `isAgeBlocked`）过滤作品列表，总览、近 7 / 30 天活跃与平均会话按可见列表重算，并监听源仓库变化即时刷新；日聚合无来源维度，热力图 / 趋势 / 连续天数仍按模块整体统计。
- **构建 · Windows**：注入 `CMAKE_POLICY_VERSION_MINIMUM=3.5`（变量与 ENV 双写，确保 `execute_process` 派生的子 cmake 也继承），兼容 CMake 4.x 下 pdfium 辅助工程仍声明 2.8.12 的配置失败。
- **文档**：中英 README 统一为居中头部（图标 / 定位 / 技术栈与发行徽章 / 平台徽章 / 语言切换 / QQ 群），版本提示区补群入口。
- **内部**：桌面卡片整组文件入库（Dart + Kotlin + ArkTS + 资源）；本地化生成产物补交；无破坏性依赖变更。

### 📝 更新日志（v3.2.0 → v3.3.0）

> 🎉 **正式版**。相对 v3.2.0 共 16 个提交，核心是**翻译体系升级**（上下文 / 术语闭环 / 缓存指纹 / 精译 / AI 审校 / 漫画两阶段兜底）、**小说阅读与朗读增强**（多角色朗读、划词翻译、问 AI、笔记导出、划线云同步、趋势图、Edge TTS）与**鸿蒙 PC 适配**。无破坏性数据变更，可直接覆盖安装。

- **翻译 · 上下文增强**：滚动前文译文注入、批边界续句提示与下一段原文、前章尾部衔接；术语表按当前批原文出现与否过滤；未列出专名要求沿用前文译法。
- **翻译 · 术语闭环**：译后从实际译文自动提取术语（新词按作品入库、同译合并别名、异译只记冲突不覆盖）；作品术语页展示全局 + 作品生效表与待裁决冲突，支持采用 / 保留；自动提取开关；术语版本号纳入缓存指纹。
- **翻译 · 缓存指纹与过期提示**：章节译文缓存记录输入指纹（版本 / 语言 / 风格 / CoT / 归一化原文 / 实际命中术语），打开面板与术语页返回时重算，过期提示一键重译；旧缓存无指纹不误判。
- **翻译 · 精译模式**：每块三路不同温度草稿并发，再逐段比对合成；草稿部分失败用剩余合成、全败回落单译、合成失败取第一稿；默认关闭（约 4× token），开关持久化并纳入指纹。
- **翻译 · AI 审校**：审查页云端逐段审校，分块打包证据一次请求产出发现与修订全文；修订以影子形式仅随用户采纳写回缓存，指纹与原文保持对齐。
- **翻译 · 漫画两阶段兜底**：页级视觉一次出译文，校验失败纠错重试，再降级 OCR → ID 逐条翻译；严格 ID 协议与定向补译；部分结果状态 + 后台补译 + 跨会话续补；覆盖层只渲染真实译文，提供徽标与手动重试；错误按 HTTP 状态分类，仅可切换错误做端点容灾。
- **翻译 · 详情页三修复**：长按手势抖动容错（公共 tolerant_long_press，40px）；标签长按归属翻译（Tooltip 不再抢手势）；六个翻译开关改为即时落盘；目标语言一致时提示「无需翻译」。
- **小说 · 多角色朗读**：角色卡（名字 / 别名 / 性别 / 双域音色）、双域兜底路由、HTTP TTS 滑动窗口并发合成与按序播放（首句即播）、音频 md5 缓存、AI 分镜两段式归因（只返回角色 / 性别 / 置信度，幻觉 id 丢弃、≥0.6 采纳、章级缓存指纹）、跨章连播开关、系统 TTS 逐句分声（鸿蒙退化为单声）；修复朗读起点被忽略、语速恒 1.0、dispose 时 Wakelock 异步异常。
- **小说 · 阅读器六项**：选区工具条「翻译 / 问 AI」（携带章节上下文，复用 AI 多路路由）；笔记 / 标记 Markdown 导出（按章节分组、系统分享）；划线笔记 WebDAV 细粒度同步（逐书文件、启动 pull 合并、退后台 / 退出 push、集合并集语义）；统计总览 7 / 30 天阅读时长趋势折线图；在线 TTS 内置 Edge 语音（Sec-MS-GEC v2 令牌 Dart 实现，WSS 合成实测通过）；工具条宽窄屏适配与背景铺满。
- **小说 · 互动阅读层**：设置新增开关（默认关），中心点按聚焦；翻页单页且未缩放 / 未旋转时启用，其余模式保持原动效层。
- **设置 · AI 页与云同步**：AI 页重排三段分区、去掉二级折叠、嵌套小卡平铺；新增「问 AI」专用端点配置卡（留空回落通用）；云同步页新增「同步划线笔记」按钮与状态卡；Edge TTS 音色下拉与试听统一新样式。
- **鸿蒙 · PC（2in1）适配**：新增设备形态与窗口控制原生通道，按设备类型区分 PC / 手机；PC 初始化桌面窗口、滚动条与窗口全屏；目录导入 6 入口在 PC 恢复（DocumentViewPicker FOLDER + 复制进沙箱），手机保持降级。
- **鸿蒙 · 特有能力**：跨设备接续（流转接管后按章节窗口 / 位置重建）、后台下载保活（dataTransfer）、应用分身（≤5 实例）、窗口矩形记忆、状态栏点按回顶、旋转与 2in1 布局适配。
- **鸿蒙 · ECH 出包**：CI 自动交叉编译 `libechproxy.so` 并校验体积与四个导出符号；构建脚本兼容 NDK 根目录约定。
- **修复 · Bangumi**：401 自动用 refresh_token 续期并重试（并发共用一次刷新）；个人 token 无法续期时保留原始 401。
- **致谢**：wenyi（MIT © BigDawnGhost）—— 翻译管线各阶段为净室独立实现，仅在致谢面（README 双语 / 关于页 / l10n）署名。
- **内部**：补交本地化生成产物；注释与文档延续中性表述清理；无破坏性依赖变更。

### 📝 更新日志（v3.1.0 → v3.2.0）

> 🎉 **正式版**。相对 v3.1.0 共 81 个提交，核心是**鸿蒙（HarmonyOS / OpenHarmony）适配正式落地**（阶段 1–5 全流程 + 收尾 23 提交），并带来 iOS 未签名构建、内置免费翻译、投屏恢复、莫奈壁纸取色、鸿蒙音量键翻页与朗读等能力。无破坏性数据变更，可直接覆盖安装。

- **鸿蒙适配 · 架构与平台层**：全仓平台判定收口到统一服务（30 处）；依赖换源（16 项插件与传递依赖）与本地补丁；功能降级矩阵与目录选择类入口全量降级；显示名 / 图标 / 下载目录适配。
- **鸿蒙适配 · 源解析**：自研 QuickJS 原生桥（C API + 每次求值后泵空微任务队列），内嵌 JS 脚本源可直接运行；壳工程与补丁脚本纳入版本管理；模拟器 x64 补齐 QuickJS / WebView 原生库。
- **鸿蒙适配 · 播放内核**：media_kit / media_kit_video 鸿蒙适配源接入，libmpv 预编译产物随包（arm64），播放默认开启，可用构建开关退回降级提示；播放器画中画二次兜底与降级提示齐备。
- **鸿蒙适配 · 系统能力**：系统通知（含槽位与权限请求）、画中画（社区适配 fork，控制面板与状态同步）、图片存相册（`photoAccessHelper` 系统确认框，免权限）、剪贴板图片（原生 pasteboard）、系统「另存为」导出（插件 / 备份）、CoreSpeechKit 离线朗读、音量键翻页（原生按键通道）、原生 mDNS 投屏发现、系统壁纸主色莫奈取色（实时跟随）。
- **鸿蒙适配 · 网络**：源 WebView 接入 ArkWeb ProxyController；ECH 引擎按 OHOS NDK 交叉编译并随 HAP 打包（FFI），构建脚本补齐 OpenSSL 环境变量与符号校验，避免静默编成无 ECH 版本。
- **iOS**：新增未签名 IPA 构建（`--no-codesign` + Payload 打包），PRODUCT_BUNDLE_IDENTIFIER 统一为 `com.nexhub.app`；全平台显示名统一 NexHub。
- **翻译 · 内置免费通道**：接入 Edge/Bing 免费翻译端点，标题 / 标签 / 简介 / 评论 / 小说 / 字幕默认走免费通道，失败或不可用时回退 AI；熔断（连续 3 次失败静默 5 分钟）、术语表与高级风格自动切 AI；UI 文本 40ms 聚合批量 + 本地缓存。
- **播放器**：缓冲档位对齐（修复省流档缓冲过浅的轻微卡顿）；启动时记录实际软 / 硬解与缓存档位（卡顿排查依据）；投屏恢复；画中画双平台。
- **数据与稳定性**：历史记录独立文件持久化（修复重启丢失）；收藏与下载任务独立文件存储 + 一次性迁移；文件偏好按键串行写入；QuickJS 释放竞态刷屏修复；图片保存补写回校验；弹幕凭据缺失时跳过整批匹配；安装包按平台严格匹配、鸿蒙更新跳转浏览器。
- **界面**：页面转场改为各平台系统默认；鸿蒙返回强调色突变修复、加载页首帧直显壁纸主色；存储位置弹层横屏 / 小窗溢出修复；低配整卡模式源卡片空白修复。
- **CI · 发版纪律统一（v30）**：任何 `v*` 标签都构建全部平台（含 iOS），鸿蒙 HAP 由独立工作流并行构建后追加到**同一个** Release；取消「标签含 ohos 跳过全平台」特例，不再使用平台后缀标签单独发版。
- **内部**：平台降级矩阵与已知缺陷清单随真机验证更新；注释 / 文档延续中性表述清理。

### 📝 更新日志（v3.0.0 → v3.1.0）

> 🎉 **正式版**。相对 v3.0.0 共 13 个提交，以**播放器与视频嗅探增强（逐帧步进、起播自动全屏、嗅探候选选优）、搜索体验升级（实时热词、回车提交）与一批修复（历史封面丢失、应用内更新下载受阻、Windows 缺 ECH 引擎）**为主。无破坏性数据变更，可直接覆盖安装（沿用同一签名密钥）。

- **播放器 · 逐帧步进**：暂停时中央播放键两侧新增「上一帧 / 下一帧」按钮，走 mpv frame-step / frame-back-step 原生命令，按容器真实帧率精确走帧（非内核回退 1/24s seek）；桌面键盘逗号 = 上一帧、句号 = 下一帧（播放中按下先暂停再走帧）。
- **播放器 · 起播自动全屏**：起播即进入全屏沉浸（横屏锁定），底栏全屏按钮移除；移动端系统返回退页（dispose 无条件还原方向与系统 UI），桌面保留 F 键；切集 / 连播每集重新全屏，画中画与断流自愈不误触发；左缘锁定 / 右缘截图按钮与中央播放键水平对齐。
- **播放器 · 错误页返回栏**：解析 / 抽取失败与自动重连耗尽的错误页顶部新增半透明渐变返回栏——此前错误页无控制层且桌面无系统返回手势，失败后没有退出入口。
- **搜索 · 实时热词**：热词数据源改为实时拉取注目榜条目（动画 / 图书频道），经详情接口补全中文名并持久缓存；榜单不可用回退实时热搜接口；移除旧的远程运营清单层（旧样本词霸占优先级导致实时层永不执行）；历史热词胶囊长按删除单条（确认弹窗）。
- **搜索 · 回车提交**：源搜索移除输入实时检索（不再打字途中连发请求），仅回车 / 搜索键 / 点历史热词与清空触发；删除冗余 300ms 防抖。SearchHistoryStore 读写串行化，防止历史词条交错复活。
- **视频嗅探 · 候选排序选优**：SnifferEngine.bestPlayable 按「播放列表 / 整片 > ts 分片 > MIME 视频 > 其它」排序取最优，同分先捕获优先；无头下载嗅探改用排序选优而非取首个——无扩展名广告占位（部分站点风控下发短视频）不再顶掉真直链。
- **视频嗅探 · 网络层被动捕获**：无头嗅探接入 shouldInterceptRequest 网络层捕获，覆盖 iframe 内播放器 / Worker fetch 等钩子盲区；播放器首嗅探 12s→15s（慢链路：播放页 → 跨域 iframe → hls.js 实测 10s+，捕获即提前返回不影响正常页面）。
- **视频嗅探 · 真链捕获修复**：无扩展名媒体元素直链提权、嗅探不再跳到顶层播放器页，修复部分站点「精品线路」真链捕获；内置嗅探钩子脚本入库（原被 *.js 生成物忽略规则误伤）。
- **历史 · 封面修复**：本地入口合并继承封面、封面信息穿透阅读器，缓存文件名加模块前缀防串写；启动回填时不可达源打标跳过，不再整批重发封面请求。
- **应用内更新 · 测速下载修复**：镜像探测加硬时限与自卫取消，测速期间不再卡死下载；候选镜像分批限流 + 总预算控制。
- **Windows · ECH 引擎补齐**：Windows 发布包补打 ECH 本地引擎 DLL（改用入库 DLL + CI 产物校验）——此前 Windows 安装版 ECH 因缺 DLL 不生效，本版起真正可用。
- **内部**：注释 / 提交信息 / 文档延续中性表述清理；CI 构建脚本调整；仓库忽略规则修订（.mimosa 扫描状态、源调试备份）；无新增依赖。

### 📝 更新日志（v2.0.3 → v3.0.0）

> 🎉 **正式版**。相对 v2.0.3（上一稳定版）共跨越整个 3.0.0 测试线（beta.1 → beta.4，约 80+ 提交）加最后一轮 26 个提交，是一次大型功能跨越的稳定收口。无破坏性数据变更，可直接覆盖安装（沿用同一签名密钥）。

- **全应用 Material 3 视觉体系**：全动态取色（莫奈跟随系统壁纸）+ 9 种调色板风格；全应用 UI 与设置统一到设计系统；侧栏 / 底栏毛玻璃、本地 / 网络导入独立预览页。
- **媒体服务器（Emby / Jellyfin）**：浏览 / 搜索 / 播放 / 收藏 / 进度全打通，多地址自动切换 + 前台探活，播放前原画直连 / 直接播放 / 服务端转码决策，收藏与进度双向同步。
- **网络 · ECH 多平台化**：原生 ECH 引擎（OpenSSL）覆盖 Android 三架构 + Windows 桌面端；作用域应用级 / 源级 / Bangumi 专用；macOS / Linux 暂未打包原生库自动降级。代理 / DNS / Hosts / SNI 两层模型。
- **源编辑与源管理重构**：源编辑页拆分五页签 + 模块化折叠；源管理连体卡 + 拖拽排序。
- **三大阅读器增强**：小说样式自定义 + 双页 / 整本页码；漫画超分 + 缓存清理；视频 media_kit + 弹幕、后台播放 / 画中画 / 跳过片头片尾。
- **漫画动态效果**：分层动效引擎（视差 / 呼吸 / 天气 / 光效），阅读器内可开关。
- **最后一轮打磨（26 提交）**：网络连通性大批量加固（请求头大小写保真规避 WAF 指纹、403 换 IP 先丢连接池、SNI 清空不再被丢弃、CF 1034 边缘限制修复、源登录 WebView 网络跟随）；抓取解析健壮性（图片 302 跟随、验证码误判修复、VideoExtractor 嵌套花括号、常见视频采集 CMS 的「系统安全验证」页自动通过、WebView UA/Cookie 统一）；路由 body/headers + 可选参数、搜索改勾选源模型、一批源回归测试锁定。
- **内部**：注释 / 提交信息 / 文档延续中性表述清理；无新增依赖，CI 四平台构建沿用。

### 📝 更新日志（v3.0.0-beta.3 → v3.0.0-beta.4）

> 🧪 **预发布测试版**。相对 v3.0.0-beta.3 共 10 个提交，是一次以**网络链路加固（ECH 多平台化 + 代理 / Hosts / WebView 全链路打通）、界面细节打磨（源编辑页拆分五页签、筛选面板折叠懒加载）与更新弹窗修复**为主的小幅更新。无破坏性数据变更，可直接覆盖安装（沿用同一签名密钥）。

- **网络 · ECH 多平台化**：原生 ECH 引擎（OpenSSL）现已覆盖 Android 三架构（arm64-v8a / armeabi-v7a / x86_64）+ Windows 桌面端（FFI 接入）；Bangumi 的 ECH 并入连接模式「三选一」统一开关；macOS / Linux 暂未打包原生库，自动降级为直连。作用域仍为应用级 / 源级（`network.ech`）/ Bangumi 专用三档。
- **网络 · 代理 / Hosts / WebView 全链路**：源内置 `hosts` 真正接入 WebView / 嗅探 / 下载三条链路，并补多 IP 故障转移（修复「浏览器能开、应用超时」）；Android WebView 跟随改走静态代理规则（ProxyConfig 不支持 PAC）；Windows WebView2 的 `host-resolver-rules` 加引号防命令行切碎——修复此前 DIRECT 兜底从未生效的根因。
- **界面 · 源编辑页重构**：源编辑页按「基本信息 / 网络 / 解析 / 筛选 / 高级」拆分为五页签，长表单更易用；各模块支持按需折叠。
- **界面 · 筛选面板**：分组支持折叠 + 懒加载，分组多、条目长的源打开更快、更省内存。
- **Android · 刘海屏**：主题新增 `windowLayoutInDisplayCutoutMode=shortEdges`，修复阅读器沉浸全屏顶部黑边，刘海 / 挖孔屏不再被遮挡或留黑。
- **隐私**：隐藏源历史展示层过滤；无痕判定口径统一收敛、无痕状态在菜单中文字化呈现。
- **应用内更新**：更新弹窗不再被 6 行截断，自建轻量 markdown 渲染器，长发布说明也能完整、正确展示基础排版。
- **内部**：注释 / 提交信息 / 文档延续中性表述清理；无新增依赖，CI 四平台构建沿用。

### 📝 更新日志（v3.0.0-beta.2 → v3.0.0-beta.3）

> 🧪 **预发布测试版**。相对 v3.0.0-beta.2 共 11 个提交，是一次以**界面个性化（字体 / 详情外观）、网络增强（ECH 实装）、源管理与媒体服务器打磨**为主的功能更新。无破坏性数据变更，可直接覆盖安装（沿用同一签名密钥）。

- **网络 · ECH 实装**：移植原生 ECH 引擎（OpenSSL），对直连 HTTPS 真实生效，不再依赖外部代理；作用域分应用级 / 源级（`network.ech` 可由源 JSON 声明）/ Bangumi 专用三档；不支持 ECH 的站点逐域自适应回落；原生库缺失（非 Android / 未打包）时整套自动降级为直连。
- **界面与主题**：新增全局字体设置（跟随系统 / 三款内置 OFL 字体 / 自定义导入）；详情页外观设置（封面动态强调色 + 封面模糊背景）。
- **详情页交互**：窄屏章节列表滑动操作、全类型网格模式、chips 精简；在线浏览换源改为标题底部弹窗，移除源 chip 栏。
- **源管理**：源列表统一连体卡样式 + 拖拽排序。
- **嗅探器**：结果面板高度可拖拽自定义，初始默认折叠。
- **媒体服务器**：海报分辨率按密度自适应 + backdrop 预取、合集浏览、搜索历史 / 防串台、统计面板媒体服务器数据维度；桌面端鼠标拖动横向滚动与媒体服务器区块随列表滚动。
- **源修复**：部分受 Cloudflare 保护的动漫源工程化修复（验证墙重抛、WebView2 代理、失效域名迁移、标签数组筛选）；媒体服务器能力并入核心特色详解（中 / 英）。
- **内部**：注释 / 提交信息 / 文档延续中性表述清理；无新增依赖，CI 四平台构建沿用。

### 📝 更新日志（v3.0.0-beta.1 → v3.0.0-beta.2）

> 🧪 **预发布测试版**。相对 v3.0.0-beta.1 共 28 个提交、134 个文件改动（+15112 / -925），是一次以**媒体服务器接入（Emby / Jellyfin）与漫画图片超分**为主的大型功能更新。无破坏性数据变更，可直接覆盖安装（沿用同一签名密钥）。

🇨🇳 2026-10-01 国庆发布，祝大家国庆假期快乐。

- **媒体服务器接入（Emby / Jellyfin）**：新增媒体服务器数据模型与 API 客户端，兼容 Emby / Jellyfin 两种方言；按服务器地址 + 账号登录，服务器条目使用独立命名空间，与本地内容、源内容互不串扰。
- **连接稳定性**：同一服务器可配置多地址，连接失败自动逐个切换备用地址；应用前台期间周期探活；地址可在设置中增删管理。
- **浏览与播放**：海报墙（海报统一缓存）、流派 / 年份筛选与排序、详情页视差头图与共享元素转场；海报卡已看徽章 / 进度轨道、集卡集数徽章、详情头标题投影与信息 chips、骨架屏与入口分组统一样式；播放前自动在「原画直连 / 直接播放 / 服务端转码」间三段式决策，支持手动码率档位与音轨切换与实时播放信息，播放器内切集连播；媒体元数据就绪等待放宽至 30s × 两轮自愈重开（兼容慢速首包服务器）。
- **互动与体系并入**：收藏双向同步、继续观看（NextUp）、已看标记；观看进度本地 / 服务器双写；服务器条目并入统一历史管理与全局搜索；删除服务器条目时本地历史 / 收藏联动清理。
- **漫画阅读**：图片超分辨率增强（多档位，仅低分辨率图片自动显现入口）、图片缓存分类与自动清理、阅读器界面精简。
- **修复**：WebDAV PROPFIND 响应解析失败；播放卡死探针（区分 Cloudflare 质询拦截与网络不可达并给出可行动提示）；播放地址追加自鉴权参数（播放器重定向丢头导致无限加载）与详情标题台标优先级；系统导航条全局透明样式 + 各页面底部手势条避让；超分档位改为自动隐显（开关打开平滑展开、关闭自动收起）并去掉小卡包裹避免卡中卡；修正离线状态单测的探测假实现时序。
- **内部**：代码注释与提交信息统一中性表述，延续 beta.1 的清理工作。

### 📝 更新日志（v2.0.3 → v3.0.0-beta.1）

> 🧪 **预发布测试版**。相对 v2.0.3 共 12 个提交 + 工作树改动，是一次以**全应用 MD3 视觉体系落地、毛玻璃与导入预览、漫画动态效果**为主的大型更新；底层完成 material_ui 1.4.0 迁移与 dynamic_color 解钉。无破坏性数据变更，可直接覆盖安装（沿用同一签名密钥）。

🌟 特别感谢 **mobai0z0** 贡献了漫画动态效果（分层动效引擎）。

- **MD3 视觉体系**：全动态取色（莫奈跟随系统壁纸）+ 9 种调色板风格；全应用 UI 与设置统一到设计系统（连体卡、行样式、三级设置页）；阅读设置全部折叠 + 三端内联面板。
- **毛玻璃与导入预览**：侧栏 / 底栏毛玻璃（可自定义）；本地 / 网络导入独立预览页。
- **漫画动态效果（mobai0z0 贡献，实验性）**：分层动效引擎（静态页 → 深度分层 → 32 种分层动效 → GIF），阅读器内可开关与调节；⚠️ 仍在打磨中，后续继续优化。
- **底层与依赖**：material_ui 1.4.0 迁移（329 处 import + 兼容桥）、dynamic_color 解钉 1.8.1 → 2.1.0（莫奈链路验证）、弃用 API 全量迁移、震动反馈统一走官方 HapticFeedback、注释与文档统一中性表述（清理内部编号与示例源站名）。

### 📝 更新日志（v2.0.2 → v2.0.3）

> ✅ **正式版**。相对 v2.0.2 共 3 个提交、52 个文件改动，集中在**引擎健壮性、MD3 触感规范、下载与界面稳定性**。无破坏性数据变更，可直接覆盖安装（沿用同一签名密钥）。

🌕 中秋快乐，月圆人安。

### 🛠️ 引擎与源解析

- **JS 沙箱预置 atob / btoa**：`_jsContextPrelude` 预置 atob / btoa polyfill（解码语义对齐源脚本内嵌版，宽松剥离非法字符与尾部 `=`）；源脚本自带同名声明原样覆盖，既有源不受影响，新源可省略内嵌 polyfill。
- **meta 多跳全局存续**：`FlutterJsEngine` 新增 `_loadedScripts`，同一脚本每实例只评估一次（评估失败不缓存）；meta 多跳链各跳 `__processor` 不再重放整脚本，顶层 var 跨跳状态持续可见，符合「同一 JsEngine 内全局持续可见」约定。

### 🎮 界面与触感

- **按 Material 3 官方语义重构震动反馈**：`AppHaptics` 重写为 `tick` / `click` / `toggleOn` / `toggleOff` / `thunk` / `confirm` / `reject` / `gestureThreshold`；旧 `selectionClick` / `light` / `medium` / `heavy` 保留为兼容别名（约 200 处调用点自动映射）。
- **Android 原生端改用官方振动原语**：API 31+ 用 `VibrationEffect.Composition` 组合原语（`TICK` / `CLICK` / `THUD`，先 `areAllPrimitivesSupported` 检查），29+ 用 `createPredefined`，再退化为振幅单脉冲；保留 `vibrator.cancel()` 防队列滞留。
- **组件按规范挂载**：开关 / 复选框约 45 处 → `toggleOn` / `toggleOff`；滑块逐档 `tick`（松手确认）；单选 `tick`；下拉刷新 → `gestureThreshold`；长按 `thunk`（约 15 处动作入口）。

### 📦 下载与稳定性

- **SAF 下载修复**：`.cbz` 配 `application/zip` 被 provider 按 MIME 改写为 `.cbz.zip` 且 `rename` 被 ROM 拒绝，改用 `octet-stream` 创建即得正确文件名；`rename` 后备路径加重试与同名清理。
- **入场动画修复**：`Entrance._play` 由 `late final` 改 `late`，修复切 tab 重播时二次赋值抛 `LateInitializationError` 刷屏且重播失效。
- **书架历史**：年龄限制开启时自动隐藏 `mature` 源条目（展示层过滤，关闭即恢复）；新增 widget 测试与入场重播回归测试。

### 📝 更新日志（v2.0.1 → v2.0.2）

> ✅ **正式版**。相对 v2.0.1 共 2 个提交、15 个文件改动，集中在**下载 / 更新通道可靠性**与**图片保存、分享体验**。无破坏性数据变更，可直接覆盖安装（沿用同一签名密钥）。

### 📦 下载与更新

- **更新安装包完整性校验**：应用内更新此前无任何完整性校验，镜像返回 200 + HTML 错误页、服务器提前断流、本地截断残留三种情形都会产出坏包并被静默交付安装。本次发布资产解析 GitHub API 的字节数字段；下载完成后三重校验（流截断 / 字节数比对 / 文件头魔数），任一不过则删除坏文件自动换下一镜像重下；同名复用加入字节数比对；发起安装前二次校验。修复更新偶发「无法解压」（Fixes #13）。
- **Android 高版本下载路径修复**：`defaultDownloadPath` 在 `getExternalStorageDirectory()` 为 null 时回落应用文档目录；启动自修复分区存储下不可写的历史 `file_picker` 真实路径。

### 🖼️ 图片保存与分享

- **图片保存公共相册**：新增 `ImageSaver` + `nexhub/media_store` 原生通道，Android 10+ 经 MediaStore 写 `Pictures/NexHub`（免权限），桌面落下载目录；漫画阅读器与 RSS 图片「保存」接入。
- **图片分享修复**：漫画 / RSS 图片「分享」改用 `share_plus` 系统分享面板真分享图片文件（原仅复制本地路径）。

### 🎨 界面与体验

- **全局列表弹窗样式统一**：`bottomSheetTheme`（去阴影 + 圆角 + 抗锯齿裁剪）与 `popupMenuTheme`（去阴影 + 圆角），未显式传样式处自动继承。
- **防盗链源 403 修复**：修正 `_buildHeaders` 局部变量遮蔽章节页 Referer 参数，修复绑定型防盗链源保存 / 复制 / 分享 403。

### 📝 更新日志（v2.0.0 → v2.0.1）

> ✅ **正式版**。相对 v2.0.0 共 7 个文件改动，集中在**源解析健壮性、网络收藏脚本通道、视频解析稳定性**。无破坏性数据变更，可直接覆盖安装（沿用同一签名密钥）。

### 🔧 源解析与网络收藏

- **路由占位符数值运算**（`lib/core/models/plugin_config.dart`）：数值型占位符支持 `{page-1}` / `{page+1}` / `{page*30-30}`，运算符 `+` `-` `*` `/` 后接非负整数、按书写顺序从左到右求值（无优先级），结果负则夹 0。0 基分页用 `{page-1}`，JSON API 的 `offset` 分页用 `{page*30-30}` 一次算出。非数值占位符不处理。
- **网络收藏列表脚本通道**（`online_content_list_screen.dart` + `script_resolver.dart`）：`webFavorite.route` 指向 JSON 脚本端点时，经 `ScriptResolver` 抓取收藏列表并注入 `comments.login` 令牌，最多 200 条；HTML 源站维持原 `getHtml` 路径。
- **加入收藏脚本通道**（`web_favorite_action.dart`）：`webFavorite.add.route` 指向脚本端点时由源脚本完成多步请求 + 鉴权（先取作品 id 再 POST）；未登录提示先去源账号设置粘贴 Token；返回非空列表视为成功。
- **meta 协议链式多跳**（`script_resolver.dart`）：处理器返回仍是 meta 描述符时再走一跳（上限 4 跳），用于「先取 id 再提交」两步接口；单跳脚本无副作用。
- **`{detailUrl}` 直通 + 同源 http→https 升级**（`plugin_config.dart`）：模板恰为 `{detailUrl}` 且值为绝对地址时直接返回，避免 `https://base/http://real` 双 host 坏链；列表页同源 `http://` 绝对链接升级为 `https://`，规避 http 直连超时。

### 🎬 视频解析

- **脚本型视频路由优先**（`video_player_screen.dart`）：`hybrid` + 视频覆盖层 `type=='script'` 的源走脚本确定性解析，省去嗅探最坏 12s 等待、避开 Windows 内嵌浏览器崩溃高发区；脚本失败落回通用嗅探。
- **跨域直链 Referer 修正**（`video_player_screen.dart`）：抽取直链与源站不同域时改用捕获页自身 Referer，减少第三方解析站 / CDN 的 403。

### 📚 开发者文档

- `docs/developer-guide.md` / `docs/developer-guide.en.md`：占位符说明更新为「数值运算」，补充 `{page*30-30}` 与 `+ - * /` 左到右求值规则。

### 📝 更新日志（v2.0.0-beta.8 → v2.0.0）

> ✅ **正式版**。相对 beta.8 共 6 个提交，集中在**漫画图片加载与源解析健壮性**，并新增源声明式图片字节解密能力 `imageTransform`。无破坏性数据变更，可直接覆盖安装（沿用同一签名密钥）。

### 🖼 漫画图片能力

- **源声明式图片字节解密（`imageTransform`）**：部分图床对图片字节本身加密（浏览器端由站点 JS 解密渲染），只配防盗链头拿到的仍是密文。源可在 `imageTransform` 段声明「按 host 匹配 + 解密方式」，引擎在图片下载层统一解密——支持 `aes-cbc` / `aes-ecb` / `rc4` / `xor`，IV 支持文件头前缀 / 固定 / 全零，填充 `pkcs7` / `none`，密钥与 IV 支持 `utf8` / `base64` / `hex`；解密明文进磁盘缓存，保存 / 分享自动继承（9158d33）。
- **章节页 Referer 推导取图**：漫画章节页按当前页 URL 推导 Referer 取图，防盗链站点取图更稳（d387c46）。
- **图片收藏本地缓存**：图片收藏支持本地缓存，离线可回看（d387c46）。
- **分级注释对齐 16+**：分级注释与 16+ 分级标签对齐展示（d387c46）。

### 🛠 引擎与图片兼容

- **通用渲染与图片兼容增强**：通用渲染路径与图片格式兼容性增强，更多图源 / 图床可正常加载（c503ea0）。
- **抓取层 JSON 协商**：`getJson` / `postJson` 按 JSON 协商正确携带 `Accept: application/json` 并兜底反转义，修复部分站点 JSON 路由因协商返回 HTML 包裹转义 JSON 而解析失败（d0cd74d）。
- **Cookie 轮换站点图片修复**：配置 Cookie 轮换的源，图片不再陷入不停刷新（9d4098a）。
- **启动回填本地封面崩溃修复**：修复启动时回填本地封面导致的并发修改崩溃（e704c3c）。


### 💬 作者说明

- 作者高强度连续开发两三个月（常每日十小时以上）后到达 2.0.0 里程碑，将进入休息期；后续仍持续维护（修 bug、保稳定），但功能可能不大幅增长。详见 RELEASE_BODY.md《作者有话说》。

### 📝 更新日志（v2.0.0-beta.7 → v2.0.0-beta.8）

> ⚠️ **预发布测试版**。相对 beta.7 共 5 个提交，全部为界面 / 交互重构，未改动解析与数据逻辑。无破坏性数据变更，可直接覆盖安装。

### 🎨 视觉与微交互

- **统一设计令牌与微交互动画**：新增 `app_tokens` / `app_theme` 与 `app_animations`（作品卡片划入 / 悬停、数值变化脉冲 `AppValuePulse`、刷新指示器等），一批写死的尺寸改为设计令牌；设置-外观页重构（890b7c1）。
- **字号与间距更紧凑**：整体偏小字号、收紧间距，长列表滚动更轻松（890b7c1）。

### 🧭 导航与列表体验

- **滑动切换导航**：首页 / 分类支持左右滑动切换（9e43003）。
- **源列表更干净**：源管理列表去掉冗余 URL 行、源名称单行显示；源库添加栏两个输入框圆角统一（radiusMd）（9e43003 / ec64f0e）。
- **在线浏览对齐**：在线浏览的搜索与筛选布局左右对称；RSS 顶栏恢复；源列表分类条宽度平分（b75c8b0）。

### ✨ 细节打磨

- 历史按钮移至搜索旁、嗅探状态用彩色区分、添加栏整体改小；滑动改用 Offstage 优化，在线源浏览器界面精简（d389e7c）。
- 网络设置页代理模式切换由 `SegmentedButton` 改为 `AppValuePulse` 脉冲动画（纯 UI，无逻辑变化）（890b7c1）。

### 💬 作者说明

- 作者高强度连续开发两三个月（常每日十小时以上）后需要休息一段时间；后续仍会持续维护（修 bug、保稳定），但功能上可能不会有大的新增，节奏放缓。详见 RELEASE_BODY.md《作者有话说》。

### 📝 更新日志（v2.0.0-beta.6 → v2.0.0-beta.7）

> ⚠️ **预发布测试版**。相对 beta.6 共 1 个提交，是一次小而关键的修复更新：解决「应用内更新提示下载完成、装上的却是旧版本安装包」的问题。无破坏性数据变更，可直接覆盖安装。

### 🔄 应用内更新

- **修复误装旧安装包**：应用内更新下载的安装包改为按发布版本号分目录存放（`<缓存目录>/updates/<版本号>/`）。根因：部分平台资产文件名固定不带版本号（如 Android 通用包 `app-release.apk`），上一版下载残留的旧包与新版资产同名，被「本地同名文件直接复用」逻辑误认成新包——表现为秒显示下载完成、安装后版本号不变（8023242）。
- **安装包完整性校验**：复用本地已下载安装包前，按扩展名校验文件头魔数（APK/ZIP = `PK\x03\x04`、EXE = `MZ`），防御进程被杀等异常留下的截断残留（`deleteOnError` 仅覆盖 Dio 抛错路径，杀进程不经过）（8023242）。
- **旧版本残留自动清理**：新版本下载时 best-effort 删除 `updates/` 下其他版本的残留子目录（仅限该子目录内，不碰其他路径），避免缓存累积（8023242）。
- **兼容性说明**：Android `FileProvider` 的 `cache-path` 配置为 `path="."`（递归覆盖），子目录中的 APK 交给系统安装器不受影响；Windows 安装包文件名自带版本号，此前不受此 bug 影响，统一走新目录规则（8023242）。

### 📝 更新日志（v2.0.0-beta.5 → v2.0.0-beta.6）

> ⚠️ **预发布测试版**。相对 beta.5 共 8 个提交，是一次以 **RSS 订阅阅读** 为主的大型更新：RSS 从浏览页内的简单列表升级为独立的完整阅读模块（离线缓存 / 全文抓取 / 图片画廊 / 内嵌视频与播客 / 分组与 OPML / 站内搜索 / 系统通知），并修复了一批实机反馈的媒体加载与排版问题。无破坏性数据变更，可直接覆盖安装。

### 📡 RSS 订阅管理

- **绑定分类 / 移回全局**：订阅可在「全局订阅」与小说 / 漫画 / 影视分类之间绑定与解绑；全局列表显示全部订阅，分类页仅显示本分类（0fd4a18）。
- **分组（多值标签）**：一个订阅可属于多个分组，列表顶部水平滚动分组筛选条，支持新建 / 重命名（重名合并）/ 删除分组（仅去标记，不删订阅）（0fd4a18）。
- **OPML 导入 / 导出**：支持文件选择（`.opml` / `.xml`）与粘贴文本两种导入方式，导入前逐条勾选预览；导出按分组整理后经系统分享发出（0fd4a18）。
- **网站自动发现**：输入站点地址后抓取首页解析候选订阅源，未声明时再走常见路径探测，勾选即可添加（0fd4a18）。
- **favicon 回填**：订阅列表展示站点图标，自带图标优先、否则回退站点根路径 favicon，取不到时回退通用 RSS 图标（0fd4a18）。

### 📖 RSS 阅读体验

- **离线缓存 + 全文抓取**：打开文章自动抓取并缓存正文，断网可读；抓取失败回退离线内容并提示（0fd4a18）。
- **已读与收藏**：打开即标已读（已读条目整条置灰）、单篇星标收藏、跨源「RSS 收藏」汇总页（入口：设置 → 数据与账户）（0fd4a18）。
- **站内搜索**：单订阅内搜索与跨全部订阅的全局搜索，基于本地缓存离线可用，带命中计数（0fd4a18）。
- **图片画廊**：文章内图片点击进入全屏画廊，支持缩放、拖动、保存与分享（0fd4a18、901fc5c）。
- **阅读设置分门归类 + 夜间模式**：字号 / 行距 / 对齐 / 页边距等按类别分组，新增夜间模式并同步应用主题（c30118c）。
- **排版对齐与内容消毒**：列表与正文排版统一；正文渲染跳过脚本、内嵌框架、表单等元素，外链走系统浏览器并拦截不安全协议（901fc5c、05cd683）。

### 🎬 文章内媒体播放

- **视频内嵌播放**：文章内视频改为 16:9 内嵌播放，控制条进度 / 时长 / 底部定位修复并同步缓冲指示（901fc5c、6bf9f68）。
- **播放器能力对齐主播放器**：手势调节（亮度 / 音量 / 进度）、锁定控制条、画面比例切换、播放进度记忆（1eb5cb1、dee5388）。
- **播客与附件**：音频附件可在文章页直接播放（多音频切换、拖动进度）；视频 / 文件类附件提供「打开附件」（901fc5c、05cd683）。
- **图片 403 与音频 0:00 修复**：图片下载改走应用统一网络层并补来源标识，修复部分站点图片无法加载；修复音频类型识别失败导致时长显示 0:00（05cd683、901fc5c）。

### 🔔 更新提醒

- **系统通知**：新增「系统通知」开关，更新检测后聚合发一条系统级通知；Windows / Web 自动降级为应用内未读 badge（0fd4a18）。
- **充电时自动检测**：RSS 更新检测新增「充电时」触发条件，与「打开应用时」并存（c6f3c2d）。

### 🧩 格式兼容与解析

- **四格式支持**：RSS 2.0 / Atom / RDF（RSS 1.0）/ JSON Feed 均可解析，不再抛「不支持的格式」（0fd4a18）。
- **非 UTF-8 编码修复**：按 XML 声明与响应头探测字符集，正确解码 GBK 系列与 Latin-1 系列，修复乱码（0fd4a18）。
- **相对链接绝对化**：条目链接 / 封面 / 附件与订阅站点地址、图标地址统一按订阅地址补全为绝对地址（0fd4a18）。
- **条件 GET（304）**：携带 ETag / Last-Modified，服务端返回 304 时复用本地缓存，刷新不再重复下载（0fd4a18）。

### 🌐 网络与连通性

- **DNS 多地址逐个重试**：自定义 DNS / 钉 IP 解析出多个 IP 时按序逐个尝试，修复「浏览器能打开、应用连接超时」（c6f3c2d）。

### 🐛 其他修复与加固

- **抓取超时与缓存优先**：修复订阅刷新超时；列表改为先展示缓存、后台再刷新，打开更快（c6f3c2d）。
- **内嵌视频时序竞态**：改为点击播放后才创建播放器实例，修复偶发连接失败（c6f3c2d）。
- **订阅入口统一**：浏览页与设置页统一走同一套 RSS 订阅实现，删除早期重复的内部实现（0fd4a18）。
- **l10n**：净新增 151 条中英文案（2567 → 2718 条，无删减），覆盖长文阅读、附件、分组、OPML、搜索、通知等相关界面（多提交累计）。
- **依赖**：新增 `flutter_local_notifications ^17.2.0`（系统通知，Windows / Web 平台降级）与 `http ^1.6.0`（图片下载复用统一网络层）（0fd4a18、901fc5c）。
- **测试**：新增 RSS 解析与 OPML 单元测试（0fd4a18）。

### 📝 更新日志（v2.0.0-beta.4 → v2.0.0-beta.5）

> ⚠️ **预发布测试版**。相对 beta.4 共 1 个提交，集中修复**网络收藏多文件夹体验**与**源网络档案覆盖范围**。无破坏性数据变更，可直接覆盖安装。

### 📚 网络收藏（多文件夹）

- **文件夹切换修复**：修复文件夹列表恒为空（解析结果被误当 MediaItem 强转导致取不到数据），现在能正常列出各文件夹（92d6a3e）。
- **两级导航修复**：网络收藏改为「文件夹列表 → 作品」两级，修复「全部」点击无效、空文件夹无返回按钮（92d6a3e）。
- **文件夹条目数**：文件夹卡片显示该文件夹下的条目数（92d6a3e）。

### 🛰️ 网络与连通性

- **源网络档案统一下发**：评论、标签浏览、收藏列表现在统一应用源声明的网络配置（SNI / 钉 IP / 自定义 DNS），修复这几类页面因未走源网络档案而连接失败的问题（92d6a3e）。

### 🐛 修复与加固

- l10n：新增「返回文件夹」文案（92d6a3e）。

### 📝 更新日志（v2.0.0-beta.3 → v2.0.0-beta.4）

> ⚠️ **预发布测试版**。相对 beta.3 共 20 个提交，以**跨语言翻译可靠性与可用性 overhaul**为主，并对**网络连通性、收藏、下载、更新通道、源库**做了大量加固。无破坏性数据变更，可直接覆盖安装。

### 🌐 翻译（跨语言阅读）

- **翻译接口主备容灾 + 健康熔断**：主端点失败自动切备用端点，连续失败临时熔断并恢复探测，降低 AI 接口偶发 5xx / 超时导致的整段失败（1764607）。
- **章节翻译断点续译**：按块写入检查点，中断后可从断点继续，避免重翻整章（532c7c9）。
- **术语表注入 + 统一提示词管线**：专有名词跨段一致，多书共享术语表；翻译提示词统一收口（9c18011）。
- **可选润色 + 证据驱动审校**：译文可选二次润色，关键句附原文证据便于核对（1c59adc）。
- **书籍预扫描**：进翻译前生成章节摘要 + 全书总览注入，长书上下文更连贯（5204e53）。
- **可复用译文资源导出**：译文导出为可复用资产（f59fb72）。
- **漫画页翻译气泡回填渲染**：译文气泡按版面回填，翻页残留更少、覆盖更准（9e4893f）。
- **视频整片离线字幕翻译 + 双语导出**：整片字幕离线翻完并导出双语字幕（eba1dd7）。

### 🔄 更新通道

- 下载候选链降级重试、测速严格校验、自定义镜像健壮性增强（5b47eca）。上次 beta.3 修复测试版通道识别，本次修复候选链与测速。

### 🛰️ 网络与连通性

- **同站请求串行化 + 智能退避**（防限流）：per-host 异步串行队列，杜绝并发扎堆触发 RST；重试按错误性质区分——connectionError 补重试、connectionTimeout（限流挂起）单补 + 长退避，避免给已限流站点火上浇油；修复流式下载重定向连接泄漏（71bc7f1）。
- **网络收藏修复**：修复列表走错解析入口导致的空白（源声明 `listEntry` 走正确入口，acf1530）；应用内文件夹切换 + 选夹添加（9cbc49c）；错误不再静默吞，改为错误态 + 重试入口。
- **e-hentai 登录粘贴 Cookie 归一化**：粘贴任意常见格式都能正确登录并解析（4a41c5d）。

### 📚 收藏 / 下载

- **收藏修复**：详情页无法收藏、图片收藏持久化丢失修复；收藏弹窗新增「收藏本章」（d6ae661）。
- **下载修复**：遗留产物按条目隔离，meta 写入失败回退下载根目录（b6fc0f7）。

### 🧩 源库

- 年龄限制下源库自动隐藏 18+ 源，源管理移除隐藏提示；全应用补齐触感反馈（416282d）。

### 🐛 修复与加固

- 修复对话框 `TextEditingController` 退场动画期被释放导致的连锁崩溃（a3d29ae）。
- 视频后台播放通知初始化失败修复，移除 `demo_multi_line` 死引用（442ec0b）。
- 构建链升级 Gradle 9.1.0 / AGP 9.0.1 / Kotlin 2.3.20（36a0f93）。
- `gen_icons.py` 输出路径统一走 `out_path` 校验（13d3215）。
- 文档：新增「翻译进阶」章节与引导入口（03f2cc5）。

### 📝 更新日志（v2.0.0-beta.2 → v2.0.0-beta.3）

> ⚠️ **预发布测试版**。相对 beta.2 共 8 个提交，以**漫画页翻译 + 视频字幕实时翻译**两大跨语言阅读能力为主，并对**更新通道、网络连通性、翻译稳定性**做了大量加固。无破坏性数据变更，可直接覆盖安装。

### 🌐 翻译（跨语言阅读）

- **漫画页翻译**：漫画阅读器翻页自动对当前页做视觉 OCR + 翻译，译文气泡按视口 / 宽高比 / 阅读模式映射叠加；按「作品 | 章 | 页 | 语言」缓存；长按菜单与阅读设置面板开关（按作品记忆），失败可重试。
- **视频字幕实时翻译**：字幕面板开关（跨会话记忆），节流读取播放器字幕逐句翻译；无字幕时截帧画面 OCR 兜底；译文底部覆盖层可选显示原文；按「语言 | md5」持久缓存。
- **AI 设置页**：新增漫画翻译 / 视频翻译接口卡片（留空回落通用翻译），设置内搜索可达。
- **翻译稳定性全套加固**：漫画页翻译并发信号量（上限 2，缓存命中不占槽）避免快速翻页触发 429；视频 OCR 兜底防重入；字幕单句指数退避重试（最多 3 次）；小说整章批量翻译预算保护（超阈值分块）；翻译缓存容量上限（各 5000 条）+ 设置页展示条数 / 一键清空；异常归一为连接 / 超时 / 其他三类；OCR 兜底轨道检测避免误触发；图片缩放收口并正确释放解码器。

### 🔄 更新通道

- 版本比较改为 SemVer：同核心版本按预发布段逐段比较，修复测试版通道「beta.1 → beta.2 被判为已最新」收不到更新；
- 正式版 > 预发布，alpha < beta < rc 按 SemVer 排序，可逐级升级；新增预发布识别（按 tag），稳定版通道增加 tag 兜底；测试版通道描述更新为含 alpha / beta / rc。

### 🛰️ 网络与连通性

- **运行时 SNI 控制**：默认 SNI 取域名；「-」表示免 SNI（绕 SNI 封锁）；支持 `.example.com` 后缀通配按站点覆盖；仅对直连 https 生效；设置页新增域名 → SNI 映射编辑器与「测试 SNI 握手」；SNI / ECH 文案据实改写。
- **直连 TLS / 端口修复**：https 直连补全 TLS 握手；尊重显式端口（此前带端口源被连到 443）。
- **DNS 解析后缀**：源只声明后缀，运行时各设备用自身 DNS 现算地址，配置文件不含 IP，便于公开发布社区源；四模式查询改用「主机 + 后缀」，失败回退原主机，支持作用域命中 / 子域通配，IPv4 优先 + 同族轮换规避污染掺入的不可路由 IPv6；多条 Hosts 全部收集并轮换；修复源级网络覆盖保存时丢失后缀。
- **源级网络覆盖沿用源自带配置**：导入自带 network 块的源后无需重配；清除自定义覆盖回落源自带块（而非全局）。
- **无头静默抓取跟随源网络**：静默抓取跟随源 hosts / DoH / 代理；接入 Cloudflare 挑战检测与可见验证页，并绕行 DNS 污染。

### 🧩 源解析能力（面向源作者）

- **路由占位符偏移**：`{page-1}` / `{page+1}`；仅对纯整数变量生效，负偏移夹到 0，非数值原样保留；解决「第 1 页取不到 / 翻页重复」。
- **meta 批量预取**：源可返回 `__fetchUrls` 数组（配合 `__fetchConcurrency`，默认并发 6、上限 16），引擎并发抓取后把响应数组交给 `__processor` 同步处理；单条失败该位置填 null，不中断整批。
- **分类键名容错**：分类读取兼容 title / name / type_name。

### 🐛 其他

- 配套文档与测试同步更新，覆盖上述翻译 / 更新 / 网络 / 源解析能力。

> ⚠️ **beta 已知待做 / 未完全验证**：漫画页翻译与视频字幕实时翻译的效果依赖 AI 接口质量与网络环境；SNI / 免 SNI 在部分站点仍需实测；ECH 直连仍不可行（Dart TLS 栈限制）。升级如遇问题请到 Issues 反馈。

### 📝 更新日志（v2.0.0-beta.1 → v2.0.0-beta.2）

> ⚠️ **预发布测试版**。相对 beta.1 共 107 个提交，以**三大阅读器体验增强 + 大量实机修复**为主：小说阅读器补齐双页 / 翻译 / AI 配图 / 内容编辑 / 云同步 / 便携格式解析等；漫画阅读器新增夜览 / 睡眠定时 / 资源内存优化；播放器新增超分辨率 / 弹幕发送 / 缓存降级 / 错误重试 / 声明式菜单，以及系统画中画与投屏的完整生命周期、桌面端画中画等。本版为 beta 测试，可能有个别未发现的 bug，建议反馈问题。无破坏性数据变更，可直接覆盖安装。

### 📚 小说阅读器（大量新功能）

- **双页模式**：宽屏翻页模式下左右并排双页，如摊开的书，进度以左页为准。
- **整本页码**：页眉 / 页脚新增「整本页码」槽位，跨章累计全书页位（部分校准以 + 标注估算）。
- **双语 / 段落翻译**：接入 AI 翻译（OpenAI 兼容），原文 / 译文对照面板，译文按书缓存；导出时附 `_段落翻译` 附录。
- **AI 配置页**：翻译 / 配图等 AI 能力集中配置（模型、密钥、接口地址），双语 / 段落翻译设置并入同一页。
- **AI 章节配图**：根据章节内容生成插图，以插图行插入本章，重载即图文混排。
- **AI 阅读总结 / 内容摘要**：按全书或章节生成摘要，快速回顾剧情。
- **内容编辑**：阅读器内直接改正文并保存，已编辑章节带角标、可「恢复原文」。
- **墨水屏主题**：选中墨水屏预设时正文炭灰 + 朱批强调色联动，夜间自动回退亮色文字。
- **书源 JS 简繁函数**：源脚本可直接调用 `t2s()` / `s2t()` 做简繁转换（与阅读器正文转换同语义）。
- **压缩包批量导入**：支持 zip / cbz / rar / 7z 归档内 txt / epub 解包入库，自动解析书名 / 作者。
- **便携文档解析**：新增 Mobi / PDF 文本层解析（纯 Dart，无需额外依赖）；UMD 暂无可靠样例，暂明确提示不支持。
- **阅读进度细粒度云同步**：WebDAV 逐书单文件同步，退后台静默上传，冲突自动裁决。
- **EPUB 导出自定义模板 + WebDAV 上传**：自定义 CSS / 封面 / 简介，导出产物可一键上传到 WebDAV。
- **划线 / 高亮 / 摘录 / 分享**：选区高亮 + 摘录笔记 + 文艺分享卡片；支持换源重定位，随 EPUB / TXT 导出附带。
- **在线多音色朗读**：可自定义 HTTP 朗读接口接入云端多音色；分句器按引号 / 冒号判旁白与角色，预下载 1–8 并发，失败以静音占位降级并自动续章。
- **朗读通知栏控制**：TTS 通知栏显示播放 / 暂停 / 上句 / 下句。
- **阅读中预下载**：读到阈值后后台预下载后续章节，离线可读。
- **平滑自动翻页**：可按间隔平滑推进，滚动推像素 / 翻页推过渡进度。
- **书签角标自定义图**：可为书签设置自定义角标图标。
- **书架未读角标 / 新章提示**；排序按最新章时间 / 中文拼音序。
- **繁简转换增强**：搜索标注与结果应用繁简转换，支持词组级最长匹配与排除词表；本地书文件名自动解析书名 / 作者。
- **长正文多页并发抓取**：目录多页（nextContentUrl）并发保序拼接，加快大章加载。
- **翻页动画与手势**：6 种动画、下滑切书签手势、音量键翻页。
- **滚动模式图文增强**：滚动正文两端对齐 + 插图 banner / card 与对齐。

### 🖼 漫画阅读器（增强 + 优化）

- **夜览暖色盖层**：独立开关 + 强度滑杆，暗光阅读更舒适。
- **睡眠定时**：按分钟（15–90）或按话数（1–3）双模式。
- **资源 / 内存优化**：归档临时目录退出回收、预载 / 渲染窗口淘汰、图片缓存按内存预算 + 磁盘清理入口、退后台冲刷进度防进程被杀、条漫解码限幅。
- **双击三态循环**、**E-Ink 刷新**、**ICC 校色**（6 种色彩预设）、**自动收藏封面**。
- **预加载数量可配（1–16）**、键盘快捷键补全、鼠标滚轮速度可调、鼠标光标反馈、放大态边缘滑动切页、缩放锚点可配、图片加载失败重试。

### ▶ 影视 / 播放器（增强 + 稳定）

- **超分辨率（Anime4K）**：效率 / 质量两档，无清晰度源时提升观感（按需开启，注意性能）。
- **系统画中画完整生命周期**：进入时记录播放位置、退出后续播，小窗三动作（播放 / 暂停、弹幕、快进），不满足条件不进入。
- **投屏完整生命周期**：投屏中与设备位置双向同步、错误可上报、断开自动暂停。
- **桌面端画中画**：改用缩小窗口置顶的小窗，可拖动，关闭后恢复原窗口。
- **弹幕发送上传**：登录弹弹play 后可发送弹幕（未登录就地登录，成功自动续发）。
- **缓存策略降级**：蜂窝网络 / 低内存设备自动降档缓存，切换即时生效。
- **错误分级重试**：分级超时 + 初始 / 切集自动重开自愈，减少卡死。
- **声明式播放器菜单**、**字幕按视频记忆**（外部字幕 / 样式按 URL 记忆）、**防重叠轨道算法**、**seek 后弹幕位置稳定**。
- 播放器抽象层与异步会话取消统一，播放页拆分为多个模块文件，提升稳定性与可维护性。

### 🔗 跨类型 / 书架 / 图库

- **跨作品待读队列**（小说 / 漫画）：阅读器三点菜单「加入 / 打开队列」，书架收藏长按也可加入，打开自动移出。
- **统一图片收藏图库**：播放器截图 / 小说插图 / 漫画分镜统一入库，缩略图带来源角标。
- **书架排序 / 分类筛选**：按最新章时间 / 拼音序排序，分类按实际格式派生并隐藏无文件项，支持手动拖拽。
- **图库**：文件夹 + 多选、预下载接入正式下载、筛选收起、手机适配。


### 🔐 源登录 / 验证

- **源登录 API Key 模式**：登录面板按源配置自动显隐账号 / 密码 / API Key。
- **内嵌 WebView 登录 + 手动获取 Cookie 回灌**：登录改内嵌浏览器，浮动按钮手动回灌 Cookie。
- **Cloudflare 验证修复**：验证域改用移动 / 完整浏览器 UA，修复 turnstile 600010。
- **弹弹play 新用户注册**：未注册用户可在应用内直接注册弹弹play 账号，与账号页整合。

### ⚙️ 设置 / 引导 / 更新

- **设置体系整理**：设置页结构重新归类，新增独立的「更新设置」页（更新检查 / 下载 / 提醒等）。
- **设置搜索补全**：内联设置弹窗的搜索也能命中全部具体设置项。
- **内容与源改名规则**：可自定义内容名 / 源名的改名配置与网络相关设置。
- **新手引导改版**：引导页内容与流程更新；操作时增加轻震动反馈。

### 🐛 其他修复与加固

- 封面偶尔丢失修复；条漫上翻跨章无缝衔接（不再瞬移 / 闪帧）。
- 本地漫画阅读进度全面恢复：切话 / 回目录 / 点击退出 / 重进四类入口都能续读。
- 加密源视频下载小概率解析失败修复；单章 / 单集下载进度显示修复；横屏上滑取消 seek 失效修复。
- 翻页模式正文溢出显示区、导致页底文字被裁的排版问题修复。
- 本地导入视频无封面修复；划线颜色自定义 / 工具栏溢出 / 点击退出等小说阅读器多项打磨。
- 分类首屏冷启动自愈并预载首个分类，避免弹错；历史记录「隐藏」软删除保留进度。
- 构建侧同步 CI 的 Flutter 版本并钉定 PDF 依赖版本。
- 大量播放器 / 漫画 / 小说阅读器交互与稳定性修复。

> ⚠️ **beta 已知待做 / 未完全验证**：超分辨率画质与性能档位、弹幕发送与 token 过期路径，以及投屏 / 画中画在部分机型与桌面环境的表现，仍需真机验证；进度条拖拽帧预览经评估暂不实现。升级如遇问题请到 Issues 反馈。

---

### 📝 更新日志（v1.2.0 → v2.0.0-beta.1）

> ⚠️ **预发布测试版**。相对 v1.2.0 共 44 个提交，是一次大型更新：底层升级到 Flutter 3.47、**小说 / 漫画 / 影视三大模块大量新功能与实机修复**、并新增 **Legado（阅读）格式书源导入兼容**。本版为 beta 测试，可能有个别未发现的 bug，建议反馈问题。无破坏性数据变更，可直接覆盖安装。

### 🛠 底层升级：Flutter 3.32.0 → 3.47.0

- 升级 Flutter / Dart 到 3.47 稳定版，构建链同步对齐（Java 17 / AGP 8.11.1 / Gradle 8.14 / Kotlin 2.2.20）；**最低 Android 版本仍为 7.0（API 24），不变**。
- 代码层 API 迁移（`withOpacity`→`withValues`、`surfaceVariant`→`surfaceContainerHighest` 等），Material 3 适配更规范。
- 升级后 Windows 桌面端增量构建缓存清理（字体 / 资源打包更稳）。

### 📚 小说阅读器增强（大量）

- **Legado（阅读）格式书源导入兼容**：支持导入 Legado 书源（JSON / XML / NDJSON），自动转成本地源 JSON；兼容其 `@css/@xpath/@json/@js`、`##` 正则替换、`@put` 变量、复合规则、目录 / 正文分页、分类（explore）复用搜索规则、`subContent` 分段正文、`formatJs/preUpdateJs`、`imageStyle/imageDecode` 等语法；网络导入对纯文本源（type=0）五链路（搜索 / 发现 / 详情 / 目录 / 正文）打通。
- **书内搜索重构**：结果携带章内字符偏移，跨章也能直接跳到命中页（不再只落到章节首页）；全书搜索由串行改 6 路并发并按章序归并，面板存活期内缓存已拉正文；段内一词多现逐条列出（此前每段只报首现）；单次结果上限 300 条防列表卡顿；正文与关键词都按阅读器繁简口径转换后再匹配（屏显简体、原文繁体时也能用简体词搜到）；搜索中显示「已搜索 N/M 章」进度。
- **阅读总结 / 速览**：新增离线抽取式摘要 + 云端 AI 摘要（模式可切），快速回顾全书脉络。
- **进度恢复修正**（重要）：翻页进度改为「章内字符偏移」，抗字号 / 边距变化；修复「翻到首页退出重进回退到上一章末页」；退出 / 切后台自动落盘，不再丢失位置。
- **音量键翻页**：默认开启（与漫画一致），手机侧键翻页。
- **滚轮翻页**：翻页模式下鼠标滚轮翻页（可反转方向）。
- **TXT 内部章节细化**：导入的 TXT 由「按双换行分段」改为逐行扫描，段落间只有一个换行的文本不再整本塌成一章；标题规则增强（英文 Chapter 支持阿拉伯数字与英文拼写数字、中文数字补「两」、「前言 / 终章 / 结语」等固定名）；标题行三重校验（非空、行长 ≤40、相邻间隔 ≥500 字）过滤误判；首个标题前的长正文独立为「前言」章；全书零命中时按约 10KB 在段落边界兜底硬切，超 100KB 单章二次切分；阅读器接入章节结构（与 EPUB 同构），目录 / 上下章导航 / 章节级进度与书签可用。
- **EPUB 导出内嵌插图**：导出的 EPUB 正确携带插图。
- **下载繁简转换**：下载产物应用简繁转换设置。
- **朗读（TTS）修复**：连续续读、点按段落立即切换、ListTile 断言洪水修复。
- **GBK / GB2312 站点乱码修复**：自动探测 HTML `<meta charset>`，gb2312 / gbk 站点书名、作者、章节标题与中文章节 URL 不再乱码（常见书源类站点可用）。
- **某书源反爬兜底**：源声明 `useWebview` 时，被 Cloudflare 类拦截的页面改走真浏览器取渲染后 HTML 回灌解析。
- **标题行溢出 / 字号拖动防卡死、目录分卷分组**等细节打磨。
- **搜索历史**：记录并快速复用近期搜索词。
- **已下载章节标题显示修复**：下载到本地的小说不再把章节标题显示成内部文件名。
- **搜索按钮卡退修复**：阅读器搜索按钮在部分布局下触发崩溃的问题修复。
- **替换规则 / 高亮规则**：排版期正文净化（pattern / 替换 / 正则）与高亮（字色 / 背景 / 下划线），书籍级开关，变更不重拉全书。

### 🖼 漫画阅读器增强（大量）

- **书签**：为当前页加书签，书签列表可跳转 / 删除。
- **图片收藏图库**：长按 / 右键图片「保存」，归入图片收藏，集中查看。
- **自然排序**：本地漫画 / 归档按自然顺序（2.jpg < 10.jpg）正确排序，不再字典序错乱。
- **自动下载**：阅读中自动预下载后续内容（>阈值触发），离线更顺。
- **缩放倍数指示**：缩放时显示当前倍数。
- **顶栏章节链接绝对 URL**：顶栏章节地址按绝对 URL 判定，拼接更正确。
- **全屏快捷键仅绑 F11**：F 键不再抢占全屏，避免误触。
- **音量键翻页**：手机侧键翻页（与小说一致）。
- **连续阅读 7 项修复 + 多项实机修复**：本地漫画连续阅读、双击缩放三态、自动翻页 / 滚动、首屏单图进度、条漫导航连续性、自动滚动触顶卡顿、设置面板关闭丢改动等一大批实机问题修复。
- **聚合本地回上一话末页修复**：本地聚合漫画回上一话精确落末页。
- **双击缩放开关修复**：「双击缩放」设置项此前不响应开关，现已正确生效。
- **桌面端真实全屏与键盘快捷键**：window_manager 接管全屏（F11 进入 / Esc 退出）；方向键 / PageUp·Down 翻页、± 缩放、N·P 上下话；图片区右键呼出操作菜单。
- **缩放手势一组修复**：条漫未放大时也能双指捏合发起缩放（跨页同样生效）；放大后单指点击不再误触发翻页 / 导航；双击不再同时触发「翻页 + 缩放」；双击缩放锚点改为手指点击点而非屏幕中心；缩放回 1x 后清除残留平移偏移；放大后平移带边界夹紧；翻页前自动重置缩放。
- **进度写入可靠性**：退出阅读器时先把防抖中待写的进度落盘再取消定时器，不再丢最后几秒；恢复进度期间屏蔽滚动回写，避免污染存档。
- **亮度双轨**：亮度为正时写系统亮度，为负时把系统亮度压到最低再叠加黑遮罩，暗光下可读更低。
- **条漫负 margin 崩溃修复**：升级 Flutter 3.47 后条漫负 margin 触发框架断言崩溃，已修复。

### ▶ 影视 / 播放器增强（大量）

- **多源自动选源 + 故障回退**：进集 / 切集按记忆线路优先解析；某线路失败时自动轮换下一个候选并提示，全试过才报「链接失效」。
- **跨作品播放队列**：更多菜单「加入队列 / 下一部 / 队列管理」，跨作品自动连播；启动可恢复最近队列；支持本地 / 直连视频入队。
- **后台播放 + 通知栏**：接入前台媒体会话，锁屏 / 切后台继续播放并显示通知控制（音频类内容）。
- **画中画生命周期**：进 / 出画中画恢复位置与续播。
- **跳过片头 / 片尾**：自定义跳过区间，自动跳过。
- **自动连播倒计时**：一集结束前显示倒计时并自动连播。
- **睡眠按集数**：按剩余集数定时停止，而非仅按分钟。
- **双击 seek 累加**：连续双击累加快进 / 快退（±Ns 指示）。
- **底部细进度条**：控制栏隐藏时显示 2.5px 细进度条。
- **弹幕同文本去重**：5 秒窗口内相同弹幕合并，不再刷屏。
- **本地视频封面（文件夹优先 + 截帧）**：优先用文件夹封面 / 同名图，否则静音截首帧生成封面；Android SAF（content://）导入的视频也能生成封面。
- **横滑取消手势**：横滑 seek 中明显上下偏移可取消跳转，有触觉反馈。
- **m3u8 可下载**：HLS 流支持分段拼接 .ts 下载（变体流与初始化段已处理）；加密分片仍需密钥，保持已知限制。
- **控制栏隐藏租约**：拖动进度条或打开菜单 / 面板时「持有」控制栏，期间不自动隐藏，释放后重启计时。
- **双击防抖**：双击后 600ms 内屏蔽单击，避免三分区误触。
- **网络测速显示**：缓冲时实时显示网速（MB/s），无此能力自动隐藏。
- **本地 / 直链视频自动播放**：打开本地与直链视频不再停在暂停态，行为与在线路径一致。
- **横滑 seek 方向修正**：横滑方向此前与双击快进相反（右滑反而快退），现已统一。
- **画面比例真正生效**：容器不再固定 16:9，改为跟随比例设置，4:3 与填充模式视觉正确。
- **切集失败不再静默**：切集失败会回滚到原来的集并给出提示，不再停留在「新集索引 + 旧画面」。
- **退出前进度不丢**：退出 / 切后台时最后几秒的进度能正常保存（此前会静默丢失）。
- **睡眠定时到点状态同步**：到点后界面同步为暂停态，并取消控制栏自动隐藏。
- **错误清缓存重连与弹幕稳定**：加载失败附「清除缓存」动作避免过期直链假死；分级超时 + 切集自动重开自愈；弹幕 seek 后位置稳定、tick 性能优化不再卡顿。
- **播放器内部健壮性修复**：重试不再泄漏旧播放实例；初始化各阶段补齐生命周期复查；播放位置回调 250ms 节流避免整页重建；线路名为空时走统一翻译；投屏断连改为可等待，快速重进不残留会话；切集时的弹幕加载错误提示与首次加载一致。
- **退出 / 切换稳定性与弹幕崩溃修复**：播放器进入 / 退出稳定性、弹幕加载崩溃、退出后快速重进崩溃、播放中崩溃防御等一大批修复。
- **播放位置记录限流**：按作品维度只保留最近 50 条位置记录，避免长期积累膨胀。
- 画面比例、投屏握手超时回滚、线路切换恢复原位置、睡眠定时跨集保留、弹幕增量注入等交互打磨；弹幕源并行竞争取最快返回并缩短超时。

### ⬇ 下载 / 源 / 首页 / 导入

- **应用内版本升级**：设置内检查新版本、显示下载进度百分比、镜像列表增强。
- **下载进度中间值修复**：HLS 分片 / 直链 / 小说三类下载都能报告真实中间进度，不再只跳 0% 与 100%。
- **shuyuan（Legado）导入**：见上「小说阅读器」；非文本类型源（音频 / 图片 / 文件 / 视频）标为「类型不支持」不勾选。
- **PluginConfig author 字段**：源可声明作者信息。
- **书源合规去标示**：源格式兼容描述中性化。
- **某书源 WebView 兜底**：见上「小说阅读器」。

### 🐛 其他修复与内部加固

- 新手引导、软件公告弹层适配小屏 / 横屏并加 SafeArea。
- 运行日志体系升级（分级 + 自动采集下载 / 解析 / HTTP 错误），shuyuan 链路补日志便于排查。
- 核心入口 / 导航 / 存储 / 服务整理；构建与工程配置稳定性提升。
- UI_BASELINE.md 移出 git 跟踪（保留文件）；RELEASE_NOTES 去重整理；文档瘦身（公开文档白名单）。

> ⚠️ **beta 已知待做 / 未完全验证**：后台播放 / 画中画的系统级行为需在真机验证；Legado 高级特性（如个别 JS 规则语法）可能仍需个别打磨；视频清晰度的手动切换、进度条帧预览暂未实现。升级如遇问题请到 Issues 反馈。

---

### 📝 更新日志（v1.1.0 → v1.2.0）

> 相对 v1.1.0 共 20 个提交，重点是**本地内容（下载 / 导入）体系稳定性大修**与**三大阅读器体验增强**：Android SAF 下载写入、本地视频 / 漫画 / 小说打开、大文件加载、EPUB 章节解析、下载落盘等此前反馈的痛点集中修复，并新增「运行日志」便于反馈排障。

### 📥 本地内容导入 / 解析增强

- 新增**文本编码自动识别**，提升本地 TXT / 无 BOM 文件的解析正确率，减少乱码。
- **EPUB 导入更稳**：目录文件（toc.ncx）不再混入正文；支持按 `class="chapter"` / `class="part"` 等常见写法切分章节，解决「整本只出一章」；Android SAF 文件无扩展名时按 MIME 类型兜底识别，文件夹为空的误判大幅减少。
- 本地文件夹扫描更健壮：单个子目录读取失败不再中断整次导入。

### ⬇ 下载管理增强 + Android SAF 文件系统

- **Android 下载路径**：改用系统文件夹选择器（SAF），默认下载目录在 Android 上正确可用；可在「设置 → 下载」重新选择。
- 修复 Android SAF 下载后**文件名被系统改写**（如 `.cbz` → `.cbz.zip`）导致下载内容打不开的问题；写入后自动回读校验、改名并清理残留文件。
- 修复下载任务 ID 含链接斜杠导致**写入 / 读取路径错乱**（重下即可生效）。
- 下载失败不再「看不见」：失败任务在下载列表正常显示，并新&#x589E;**「运行日志」页**（设置 → 高级）集中查看下载 / 解析 / 网络错误，反馈 bug 时可一键复制。

### 📚 小说阅读器增强

- **大 EPUB / TXT 加载卡顿大幅改善**（移除分页热路径瓶颈），超大章节也能流畅翻页。
- **本地小说下载落盘改造**：改为**逐章独立 TXT 文件 + 插图 images/ 子目录**，根治「分两批下载只显示一章」；默认下载格式由 EPUB 改为 TXT（更通用、可直接打开）。
- 本地小说点击统一走文件夹扫描阅读，逻辑更一致；EPUB 章节跳转更顺。

### 🖼 漫画阅读增强

- 本地漫画 / 图片导入与阅读体验打磨（阅读页操作、看图菜单等）。

### ▶ 影视 / 播放器增强

- 修复**本地下载视频（含 Android SAF / HLS .ts）一直加载、无法播放**的问题。
- 视频下载改&#x4E3A;**「先嗅探真实地址、再下载」**；修复 HLS 分片下载与单分片超时，下载成功率更高。
- 影视首页浏览 / 搜索体验打磨。

### 🔌 抓取 / 源 / 首页与导入流程

- **HTTP 抓取增强**：同源 Referer 兜底等，提升防盗链站点的连通与下载成功率。
- **源即插件系统增强**：源加载 / 图片 / 管理面板更稳定。
- **首页与导入流程增强**：本地导入入口、本地文件查看器（图片 / 视频 / 文本）体验打磨。
- 书架组件修复。

### 🐛 其他修复与内部加固

- 修复用户反馈的多个问题。
- 新手引导、软件公告弹层适配小屏 / 横屏，并加 SafeArea 防止被导航栏 / 刘海遮挡。
- 运行日志体系升级（分级 + 自动采集下载 / 解析 / HTTP 错误），反馈排障更轻松。
- 核心入口 / 导航 / 存储 / 服务整理；构建与工程配置稳定性提升。

---

### 📝 更新日志（v1.0.0 → v1.1.0）

本版相对 v1.0.0 共 7 个提交，核心是**本地内容导入体系**：小说 / 漫画离线内容从「仅图片与 TXT」扩展为 **EPUB / PDF / 多格式漫画归档 / 整文件夹 / Android SAF** 的完整导入链路，同时**设置搜索升级为 226 项全覆盖 + 精确滚动定位**。

### 📥 本地小说：EPUB 支持（核心）

- 小说阅读器新增 **EPUB** 导入：应用内直接解析 OPF / XHTML 生成章节结构，无额外依赖；TXT 继续支持。
- 导入路由修正：.txt / .epub 正确分派到小说阅读器，章节切换、进度保存与在线章节一致。

### 🗂 本地漫画：PDF + 多格式归档 + 文件夹聚合（核心）

- **PDF 漫画**：每页渲染成图片复用现有漫画看图管线（`pdfx` 原生引擎），首次打开逐页渲染、之后复用缓存；支持封面预览与按页序阅读。
- **漫画归档多格式**：新增 `.cbr / .rar / .7z / .cb7 / .cbt` 支持（纯 Dart 解压，含 RAR5），原有 `.cbz / .zip` 继续可用；按图片路径自然排序，页码顺序正确；单张图片解压上限保护防解压炸弹。
- **文件夹导入聚合**：选择目录后询问「合并为整部（文件夹 = 一部作品，内部文件 = 章 / 话）」或「逐文件分别导入」；聚合条目复用在线章节导航（目录 / 上下章）。
- **Android SAF 文件夹导入**：解决 `file_picker` 在 Android 返回 `content://` 目录无法读取的问题——递归枚举目录树、缓存为本地文件后复用全部读取管线，选中目录即能导入。
- 漫画 / 影视 / 小说三个书架「本地」分段顶栏导入入口常驻，随时导入不迷路。

### 🔍 设置搜索：226 项全覆盖 + 精确滚动定位

- 设置项注册表覆盖 **226 条真实设置项**，搜索结果不再只跳到设置页，而是**直接滚动到具体那一项**（如搜「主题色」直达自定义取色器那一行）。
- 新增滚动定位机制（`SettingsAutoScroll`）：懒列表自动扫掠构建锚点，命中后平滑滑入并叠加高亮脉冲，增强「灵动感」。

### 🔧 其他体验与内部加固

- Bangumi OAuth 授权对话框增加加载进度条与圆角样式，加载状态更直观。
- 软件公告服务与设置页内部逻辑梳理，减少重复渲染。
- 清理 .gitignore 重复条目；公告 ID 随版本更新。

---

### 📝 更新日志（v0.5.1 → v1.0.0）

本版相对 v0.5.1 共 1 个提交，重点是**新手引导扩展、软件公告系统、Bangumi 登录重写修复**，以及若干界面收敛与体验优化。

### 🧭 新手引导（Onboarding）扩展为 6 页（核心）

- 首次启动走完引导再进主页：欢迎 → 添加源 → 关联 Bangumi → 隐私与合规 → 基础设置（外观主题 / 界面语言）→ 授予 Android 权限。
- 引导内含隐私声明：「你的源、凭据与浏览记录只保存在本机，不上传任何服务器；应用不写死任何密钥。」

### 📢 软件公告系统（全新）

- 远程公告经 jsDelivr CDN 加速（失败自动回退官方源），首帧后弹出未读公告；新增 `SoftwareAnnouncementService` / `SoftwareAnnouncementDialog` 与 `assets/announcements.json`。

### 🔐 Bangumi OAuth 登录重写（修复卡死）

- 从独立内置浏览器窗口改为嵌在对话框里的 WebView；修复「授权后返回时回调丢失、界面一直转圈」的故障。

### 🖥️ 浏览器窄屏底栏收窄

- 窄屏底栏改用纯 Container，高度可控（40px）+ 1px 顶部分隔线，5 个按钮带 tooltip。

### 📥 源管理 / 采集 API 入口收敛

- 采集 API 入口收进「网络导入」Tab 搜索框，移除悬浮按钮与多余内联按钮。

### 🧪 测试

- 新增漫画解析器测试（`test/manga_311s_parser_test.dart`）。

---

### 📝 更新日志（v0.5.0 → v0.5.1）

本版相对 v0.5.0 共 2 个提交，重点是**源管理与收藏流程重构**，一批**源能力增强**（库源一键更新 / 镜像测速 / 镜像自动获取 / 评论兼容 / 脚本文本预取），以及若干崩溃修复与体验优化。

### 📚 源管理 / 收藏流程重构（核心）

- **拖动排序灵动动画**：源管理器与设置 Hero 页拖动排序改用 `proxyDecorator`（缩放 + 主题色描边 + 双层阴影）。
- **源磁贴 Material 崩溃修复**：统一包裹透明 `Material`，修复部分页面运行时 `No Material widget found` 崩溃。
- **单源搜索横向列表**：启用鼠标 / 触控板拖动；媒体 / 小说 / 漫画主页隐藏采集 API 浮动按钮避免遮挡；库源 / 在线内容 / 在线浏览 / 镜像等页面多项交互与布局优化。

### 📦 库源一键更新（全新）

- 库源支持版本比对与一键更新，状态覆盖更新中 / 已更新 / 更新失败 / 全部最新。

### 🌐 镜像增强（全新）

- 镜像页自动从源 `mirrors` 路由获取并添加可用镜像（主域失效也能回退内置备用域名）；新增「测速全部」。

### 💬 评论兼容增强

- 兼容以 id 为键的对象形评论列表（如再漫画）；Unix 秒 / 毫秒时间戳自动格式化为绝对时间。

### 🧩 脚本解析器增强

- 新增 `__fetchResponseType`（json / text）文本预取；`mirrors` 路由返回 `[{name,domain,baseUrl}]` 原样透传，保持源即插件原则。

### 🔧 编译与工程修复

- 修复 `PointerScrollEvent` 导入缺失、`lerpDouble` 调用、ReorderableListView 括号等编译错误；补齐新功能所需 l10n 文案。

---

### 📝 更新日志（v0.4.5 → v0.5.0）

本版是 v0.4.5 的**功能增量版**，相对 v0.4.5 共 5 个提交，引入两块全新能力并重做设置与播放器设置。

### 📊 阅读统计页（全新）

- **阅读时长追踪**：`ReadingSessionRecorder` 在视频 / 漫画 / 小说阅读器内实时记录会话时长，自动聚合到按日、按作品。
- **统计页**：设置 → 统计，三 Tab（总览 / 按日 / 列表）+ 搜索 + 汇总卡，按作品展示累计阅读时长与最近活跃。
- **热力图日历**：GitHub 风格日网格，按月份切换、null 表示「全部」，直观呈现每日 / 每月阅读密度。


### 🐞 调试 / 崩溃日志（全新）

- 新增 `crash_log` 模块与「崩溃日志」页（设置 → 高级 / 关于入口），集中展示运行期异常堆栈，便于向 Issues 附准确日志；顺带清理死代码、规范日志输出。

### 🎛️ 设置页重构

- **设置分类化**：拆分出「高级」「外观」「分类管理」独立页面，设置主页结构更清晰。
- **阅读器全局设置补全**：小说 / 漫画 / 弹幕三模块「全局默认设置」页打通并清理冗余控件——小说补「繁简转换 / 正文字体族」，漫画 / 弹幕设置项归一；媒体库等用户可见文案同步打磨；设置页整体加灵动动效。

### 🎬 播放器设置打通全局 + 剧集覆盖

- 播放器设置打通「全局默认 + 单作品（per-episode）覆盖层」：解码 / 音频 / 比例 / 倍速 / 连播 / 长按开关 / 长按倍速 7 项可在作品级覆盖、无覆盖回落全局；弹幕显示设置清理冗余控件。

### 🖼️ 条漫反向翻页修复

- 修复条漫末页继续上翻时的反向翻页判定，配合上一版落点修复，上下翻页均稳定。

### 🔧 备份 / 自动同步修复

- 修复自动同步定时器与备份归档的边界问题，备份 / 同步更可靠（统计盒已纳入备份白名单）。

---

### 📝 更新日志（v0.4.4 → v0.4.5）

本版是 v0.4.4 的**紧急修复跟进版**，相对 v0.4.4 共 2 个提交，聚焦影视播放器与条漫阅读器的体验修复。

### 🎬 影视播放器修复

- **视频退出横屏恢复**：修复从全屏播放退出后屏幕方向残留横屏、未恢复进入前方向的问题。原逻辑仅在「经过全屏」时才还原方向，而进入播放页默认锁定横屏（`lockOrientation: landscape`），导致退出后方向被锁死；现改为退出播放页时**无条件还原方向**（`SystemChrome.setPreferredOrientations([])`），桌面 / 平板不受影响。

### 🖼️ 条漫（Webtoon）阅读器修复

- **消除割裂感**：图片加载完成后移除占位约束、按真实图高显示，根治长条图拼接处的「割裂 / 跳变」观感（`SourceImage` 新增 `onLoadComplete` 回调支撑占位移除）。
- **消除细白条**：修复图片之间的缝隙透出浅色背景、形成「细白条」的问题，长条图连续滚动不再露白。
- **选集界面手机端显示**：选集 `BottomSheet` 限高由 0.6 屏高放宽到 0.85 屏高，集数列表改为紧凑布局，线路改为横向 Chip 行——窄屏（手机端）下选集与线路正常展示，不再拥挤或显示不全。

---

### 📝 更新日志（v0.4.3 → v0.4.4）

本版重点三大块：**UI 设计基准落地**（弹层限高合规化、语义状态色 token 化、间距 / 圆角统一收敛）、**漫画阅读器缩放交互修复**与 **五项功能修复**（小说目录实时同步、本地导入漫画、本地文件管理、下载路径选择器防冻结、RSS 订阅优化）；同时恢复上一版误删的平台工程文件。

### 🎨 UI 设计基准落地

- **弹层限高合规化（12 处 + 播放器 9 处）**：所有 `showModalBottomSheet` 统一 `isScrollControlled: true` + 限高 85% 屏高 + 滚动容器——书架长按菜单、章节排序 / 操作、收藏方式选择、文章阅读设置、阅读模式选择、图片长按菜单、线路选择、笔记列表、下载格式选择、导出目录选择等，窄屏不再显示不全。
- **语义状态色 token 化**：新增 `AppStatusColors`（`ok` / `warn` / `fail` / `containerOf`），替换 17 处硬编码颜色；SnackBar 传 `onInverseSurface` 自动适配深浅主题。
- **间距 / 圆角统一收敛**：新增 `spaceXxs(2)` / `radiusXs(4)` 档位，40 个文件 92 处魔法数字机械替换为 `AppTokens`（像素级不变）。
- **UI 优化八项**：窄屏标签隐藏图标只留文字、源管理内层 Tab 可滚动；源列表「未登录」徽章；播放方向默认横屏（桌面 / 平板不强制转向）；播放器 9 个弹层合规化 + 发弹幕横竖屏适配 + 媒体信息 URL 复制按钮 + 播放统计标签可换行；全屏退出残留修复（`edgeToEdge` 统一）；小说主题跟随三档（跟随应用 / 始终夜间 / 始终日间）；**加载态刺眼修复**（阅读器加载指示器加当前阅读背景色底板，夜间不再闪白）；**弹层基准合规首批**（播放器长按倍速、更多菜单、投屏、定时关闭四个弹层补齐滚动与限高）。

### 🖼️ 漫画阅读器缩放交互（专项修复）

- **双击三态**：缩小 → 放大 → 复原循环切换，无需进入设置。
- **触摸板捏合**：支持触控板捏合手势直接缩放。
- **放大后拖动平移与滚轮浏览分离**：放大状态下拖动平移浏览细节，滚轮仍用于翻页浏览，互不干扰。
- **长按与拖动不再冲突**：手势识别层修复，长按唤起菜单不会误触发放大拖动。
- 新增 `docs/UI_BASELINE.md` 设计基准文档（Material 3 + 莫奈动态色体系融合，含窄屏响应式适配规范）。

### 🔧 五项功能修复

- **小说目录实时同步**：详情页与阅读器的目录共用单一数据源（`NovelTocStore`），实时同步。
- **本地导入漫画阅读**：导入的漫画图片目录视为一部漫画，按文件名顺序阅读。
- **本地文件管理**：本地导入的文件支持**删除 / 重命名**（导入历史列表 + 书架本地段均可用，长按 / 右键唤起）。
- **下载路径选择器防冻结**：下载路径设置持久化并立即生效；目录选择器放后台 isolate 执行，**Windows 不再冻结、不再报 0x80070057 / LateInitializationError**。
- **RSS 订阅优化**：订阅先入库、后台补全校验，消除添加订阅时的卡顿。

### 🛠️ 工程修复（重要）

- **恢复误删的平台工程文件**：修复上一版整理 gitignore 时误删的 Windows 构建目录（`windows/`）、Web 平台工程（`web/`）、工具脚本（`tools/`）、弹幕渲染库（`third_party/canvas_danmaku`，vendored MIT）、l10n 产物与测试文件——四平台构建恢复正常。
- **Windows 播放器冻结修复**：`windows/runner/main.cpp` 启用独立 UI 线程策略，修复 window_manager 全屏与引擎线程互锁导致的画面冻结（Flutter issue #176088）。
- **Windows 构建 UTF-8**：CMake 增加 `/utf-8` 编译选项，避免非 ASCII 注释在默认代码页下的 C4819 警告。
- **窗口管理器初始化前置**：`main()` 中 `windowManager.ensureInitialized()` 移至 `runApp` 之前，修复进入 / 退出阅读器画面冻结、F11 / Esc 全屏失效的问题。

### 🎨 应用图标全面更新

- 所有平台启动图标统一替换为 `assets/icon/icon.png` 的新图标（Android mipmap + 自适应图标、iOS / macOS AppIcon、Windows ICO、Web、Linux），并保留自适应图标背景色。

---

### 📝 更新日志（v0.4.2 → v0.4.3）

本版是 v0.4.2 的跟进版，核心是**漫画阅读器的一次系统性重构**：翻页改为「意图驱动」，并对**条漫（Webtoon）回上一话的落点**做了七轮连续修复，彻底解决「停在倒数第二页 / 快速滚动回弹」问题；同时新增常驻捏合缩放与控制栏防误触。

### 📚 漫画阅读器重构

- **意图驱动翻页**：翻页改为「先算目标页，越界直接换章」，修复窄屏末页点击无反应的问题。
- **边界拖拽换章**：在章节边界持续拖拽累计位移后自动切换下一章（松手 / 重新滚动时清零），解决末页无法翻下一章的问题。
- **上一话落点七连修**（条漫）：占位高度 → 判据稳定 → 锚定补差 → `jumpTo` 计算对齐系数，彻底消除「停在倒数第二页」与「快速滚动回弹」：
  - 修复 `fitWidth` 模式未加载图片的占位高度，修正回上一话落点偏移；
  - 修正两处「到底」逻辑误认占位高度为真实高度；
  - 改用「跳到底部 + `maxScrollExtent` 稳定」判据落末页；
  - 收尾改为校验落点重锚，同步恢复期页码显示；
  - 锚定 + 像素补差精准落末页；
  - 最终改用 `jumpTo` 计算对齐系数瞬移落末页，消除快速滚动回弹。
- **常驻捏合缩放**：放大手势常驻——翻页模式下双指捏合可直接放大；单指平移仅放大态生效，未放大时交还底层滚动 / 翻页。
- **控制栏防误触**：点击热区新增控制栏区域保护，点在顶部 / 底部按钮上不触发翻页。
- **章节边界提示**：已是第一 / 最后一章时给出提示文案。

---

### 📝 更新日志（v0.4.1 → v0.4.2）

本版是 v0.4.1 的**紧急修复版**，专门修复**条漫（Webtoon）阅读器**在 v0.4.1 中暴露的两个翻页体验问题。

### 📚 条漫阅读器修复

- **条漫滚到底时当前页锁定末页**：修复窄屏下滚动到底后当前页停在倒数第二页、进度条与章节进度不同步的问题——滚到最底部时当前页正确锁定为末页。
- **条漫末页翻不动时兜底切下一话**：当条漫在末页继续向上翻、滚动被页面夹紧导致翻页失效时，自动兜底切换到下一话，避免「卡在最后一页翻不过去」。

---

### 📝 更新日志（v0.4.0 → v0.4.1）

本版是 v0.4.0 的跟进版，重点是**修复 v0.4.0 在海外 CI 上因 Gradle 仓库镜像顺序导致的构建失败（四平台现已正常出包）**，并强化 Bangumi 同步、重构源管理、补齐年龄限制与一批阅读体验修复。

### 🌸 Bangumi 同步增强

- **详情页一键同步**：条目详情页直接「同步到 Bangumi」，可精确到某一集 / 某一章。
- **手动集 / 章同步**：支持对单集、单章手动触发同步，不再只能全量。
- **播放器单线路可选 + 清理菜单**：剧集按当前线路过滤；播放器新增「清理」菜单（清除观看记录 / 进度等）；同步弹窗按网站样式重做，可一次勾选多集 / 多章批量同步。
- **选线路 → 展示全部线路**：详情页选线路后，播放器展示该源全部线路，批量勾选更顺手。
- **增量同步 + 冲突解决**：云同步改为增量传输，新增冲突检测与状态明细（哪里同步了、哪里冲突了看得清）。
- **统一备份归档**：本地导入 / 导出与云同步重设计，备份包结构统一、可渐进恢复；补齐「记住播放 / 阅读位置」开关。
- **数据安全修正（重要）**：修复云同步 / 本地备份白名单漏掉多个存储盒的问题，避免备份与同步时丢失数据；并补齐 Bangumi 登出后 UI 实时刷新、线路面板无线路时的友好提示、帮助文档链接。
- **阅读 / 进度 / 播放修复**：修复若干阅读进度、播放进度与同步弹窗的体验问题。

### 🧩 源管理重构

- 源库**订阅 / 挑选导入**，不再只能手动粘贴 JSON；源 JSON **全字段可视化编辑**；修复部分源在源管理页的登录态识别与刷新。

### 🔞 年龄限制体系

- 完善的年龄限制策略；**18+ 源默认自动隐藏**（可手动开启）；新增**网络收藏**与**源公告（announcement）**&#x80FD;力。
- **源作者责任**：请在源 JSON 中如实填写 `ageRating` 字段（`general` 全年龄 / `teen` 青少年 16+ / `mature` 成人 18+，支持 `all`/`16`/`r18`/`nsfw` 等别名，缺省 `general`）。应用仅依据该字段自动分级与隐藏，**最终的内容合规性与年龄适宜性由源的提供方与使用方负责**。

### 📚 阅读 / 漫画体验

- 漫画阅读器：修复翻页与进度条不同步。
- 暗色模式阅读体验修复（背景与预览）；阅读器文案 / 预览调整；详情页选集 / 章节目录日期跟随全局日期格式；收起态标题定位修复；Bangumi 评论文档整合。
- **6 项体验问题修复** + 补齐此前轮次未提交的改动。

### 🔧 其他

- 视频嗅探页 release 包一直加载的兜底修复。
- 新增 GitHub Issue 模板（bug / feature / docs）。
- 补齐遗漏文件（content_detail_tabbed_shell 等），确保远端 master 与工作树一致。
- 同步源 JSON 字段规范文档更新至 v0.4.0（新增 `network` / `comments` / `login` / `webFavorite` / `ageRating` 等字段说明）。
- **CI 构建修复**：Android Gradle 仓库改 `google()` / `mavenCentral()` 优先、阿里云兜底，解决海外 runner 拉不到 Google 构件（如 flatbuffers-java）导致构建失败。

---

### 📝 更新日志（v0.3.1 → v0.4.0）

> ⚠️ **这是一次大版本更新**：相对 v0.3.1 变更 **93 个文件、新增约 2 万行代码**，一次性引入六大块新功能并重构了详情页。**本版 Bug 数量预计明显高于以往**，升级前请务必备份数据；追求稳定的用户建议等待 v0.4.x 修补版本。
>
> ✅ **数据兼容**：无破坏性变更。旧收藏 / 进度 / 书签 / 历史可直接沿用；新增的分组、评分、短评均为追加字段；**旧源 JSON 无需修改、无需重新导入**。
>
> ✅ **签名沿用**：与 v0.3.0 / v0.3.1 同一密钥，可直接覆盖安装。
>
> 🗳️ **征求意见**：Bangumi 集成的设计方向（同步方向 / 自动上报 / 绑定策略 / 隐私边界 / 是否扩展到影视）正在 [Discussions](https://github.com/nexhub-app/Nexhub/discussions) 公开征求社区意见，欢迎参与。

本版主题是「**从单机工具走向可同步、可配置、可社交的聚合客户端**」。

### 🌸 Bangumi 集成（核心）

- **两种登录**：OAuth 2.0 授权登录（浏览器授权 → `nexhub://oauth/callback` 深链回跳，带 refresh_token 自动续期）与手填个人 Access Token（保存前校验 `/v0/me`）；凭据存系统安全存储。
- **OAuth 应用凭据编译期注入**（`String.fromEnvironment`），源码不含凭据；CI 已注入，自建构建未注入时 OAuth 按钮提示「未配置」，可改用 Access Token。
- **同步内容**：收藏状态（想看 / 在看 / 看过）、动漫已看集数（增量标记，只标差集）、漫画 / 小说阅读进度（ep_status）、本地评分、短评；可选把本地分组名作为标签推送、新建收藏设为私有。
- **同步策略保守**：以推送为主，仅「本地空缺时回拉」评分 / 短评；状态只进不退、进度只增不减，不覆盖远端「搁置 / 抛弃」。
- **同步粒度**：按模块分别开关（动漫 / 漫画 / 小说）；支持全量同步、详情页单条同步、「从 Bangumi 导入」（按标题相似度自动绑定，不新建本地收藏）。
- **详情页 Bangumi 标签页**：封面、评分与评分人数、五状态收藏统计、简介（展开 / 收起）、集数与放送日期、全部标签、角色、关联作品、吐槽；含「网页打开 / 手动绑定 / 同步状态覆盖」入口。
- **条目绑定**：本地条目 ↔ Bangumi 条目映射；优先缓存，其次标题相似度自动匹配（≥0.85 自动采用），否则给候选列表手选；可解绑、可手动指定收藏状态。
- **代理 / 镜像**：直连 / 镜像两模式，镜像下可分别填主站域名、API 域名、图片域名，解决官方域名不可直连与封面加载失败。

### 🌐 网络配置体系（全局 + 源级）

- **全局可配**：代理（直连 / 系统 / 手动，HTTP 或 SOCKS5，含账号密码，密码单独加密存储）、DNS（系统 / 自定义 UDP / **DoH** / **DoT**，含解析缓存，内置 Cloudflare / Google / Quad9 预设）、自定义 Hosts、SNI、ECH。
- **源级覆盖**：源管理内进入某源的网络覆盖页，按「代理 / DNS / SNI / ECH / Hosts」逐项选择继承全局或单独覆盖。优先级：**用户覆盖 > 源 JSON `network` 块 > 全局 > 默认**。
- **全局生效**：`NexhubHttpOverrides` 使配置覆盖全应用 `dart:io` 流量（含图片加载、下载器）；DNS 解析带 TTL 缓存并优先命中自定义 Hosts；**改动即时生效，无需重启**。
- **内置连通性测试**：代理测试、DNS 测试、DoH 测试。
- ⚠️ **限制**：SNI 受 Dart TLS 栈限制仅尽力生效；**ECH 界面完整但运行时暂不生效**。

### 🗂️ 收藏分组与本地评分

- 一个条目可属**多个分组**（标签式），与站点题材分类相互独立。
- **按模块隔离**：动漫 / 漫画 / 小说分组各自独立，互不串台。
- **可隐藏**：分组可标记隐藏，不出现在分组栏与筛选中，可在「分类管理」恢复。
- **多选**：分组栏可同时选中多个分组做并集筛选；条目分组指定面板为多选覆盖式赋值。
- 书架顶部分组栏 \[全部\]\[未分组\]\[各分组]，点击自动居中；管理面板支持拖拽重排、重命名、删除（仅解除关联）、新建。
- **书架筛选新增「分组」维度**（含「未分组」哨兵），与排序 / 分类 / 状态 / 进度叠加。
- **本地评分与短评**：0–10 分 + 短评，入口为详情页 Bangumi 面板与书架卡片长按；可作为 rate / comment 推送 Bangumi。

### 💬 评论功能

- 详情页新增「评论」标签，分「网站评论」（源站）与「Bangumi 吐槽」两个子页。
- **Bangumi 吐槽只读**（公开接口，无需登录）。
- **源站评论可读写**：列表、加载回复、发表、回复、点赞、举报——每项按源 JSON 声明的路由决定，未声明的操作按钮不渲染。
- 源未声明 `comments` 时只显示 Bangumi 吐槽子页。

### 🔑 源登录鉴权

- **网页登录**：内嵌 WebView 登录站点，自动捕获会话 Cookie；**手动粘贴 Cookie** 作为桌面端降级方式。
- 登录态自动识别与刷新（Cookie 变化时重新评估），面板顶部显示当前登录状态。
- 支持**退出登录**：`CookieStore` 新增按 host 删除，仅清除该站点会话，不影响其他源。

### 🧭 详情页重构（三模块统一）

- **删除** `comic_detail_screen.dart` 与 `novel_detail_screen.dart`，漫画 / 小说 / 影视统一走 `content_detail_screen` + `content_detail_tabbed_shell`。
- **Tab 化**：Hero 大图（滚动收起吸顶）+ 浮层主操作（续看 / 续读，首屏可点）+ 吸顶标签栏「详情 / Bangumi / 选集（章节目录）/ 评论 / 推荐」；**选集一次点击直达**（旧版需点开折叠入口或弹窗）。
- 重构后能力**一项未减**。

### 🎨 其他体验

- **统一批量下载选集弹窗**：三模块共用，影视自动按线路去重计总数，修复旧实现的控制器泄漏。
- **骨架屏**：微光加载占位，支持相位错开避免整屏同频闪烁。
- **进度卡片**：新增全部读完 / 看完的完结态高亮，数字改为补间滚动动画。
- 详情页与书架若干窄屏布局修复。

### 🧩 源 JSON 新增字段（面向源作者，全部可选）

| 字段                                             | 用途                                                                                                                                        |
| ---------------------------------------------- | ----------------------------------------------------------------------------------------------------------------------------------------- |
| `network`                                      | 源级网络覆盖块：`proxy` / `dns` / `hosts` / `sni` / `ech`；缺省继承全局；非法值只告警不阻断启用                                                                      |
| `comments.provider`                            | 默认 `source`；`bangumi` 仅解析、本期未实现                                                                                                           |
| `comments.routes`                              | 仅 `list` 必需；`replies` / `post` / `reply` / `like` / `report` 可选，未声明则按钮不渲染                                                                 |
| `comments.selectors`                           | `items` / `commentId` / `author` / `avatar` / `content` / `time` / `likeCount` / `replyCount` / `hasMore` / `success` 等，与顶层 selectors 同引擎 |
| `comments.login.url`                           | WebView 登录页地址                                                                                                                             |
| `comments.login.checkCookie`                   | Cookie 出现该键名即视为已登录                                                                                                                        |
| `comments.login.checkUrl` + `loggedInSelector` | 可选二次探测，确认登录有效                                                                                                                             |

评论路由支持 `comments.` 命名空间，占位符替换 / 镜像切换 / 相对路径补全与主路由一致。

### 🔧 构建与 CI

- CI 四平台（Android / Windows / Linux / macOS）build 命令补齐 `--dart-define=BANGUMI_CLIENT_ID` 与 `BANGUMI_CLIENT_SECRET`（来自仓库 Secrets），修复官方 Release 包 OAuth 登录不可用的问题。

### 🧪 测试

- 新增 13 个测试文件，覆盖 Bangumi 绑定 / 条目 / 同步服务、评论 API 与 UI、DNS 解析、网络配置与客户端构建、有效网络画像、收藏分组与分组栏、源鉴权管理、HttpFetcher 画像等。

---

### 📝 更新日志（v0.3.0 → v0.3.1）

本版聚焦**视频播放内核与解码健壮性**，补充**中国传统色主题**与**签名管理生产级升级**；同时提升 Android 在部分机型与国内网络下的构建 / 渲染稳定性，并修复若干解析与弹幕匹配问题。

### 🎞️ 视频后端简化

- 移除 `fvp` 视频后端依赖，统一为 **media_kit + media_kit_libs_video（libmpv）** 单一内核路径；清理 fvp 注册与注释（splash / main / platform_service）。

### 📊 新增：播放统计面板

- 新增 `PlayerStats` 模型，读取 mpv 只读属性（实际解码器 `hwdec-current`、编码、像素格式、分辨率、渲染 / 解码掉帧、码率、缓冲进度）。
- `VideoPlayerBackend` 增加 `getProperty`，`MediaKitBackend` 实现读取 mpv 属性。
- 播放器「更多」菜单新增「播放统计」项，展示当前解码方式（软 / 硬解）、编码、像素格式、分辨率、掉帧、码率与缓存缓冲。

### 🛡️ 解码异常自动降级与自愈

- 硬件解码失败（花屏）时，`PlayerController` 自动降级为软件解码并广播 `decodeFallbackStream`；播放页弹出提示并 **re-open 当前地址** 使新解码路径真正生效（mpv 的 hwdec 对已在播解码器不即时生效）。
- 手动切换解码模式同样 re-open 生效；新增「硬件解码+」选项提示「花屏时推荐」。


### 🔐 签名管理生产级升级（安全性）
- 固定签名密钥不再提交入库：`android/app/upload-keystore.jks` 改由 **CI Secret 注入**，密码存放于 `android/key.properties`（不入库，提供 `key.properties.example` 模板）；`.gitignore` 补充密钥临时文件忽略。
- 签名密钥本身与 v0.3.0 完全一致，**从 v0.3.0 仍可覆盖安装**（无需卸载）。

### 💬 弹幕匹配修复
- 修复跨标题误匹配：弹幕库匹配须 `isMatched` 或标题相似，取消盲选回退，避免错配到不相关的弹幕库。

### 🔎 解析 / 嗅探修复
- 常见书源类验证拦截修复 + Cookie 持久化，提升小说源稳定性。
- 视频嗅探稳定性修复（含此前对象库损坏后重建丢失提交的修复）。

### 🤖 Android 渲染修复（花屏）
- `AndroidManifest.xml` 增加 `io.flutter.embedding.android.EnableImpeller=false`，回退 **Skia** 渲染，修复部分旧 GPU / 驱动（Mali、旧 Adreno）在 Impeller OpenGL 后端下视频外纹理**闪烁 / 花屏**的问题（与解码方式无关，软解亦如此）。

### 🔧 Android 构建可靠性（国内网络）
- `build.gradle.kts` / `settings.gradle.kts` 增加阿里云 maven 镜像（google / central）优先、官方源兜底，缓解 `dl.google.com` 直连断流假死。
- `gradle.properties` 增加 Gradle HTTP 连接 / 套接字超时（60s）与最大重试（3 次），避免下载超时无限假死。

### 🎨 主题：6 套中国传统色预设
- `app_tokens.dart` 新增 **茶红 / 桃夭 / 天水碧 / 朱殷 / 群青 / 玄色** 种子色（含中文名，权威值与 zhongguose.com 及郭浩《中国传统色》一致）。
- 修复**玄色渲染**：选中玄色时走专属「墨黑 + 赤」主题，修复近黑种子色经 `fromSeed` 生成灰阶导致「无效果」的问题。
- 预设色块**长按 Tooltip 显示中文色名**。

### 🖥️ 界面
- 详情页窄屏响应式布局优化。
- 在线浏览页「布局」按钮重复显示修复，统一布局入口。
- 视频嗅探页提示文字被挤成竖排修复。

### 🧪 测试
- `test/player_screen_test.dart` 新增约 138 行，覆盖播放统计与解码降级 / 手势相关逻辑。

---

### 📝 更新日志（v0.2.13 → v0.3.0）

本版是一次较大的播放器与弹幕体验升级，并新增视频嗅探引擎、统一许可证为 Apache-2.0。相对 v0.2.13 共合并 16 个提交，涉及 40+ 文件。

### ⚖️ 许可证与合规
- 仓库许可证统一规范为 **Apache-2.0**，新增 `NOTICE` 文件并完善第三方致谢署名（canvas_danmaku MIT、Legado、Mihon、RSSHub 等）。
- 致谢章节移除未实际借鉴的 GPL-3.0 仓库脚注，避免许可混淆。
- 「关于」页（about_screen）新增第三方许可 / 致谢展示与 NOTICE 入口。

### 🔎 新增：视频嗅探引擎
- 新增独立**视频嗅探引擎**（`lib/core/sniffer/*`：sniffer_engine / sniffer_bridge / sniffer_models / sniffer_rules）+ 规则文件 `assets/sniffer/sniffer_rules.json`。
- 嗅探页（`browse_sniffer_screen`，626 行）替换旧的 `video_sniffer_screen`：通过 WebView 注入 JS 捕获页面内 m3u8 / 视频直链（含 `URL.createObjectURL`），经桥接回传 Dart；规则自动过滤广告 / 缩略图 / beacon。
- 视频解析改为**嗅探优先**：优先用嗅探结果定位真实播放地址，并修复「拖动进度后重连从头播放」的问题。
- 嗅探结果支持复制到剪贴板 / 保存到 `NexHub/sniffer` 目录，自动带 Referer 避免 403。

### 💬 弹幕系统重构
- **本地化弹幕渲染引擎**：将 canvas_danmaku 引擎 vendor 到 `third_party/canvas_danmaku`（保留 MIT 许可），支持定制渲染。
- **本人发送弹幕改为白色胶囊描边**（原引擎硬编码绿色矩形）：补丁支持圆角胶囊 + 白色描边，区分自己与他人的弹幕。
- 统一**播放器弹幕设置**与**全局弹幕页设置**为单一数据源，避免两套设置互相覆盖；并加双重保险 apply。
- 弹幕设置持久化改为**以文件为主**，退出重进仍保持；修复加载时序导致的「退出重进不保持」。
- 弹幕设置生效修复：字号 / 不透明度 / 自定义颜色实际生效。
- 弹幕设置面板改为**页面内悬浮面板**，修复 Windows 上点开即崩溃。
- 新增**弹幕匹配面板**（`danmaku_match_sheet`）：手动 / 自动匹配弹幕库（DandanPlay）。
- 修复连续打开视频闪退、弹幕设置套用时序、`onReady` 残留、屏幕亮度异步未捕获异常等。

### 🎬 播放器手势与稳定性
- **手势系统重构**（`video_player_screen`，+992 行）：
  - 单击：显隐控制栏。
  - 双击分区：中=播放/暂停，左=快退 10s，右=快进 10s（锁定态忽略）。
  - 长按：切到自定义倍速，松手恢复（受 `longPressSpeedUp` 开关控制，可在「更多」菜单选倍速值）。
  - 左竖滑亮度 / 右竖滑音量 / 横滑 seek 预览 + 中央手势指示器浮层。
  - 键盘：空格播放/暂停，左右 seek ±10s，F 全屏，M 静音。
- **设置生效地基**：全局播放器默认设置（解码 / 音频 / 比例 / 倍速 / 音量 / 连播 / 方向锁定 / seek 倍率 / 字幕样式）加载与应用打通，使「设置页」字段真正即时生效。
- 修复 **HLS 原生崩溃**：退出重进时正确释放 VideoController。
- 修复**视频重连循环**：同实例 re-open 自愈 + seek 宽限期放宽至 60s。
- 修复连续打开视频闪退、弹幕设置套用时序、屏幕亮度异步未捕获异常、`final` 局部变量 speed 延迟赋值编译错误等。

---

### 📝 更新日志（v0.2.12 → v0.2.13）

本版聚焦影视模块的解析与播放稳定性，并顺带纳入 v0.2.12 的 Android 固定签名：

### 🐛 修复 / 稳定性（影视模块）
- **解析层重构与稳定**：重写 `http_fetcher`（重试 / 编码 / 超时更稳），并修复 `builtin_resolver` / `webview_resolver` / `video_extractor` / `media_api_service` 多处解析失败与视频提取异常；WebView 渲染后回灌 HTML 再解析的路径更稳健。
- **播放器退出崩溃修复**：播放器在 `deactivate` 时切断 `stall/position/completed` 流订阅并置 `_disposed` 标记，修复「访问已 deactivated widget 的 ancestor」溢出崩溃；snackBar 退出动画 context 丢失兜底；修复嵌入 `Positioned` 自适应视频区填充。`webview_verification_screen` 验证 / 提取流程更稳定。
- **总集数统计修正**：改为按线路（`Episode.lineName`）分组取最大一组集数，避免多线路镜像集数被累加（如 4 线路 30 集误算 120 集）。
- **选集精确解析**：`fetchEpisodes` 支持透传 `detailUrl`，按详情页地址精确解析选集。

### ✨ 解析引擎增强（源即插件能力）
- **POST 表单路由**：`builtin_resolver` 支持 `routes.X.method:"post"`，自动把查询参数拆成表单体发送，适配常见视频采集 CMS 等「分类 / 列表由前端 JS POST 接口填充」的站点（如 `/ds_api/vod`）；纯配置驱动，不写死站点。
- **周期表（周更）解析**：新增 `week` 路由与周列表选择器支持，能从 `status` 解析开播星期并分组展示。
- **分类筛选「各不相同」**：`SourceFilterConfig` 新增 `byCategory`（按分类 id 覆盖筛选组）与 `defaults`（分类默认参数，如 233 动漫 `sort=hits/year=2026`），全部由源 JSON 声明，无需在 Dart 写死。
- **坏链修复**：`video` 路由 `{url}` 直达绝对地址，避免被 base 前缀成双 host 坏链（`https://base/https://episode`）导致播放失败；相对地址也做了 base 规范化避免 `//` 双斜杠。
- **中文搜索 / 筛选修复**：`keyword` 与含中文的筛选占位符自动 `encodeComponent`，修复中文关键词搜索错乱、常见视频采集 CMS 中文筛选（如「奇幻」）无结果；其 `show` 路由第 1 页 `page` 段留空，避免拼出错误段导致 404。
- **JsonPath 空值保护**：非字符串 selector 增加空值兜底，避免解析崩溃。

### 🎨 UI / 布局
- **周期表统一布局**：改用统一 `ContentCard`，跟随全局布局（网格列数 / 列表模式 / 圆角 / 标题 / 作者），`ListenableBuilder` 实时刷新；星期 Chip 全部可点（空日显示空态）。
- **全局「布局」按钮**：浏览页 AppBar 新增「布局」按钮，首页 / 周期表 / 分类 / 排行榜 Tab 均可改布局。
- **详情页主演可折叠**：影视详情页主演信息块改为可折叠（`_InfoChipsSection`），每组默认显前 N 位，超长显示「展开 N 位 / 收起」，年份始终显示。
- **首页 / 内容列表 / 源搜索 / 章节列表**等稳定性与布局修复（`online_content_list_screen` / `online_home_section` / `module_source_search_screen` / `chapter_list_section`）。
- 新增多语言文案（l10n）。

> 本版已包含 v0.2.12 的固定签名 keystore，Android 包可覆盖安装（更早的随机签名旧包需先卸载一次）。

---

### 📝 更新日志（v0.2.11 → v0.2.12）

本版修复 Android 包因「每次 CI 随机生成签名」导致**无法覆盖安装**的问题：

### 🐛 修复
- **Android 无法覆盖安装**：此前 release 构建使用默认 debug 签名，而 CI 每次都是全新虚拟机、`~/.android/debug.keystore` 不存在，构建工具每次随机生成新 keystore，导致每个 APK 签名证书都不同、旧包无法覆盖。本版生成固定签名 `android/app/upload-keystore.jks`（别名 nexhub，PKCS12，RSA 2048，有效期至 2053 年）并提交入库，`build.gradle.kts` 的 release 构建改用它；并加 `.gitattributes` 把 `*.jks` 标为二进制，防止 Git 检出时换行符转换损坏 keystore。
- ⚠️ **安装注意**：你手机上已装的随机签名旧包无法被换签覆盖，必须**先卸载一次**再装 v0.2.12；之后各版本均可直接覆盖升级。

---

### 📝 更新日志（v0.2.10 → v0.2.11）

本版相对 v0.2.10 **无应用功能变更**，仅为项目补充「致谢」说明：

### 🙏 文档
- **新增致谢章节**：在 README 与发布说明中正式感谢 [Legado](https://github.com/gedoor/legado)（及各类改版）、[Mihon](https://github.com/mihonapp/mihon)（Tachiyomi 衍生版，及各类改版）与 [RSSHub](https://github.com/DIYgod/RSSHub)。
  - Legado 的「书源」规则系统为 NexHub「源即插件」的解析与共创理念提供了核心启发；NexHub 小说分页器以独立 Dart 实现借鉴其 `ChapterProvider` 分页算法（未复制源码），Legado 上游未附许可证，本致谢仅作启发署名。
  - Mihon（Apache-2.0，© Mihon contributors）的扩展源与漫画阅读器交互为 NexHub 的漫画解析与阅读体验提供了重要参考。
  - RSSHub（AGPL-3.0，© DIYgod）为 NexHub 的订阅功能提供 RSS 聚合服务，NexHub 仅作客户端调用，未修改或再分发其源码。
- 仅更新文档与致谢，不涉及任何代码 / 构建产物变更；应用功能与 v0.2.10 完全一致。

---

### 🎨 更新日志（v0.2.9 → v0.2.10）

本版**新增一个用户可见的平台能力**：Android 13+ 的「主题图标(themed icon / 莫奈取色)」——桌面图标会**跟随壁纸颜色**而变色。

### ✨ 新增
- **App 图标莫奈取色（Android 13+ 主题图标）**：之前 `flutter_launcher_icons` 只配了 `adaptive_icon_background` 和 `adaptive_icon_foreground`，**缺一个 single-layer 的单色图层**，所以系统在 Android 13+ 桌面要把图标染成壁纸色时染色层缺席，图标始终是固定的青底白 "N"。本版新增 `assets/icon/icon_monochrome.png`（白"N" + 四角白色装饰点，透明背景），并在 `pubspec.yaml` 的 `flutter_launcher_icons` 块里挂上 `adaptive_icon_monochrome`。下次 CI 重新跑 `flutter_launcher_icons` 时，Android job 会一并产出 `ic_launcher_monochrome` 资源，桌面图标就会按系统壁纸色取色（青底不变作为品牌色，"N"+ 装饰点跟随壁纸变色）。
- 仅影响支持主题图标的 Android 13+ 设备；老设备、Android 其它版本以及 Windows/macOS/Linux 完全不受影响（图标显示行为照旧）。

---

### 📝 更新日志（v0.2.0 → v0.2.9）：多平台安装包 / 图标 / 签名修复（无应用功能变更）

v0.2.1 至 v0.2.9 这一阶段**没有应用功能变动**，集中修复各平台安装包的打包、图标与签名问题（为避免重复，合并记录在此）：

- **Windows 自定义启动图标**：`flutter_launcher_icons` 重新生成图标，安装包 / 解压包均带 NexHub 官方图标（此前是 Flutter 默认 Logo）。
- **Windows exe 安装包**：改用 Chocolatey 装 Inno Setup 后直接调 `ISCC.exe` 编译 `windows/installer/NexHub.iss`，去除失效的第三方 action 依赖；并依次修复 `SetupIconFile` 路径多写一层 `..\..`、随仓库提交官方 `ChineseSimplified.isl` 语言包并改用相对仓库根的正确路径、`OutputDir` 输出目录错位（ISCC 写到仓库根 `Output/` 而非 `windows/installer/Output/`）、以及 CI「复制兜底」把已在目标位的 exe 再复制到自己身上导致的 `with itself` 自覆盖报错（加绝对路径比较守卫）。
- **macOS / Linux 应用图标**：CI 在 build 前重生成 `AppIcon.appiconset`；Linux 用 `flutter create --platforms=linux .` 重建工程后覆盖图标；清理仓库里无关的视频播放占位图（带"图片由AI生成"水印）。
- **致谢补充**：此阶段在 README / 发布说明补充了对 Legado / Mihon / RSSHub 的致谢（详见 v0.2.10 前的说明）。

---

### 📝 更新日志（v0.1.0 → v0.2.0）

本版相对 v0.1.0 共合并 22 个提交，重点如下：

### 🐛 关键修复
- 修复全局页面转场淡出方向写反导致整页隐形（全局黑屏）的问题。
- 视频内核初始化失败时不再拖垮整个应用（黑屏兜底：仅视频不可用，浏览 / 阅读照常）。
- 新增全局错误兜底：构建期异常显示可读红字而非黑屏，便于定位根因。

### ✨ 新功能 / 体验
- 漫画阅读器：支持鼠标拖拽 / 滑动翻页、滚轮「作用 / 方向」设置、条漫缩放与翻页。
- 封面图 Hero 共享元素：从列表卡片平滑飞入详情页。
- 弹弹 play 弹幕改为编译期注入，并移除凭据页（密钥经 CI Secrets 注入）。

### 💫 灵动动效（全套升级）
- 底栏灵动动效 + 主题色胶囊指示。
- 统一灵动动效原语：按压回弹（AppTapScale）、入场（Entrance）、弹窗 / 抽屉回弹（AppSheetBody）。
- 全局页面切换转场最终改为零动画瞬切，消除返回时的定格卡顿。
- 列表项 / 卡片灵动入场；图标按钮与播放器控制按压回弹。
- 加载指示器升级为三点弹跳；下拉刷新弹性；顶栏滚动渐隐。
- 内容卡片按压回弹 + 对话框弹性弹出。
- 性能优先：去除唯一不必要的无限循环动画（空闲零开销）。

---

## 📦 安装

在下方 **Assets** 中下载对应你系统的安装包：

| 系统 | 文件 | 安装方式 |
| --- | --- | --- |
| **Android** | `app-arm64-v8a-release.apk`（绝大多数手机）/ `app-armeabi-v7a-release.apk`（老机型）/ `app-x86_64-release.apk`（模拟器） | 手机允许「未知来源」安装后，点击对应架构的 APK 安装。装错架构会提示「安装包无效」 |
| **Windows** | `NexHub-setup-x.y.z.exe`（推荐）/ `NexHub-windows-x64.zip` | 双击 exe 按向导安装；或解压 zip 后运行里面的 `NexHub.exe` |
| **Linux** | `NexHub-linux-x64.tar.gz` | 解压后运行 `bundle/nexhub` |
| **macOS** | `NexHub-macos.zip` | 解压后将 `NexHub.app` 拖入「应用程序」文件夹 |

> ⚠️ macOS 包**未公证**，首次打开可能需要在「系统设置 → 隐私与安全性」中点击「仍要打开」。

## 🔌 重要：先导入源

本应用**不内置任何源**，首次打开是空的，这是正常现象。请先导入至少一个源 JSON（应用内「源管理 / 导入源」），才能看到内容。源由社区共享维护，请通过社区渠道获取，并自行评估其合规性与内容合法性。

> 完整的使用与开发指南见仓库 [README](https://github.com/nexhub-app/nexhub#readme)。

## ⚠️ 免责声明

NexHub 是一款开源技术演示项目，本身**不提供、不存储、不中转任何受版权保护的内容**，也**不内置任何内容源**。所有内容均来自用户自行导入的源，其合法性与版权状况由源的提供方与使用方负责。使用本软件即表示你已阅读、理解并同意仓库内完整的《免责声明》（依据中华人民共和国相关法律法规拟定）。

## 🙏 致谢

感谢 [Legado](https://github.com/gedoor/legado)（及各类改版）与 [Mihon](https://github.com/mihonapp/mihon)（Tachiyomi 衍生版，及各类改版）——前者「书源」规则系统启发了 NexHub「源即插件」的解析与共创理念，后者的扩展源与漫画阅读器交互为漫画解析与阅读体验提供了重要参考。也感谢 [Legado with MD3](https://github.com/HapeLee/legado-with-MD3)，其书源解析规则为 NexHub 的源解析提供了参考（GPL-3.0 © HapeLee，仅借鉴规则思路、未复制源码，本致谢仅作启发署名）。也感谢 [Flutter](https://flutter.dev) / Dart 团队，以及 [flutter_js](https://pub.dev/packages/flutter_js)、[media_kit](https://pub.dev/packages/media_kit)、[canvas_danmaku](https://pub.dev/packages/canvas_danmaku) 等开源项目，和所有为「源即插件 · 共创社区」理念做出贡献的开发者与源作者。

## 📝 已知限制

- **iOS 安装包暂未提供**：需 Apple 开发者账号签名，请在本机执行 `flutter build ios` 自行打包。
- **macOS 包未公证**：跨设备分发可能受系统拦截。
- **安卓 APK 签名密钥（经 CI Secret 注入）**：release 包的固定签名密钥**不再提交入库**，改由 **GitHub Actions Secret 注入**，`android/key.properties` 仅存密码（不入库，提供 `key.properties.example` 模板），符合生产级安全要求。密钥本身与 v0.3.0 一致，**从 v0.3.0 起可覆盖安装**；若你仍停留在更早的随机签名旧包，则需先卸载一次。若要上架应用商店，请改用你自己的私有正式签名密钥。
- **基础功能已完成**：后续版本以修复 bug 与功能进阶为主，欢迎通过 Issue / 社区反馈问题。
- **ECH 暂不生效**：网络设置中的 ECH 界面已就绪，运行时尚未接通；**SNI 仅尽力生效**（受 Dart TLS 栈限制）。
- **自建构建的 Bangumi OAuth 不可用**：应用凭据经编译期注入，未注入时请改用 Access Token 登录，或自行到 [bgm.tv/dev/app/create](https://bgm.tv/dev/app/create) 注册应用（回调地址 `nexhub://oauth/callback`）。
- **Bangumi 吐槽仅只读**；源站评论的可用操作取决于源 JSON 声明了哪些路由。
