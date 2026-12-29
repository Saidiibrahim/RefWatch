#!/usr/bin/env bash
set -euo pipefail
umask 077
scratch=$(mktemp -d "${TMPDIR:-/tmp}/refwatch-host-contracts.XXXXXX")
trap 'rm -rf "$scratch"' EXIT
for host in node worker; do
  REFWATCH_CONTRACT_PROOF="$scratch/$host.json" bash scripts/run-local-route-matrix.sh "$host"
done
diff -u "$scratch/node.json" "$scratch/worker.json"
echo "Scheduled match, event order, metrics and fixture link agree on both HTTP hosts."
