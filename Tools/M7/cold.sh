set -euo pipefail
for round in 1 2 3 4 5;do
 for layout in nine full;do
  M7_MODE=B M7_COLD=$layout "$1" >"$2/$layout-$round.jsonl"
 done
done
