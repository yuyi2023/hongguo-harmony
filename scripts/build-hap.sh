#!/usr/bin/env bash
set -euo pipefail

cd "$(dirname "$0")/.."

if [[ ! -f build-profile.json5 ]]; then
  echo "缺少 build-profile.json5，请先复制模板："
  echo "  cp build-profile.example.json5 build-profile.json5"
  echo "然后在 DevEco Studio 中配置自动签名。"
  exit 1
fi

HVIGOR_BIN="${HVIGOR:-}"
if [[ -z "$HVIGOR_BIN" ]]; then
  if command -v hvigorw >/dev/null 2>&1; then
    HVIGOR_BIN="hvigorw"
  elif [[ -x "/Applications/DevEco-Studio.app/Contents/tools/hvigor/bin/hvigorw" ]]; then
    HVIGOR_BIN="/Applications/DevEco-Studio.app/Contents/tools/hvigor/bin/hvigorw"
  else
    echo "未找到 hvigorw，请安装 DevEco Studio 或设置 HVIGOR 环境变量。"
    exit 1
  fi
fi

"$HVIGOR_BIN" assembleHap \
  --mode module \
  -p product=default \
  -p module=entry@default \
  --no-daemon

echo
echo "构建完成，产物："
ls -lh entry/build/default/outputs/default/ 2>/dev/null || true
