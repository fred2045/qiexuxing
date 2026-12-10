#!/usr/bin/env python3
"""把 String Catalog (.xcstrings) 展开成传统 .lproj/Localizable.strings。

SwiftPM 命令行构建只会把 .xcstrings 原样拷贝进资源 bundle，而运行时
Bundle.localizedString 读的是编译后的 .strings/.loctable，不会读源文件。
本脚本让命令行打包的 app 也能真正支持语言切换。

用法：python3 compile-xcstrings.py <xcstrings 路径> <资源输出目录>
"""

import json
import sys
from pathlib import Path


def escape(value: str) -> str:
    return (
        value.replace("\\", "\\\\")
        .replace('"', '\\"')
        .replace("\n", "\\n")
        .replace("\r", "\\r")
    )


def main() -> int:
    if len(sys.argv) != 3:
        print("用法: compile-xcstrings.py <xcstrings> <resources-dir>", file=sys.stderr)
        return 2

    catalog = Path(sys.argv[1])
    out_dir = Path(sys.argv[2])

    try:
        data = json.loads(catalog.read_text(encoding="utf-8"))
    except (OSError, json.JSONDecodeError) as exc:
        print(f"✗ 读取 {catalog} 失败: {exc}", file=sys.stderr)
        return 1

    # 收集每个语言 -> {key: translated value}
    buckets: dict[str, dict[str, str]] = {}
    for key, entry in data.get("strings", {}).items():
        localizations = entry.get("localizations", {})
        for language, payload in localizations.items():
            unit = payload.get("stringUnit", {})
            value = unit.get("value")
            if not value or unit.get("state") == "needsReview":
                continue
            buckets.setdefault(language, {})[key] = value

    # 源语言（sourceLanguage）在 xcstrings 里没有自己的 localizations 条目，
    # key 本身就是源文本。必须为它也生成 .lproj，否则选源语言时系统找不到
    # 对应语言包，会回退到英文名——表现为"选了简体中文却全是英文"。
    source_language = data.get("sourceLanguage", "zh-Hans")
    if source_language not in buckets:
        buckets[source_language] = {key: key for key in data.get("strings", {})}

    if not buckets:
        print("✗ xcstrings 中没有可翻译条目", file=sys.stderr)
        return 1

    for language, entries in buckets.items():
        lproj = out_dir / f"{language}.lproj"
        lproj.mkdir(parents=True, exist_ok=True)
        lines = [f'"{escape(key)}" = "{escape(value)}";' for key, value in entries.items()]
        (lproj / "Localizable.strings").write_text(
            "\n".join(lines) + "\n", encoding="utf-8"
        )
        print(f"✓ {lproj.name}/Localizable.strings ({len(entries)} 条)")

    return 0


if __name__ == "__main__":
    raise SystemExit(main())
