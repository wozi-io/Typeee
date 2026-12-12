#!/bin/bash
# Explicit external step. Submits the signed disk image only to Apple.
set -euo pipefail
if [[ $# != 2 || ( "$1" != test && "$1" != stable ) ]]; then
    echo "Usage: $0 test|stable /absolute/path/to/Typeee-VERSION.dmg" >&2
    exit 2
fi
source "$(dirname "$0")/distribution-common.sh"
configure_channel "$1"
image=$2
bash scripts/verify-distribution.sh "$channel" "$image" --before-notarization
if xcrun stapler validate "$image" >/dev/null 2>&1; then
    fail "Already stapled. Verify this image instead of submitting it again."
fi
record=$(mktemp -d "$(dirname "$image")/notary.XXXXXXXX")
echo "Submission and Apple log: $record"
digest=$(shasum -a 256 "$image" | awk '{print $1}')
auth=(--keychain-profile "${TYPEEE_NOTARY_PROFILE:-Typeee}")
if [[ -n "${TYPEEE_NOTARY_KEY:-}" ]]; then
    auth=(--key "$TYPEEE_NOTARY_KEY" --key-id "${TYPEEE_NOTARY_KEY_ID:?missing App Store Connect key ID}")
    if [[ -n "${TYPEEE_NOTARY_ISSUER:-}" ]]; then auth+=(--issuer "$TYPEEE_NOTARY_ISSUER"); fi
fi
xcrun notarytool submit "$image" "${auth[@]}" --wait --output-format json > "$record/submission.json"
job=$(plutil -extract id raw -o - "$record/submission.json")
xcrun notarytool log "$job" "${auth[@]}" "$record/log.json"
python3 - "$record" "$digest" <<'PY'
import json, pathlib, sys
path = pathlib.Path(sys.argv[1])
submission = json.loads((path / "submission.json").read_bytes())
log = json.loads((path / "log.json").read_bytes())
if (submission["status"] != "Accepted" or log["status"] != "Accepted"
        or log["jobId"].lower() != submission["id"].lower()
        or log["sha256"].lower() != sys.argv[2] or log["issues"]):
    sys.exit("Notarization did not pass cleanly. Review " + str(path / "log.json"))
PY
[[ "$digest" == "$(shasum -a 256 "$image" | awk '{print $1}')" ]] || fail "DMG changed during notarization"
xcrun stapler staple "$image"
bash scripts/verify-distribution.sh "$channel" "$image"
shasum -a 256 "$image"

