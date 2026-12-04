#!/usr/bin/env bash
# 更新部署仓库中某个 overlay 的镜像 tag，行为与 Tekton 的 gitops-update-image 一致。
# 用法：
#   ./update-deploy-repo.sh --repo URL --overlay dev --image REG/IMG --tag SHA [--workdir DIR]
set -euo pipefail

REPO=""
OVERLAY="dev"
IMAGE=""
TAG=""
WORKDIR=""
BRANCH="main"

while [[ $# -gt 0 ]]; do
  case "$1" in
    --repo) REPO="$2"; shift 2 ;;
    --overlay) OVERLAY="$2"; shift 2 ;;
    --image) IMAGE="$2"; shift 2 ;;
    --tag) TAG="$2"; shift 2 ;;
    --branch) BRANCH="$2"; shift 2 ;;
    --workdir) WORKDIR="$2"; shift 2 ;;
    *) echo "unknown arg: $1" >&2; exit 2 ;;
  esac
done

[[ -n "$REPO" && -n "$IMAGE" && -n "$TAG" ]] || {
  echo "usage: $0 --repo URL --image REG/IMG --tag SHA [--overlay dev]" >&2
  exit 2
}
command -v yq >/dev/null || { echo "yq is required" >&2; exit 1; }
command -v git >/dev/null || { echo "git is required" >&2; exit 1; }

if [[ -z "$WORKDIR" ]]; then
  WORKDIR="$(mktemp -d)"
  trap 'rm -rf "$WORKDIR"' EXIT
  git clone --depth 1 --branch "$BRANCH" "$REPO" "$WORKDIR"
fi

FILE="$WORKDIR/apps/shop/overlays/$OVERLAY/kustomization.yaml"
[[ -f "$FILE" ]] || { echo "overlay not found: $FILE" >&2; exit 1; }

IMAGE="$IMAGE" TAG="$TAG" yq -i \
  '(.images[] | select(.name == strenv(IMAGE))).newTag = strenv(TAG)' "$FILE"

if git -C "$WORKDIR" diff --quiet -- "$FILE"; then
  echo "tag already $TAG, nothing to do"
  exit 0
fi

git -C "$WORKDIR" add "apps/shop/overlays/$OVERLAY/kustomization.yaml"
git -C "$WORKDIR" -c user.name=tekton-ci -c user.email=tekton-ci@shop.local \
  commit -m "chore($OVERLAY): bump ${IMAGE##*/} to $TAG"
git -C "$WORKDIR" push origin "HEAD:$BRANCH"
echo "updated $IMAGE -> $TAG in $OVERLAY"
