#!/bin/zsh
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
APP_PATH="$1"
INSTALLED="/Applications/Yaptype.app"
SIGN_IDENTITY="${YAPTYPE_CODESIGN_IDENTITY:-}"
# Reuse the installed certificate. Ad-hoc signatures change across builds.
if [[ -d "$INSTALLED" && -z "$SIGN_IDENTITY" ]]; then
  AUTHORITY="$(codesign -dv --verbose=4 "$INSTALLED" 2>&1 | awk '/^Authority=/ && !seen++ {print substr($0, 11)}')"
  if [[ -n "$AUTHORITY" ]]; then
    SIGN_IDENTITY="$(security find-identity -v -p codesigning | awk -v name="$AUTHORITY" 'index($0, name) && !seen++ {print $2}')"
    if [[ -z "$SIGN_IDENTITY" ]]; then
      echo "The installed signing identity is unavailable. Set YAPTYPE_CODESIGN_IDENTITY to select a replacement." >&2
      exit 1
    fi
  fi
fi
if [[ -z "$SIGN_IDENTITY" ]]; then
  SIGN_IDENTITY="$("$ROOT/scripts/ensure-codesign-identity.sh")"
fi
codesign --force --sign "$SIGN_IDENTITY" --timestamp=none --options runtime \
  --entitlements "$ROOT/Yaptype/Resources/Yaptype.entitlements" "$APP_PATH"
codesign --verify --deep --strict "$APP_PATH"
if [[ -d "$INSTALLED" && -z "${YAPTYPE_CODESIGN_IDENTITY:-}" ]]; then
  OLD="$(codesign -dr - "$INSTALLED" 2>&1 | tail -1)"
  NEW="$(codesign -dr - "$APP_PATH" 2>&1 | tail -1)"
  if [[ "$OLD" != "$NEW" ]]; then
    echo "Signing requirements changed. Check the identity before replacing Yaptype." >&2
    exit 1
  fi
fi
