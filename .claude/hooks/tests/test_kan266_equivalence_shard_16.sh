#!/usr/bin/env bash
# KAN-266 equivalence, shard 16 of 16. See _kan266-equivalence.sh.
KAN266_SHARD=16
KAN266_SHARDS=16
# shellcheck disable=SC1091
. "$(cd "$(dirname "${BASH_SOURCE[0]:-$0}")" && pwd)/_kan266-equivalence.sh"
