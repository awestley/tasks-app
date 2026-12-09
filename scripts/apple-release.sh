#!/usr/bin/env bash
# Builds the Apple apps for release from this checkout, on any Mac that can
# sign for the team (see below).
#
#   scripts/apple-release.sh ios   # archive the iPhone app and upload it to TestFlight
#   scripts/apple-release.sh mac   # a Developer ID signed Tasks.app and zip in apple/build.noindex/release
#   scripts/apple-release.sh all   # both
#   scripts/apple-release.sh adhoc # an Ad Hoc iPhone build, uploaded to the Space
#                                  # with a Safari install page (no TestFlight)
#
# Signing is automatic (-allowProvisioningUpdates): Xcode registers the bundle
# ids and makes the certificates and profiles it needs. It signs in with an
# App Store Connect API key when there is one, else with the account in
# Xcode, Settings, Accounts. The key (Users and Access, Integrations, Team
# Keys, Admin role) goes in ~/.appstoreconnect/private_keys/AuthKey_<id>.p8,
# with its ids in ~/.appstoreconnect/tasks.env:
#   ASC_KEY_ID=<key id>
#   ASC_ISSUER_ID=<issuer id>
# Copy both files to each Mac that releases. Settings (the environment wins):
#   DEVELOPMENT_TEAM   the team, 56G4XNC8NZ unless set
#   TASKS_BUNDLE_ID    the bundle id prefix, com.westley.tasks unless set.
#                      The apps are <prefix>.ios and <prefix>.macos. TestFlight
#                      needs an App Store Connect app record for <prefix>.ios.
#   NOTARY_PROFILE     a notarytool keychain profile, used when there is no API
#                      key. With either, the Mac app is notarized and stapled,
#                      so it opens on other Macs without a Gatekeeper warning.
#   SPACES_*           the Space adhoc uploads to; scripts/publish_adhoc.py reads
#                      them from ~/.config/tasks/do-app.yaml unless set.
# The version is MARKETING_VERSION in apple/project.yml. The build number is
# the commit count of HEAD, so a later commit always uploads a higher one.
set -euo pipefail

cd "$(dirname "$0")/.."
what=${1:-}
case "$what" in
    ios | mac | all | adhoc) ;;
    *) sed -n '2,30p' "$0" | sed 's/^# \{0,1\}//'; exit 2 ;;
esac

if [[ -f $HOME/.appstoreconnect/tasks.env ]]; then
    while IFS='=' read -r k v; do
        if [[ $k == ASC_KEY_ID || $k == ASC_ISSUER_ID ]] && [[ -z ${!k:-} ]]; then export "$k=$v"; fi
    done <"$HOME/.appstoreconnect/tasks.env"
fi
auth=()
notary=()
if [[ -n ${ASC_KEY_ID:-} ]]; then
    key=$HOME/.appstoreconnect/private_keys/AuthKey_$ASC_KEY_ID.p8
    [[ -f $key ]] || { echo "Put AuthKey_$ASC_KEY_ID.p8 in ~/.appstoreconnect/private_keys/." >&2; exit 1; }
    : "${ASC_ISSUER_ID:?Set ASC_ISSUER_ID beside ASC_KEY_ID}"
    auth=(-authenticationKeyPath "$key" -authenticationKeyID "$ASC_KEY_ID" -authenticationKeyIssuerID "$ASC_ISSUER_ID")
    notary=(--key "$key" --key-id "$ASC_KEY_ID" --issuer "$ASC_ISSUER_ID")
elif [[ -n ${NOTARY_PROFILE:-} ]]; then
    notary=(--keychain-profile "$NOTARY_PROFILE")
fi

team=${DEVELOPMENT_TEAM:-56G4XNC8NZ}
bundle=${TASKS_BUNDLE_ID:-com.westley.tasks}
version=$(sed -n "s/^ *MARKETING_VERSION: '\(.*\)'/\1/p" apple/project.yml)
build=$(git rev-list --count HEAD)
out=apple/build.noindex/release
derived=apple/build.noindex/DerivedData-release
mkdir -p "$out"

xcodegen generate --spec apple/project.yml --quiet

archive() { # scheme, destination, archive path, extra build settings
    echo "Archiving $1 $version ($build) as $bundle, team $team"
    xcodebuild -quiet archive -project apple/Tasks.xcodeproj -scheme "$1" -configuration Release \
        -destination "$2" -archivePath "$3" -derivedDataPath "$derived" "${@:4}" \
        MARKETING_VERSION="$version" CURRENT_PROJECT_VERSION="$build" TASKS_BUNDLE_ID="$bundle" \
        CODE_SIGN_STYLE=Automatic DEVELOPMENT_TEAM="$team" -allowProvisioningUpdates ${auth[@]+"${auth[@]}"} \
        >"$out/archive-$1.log" 2>&1 || { tail -40 "$out/archive-$1.log" >&2; exit 1; }
}

export_options() { # method, destination
    cat <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>method</key><string>$1</string>
<key>destination</key><string>$2</string>
<key>teamID</key><string>$team</string>
<key>signingStyle</key><string>automatic</string>
$(if [[ $1 == app-store-connect ]]; then
        printf '%s\n' '<key>manageAppVersionAndBuildNumber</key><false/>' \
            '<key>testFlightInternalTestingOnly</key><false/>' '<key>uploadSymbols</key><true/>'
    fi)
</dict></plist>
PLIST
}

if [[ $what == ios || $what == all ]]; then
    archive Tasks-iOS 'generic/platform=iOS' "$out/Tasks-iOS.xcarchive"
    export_options app-store-connect upload >"$out/ExportOptions-ios.plist"
    echo "Uploading $version ($build) to App Store Connect"
    xcodebuild -exportArchive -archivePath "$out/Tasks-iOS.xcarchive" -exportOptionsPlist "$out/ExportOptions-ios.plist" \
        -exportPath "$out/ios" -allowProvisioningUpdates ${auth[@]+"${auth[@]}"} >"$out/upload-ios.log" 2>&1 \
        || { tail -40 "$out/upload-ios.log" >&2; exit 1; }
    echo "Uploaded $version ($build). It shows in TestFlight once App Store Connect has processed it."
fi

if [[ $what == adhoc ]]; then
    # Ad Hoc ("release-testing"): installs from Safari on the team's registered
    # devices, with no review. Register a new device on the developer site first.
    archive Tasks-iOS 'generic/platform=iOS' "$out/Tasks-iOS.xcarchive"
    export_options release-testing export >"$out/ExportOptions-adhoc.plist"
    rm -rf "$out/adhoc"
    xcodebuild -exportArchive -archivePath "$out/Tasks-iOS.xcarchive" -exportOptionsPlist "$out/ExportOptions-adhoc.plist" \
        -exportPath "$out/adhoc" -allowProvisioningUpdates ${auth[@]+"${auth[@]}"} >"$out/export-adhoc.log" 2>&1 \
        || { tail -40 "$out/export-adhoc.log" >&2; exit 1; }
    ipa=$(find "$out/adhoc" -maxdepth 1 -name '*.ipa' | head -1)
    [[ -n $ipa ]] || { echo "The export made no .ipa; see $out/export-adhoc.log" >&2; exit 1; }
    api/.venv/bin/python scripts/publish_adhoc.py --ipa "$ipa" --version "$version" --build "$build" --bundle-id "$bundle.ios"
fi

if [[ $what == mac || $what == all ]]; then
    # Developer ID apps cannot have Sign in with Apple, so the Mac app is signed
    # without it and signs in another way (a server account or local workspace).
    entitlements=$PWD/$out/macOS-DeveloperID.entitlements
    cp apple/macOS.entitlements "$entitlements"
    /usr/libexec/PlistBuddy -c 'Delete :com.apple.developer.applesignin' "$entitlements"
    archive Tasks-macOS 'generic/platform=macOS' "$out/Tasks-macOS.xcarchive" TASKS_MACOS_ENTITLEMENTS="$entitlements"
    if [[ -n ${ASC_KEY_ID:-} ]]; then
        # An API key cannot use Xcode's cloud-managed Developer ID certificate, so the
        # export signs manually with the one in the keychain and a profile from the API.
        api/.venv/bin/python scripts/developer_id_profiles.py "$bundle.macos" >"$out/profiles-mac.txt"
        profile=$(cut -f2 "$out/profiles-mac.txt")
        cat >"$out/ExportOptions-mac.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>method</key><string>developer-id</string>
<key>destination</key><string>export</string>
<key>teamID</key><string>$team</string>
<key>signingStyle</key><string>manual</string>
<key>signingCertificate</key><string>Developer ID Application</string>
<key>provisioningProfiles</key><dict><key>$bundle.macos</key><string>$profile</string></dict>
</dict></plist>
PLIST
    else
        export_options developer-id export >"$out/ExportOptions-mac.plist"
    fi
    rm -rf "$out/mac"
    xcodebuild -exportArchive -archivePath "$out/Tasks-macOS.xcarchive" -exportOptionsPlist "$out/ExportOptions-mac.plist" \
        -exportPath "$out/mac" -allowProvisioningUpdates ${auth[@]+"${auth[@]}"} >"$out/export-mac.log" 2>&1 \
        || { tail -40 "$out/export-mac.log" >&2; exit 1; }
    zip="$out/Tasks-$version.zip"
    rm -f "$zip"
    if [[ -n ${notary[*]+set} ]]; then
        echo "Notarizing"
        ditto -c -k --keepParent "$out/mac/Tasks.app" "$zip"
        xcrun notarytool submit "$zip" "${notary[@]}" --wait
        xcrun stapler staple "$out/mac/Tasks.app"
        rm -f "$zip"
    else
        echo "Not notarized (no API key or NOTARY_PROFILE). Another Mac opens it after right-click, Open."
    fi
    ditto -c -k --keepParent "$out/mac/Tasks.app" "$zip"
    echo "Built $out/mac/Tasks.app and $zip"
fi
