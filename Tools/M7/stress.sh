set -eo pipefail
for mode in C D E; do
 for set in cases contrast words weak;do
    file=$set
    args=()
    if [[ $set == weak ]];then file=cases;args=(我在想一个字);fi
    M7_MODE=$mode "$1" "$2/$file.txt" "${args[@]}" > "$3/$set-$mode.jsonl"
 done
done
