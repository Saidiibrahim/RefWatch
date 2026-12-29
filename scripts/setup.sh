#!/bin/bash
# Configure physical-device signing. Clean simulator builds use Base.xcconfig.
set -eu

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
CONFIG_FILE="$(dirname "$SCRIPT_DIR")/RefWatchiOS/Config/Config.xcconfig"

echo "RefWatch device setup"
echo "For simulator builds, open RefWatch.xcodeproj directly."

if [[ -f "$CONFIG_FILE" ]]; then
    read -r -p "Overwrite your existing Config.xcconfig? (y/N) " OVERWRITE
    if [[ ! "$OVERWRITE" =~ ^[Yy]$ ]]; then
        echo "Setup cancelled."
        exit 0
    fi
fi

echo "Find your Team ID under Membership Details at https://developer.apple.com/account."
echo "For upgrades, verify the existing Watch group before moving the library or queued edits."
read -r -p "Apple development Team ID: " TEAM_ID
read -r -p "Bundle ID prefix (e.g. com.yourcompany): " BUNDLE_PREFIX
read -r -p "Registered App Group (e.g. group.yourcompany.refwatch): " APP_GROUP
read -r -p "iPhone deep link scheme [refwatch]: " URL_SCHEME
URL_SCHEME=${URL_SCHEME:-refwatch}

if [[ ! "$TEAM_ID" =~ ^[A-Za-z0-9]+$ ||
      ! "$BUNDLE_PREFIX" =~ ^[A-Za-z0-9-]+(\.[A-Za-z0-9-]+)*$ ||
      ! "$APP_GROUP" =~ ^group\.[A-Za-z0-9-]+(\.[A-Za-z0-9-]+)*$ ||
      ! "$URL_SCHEME" =~ ^[A-Za-z][A-Za-z0-9+.-]*$ ]]; then
    echo "Check the team, bundle prefix, group and scheme. No file was written." >&2
    exit 1
fi

TEMP_CONFIG="$(mktemp "$CONFIG_FILE.tmp.XXXXXXXX")"
trap 'rm -f "$TEMP_CONFIG"' EXIT
cat > "$TEMP_CONFIG" << EOF
// Local Apple signing settings. Keep this file out of version control.
#include? "Secrets.xcconfig"

DEVELOPMENT_TEAM = $TEAM_ID
BUNDLE_ID_PREFIX = $BUNDLE_PREFIX
APP_GROUP_ID = $APP_GROUP
URL_SCHEME = $URL_SCHEME
EOF
mv -f "$TEMP_CONFIG" "$CONFIG_FILE"

cat <<'END'
Created RefWatchiOS/Config/Config.xcconfig.
Enable the same App Group for the Watch app and widget in your signing profiles.
Xcode uses APP_GROUP_ID for both the entitlements and shared storage.

Open RefWatch.xcodeproj and select your device and scheme.
The Watch can time a match offline. iPhone sign-in needs an admitted WorkOS
account and a reachable API. The native callback is ai.ibby.refwatch://auth/callback.

For Debug, set WORKOS_STAGING_CLIENT_ID and BACKEND_STAGING_API_BASE_URL together
in RefWatchiOS/Config/WorkOS.Staging.local.xcconfig. For Release, use the public
WORKOS_CLIENT_ID and BACKEND_API_BASE_URL pair in RefWatchiOS/Config/Secrets.xcconfig.
See Secrets.example.xcconfig for URL syntax. Keep all server credentials off the device.
See docs/references/getting-started/installation.md for details.
END
