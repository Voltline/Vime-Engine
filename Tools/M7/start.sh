set -euo pipefail
for i in 0 1 2 3 4;do
    modes=(lazy load batch)
    for n in 0 1 2;do
        for layout in full nine;do
            M7_MODE=B START="${modes[$(((i+n)%3))]}" LAYOUT=$layout "$1" >> "$2/start.jsonl"
        done
    done
done
