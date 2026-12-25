/// 书源 `ruleContent.imageStyle` 的受限 CSS 解析。
///
/// 基准（legado）把 `imageStyle` 直接拼进正文 `<img style="…">`，由 WebView
/// 按完整 CSS 渲染；NexHub 是原生 Flutter 渲染，只在**滚动模式**取对插图
/// 排版有意义的声明，其余忽略：
/// - `display: none` → 不渲染（占位图 / 统计像素常这么写）；
/// - `width` / `max-width` → `Npx` 或 `N%`（百分比相对正文宽度）；
/// - `max-height` → `Npx`（超高图按上限截断显示高度）。
///
/// 明确不处理：`height`（显式高度会拉伸变形，源里 99% 是 `auto`）、
/// `em/rem/vw/calc()` 等无法换算的单位、以及卡片模式（卡片宽度由用户设置
/// 决定，源样式不覆盖）。`style` 里的 `text` / `inline`（行内图标标记）
/// 不是 CSS，解析结果为空，不影响调用方的 `inline` 判定。
class NovelImageStyle {
  /// `display: none`。
  final bool hidden;

  /// `width: Npx`。
  final double? widthPx;

  /// `width: N%`，已归一化为 0–1。
  final double? widthFactor;

  /// `max-width: Npx`。
  final double? maxWidthPx;

  /// `max-width: N%`，已归一化为 0–1。
  final double? maxWidthFactor;

  /// `max-height: Npx`。
  final double? maxHeightPx;

  const NovelImageStyle({
    this.hidden = false,
    this.widthPx,
    this.widthFactor,
    this.maxWidthPx,
    this.maxWidthFactor,
    this.maxHeightPx,
  });

  /// 无有效声明（含 `null` / 空串 / 非 CSS 内容）。
  static const NovelImageStyle empty = NovelImageStyle();

  bool get isDefault =>
      !hidden &&
      widthPx == null &&
      widthFactor == null &&
      maxWidthPx == null &&
      maxWidthFactor == null &&
      maxHeightPx == null;

  /// 单个声明：`prop: value`，忽略行内注释与多余空白。
  static final RegExp _declaration = RegExp(r'([a-zA-Z-]+)\s*:\s*([^;]+)');

  /// 只接受 `123` / `12.5` 后跟 `px` 或 `%`（大小写不敏感）。
  static final RegExp _length = RegExp(r'^([0-9]*\.?[0-9]+)\s*(px|%)$');

  static NovelImageStyle parse(String? css) {
    final raw = css?.trim() ?? '';
    // `text` / `inline` 是插图选项，不是 CSS；没有冒号直接当无声明。
    if (raw.isEmpty || !raw.contains(':')) return empty;
    var hidden = false;
    double? widthPx;
    double? widthFactor;
    double? maxWidthPx;
    double? maxWidthFactor;
    double? maxHeightPx;
    for (final m in _declaration.allMatches(raw)) {
      final prop = m.group(1)!.toLowerCase();
      var value = m.group(2)!.trim().toLowerCase();
      // 去掉 `!important` 尾巴（书源常带）。
      final bang = value.indexOf('!');
      if (bang >= 0) value = value.substring(0, bang).trim();
      switch (prop) {
        case 'display':
          if (value == 'none') hidden = true;
        case 'width':
          final len = _parseLength(value);
          if (len != null) {
            if (len.isPercent) {
              widthFactor = len.value;
            } else {
              widthPx = len.value;
            }
          }
        case 'max-width':
          final len = _parseLength(value);
          if (len != null) {
            if (len.isPercent) {
              maxWidthFactor = len.value;
            } else {
              maxWidthPx = len.value;
            }
          }
        case 'max-height':
          final len = _parseLength(value);
          if (len != null && !len.isPercent) maxHeightPx = len.value;
      }
    }
    if (!hidden &&
        widthPx == null &&
        widthFactor == null &&
        maxWidthPx == null &&
        maxWidthFactor == null &&
        maxHeightPx == null) {
      return empty;
    }
    return NovelImageStyle(
      hidden: hidden,
      widthPx: widthPx,
      widthFactor: widthFactor,
      maxWidthPx: maxWidthPx,
      maxWidthFactor: maxWidthFactor,
      maxHeightPx: maxHeightPx,
    );
  }

  /// 按可用宽度 [available] 求插图目标宽度；无宽度声明时原样返回。
  ///
  /// 先取 `width`（px 优先于百分比），再受 `max-width` 约束，最后夹到
  /// `(0, available]`——源把宽度写超屏时不横向溢出。
  double resolveWidth(double available) {
    var w = available;
    if (widthPx != null) {
      w = widthPx!;
    } else if (widthFactor != null) {
      w = available * widthFactor!;
    }
    final maxPx = maxWidthPx;
    if (maxPx != null && w > maxPx) w = maxPx;
    final maxFactor = maxWidthFactor;
    if (maxFactor != null && w > available * maxFactor) {
      w = available * maxFactor;
    }
    if (w <= 0) return 0;
    return w > available ? available : w;
  }

  /// 按 `max-height` 截断显示高度；无声明时原样返回。
  double clampHeight(double height) {
    final cap = maxHeightPx;
    if (cap == null || height <= cap) return height;
    return cap;
  }

  static _Length? _parseLength(String value) {
    final m = _length.firstMatch(value);
    if (m == null) return null;
    final num = double.tryParse(m.group(1)!);
    if (num == null || num <= 0) return null;
    final isPercent = m.group(2) == '%';
    return _Length(isPercent ? (num / 100).clamp(0.0, 1.0) : num, isPercent);
  }
}

class _Length {
  const _Length(this.value, this.isPercent);

  final double value;
  final bool isPercent;
}
