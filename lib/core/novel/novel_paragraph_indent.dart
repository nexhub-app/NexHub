/// 正文段首缩进工具。
///
/// 缩进统一在渲染层应用（见 `NovelReaderPreferences.paragraphIndent`），
/// 解析层不再硬编码全角空格：这样本地导入的书（TXT / EPUB / PDF）与在线
/// 书源共用同一开关，分页测量与滚动渲染也拿到同一份文本，不会出现
/// 「按缩进文本测量、按不缩进文本绘制」之类的行宽错位。
library;

/// 首行缩进字符：两个全角空格（中文出版排版惯例）。
const String kNovelParagraphIndentPrefix = '　　';

/// 去掉段首已有缩进（全角 / 半角空白与制表符）。
///
/// 幂等：多次调用结果一致。源 HTML 段落自带 `　　` 或首行空格时，先剥掉
/// 再按设置统一加，避免与设置叠加成四个空格。
String stripNovelParagraphIndent(String text) =>
    text.replaceFirst(RegExp(r'^[　\s\t]+'), '');

/// 按开关给一个正文段加首行缩进。
///
/// [enabled] 为 false 时只剥离已有缩进（保留「关闭缩进」的语义）。
/// 整段仅由空白组成（在线源在含 `replaceRegex` 时用 `　　` 做空行占位）
/// 时原样返回：这类块的作用是占一个空行，既不显示文字也无缩进可言，
/// 改动它会让排版少一行。
String applyNovelParagraphIndent(String text, {required bool enabled}) {
  final String stripped = stripNovelParagraphIndent(text);
  if (stripped.isEmpty) return text;
  return enabled ? '$kNovelParagraphIndentPrefix$stripped' : stripped;
}
