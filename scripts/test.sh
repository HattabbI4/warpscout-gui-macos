#!/bin/bash
# CI and local contributors use an isolated signing key and never touch the release ZIP.
set -euo pipefail
cd "$(dirname "$0")/.."
min_macos=$(plutil -extract LSMinimumSystemVersion raw Resources/Info.plist)
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
mkdir "$work/source"
cp -R Sources Resources scripts Tests tools "$work/source/"
cd "$work/source"
cache="${TMPDIR:-/tmp}/warpscout-swift-cache"
rm Resources/UpdatePublicKey
swift -module-cache-path "$cache" tools/release-sign.swift init "$work/ci.key" Resources/UpdatePublicKey
WARPSCOUT_SIGNING_KEY="$work/ci.key" ./scripts/build.sh

compile() {
    swiftc -parse-as-library -target "$(uname -m)-apple-macosx${min_macos}" -module-cache-path "$cache" "$@"
}
compile Sources/Core.swift Tests/ScanActions.swift -o "$work/scan-tests"
"$work/scan-tests"
# Run the normal scanner window against a recording core with both switch positions.
button_app="$work/ScannerButton.app"
cp -R dist/WarpScout.app "$button_app"
compile -D SCANNER_BUTTON_TEST Sources/*.swift Tests/ScannerButton.swift -o "$button_app/Contents/MacOS/WarpScout"
codesign -fs - "$button_app"
cat > "$work/record-core" <<'CORE'
#!/bin/sh
case "$1" in
    version) echo 0.18.0 ;;
    scan)
        if [ "$2" = "-h" ]; then
            echo '  -random-trailers  random trailers (default true)'
            exit 0
        fi
        shift
        printf '%s\n' "$@" > scan-args.tmp
        mv scan-args.tmp scan-args
        echo '{"event":"done","result":{"working":[],"proto":"awg31"}}' ;;
    *) exit 1 ;;
esac
CORE
chmod +x "$work/record-core"
for trailers in false true; do
    test_dir="$work/button-$trailers"
    data="$test_dir/Library/Application Support/WarpScout"
    mkdir -p "$data"
    cp "$work/record-core" "$data/warpscout"
    echo '{}' > "$data/account.json"
    CFFIXED_USER_HOME="$test_dir" EXPECTED_TRAILERS="$trailers" python3 -c \
        'import subprocess, sys; subprocess.run(sys.argv[1:], check=True, timeout=30)' \
        "$button_app/Contents/MacOS/WarpScout" -autoUpdate NO \
        -protocolName "AmneziaWG 3.1" -padding 16-128 -trailers "$trailers"
done
mkdir "$work/core"
printf '#!/bin/sh\nprintf "0.17.0\\n"\n' > "$work/core/warpscout"
chmod +x "$work/core/warpscout"
tar -czf "$work/core.tar.gz" -C "$work/core" warpscout
compile Sources/{Core,Updates}.swift Tests/CoreUpdate.swift -o "$work/update-tests"
mkdir -p "$work/core-update-home/Library/Preferences"
CFFIXED_USER_HOME="$work/core-update-home" "$work/update-tests" "$work/core.tar.gz"
compile Sources/{Core,Updates}.swift Tests/Integration.swift -o "$work/integration"
if [[ "${WARPSCOUT_LIVE_TEST:-0}" == 1 ]]; then
    mkdir -m 700 "$work/live"
    for proto in awg31 awg wg masque masque-h2; do
        "$work/integration" --download "$work/live" "$proto"
    done
fi
./scripts/test-distribution.sh
