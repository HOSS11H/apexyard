#!/usr/bin/env bash
# KAN-178 L6 gate-skip test, shard 1 of 4, with part 1. See _kan178-gate-skip.sh.
# shellcheck disable=SC2034  # read by _kan178-gate-skip.sh
GS_SHARD=1 GS_SHARDS=4
# shellcheck disable=SC1091
. "$(cd "$(dirname "${BASH_SOURCE[0]:-$0}")" && pwd)/_kan178-gate-skip.sh"
