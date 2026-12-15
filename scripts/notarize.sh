#!/bin/bash
# Run after the final Developer ID signature, before archiving the app.
set -euo pipefail
app="${1:?Pass a signed .app path}"
profile="${NOTARY_PROFILE:-macOS App Notarization}"
codesign --verify --deep --strict "$app"
if [[ "${NOTARIZE:-1}" == 0 ]]; then
    echo "Skipping notarization for local testing."
    exit 0
fi
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
ditto -c -k --keepParent "$app" "$work/application.zip"
xcrun notarytool submit "$work/application.zip" --keychain-profile "$profile" \
    --wait --timeout 30m --output-format json > "$work/submission.json"
cat "$work/submission.json"
if [[ "$(plutil -extract status raw "$work/submission.json")" != Accepted ]]; then
    id=$(plutil -extract id raw "$work/submission.json")
    xcrun notarytool log "$id" --keychain-profile "$profile" >&2
    exit 1
fi
xcrun stapler staple "$app"
xcrun stapler validate "$app"
codesign --verify --deep --strict "$app"
spctl --assess --type execute --verbose=2 "$app"
