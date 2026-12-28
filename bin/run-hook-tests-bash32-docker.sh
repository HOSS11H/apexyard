#!/usr/bin/env bash
# Run the hook test suite under bash 3.2 in a Linux Docker container.
#
# Stands in for the macOS bash-3.2 CI leg while GitHub Actions cannot run
# (KAN-266, criterion 5). The macOS leg itself is a follow-up.
#
# Image: the official Docker Hub image `bash:3.2` (Alpine with bash 3.2 at
# /usr/local/bin/bash), pinned by the digest of its multi-platform index as
# Docker Hub gave it on 2026-12-26 (review of PR #10). This script never pulls
# or builds it: it runs with `--pull never` and stops when the image is not on
# the machine. Pull it once by hand, when that download is approved:
#
#     docker pull bash@sha256:cf0cad9724a4ef6abc3a94e83bb3b7622770ed3063f4a4827339c0ab62d2b643
#
# At each run, the container installs jq, git, python3 and the other test
# tools from the Alpine package mirror. That is a second download. These
# packages are not pinned, because the Alpine mirror drops old versions. To
# pin them too, build an image that already holds them and set BASH32_IMAGE
# to it. The install step is skipped when jq is present.
#
# Run this script from a scratch clone, not from the ops checkout. The
# container mounts the whole checkout read-only, with its untracked and
# ignored files, and the install step runs unpinned packages as root with
# network access (review of PR #10). A scratch clone holds only the
# committed files.
#
# Usage: bin/run-hook-tests-bash32-docker.sh [extra args for run-hook-tests.sh]
set -euo pipefail

IMAGE="${BASH32_IMAGE:-bash@sha256:cf0cad9724a4ef6abc3a94e83bb3b7622770ed3063f4a4827339c0ab62d2b643}"
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
MOUNT_ROOT="$ROOT"
case "${OSTYPE:-}" in
  msys*|cygwin*)
    # Git Bash on Windows: give docker a C:/... path, and stop MSYS from
    # rewriting the /src and /work paths in the arguments below.
    MOUNT_ROOT="$(cd "$ROOT" && pwd -W)"
    export MSYS_NO_PATHCONV=1
    ;;
esac

if ! command -v docker >/dev/null 2>&1; then
  echo "run-hook-tests-bash32-docker: docker is not installed." >&2
  exit 1
fi
if ! docker image inspect "$IMAGE" >/dev/null 2>&1; then
  echo "run-hook-tests-bash32-docker: image $IMAGE is not on this machine." >&2
  echo "  This script does not download it. After approval, run: docker pull $IMAGE" >&2
  exit 1
fi

# shellcheck disable=SC2016  # expanded inside the container
exec docker run --rm --pull never \
  -v "$MOUNT_ROOT:/src:ro" \
  -e CI=1 \
  "$IMAGE" sh -c '
    set -e
    if ! command -v jq >/dev/null 2>&1; then
      apk add --no-cache -q jq git python3 coreutils findutils grep sed gawk diffutils util-linux perl >/dev/null
    fi
    git config --global user.email "ci@apexyard.test"
    git config --global user.name "apexyard-ci"
    git config --global init.defaultBranch main
    git config --global --add safe.directory "*"
    # The suite writes sandboxes next to the tests: run on a copy.
    cp -a /src /work
    cd /work
    # The hooks start with #!/bin/bash, as on macOS, where /bin/bash is 3.2.
    # The image has bash 3.2 only at /usr/local/bin/bash, and a package
    # may bring a newer /bin/bash. Point /bin/bash and PATH at 3.2.
    ln -sf /usr/local/bin/bash /bin/bash
    mkdir -p /tmp/b32bin
    ln -sf /usr/local/bin/bash /tmp/b32bin/bash
    for b in /bin/bash /tmp/b32bin/bash; do
      case "$("$b" --version | head -1)" in
        *"version 3.2."*) ;;
        *) echo "$b is not bash 3.2" >&2; exit 1 ;;
      esac
    done
    PATH="/tmp/b32bin:$PATH" /bin/bash bin/run-hook-tests.sh "$@"
  ' run-hook-tests "$@"
