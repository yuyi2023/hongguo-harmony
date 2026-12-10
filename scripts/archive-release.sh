#!/usr/bin/env bash
set -euo pipefail

# 本地发布归档：把某个版本的 HAP、源码快照、变更记录与校验值归档到
#   <workspace>/releases/hongguo-harmony/v<版本>/
# 归档目录含签名 HAP（个人调试证书），只保存在本机，请勿上传或提交。
#
# 用法：
#   scripts/archive-release.sh 2.0.13 [release-notes.md]
# 可选环境变量：
#   RELEASE_ARCHIVE_ROOT  自定义归档根目录
#   ARCHIVE_APP           应用归档目录名（默认 hongguo-harmony）

VERSION="${1:-}"
if [[ -z "$VERSION" ]]; then
  echo "用法: scripts/archive-release.sh <版本号，如 2.0.13> [release-notes.md]"
  exit 1
fi
VERSION="${VERSION#v}"
TAG="v$VERSION"
NOTES="${2:-}"

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
OUT="$ROOT/entry/build/default/outputs/default"
SIGNED="$OUT/entry-default-signed.hap"
UNSIGNED="$OUT/entry-default-unsigned.hap"
ARCHIVE_APP="${ARCHIVE_APP:-hongguo-harmony}"
ARCHIVE_ROOT="${RELEASE_ARCHIVE_ROOT:-$ROOT/../releases/$ARCHIVE_APP}"
DEST="$ARCHIVE_ROOT/$TAG"

if [[ ! -f "$SIGNED" ]]; then
  echo "未找到签名 HAP：$SIGNED"
  echo "请先构建：./scripts/build-hap.sh"
  exit 1
fi
if [[ ! -f "$UNSIGNED" ]]; then
  echo "未找到未签名 HAP：$UNSIGNED"
  echo "请使用 build-profile.example.json5 构建一次未签名包。"
  exit 1
fi

mkdir -p "$DEST"

cp "$SIGNED" "$DEST/hongguo-harmony-$VERSION-signed.hap"
cp "$UNSIGNED" "$DEST/hongguo-harmony-$VERSION-unsigned.hap"

if [[ -n "${ARCHIVE_SOURCE_REF:-}" ]]; then
  SOURCE_REF="$ARCHIVE_SOURCE_REF"
elif git -C "$ROOT" rev-parse "$TAG" >/dev/null 2>&1; then
  SOURCE_REF="$TAG"
else
  SOURCE_REF="HEAD"
  echo "提示：本地没有 $TAG 标签，源码快照将使用 HEAD（$(git -C "$ROOT" rev-parse --short HEAD)）。"
fi
git -C "$ROOT" archive --format=tar.gz -o "$DEST/source-$TAG.tar.gz" "$SOURCE_REF"

if [[ -f "$ROOT/CHANGELOG.md" ]]; then
  awk -v ver="$VERSION" 'BEGIN{on=0} /^## \[/{on = index($0, "[" ver "]") > 0} on' \
    "$ROOT/CHANGELOG.md" > "$DEST/changes.md"
  if [[ ! -s "$DEST/changes.md" ]]; then
    cp "$ROOT/CHANGELOG.md" "$DEST/changes.md"
  fi
fi

if [[ -n "$NOTES" && -f "$NOTES" ]]; then
  cp "$NOTES" "$DEST/release-notes.md"
elif [[ ! -f "$DEST/release-notes.md" ]]; then
  cat > "$DEST/release-notes.md" <<EOF
## 鸿果短剧 HarmonyOS $TAG

- 版本：$VERSION
- 源码与 Release：https://github.com/yuyi2023/hongguo-harmony/releases/tag/$TAG
- 详细变更见 changes.md，历史记录见仓库 CHANGELOG.md。

> 归档中的签名 HAP 仅用于本机安装验证，包含个人调试证书与设备信息，请勿分享或上传。
EOF
fi

VERSION_CODE="$(grep -oE '"versionCode"[[:space:]]*:[[:space:]]*[0-9]+' "$ROOT/AppScope/app.json5" | grep -oE '[0-9]+$' || true)"
COMMIT="$(git -C "$ROOT" rev-parse HEAD)"
SHORT_COMMIT="$(git -C "$ROOT" rev-parse --short HEAD)"
BUILD_TIME="$(date '+%Y-%m-%d %H:%M:%S %z')"

cat > "$DEST/build-info.txt" <<EOF
App: 鸿果短剧 (HarmonyOS)
Version: $VERSION
VersionCode: ${VERSION_CODE:-unknown}
Git commit: $COMMIT
Tag: $TAG (source ref: $SOURCE_REF)
Build time: $BUILD_TIME
Build command: hvigorw assembleHap --mode module -p product=default -p module=entry@default --no-daemon
Signed HAP: hongguo-harmony-$VERSION-signed.hap
Unsigned HAP: hongguo-harmony-$VERSION-unsigned.hap
EOF

python3 - "$DEST" "$VERSION" "$VERSION_CODE" "$COMMIT" "$TAG" "$SOURCE_REF" "$BUILD_TIME" <<'PY'
import hashlib
import json
import os
import sys

dest, version, version_code, commit, tag, source_ref, build_time = sys.argv[1:8]
files = sorted(
    name for name in os.listdir(dest)
    if os.path.isfile(os.path.join(dest, name)) and name != 'metadata.json'
)
artifacts = {}
for name in files:
    path = os.path.join(dest, name)
    digest = hashlib.sha256()
    with open(path, 'rb') as handle:
        for chunk in iter(lambda: handle.read(1024 * 1024), b''):
            digest.update(chunk)
    artifacts[name] = {
        'sha256': digest.hexdigest(),
        'bytes': os.path.getsize(path),
    }
metadata = {
    'app': '鸿果短剧',
    'platform': 'HarmonyOS',
    'version': version,
    'versionCode': version_code or None,
    'tag': tag,
    'sourceRef': source_ref,
    'gitCommit': commit,
    'buildTime': build_time,
    'publicRepo': 'https://github.com/yuyi2023/hongguo-harmony',
    'releaseUrl': 'https://github.com/yuyi2023/hongguo-harmony/releases/tag/' + tag,
    'artifacts': artifacts,
    'note': '本地归档包含签名 HAP，仅限本机保存，请勿上传或提交。',
}
with open(os.path.join(dest, 'metadata.json'), 'w', encoding='utf-8') as handle:
    json.dump(metadata, handle, ensure_ascii=False, indent=2)
    handle.write('\n')
PY

(
  cd "$DEST"
  find . -maxdepth 1 -type f ! -name 'SHA256SUMS.txt' -exec shasum -a 256 {} + | sort -k2 > SHA256SUMS.txt
)

echo
echo "已归档 $TAG → $DEST"
ls -lh "$DEST"
