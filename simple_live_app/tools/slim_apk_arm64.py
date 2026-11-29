#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""slim_apk_arm64.py —— 将 universal release APK 瘦身为仅含 arm64 的单包, versionCode 不变。
用法: python slim_apk_arm64.py <输入apk> <输出apk> [abi=arm64-v8a]
剔除 lib/<其他abi>/* 后重写 zip(zipfile), 再由调用方 zipalign+apksigner。"""
import sys, os, zipfile

def main():
    inp, out = sys.argv[1], sys.argv[2]
    abi = sys.argv[3] if len(sys.argv) > 3 else "arm64-v8a"
    removed = set()
    with zipfile.ZipFile(inp, "r") as zin, zipfile.ZipFile(out, "w", zipfile.ZIP_DEFLATED) as zout:
        for item in zin.infolist():
            name = item.filename
            if name.startswith("lib/") and "/" in name[4:]:
                abi_dir = name.split("/")[1]
                if abi_dir and abi_dir != abi:
                    removed.add(abi_dir)
                    continue
            data = zin.read(name)
            zout.writestr(item, data)
    print("removed abi dirs:", sorted(removed))
    print("kept abi:", abi)
    print("size:", os.path.getsize(out))

if __name__ == "__main__":
    main()