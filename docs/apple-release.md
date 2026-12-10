# Apple release builds

`scripts/apple-release.sh` uploads the iPhone app to TestFlight, publishes an Ad Hoc iPhone build that installs from Safari, and builds a notarized Mac app. It runs on any Mac set up as below; marvin-01 was set up on 2026-12-07.

```sh
scripts/apple-release.sh ios   # archive and upload to TestFlight
scripts/apple-release.sh mac   # Developer ID signed, notarized Tasks.app and zip in apple/build.noindex/release
scripts/apple-release.sh all
scripts/apple-release.sh adhoc # Ad Hoc iPhone build and Safari install page in the Space
```

Run it from a checkout of the release tag. The version is `MARKETING_VERSION` in `apple/project.yml` and the build number is the commit count of `HEAD`, so a later commit always uploads a higher build.

## Accounts and ids

- Team: Lightsmith Energy, Inc., `56G4XNC8NZ` (`DEVELOPMENT_TEAM` in `apple/project.yml`).
- Bundle ids: `com.westley.tasks.ios`, `com.westley.tasks.macos`, and `.notifications` under each.
- App Store Connect app: "Westley Tasks" (`com.westley.tasks.ios`, SKU `com.westley.tasks.ios`), created 2026-12-07 with `fastlane produce`. The App Store Connect API cannot create apps, so a new app record needs the website or `fastlane produce` with an Apple ID.

## Setting up a Mac

1. Xcode signed in to an Apple account on the team (Xcode, Settings, Accounts). Archiving uses it for development signing.
2. An App Store Connect API key with the Admin role (App Store Connect, Users and Access, Integrations, App Store Connect API, Team Keys). The same key works on every Mac. Put it in place:

   ```sh
   mkdir -p ~/.appstoreconnect/private_keys
   mv ~/Downloads/AuthKey_<KEY ID>.p8 ~/.appstoreconnect/private_keys/
   printf 'ASC_KEY_ID=<KEY ID>\nASC_ISSUER_ID=<ISSUER ID>\n' > ~/.appstoreconnect/tasks.env
   ```

   The Key ID is the 10 character code in the key's row; the Issuer ID is the UUID above the table. The `.p8` file downloads only once, so copy it from a Mac that has it.
3. For the Mac app: the "Developer ID Application: Lightsmith Energy, Inc." certificate and its private key in the login keychain, and `api/.venv` (the profile script uses its `httpx` and `PyJWT`).

Why the key: `xcodebuild` run from Terminal does not see the account signed in to Xcode for App Store Connect ("App Store Connect access for 56G4XNC8NZ is required"), so the upload and notarization use the key.

## The Mac app and Sign in with Apple

Apple does not allow Sign in with Apple in Developer ID apps. The release script signs the Mac app with a copy of `apple/macOS.entitlements` without it (`TASKS_MACOS_ENTITLEMENTS`), so the released Mac app signs in to the server another way. Debug builds keep the entitlement.

The API key cannot use Xcode's cloud-managed Developer ID certificate, so `scripts/developer_id_profiles.py` makes a Developer ID profile for `com.westley.tasks.macos` with the keychain's certificate through the API, installs it, and the export signs manually. It replaces the profile on each run.

## Installing from Safari without TestFlight

`scripts/apple-release.sh adhoc` exports the iPhone app Ad Hoc (`release-testing`) and `scripts/publish_adhoc.py` uploads it with an install page to the app's Space. It needs no review, but it installs only on devices registered on the team (developer.apple.com, Certificates, Identifiers & Profiles, Devices). After registering a device, run it again so the profile includes it.

- The script prints the install page's address. Open it in Safari on the iPhone and tap Install. The page always offers the newest build, so its address stays the same from release to release.
- An Ad Hoc build lists the registered devices' UDIDs, so its files go under a folder nobody can guess, kept in `~/.config/tasks/adhoc.env` (made on the first run). Copy that file to another Mac that publishes, and never put the address in the repository.
- Only the build's files are public-read; the bucket stays private. The Space and its key come from the app spec, `~/.config/tasks/do-app.yaml`, unless set in the environment.
- Release builds use the production push environment, so notifications work as in the TestFlight build. The profile lasts a year; a later release replaces it.

## After a build

Attach `apple/build.noindex/release/Tasks-<version>.zip` to the GitHub release. TestFlight shows the iPhone build once App Store Connect has processed it, usually 5 to 30 minutes.
