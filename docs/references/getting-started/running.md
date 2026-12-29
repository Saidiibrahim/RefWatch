# Running RefWatch Locally

## Apple Watch

Select **RefWatch Watch App** in Xcode, choose an Apple Watch Series 9 (45 mm) simulator or your local device, and run with **⌘R**. Test offline timing and match completion directly on the watch. Background delivery requires a paired iPhone and an assigned RefWatch account. Verify the release on signed physical devices. [Watch handoff evidence](../../exec-plans/active/backend-simplification/evidence/watch-handoff.md)

Use the name of an installed Watch simulator. To list destinations, run `xcodebuild -project RefWatch.xcodeproj -scheme "RefWatch Watch App" -showdestinations`. A Series 9 build uses the following command.

```bash
xcodebuild -project RefWatch.xcodeproj \
  -scheme "RefWatch Watch App" \
  -destination 'platform=watchOS Simulator,name=Apple Watch Series 9 (45mm)' build
```

## iPhone

For a working sandbox sign-in today, use `cd api && npm run dev:pilot -- --ios` on the configured development Mac. [Setup and verification](../../../api/README.md#sign-in-with-the-sandbox-account) covers the dedicated simulator, temporary database and supported network access. The public staging Worker is intentionally closed.

Select **RefWatchiOS** and an iPhone 15 Pro Max simulator. For a live staging sign-in, provide the paired Debug configuration values and use **Sign In** with the account your operator invited. A successful hosted sign-in still requires server admission. [Local configuration](installation.md#local-sign-in-configuration)

An ad-hoc signed simulator build can exercise Keychain when no development signing identity is configured:

```bash
xcodebuild -project RefWatch.xcodeproj \
  -scheme RefWatchiOS \
  -destination 'platform=iOS Simulator,name=iPhone 15 Pro Max' \
  CODE_SIGNING_ALLOWED=YES CODE_SIGN_IDENTITY=- build
```

Run the app from Xcode. Use a development team and valid profiles under **Signing & Capabilities** for physical devices. If the Watch app cannot install, check that its iPhone simulator is present and paired.

## Testing

Run the selected scheme’s tests from Xcode with **⌘U**. Use `./scripts/test-ios-coverage.sh` for iOS coverage. See the testing guide for the backend and target-device checks. [Testing strategy](../testing/strategy.md)
