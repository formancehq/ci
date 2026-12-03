#!/usr/bin/env bash
# Adds a deploy tag to images that are already published: <version>.<suffix>
# (v3.21.3-dev.8.g1a2b3c4.main) points to the same manifest as <version>.
#
# A module's main pipeline runs it once the tests have passed, so a tool that
# deploys the latest build by tag (Kargo on the staging cluster) can follow the
# deploy tags only: pull request builds and builds that failed their tests have
# the same -dev versions (RFC-0013) but never get one. The deploy tag is still
# SemVer, sorts like its version, and the deployed version is the tag without
# the suffix.
#
# Environment:
#   DEPLOY_TAG_IMAGES   images without tag, one per line (ghcr.io/formancehq/agent)
#   DEPLOY_TAG_VERSION  published tag, a SemVer prerelease with a leading v
#   DEPLOY_TAG_SUFFIX   prerelease identifier appended to the version (default: main)
#   GITHUB_OUTPUT       file receiving the outputs (default: stdout)
#
# Outputs: tag.
#
# Needs docker with the buildx plugin and jq, logged in to the registry.

set -euo pipefail
export LC_ALL=C

die() {
  echo "::error::deploy-tag: $*" >&2
  exit 1
}

# SemVer prerelease with a leading v and no build metadata. The suffix becomes
# one more prerelease identifier, so the version must already have one.
_NUM='(0|[1-9][0-9]*)'
_ID='(0|[1-9][0-9]*|[0-9]*[A-Za-z-][0-9A-Za-z-]*)'
VERSION_RE="^v${_NUM}\.${_NUM}\.${_NUM}-${_ID}(\.${_ID})*$"
SUFFIX_RE='^[0-9]*[A-Za-z-][0-9A-Za-z-]*$'
IMAGE_RE='^[a-z0-9]+([._-][a-z0-9]+)*(:[0-9]+)?(/[a-z0-9]+([._-]+[a-z0-9]+)*)+$'

digest_of() {
  docker buildx imagetools inspect "$1" --format '{{json .Manifest}}' | jq -er '.digest'
}

main() {
  local version="${DEPLOY_TAG_VERSION:-}"
  local suffix="${DEPLOY_TAG_SUFFIX:-main}"
  local out="${GITHUB_OUTPUT:-/dev/stdout}"

  [[ $version =~ $VERSION_RE ]] ||
    die "version '${version}' is not a SemVer prerelease with a leading v (v1.2.3-dev.4.gabc1234)"
  [[ $suffix =~ $SUFFIX_RE ]] ||
    die "suffix '${suffix}' is not an alphanumeric SemVer identifier"

  local -a images=()
  local line
  while IFS= read -r line; do
    line="${line#"${line%%[![:space:]]*}"}"
    line="${line%"${line##*[![:space:]]}"}"
    [[ -z $line ]] && continue
    [[ $line =~ $IMAGE_RE ]] || die "image '${line}' is not an image name without tag or digest"
    images+=("$line")
  done <<<"${DEPLOY_TAG_IMAGES:-}"
  ((${#images[@]} > 0)) || die "no image given"

  docker buildx version >/dev/null 2>&1 || die "docker buildx is not available on this runner"

  local tag="${version}.${suffix}"
  local -a digests=()
  local i image digest tagged
  # Read every version first, so that a missing image tags none of them.
  for image in "${images[@]}"; do
    digest=$(digest_of "${image}:${version}") || die "cannot read ${image}:${version}"
    digests+=("$digest")
  done

  for i in "${!images[@]}"; do
    image=${images[i]}
    digest=${digests[i]}
    # One source, no annotation and --prefer-index=false: imagetools pushes the
    # source unchanged, whether an index or a single image manifest (by
    # default it wraps a single manifest in a new index, with another digest).
    docker buildx imagetools create --prefer-index=false --tag "${image}:${tag}" "${image}@${digest}"
    tagged=$(digest_of "${image}:${tag}") || die "cannot read ${image}:${tag}"
    [[ $tagged == "$digest" ]] ||
      die "${image}:${tag} is ${tagged}, not ${digest} like ${image}:${version}"
    echo "deploy-tag: ${image}:${tag} -> ${digest}" >&2
  done

  echo "tag=${tag}" >>"$out"
}

if [[ ${BASH_SOURCE[0]} == "$0" ]]; then
  main "$@"
fi
