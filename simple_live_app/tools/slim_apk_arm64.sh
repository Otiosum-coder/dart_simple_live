#!/usr/bin/env bash
# slim_apk_arm64.sh —— universal release APK 瘦身为仅含 arm64 的单包, versionCode 不变。
# 用法: slim_apk_arm64.sh <输入apk> <输出apk> [abi=arm64-v8a]
set -euo pipefail
IN="$1"; OUT="$2"; ABI="${3:-arm64-v8a}"
BT="E:/Enviroment/Android_SDK/build-tools/34.0.0"
JKS="E:/Project/simple_live.jks"
STOREPASS="nihaohaha"
KEYPASS="nihaohaha"
ALIAS="simple_live"
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT
mkdir -p "$WORK/apk"
unzip -q "$IN" -d "$WORK/apk"
echo "== 原有 abi =="; ls "$WORK/apk/lib" 2>/dev/null || true
for d in "$WORK"/apk/lib/*/; do
  abi="$(basename "$d")"
  if [ "$abi" != "$ABI" ]; then echo "删除 arch: $abi"; rm -rf "$d"; fi
done
echo "== 保留 abi =="; ls "$WORK/apk/lib"
( cd "$WORK/apk" && zip -q -r -X "$WORK/unsigned.apk" . -x "META-INF/*" )
"$BT/zipalign.exe" -f -p 4 "$WORK/unsigned.apk" "$WORK/aligned.apk"
"$BT/apksigner.bat" sign --ks "$JKS" --ks-pass "pass:$STOREPASS" --key-pass "pass:$KEYPASS" --ks-key-alias "$ALIAS" --out "$OUT" "$WORK/aligned.apk"
echo "== 完成: $OUT =="; ls -la "$OUT"