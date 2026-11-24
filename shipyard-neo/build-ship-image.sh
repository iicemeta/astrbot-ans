#!/usr/bin/env bash
# 构建「带浏览器 + ffmpeg」的 ship 沙箱镜像，并让它占据 :latest 这个 tag。
#
# 结果：bay / config.yaml / AstrBot 全都不用改（它们引用的是 :latest）。
# 回滚：docker tag ghcr.io/astrbotdevs/shipyard-neo-ship:origin \
#                  ghcr.io/astrbotdevs/shipyard-neo-ship:latest
#
# 用法（在 Git Bash / Linux 下）：
#   ./build-ship-image.sh
#   APT_MIRROR=mirrors.aliyun.com ./build-ship-image.sh     # 换 apt 源加速
set -euo pipefail

cd "$(dirname "$0")"

BASE=ghcr.io/astrbotdevs/shipyard-neo-ship
APT_MIRROR="${APT_MIRROR:-}"
# 增量重建用：BASE_IMAGE=...:browser ./build-ship-image.sh
# 只补新增的层，不重新下载 chromium / ffmpeg。默认仍从官方基线全量构建。
BASE_IMAGE="${BASE_IMAGE:-$BASE:origin}"

if ! docker image inspect "$BASE:latest" >/dev/null 2>&1; then
  echo "ERROR: 本地没有 $BASE:latest，先 docker pull $BASE:latest" >&2
  exit 1
fi

# 只在第一次备份。origin 已存在说明官方基线已经存好，
# 此时 latest 很可能已经是本脚本的产物，再 tag 一次会把基线覆盖掉。
if docker image inspect "$BASE:origin" >/dev/null 2>&1; then
  echo "==> $BASE:origin 已存在，跳过备份（保护原始基线）"
else
  echo "==> 备份官方镜像：$BASE:latest -> $BASE:origin"
  docker tag "$BASE:latest" "$BASE:origin"
fi

echo "==> 构建 $BASE:latest（base=$BASE_IMAGE）"
BUILD_ARGS=(--build-arg "BASE_IMAGE=$BASE_IMAGE")
if [ -n "$APT_MIRROR" ]; then
  BUILD_ARGS+=(--build-arg "APT_MIRROR=$APT_MIRROR")
fi

docker build \
  -f ship-image/Dockerfile \
  "${BUILD_ARGS[@]}" \
  -t "$BASE:latest" \
  ship-image

echo "==> 完成"
docker image inspect "$BASE:latest" --format 'id={{.Id}} size={{.Size}}'
