#!/bin/bash
# Exercise the submission gates using a private temporary fixture, never Apple.
set -euo pipefail
cd "$(dirname "$0")/.."
fixture=$(mktemp -d /tmp/Typeee-notary-test.XXXXXXXX)
trap 'rm -rf "$fixture"' EXIT
mkdir "$fixture/scripts" "$fixture/Resources" "$fixture/bin"
cp scripts/{notarize,distribution-common}.sh "$fixture/scripts"
cp Resources/Info.plist "$fixture/Resources"
cd "$fixture"
export PATH="$fixture/bin:$PATH" TRACE="$fixture/trace" DMG="$fixture/Typeee.dmg"
cat > scripts/verify-distribution.sh <<'SH'
set -eu
[[ "$1" == stable && "$2" == "$DMG" ]]
if [[ $# == 3 && "$3" == --before-notarization ]]; then
    echo preflight >> "$TRACE"
    [[ "$CASE" != preflight-failed ]]
else
    echo gatekeeper >> "$TRACE"
    [[ "$CASE" != gatekeeper-failed ]]
fi
SH
cat > bin/xcrun <<'SH'
#!/bin/bash
set -eu
case "$1 $2" in
    'stapler validate') exit 1 ;;
    'notarytool submit')
        [[ "$3" == "$DMG" && "$*" == *--wait* ]]
        echo submit >> "$TRACE"
        status=Accepted
        if [[ "$CASE" == rejected ]]; then status=Invalid; fi
        printf '{"id":"1234","status":"%s"}\n' "$status" ;;
    'notarytool log')
        echo log >> "$TRACE"
        digest=$(shasum -a 256 "$DMG" | awk '{print $1}')
        issues=null
        case "$CASE" in
            wrong-hash) digest=000 ;;
            warning) issues='[{"severity":"warning"}]' ;;
            replaced) echo different > "$DMG" ;;
        esac
        printf '{"jobId":"1234","status":"Accepted","sha256":"%s","issues":%s}\n' "$digest" "$issues" > "${!#}" ;;
    'stapler staple') echo staple >> "$TRACE" ;;
    *) exit 1 ;;
esac
SH
chmod +x bin/xcrun
[[ "$(command -v xcrun)" == "$fixture/bin/xcrun" ]]
for CASE in preflight-failed rejected wrong-hash warning replaced gatekeeper-failed success; do
    export CASE
    echo fixture > "$DMG"
    : > "$TRACE"
    result=failed
    if bash scripts/notarize.sh stable "$DMG" > "$fixture/output" 2>&1; then result=passed; fi
    expected='preflight submit log'
    case "$CASE" in
        preflight-failed) expected=preflight ;;
        gatekeeper-failed|success) expected="$expected staple gatekeeper" ;;
    esac
    if [[ "$(paste -sd ' ' "$TRACE")" != "$expected" ]] ||
        [[ "$CASE" == success && "$result" == failed || "$CASE" != success && "$result" == passed ]]; then
        echo "Unexpected notarization path: $CASE"
        cat "$TRACE" "$fixture/output"
        exit 1
    fi
done
echo 'Notarization gates passed (offline fixtures).'

