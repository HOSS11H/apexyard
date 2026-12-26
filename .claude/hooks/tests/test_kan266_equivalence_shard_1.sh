#!/usr/bin/env bash
# KAN-266 equivalence, shard 1 of 4. See _kan266-equivalence.sh.
KAN266_SHARD=1
KAN266_SHARDS=4
# shellcheck disable=SC1091
. "$(cd "$(dirname "${BASH_SOURCE[0]:-$0}")" && pwd)/_kan266-equivalence.sh"
