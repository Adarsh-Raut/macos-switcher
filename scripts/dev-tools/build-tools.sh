#!/bin/zsh
# Compiles the dev/test tools in this folder into ./bin (gitignored).
# Usage: scripts/dev-tools/build-tools.sh
set -euo pipefail
cd "${0:A:h}"
mkdir -p bin
for f in *.swift; do
  swiftc -O "$f" -o "bin/${f%.swift}" 2>&1 | grep -v warning || true
done
cp goto.sh bin/ && chmod +x bin/goto.sh
cp px.py bin/
echo "Built tools into $(pwd)/bin"
