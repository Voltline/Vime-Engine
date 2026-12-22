# Shared by the replay and standalone study builds after setting out.
flags=(-I .build/checkouts/swift-numerics/Sources/_NumericsShims/include)
for name in CVimeABI CRime CSentencePiece _NumericsShims; do
    for map in .build/out/Intermediates.noindex/*.build/Release/"$name"-t.build/"$name".modulemap; do
        if [[ -f "$map" ]]; then flags+=(-Xcc "-fmodule-map-file=$PWD/$map"); fi
    done
done
objects=()
for obj in "$out"/*.o; do
    # A previous swift test leaves test bundles and runner objects here.
    case "${obj##*/}" in
        VimeCore.o|VimeDictionary.o|*Tests*.o|CABIProbe.o) continue ;;
    esac
    objects+=("$obj")
done
