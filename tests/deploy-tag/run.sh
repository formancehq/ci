#!/usr/bin/env bash
# Tests for actions/deploy-tag, against a fake docker that keeps a registry in
# a directory. Needs only bash and jq: ./tests/deploy-tag/run.sh

set -uo pipefail
export LC_ALL=C

ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)
DEPLOY_TAG="$ROOT/actions/deploy-tag/deploy-tag.sh"

WORK=$(mktemp -d)
trap 'rm -rf "$WORK"' EXIT

PASS=0
FAIL=0

ok() { PASS=$((PASS + 1)); echo "ok   - $1"; }
ko() { FAIL=$((FAIL + 1)); echo "FAIL - $1"; [[ -n ${2:-} ]] && echo "       $2"; }

# --- Fake docker --------------------------------------------------------------
#
# $REGISTRY/<image with / replaced by _>/<tag> holds "<digest> <kind>" for each
# tag, kind being index or manifest. Like buildx, create wraps a single image
# manifest in a new index unless given --prefer-index=false. FAKE_NO_BUILDX=1
# removes buildx, FAKE_REWRITE=1 makes create push another digest than its
# source.

mkdir -p "$WORK/bin"
cat >"$WORK/bin/docker" <<'EOF'
#!/usr/bin/env bash
set -euo pipefail
echo "docker $*" >>"$REGISTRY/calls"
[[ ${1:-} == buildx ]] || exit 1
[[ -z ${FAKE_NO_BUILDX:-} ]] || { echo "docker: unknown command: docker buildx" >&2; exit 1; }
dir() { local image=$1; if [[ $image == *@* ]]; then image=${image%@*}; else image=${image%:*}; fi; echo "$REGISTRY/${image//\//_}"; }
entry() { # entry <image:tag or image@digest>: prints "<digest> <kind>"
  local ref=$1 d
  d=$(dir "$ref")
  if [[ $ref == *@* ]]; then
    grep -h "^${ref##*@} " "$d"/* 2>/dev/null | head -1
  else
    cat "$d/${ref##*:}" 2>/dev/null
  fi
}
case "${2:-} ${3:-}" in
  "version ") echo "github.com/docker/buildx v0.30.0" ;;
  "imagetools inspect")
    e=$(entry "$4") || true
    [[ -n $e ]] || { echo "ERROR: $4: not found" >&2; exit 1; }
    read -r digest kind <<<"$e"
    type=application/vnd.oci.image.index.v1+json
    [[ $kind == index ]] || type=application/vnd.oci.image.manifest.v1+json
    printf '{"digest":"%s","mediaType":"%s"}\n' "$digest" "$type" ;;
  "imagetools create")
    shift 3
    prefer_index=true dst="" src=""
    while (($#)); do
      case $1 in
        --prefer-index=*) prefer_index=${1#*=} ;;
        --tag) dst=$2; shift ;;
        -*) exit 1 ;;
        *) src=$1 ;;
      esac
      shift
    done
    e=$(entry "$src") || true
    [[ -n $dst && -n $e ]] || exit 1
    read -r digest kind <<<"$e"
    if [[ $kind == manifest && $prefer_index == true ]]; then
      digest=sha256:wrapped-${digest#sha256:} kind=index
    fi
    [[ -z ${FAKE_REWRITE:-} ]] || digest=sha256:rewritten
    mkdir -p "$(dir "$dst")"
    echo "$digest $kind" >"$(dir "$dst")/${dst##*:}" ;;
  *) exit 1 ;;
esac
EOF
chmod +x "$WORK/bin/docker"
export PATH="$WORK/bin:$PATH"

publish() { # publish <image> <tag> <digest> [index|manifest]
  mkdir -p "$REGISTRY/${1//\//_}"
  echo "$3 ${4:-index}" >"$REGISTRY/${1//\//_}/$2"
}

digest() { # digest <image> <tag>
  cut -d' ' -f1 "$REGISTRY/${1//\//_}/$2" 2>/dev/null
}

# run <name>: fresh registry, then the script with the DEPLOY_TAG_* variables
# given after the name. Sets OUT, ERR and RC.
reset() {
  export REGISTRY="$WORK/registry-$1"
  rm -rf "$REGISTRY"
  mkdir -p "$REGISTRY"
  : >"$REGISTRY/calls"
}

run() {
  OUT="$WORK/out"
  : >"$OUT"
  ERR=$(env GITHUB_OUTPUT="$OUT" "$@" "$DEPLOY_TAG" 2>&1 >/dev/null)
  RC=$?
}

expect_fail() { # expect_fail <name> <error substring> <env...>
  local name=$1 want=$2
  shift 2
  run "$@"
  if ((RC == 0)); then
    ko "$name" "succeeded, want an error containing '$want'"
  elif [[ $ERR != *"$want"* ]]; then
    ko "$name" "error '$ERR' does not contain '$want'"
  elif grep -q 'imagetools create' "$REGISTRY/calls"; then
    ko "$name" "pushed a tag before failing"
  else
    ok "$name"
  fi
}

# --- Tagging ------------------------------------------------------------------

reset single
publish ghcr.io/formancehq/agent v2.12.1-dev.12.g8358bb3 sha256:aaa
run DEPLOY_TAG_IMAGES=ghcr.io/formancehq/agent DEPLOY_TAG_VERSION=v2.12.1-dev.12.g8358bb3
if ((RC != 0)); then
  ko "tags one image" "$ERR"
elif [[ $(digest ghcr.io/formancehq/agent v2.12.1-dev.12.g8358bb3.main) != sha256:aaa ]]; then
  ko "tags one image" "v2.12.1-dev.12.g8358bb3.main is '$(digest ghcr.io/formancehq/agent v2.12.1-dev.12.g8358bb3.main)'"
elif ! grep -qx 'tag=v2.12.1-dev.12.g8358bb3.main' "$OUT"; then
  ko "tags one image" "outputs: $(cat "$OUT")"
else
  ok "tags one image"
fi
if grep -q 'imagetools create --prefer-index=false --tag ghcr.io/formancehq/agent:v2.12.1-dev.12.g8358bb3.main ghcr.io/formancehq/agent@sha256:aaa$' "$REGISTRY/calls"; then
  ok "copies the manifest by digest"
else
  ko "copies the manifest by digest" "$(cat "$REGISTRY/calls")"
fi

reset several
publish ghcr.io/formancehq/operator v3.21.3-dev.8.g02d8aa8 sha256:op
publish ghcr.io/formancehq/operator-utils v3.21.3-dev.8.g02d8aa8 sha256:utils
run DEPLOY_TAG_IMAGES=$'\n  ghcr.io/formancehq/operator\n\nghcr.io/formancehq/operator-utils  \n' \
  DEPLOY_TAG_VERSION=v3.21.3-dev.8.g02d8aa8
if ((RC == 0)) &&
  [[ $(digest ghcr.io/formancehq/operator v3.21.3-dev.8.g02d8aa8.main) == sha256:op ]] &&
  [[ $(digest ghcr.io/formancehq/operator-utils v3.21.3-dev.8.g02d8aa8.main) == sha256:utils ]]; then
  ok "tags every image, ignoring blank lines and spaces"
else
  ko "tags every image, ignoring blank lines and spaces" "$ERR"
fi

reset prerelease-base
publish ghcr.io/formancehq/ledger v3.0.0-rc.5.dev.51.ge5484ea sha256:ledger
run DEPLOY_TAG_IMAGES=ghcr.io/formancehq/ledger DEPLOY_TAG_VERSION=v3.0.0-rc.5.dev.51.ge5484ea DEPLOY_TAG_SUFFIX=staging
if ((RC == 0)) && [[ $(digest ghcr.io/formancehq/ledger v3.0.0-rc.5.dev.51.ge5484ea.staging) == sha256:ledger ]] &&
  grep -qx 'tag=v3.0.0-rc.5.dev.51.ge5484ea.staging' "$OUT"; then
  ok "prerelease base and custom suffix"
else
  ko "prerelease base and custom suffix" "$ERR"
fi

reset single-manifest
publish ghcr.io/formancehq/agent v1.2.3-dev.1.gabc1234 sha256:single manifest
run DEPLOY_TAG_IMAGES=ghcr.io/formancehq/agent DEPLOY_TAG_VERSION=v1.2.3-dev.1.gabc1234
if ((RC == 0)) && [[ $(digest ghcr.io/formancehq/agent v1.2.3-dev.1.gabc1234.main) == sha256:single ]]; then
  ok "keeps a single image manifest as is"
else
  ko "keeps a single image manifest as is" "$ERR"
fi

reset port
publish localhost:5000/formancehq/agent v1.0.1-dev.1.gabc1234 sha256:local
run DEPLOY_TAG_IMAGES=localhost:5000/formancehq/agent DEPLOY_TAG_VERSION=v1.0.1-dev.1.gabc1234
if ((RC == 0)) && [[ $(digest localhost:5000/formancehq/agent v1.0.1-dev.1.gabc1234.main) == sha256:local ]]; then
  ok "registry with a port"
else
  ko "registry with a port" "$ERR"
fi

# --- Failures -----------------------------------------------------------------

reset invalid
for v in "" v1.2.3 1.2.3-dev.1.gabc1234 v1.2.3-dev.1.gabc1234+meta v1.2.3-dev..1 v01.2.3-dev.1 v1.2.3-dev.01; do
  expect_fail "rejects version '$v'" "is not a SemVer prerelease" \
    DEPLOY_TAG_IMAGES=ghcr.io/formancehq/agent DEPLOY_TAG_VERSION="$v"
done
for s in 1 main.ok "ma in" main+x; do
  expect_fail "rejects suffix '$s'" "is not an alphanumeric SemVer identifier" \
    DEPLOY_TAG_IMAGES=ghcr.io/formancehq/agent DEPLOY_TAG_VERSION=v1.2.3-dev.1.gabc1234 DEPLOY_TAG_SUFFIX="$s"
done
for i in ghcr.io/formancehq/agent:v1 ghcr.io/formancehq/agent@sha256:aaa agent GHCR.io/formancehq/agent; do
  expect_fail "rejects image '$i'" "is not an image name without tag or digest" \
    DEPLOY_TAG_IMAGES="$i" DEPLOY_TAG_VERSION=v1.2.3-dev.1.gabc1234
done
expect_fail "rejects no image" "no image given" \
  DEPLOY_TAG_IMAGES=$'\n \n' DEPLOY_TAG_VERSION=v1.2.3-dev.1.gabc1234

reset unpublished
publish ghcr.io/formancehq/operator v3.21.3-dev.8.g02d8aa8 sha256:op
expect_fail "fails before tagging when a version is not published" \
  "cannot read ghcr.io/formancehq/operator-utils:v3.21.3-dev.8.g02d8aa8" \
  DEPLOY_TAG_IMAGES=$'ghcr.io/formancehq/operator\nghcr.io/formancehq/operator-utils' \
  DEPLOY_TAG_VERSION=v3.21.3-dev.8.g02d8aa8

reset default-suffix
publish ghcr.io/formancehq/agent v1.2.3-dev.1.gabc1234 sha256:aaa
run DEPLOY_TAG_IMAGES=ghcr.io/formancehq/agent DEPLOY_TAG_VERSION=v1.2.3-dev.1.gabc1234 DEPLOY_TAG_SUFFIX=
if ((RC == 0)) && grep -qx 'tag=v1.2.3-dev.1.gabc1234.main' "$OUT"; then
  ok "empty suffix means main"
else
  ko "empty suffix means main" "$ERR"
fi

reset no-buildx
expect_fail "fails without buildx" "docker buildx is not available" \
  FAKE_NO_BUILDX=1 DEPLOY_TAG_IMAGES=ghcr.io/formancehq/agent DEPLOY_TAG_VERSION=v1.2.3-dev.1.gabc1234

reset rewrite
publish ghcr.io/formancehq/agent v1.2.3-dev.1.gabc1234 sha256:aaa
run FAKE_REWRITE=1 DEPLOY_TAG_IMAGES=ghcr.io/formancehq/agent DEPLOY_TAG_VERSION=v1.2.3-dev.1.gabc1234
if ((RC != 0)) && [[ $ERR == *"is sha256:rewritten, not sha256:aaa"* ]]; then
  ok "fails when the deploy tag is not the same manifest"
else
  ko "fails when the deploy tag is not the same manifest" "rc=$RC $ERR"
fi

echo
echo "$PASS passed, $FAIL failed"
((FAIL == 0))
