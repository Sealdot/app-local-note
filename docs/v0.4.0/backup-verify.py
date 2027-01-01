#!/usr/bin/env python3
"""Read-only independent manifest, date and byte-integrity check for a Local Note v1 backup."""
import argparse
from datetime import date, datetime
import hashlib
import json
from pathlib import Path
import sys
from uuid import UUID


def require(condition, message):
    if not condition:
        raise ValueError(message)


def read_file(path):
    require(not path.is_symlink() and path.is_file(), f"{path.name} · 缺失或不是普通文件")
    return path.read_bytes()


def verify(directory):
    require(not directory.is_symlink() and directory.is_dir() and not directory.name.endswith(".partial"),
            "请选择已完成的备份目录")
    manifest = json.loads(read_file(directory / "manifest.json"))
    days = directory / "days"
    require(not days.is_symlink() and days.is_dir(), "缺少有效的 days 目录")
    require(type(manifest["formatVersion"]) is int and manifest["formatVersion"] == 1, "版本不受支持")
    require(isinstance(manifest["appVersion"], str) and manifest["appVersion"], "缺少应用版本")
    timestamp = datetime.fromisoformat(manifest["createdAt"].replace("Z", "+00:00"))
    require(timestamp.tzinfo, "缺少时间偏移")
    entries = manifest["entries"]
    require(isinstance(entries, list) and entries and type(manifest["dayCount"]) is int and
            len(entries) == manifest["dayCount"], "日期数量不符")
    seen = set()
    for entry in entries:
        key = entry["dateKey"]
        require(date.fromisoformat(key).isoformat() == key, f"{key} · 日期格式不符")
        require(key not in seen, f"{key} · 日期重复")
        seen.add(key)
        require(entry["path"] == f"days/{key}.json", f"{key} · 路径不符")
        raw = read_file(days / f"{key}.json")
        require(type(entry["byteCount"]) is int and len(raw) == entry["byteCount"], f"{key} · 字节数不符")
        require(hashlib.sha256(raw).hexdigest() == entry["sha256"], f"{key} · SHA-256 校验失败")
        document = json.loads(raw)
        require(document["dateKey"] == key and isinstance(document["items"], list), f"{key} · 日文件无效")
        require(document.get("schemaVersion", 1) == 1, f"{key} · 日文件版本不受支持")
        ids = [UUID(item["id"]) for item in document["items"] if item.get("id") is not None]
        require(len(set(ids)) == len(ids), f"{key} · 行标识重复")
    actual = {p.name for p in days.iterdir() if p.suffix.lower() == ".json"}
    require(actual == {f"{key}.json" for key in seen}, "days 与清单列出的文件不一致")
    return len(seen)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("directory", type=Path)
    args = parser.parse_args()
    try:
        count = verify(args.directory)
    except (OSError, ValueError, AttributeError, TypeError, KeyError) as error:
        sys.exit(f"核验失败 · {error}")
    print(f"通过 · {count} 个日文件的清单、日期、字节数和 SHA-256 一致。")
