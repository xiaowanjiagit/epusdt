#!/usr/bin/env bash
# 在本机构建 linux/amd64 镜像并推送到私有仓库；Dokploy 只拉取，不在服务器上编译。
#
# 用法：scripts/publish-image.sh   （先 docker login 一次推送地址）
#   REGISTRY   推送地址，默认 registry-direct.5191ai.com（不经 Cloudflare，大的镜像层也推得上去）
#   PLATFORM   目标平台，默认 linux/amd64
#   GOPROXY    构建时下载 Go 依赖的地址，默认 https://goproxy.cn,direct
#
# 构建的是当前 HEAD 提交（git archive 导出），未提交的改动不会进入镜像。
# 每次都推 <12位提交号> 标签；只有 HEAD 已在 origin/main 上时才同时推 latest，
# 线上 Dokploy 的 IMAGE_TAG=latest，推完直接点 Deploy 即可。回滚时把 IMAGE_TAG 改成旧提交号。

set -Eeuo pipefail

REGISTRY="${REGISTRY:-registry-direct.5191ai.com}"
PLATFORM="${PLATFORM:-linux/amd64}"
# Go 依赖从国内镜像下载，不走本机代理
GOPROXY="${GOPROXY:-https://goproxy.cn,direct}"
readonly PROJECT="epusdt"
# 组件名:构建目录（相对仓库根目录），镜像名为 <项目代号>-<组件名>
readonly COMPONENTS=("app:.")

cd "$(git rev-parse --show-toplevel)"

tag="$(git rev-parse --short=12 HEAD)"
# 只取最近的 tag（上游的 v2.x.y），作为镜像里的版本号（与上游 Release 一样带 v 前缀）
version="$(git describe --tags --abbrev=0)"
# 用提交时间而非当前时间：同一提交重跑时构建参数不变，才能命中缓存，不用重新下载依赖
build_date="$(TZ=UTC git show -s --format=%cd --date=format-local:%Y-%m-%dT%H:%M:%SZ HEAD)"

if ! git diff --quiet HEAD --; then
  printf '[WARN] 工作区有未提交的改动，镜像只包含 HEAD（%s）的内容\n' "$tag" >&2
fi

# latest 就是线上下次部署的版本，只允许已合入 main 的提交占用它，避免功能分支被误发上线
git fetch --quiet origin main
push_latest=false
if git merge-base --is-ancestor HEAD origin/main; then
  push_latest=true
else
  printf '[WARN] HEAD（%s）不在 origin/main 上，只推提交号标签，不更新 latest\n' "$tag" >&2
fi

# 先全部构建，任一组件失败就不推送，避免仓库里出现半套镜像
images=()
for entry in "${COMPONENTS[@]}"; do
  name="${entry%%:*}"
  dir="${entry#*:}"
  image="${REGISTRY}/${PROJECT}-${name}"
  tree="HEAD"
  [[ "$dir" == "." ]] || tree="HEAD:${dir}"

  printf '[INFO] 构建 %s:%s（%s，版本 %s）\n' "$image" "$tag" "$PLATFORM" "$version" >&2
  tags=(-t "${image}:${tag}")
  if [[ "$push_latest" == true ]]; then
    tags+=(-t "${image}:latest")
  fi
  git archive --format=tar "$tree" | docker build \
    --platform "$PLATFORM" \
    --build-arg BUILD_VERSION="$version" \
    --build-arg BUILD_COMMIT="$tag" \
    --build-arg BUILD_DATE="$build_date" \
    --build-arg GOPROXY="$GOPROXY" \
    "${tags[@]}" \
    -
  images+=("$image")
done

for image in "${images[@]}"; do
  docker push "${image}:${tag}"
  if [[ "$push_latest" == true ]]; then
    docker push "${image}:latest"
  fi
done

if [[ "$push_latest" == true ]]; then
  printf '\n[INFO] 已推送 %s 和 latest。线上 IMAGE_TAG=latest 时，直接在 Dokploy 点 Deploy 即可。\n' "$tag"
else
  printf '\n[INFO] 已推送 %s（未更新 latest）。要部署这个版本，把 Dokploy 的 IMAGE_TAG 临时改成它。\n' "$tag"
fi
printf 'IMAGE_TAG=%s\n' "$tag"
