#!/usr/bin/env python3
"""生成 lib/features/shuyuan/analyze/html5_entities.dart。

数据源：Python 标准库 html.entities.html5（HTML5 命名实体全集，2231 项，
其中带尾分号的 2125 项为完整名，其余为无分号的遗留简写，值与之相同）。
jsoup 1.16.2 的命名实体表与之一致（`&equals;`→`=`、`&lang;`→U+27E8、
`&NBSP;` 不解、`&amp` 无分号仍解），故 JS 侧 jsoup_dom.dart 以本表为准，
HTML4 表仅作为大小写不敏感/无分号超集兜底。

用法：python tool/parity/gen_html5_entities.py
"""
from __future__ import annotations

import html.entities
import pathlib

OUT = pathlib.Path(__file__).resolve().parents[2] / "lib" / "features" / "shuyuan" / "analyze" / "html5_entities.dart"


def dart_escape(value: str) -> str:
    parts = []
    for ch in value:
        cp = ord(ch)
        parts.append(f"\\u{cp:04X}" if cp <= 0xFFFF else f"\\u{{{cp:X}}}")
    return "".join(parts)


def main() -> None:
    items = sorted(
        (name, value)
        for name, value in html.entities.html5.items()
        if name.endswith(";")
    )
    lines = [
        "/// HTML5 命名实体表（WHATWG 全集，2125 个带分号名字，来自 Python 标准库",
        "/// `html.entities.html5`），供 JS 侧 jsoup_dom.dart 对齐 jsoup 1.16.2",
        "/// tokenizer 的实体解码范围与取值（`&equals;`、`&lang;`=U+27E8 等）。",
        "///",
        "/// 由 `python tool/parity/gen_html5_entities.py` 生成，请勿手改。",
        "library;",
        "",
        "const Map<String, String> html5NamedEntities = {",
    ]
    for name, value in items:
        lines.append(f"  '{name}': '{dart_escape(value)}',")
    lines.append("};")
    lines.append("")
    OUT.write_text("\n".join(lines), encoding="utf-8", newline="\n")
    print(f"wrote {OUT} ({len(items)} entries)")


if __name__ == "__main__":
    main()
