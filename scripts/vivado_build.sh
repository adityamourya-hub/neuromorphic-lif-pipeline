#!/usr/bin/env bash
# Wrapper: run the Vivado batch build if Vivado is installed, otherwise explain.
# Usage: scripts/vivado_build.sh [ila]
set -euo pipefail
cd "$(dirname "$0")/.."
if ! command -v vivado >/dev/null 2>&1; then
  echo "Vivado not found in PATH. Install Vivado ML Standard (free; supports xc7a35t),"
  echo "source <install>/settings64.sh and re-run. Nothing was built."
  exit 2
fi
vivado -mode batch -nojournal -log vivado/out/build.log -source vivado/build.tcl -tclargs "${1:-}"
