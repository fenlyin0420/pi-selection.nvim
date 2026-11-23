#!/usr/bin/env bash
# Drive every scenario in a headless Neovim; "e2e" also runs pi-selection's real /selection
# handler against the state file this session wrote.
set -euo pipefail
cd "$(dirname "$0")/.."

STATE=/tmp/pi-selection-test.json
for scenario in visual-mode linewise charwise held moved-away edited terminal-buffer; do
	rm -f "$STATE"
	printf '\n===== %s\n' "$scenario"
	nvim --headless --clean -l test/drive.lua "$scenario" "$STATE" 2>&1 | tail -2
done
rm -f "$STATE"

printf '\n===== e2e\n'
nvim --headless --clean -l test/drive.lua e2e 2>&1 | tail -9
