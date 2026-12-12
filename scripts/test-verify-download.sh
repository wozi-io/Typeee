#!/bin/bash
# No Apple or GitHub calls. Supply a fake local verifier and a synthetic origin.
set -euo pipefail
cd "$(dirname "$0")/.."
work=$(mktemp -d /tmp/Typeee-download-test.XXXXXXXX)
trap 'rm -rf "$work"' EXIT
mkdir "$work"/{scripts,Resources,"release files",bin}
cp scripts/{verify-download,distribution-common}.sh "$work/scripts/"
cp Resources/Info.plist "$work/Resources/"
cd "$work"
source scripts/distribution-common.sh
export PATH="$work/bin:$PATH" requests="$work/requests"
export image="$work/release files/Typeee-$VERSION.dmg" xml="$work/release files/appcast.xml"
printf 'synthetic DMG\n' > "$image"
printf '<rss/>\n' > "$xml"
cat > scripts/verify-distribution.sh <<'MOCK'
set -eu
[[ $# == 2 && "$1" == "$expected_channel" && "$2" == "$image" ]]
echo local >> "$requests"
[[ "$fault" != local ]]
MOCK
cat > bin/curl <<'MOCK'
#!/bin/bash
set -eu
[[ "$1" == -q ]]
while [[ $# -gt 1 ]]; do
    case "$1" in
        --proto|--proto-redir) [[ "$2" == '=https' ]]; shift ;;
        --output) output=$2; shift ;;
    esac
    shift
done
echo "$1" >> "$requests"
case "$1" in
    */latest/download/*) kind=latest; file=$image ;;
    */Typeee-*.dmg) kind=tag; file=$image ;;
    */appcast.xml) kind=feed; file=$xml ;;
    *) exit 1 ;;
esac
if [[ "$fault" == "$kind" ]]; then
    tr 'a-z' 'A-Z' < "$file" > "$output"
else
    cp "$file" "$output"
fi
if [[ "$fault" == status ]]; then echo 302; else echo 200; fi
MOCK
chmod +x bin/curl
[[ "$(command -v curl)" == "$work/bin/curl" ]]
check() {
    export fault=$1 expected_channel=$2
    shift 2
    : > "$requests"
    if bash scripts/verify-download.sh "$expected_channel" "$image" "$@" > "$work/result" 2>&1; then
        [[ "$fault" == none ]] || fail "Expected failure for $fault"
    else
        [[ "$fault" != none ]] || { cat "$work/result" >&2; exit 1; }
    fi
}
base=https://github.com/wozi-io/Typeee/releases
check none stable
[[ "$(cat "$requests")" == "local
$base/download/v$VERSION/Typeee-$VERSION.dmg
$base/latest/download/Typeee-$VERSION.dmg" ]]
check none test "$xml"
[[ "$(cat "$requests")" == "local
$base/download/v$VERSION-beta.$BUILD/Typeee-$VERSION-beta.$BUILD.dmg
https://raw.githubusercontent.com/wozi-io/Typeee/gh-pages/v2/test/appcast.xml" ]]
check none stable "$xml"
[[ "$(tail -1 "$requests")" == "https://raw.githubusercontent.com/wozi-io/Typeee/gh-pages/v2/appcast.xml" ]]
check local stable
[[ "$(cat "$requests")" == local ]]
check tag stable
check latest stable
check feed test "$xml"
check status test
check invalid rehearse
[[ ! -s "$requests" ]]
echo "Verified offline download checks"

