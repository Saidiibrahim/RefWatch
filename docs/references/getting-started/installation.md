# Installation and Tooling

Use Xcode 27.3 for the simulator configuration verified with the WorkOS candidate. Its native WorkOS package requires Swift tools 6.2 or newer. The app targets iOS 17.0 and watchOS 11.2 or later. A signed physical-device build requires an Apple Developer team.

## Apple apps

Open `RefWatch.xcodeproj` and select **RefWatchiOS** or **RefWatch Watch App**. Xcode resolves the pinned packages on first build. [Base.xcconfig](../../../RefWatchiOS/Config/Base.xcconfig) provides a local bundle prefix for simulator SDKs. A clean checkout can run the simulator tests without signing into an Apple developer account or configuring WorkOS. [Running the apps](running.md)

For physical devices, run `./scripts/setup.sh` to create the ignored `RefWatchiOS/Config/Config.xcconfig`. Supply your Apple development team, bundle prefix and registered App Group. Enable that group in both the Watch and widget provisioning profiles. Xcode uses `APP_GROUP_ID` in both entitlements and both runtime property lists. The optional iPhone deep link scheme is separate from the Watch's `refwatch` links and the AuthKit callback.

**Before upgrading an existing installation**, finish or export pending work and verify which container holds the Watch library and queued edits. Older builds read `group.refwatch.shared` even when someone changed the signing entitlements by hand. A mismatch could leave the library in memory only. Check both the installed entitlements and the stored data before choosing `APP_GROUP_ID`. Changing the group does not migrate data.

## Local sign-in configuration

The Watch app can run offline. For the hosted iPhone sign-in flow in Debug, set `WORKOS_STAGING_CLIENT_ID` and `BACKEND_STAGING_API_BASE_URL` in the ignored `RefWatchiOS/Config/WorkOS.Staging.local.xcconfig`. Use the two values from the same RefWatch staging environment. The native callback is `ai.ibby.refwatch://auth/callback`. The operator issues invitations and admits the exact WorkOS subject to the API.

For Release, the signed bundle must provide `WORKOS_CLIENT_ID` and `BACKEND_API_BASE_URL` together. The generated `Config.xcconfig` optionally includes `Secrets.xcconfig` for this public pair. Use the [xcconfig template](../../../RefWatchiOS/Config/Secrets.example.xcconfig) to construct URLs, since a literal `//` begins a comment. Release ignores process settings and Debug staging overrides. Keep WorkOS server and webhook secrets, database credentials, and OpenAI keys outside Xcode app configuration. [Release procedure](../refwatch-release.md)

## API development

Install Node.js 26 and PostgreSQL command-line tools. From `api/` run `npm ci` and `npm run check` to verify migrations, unit checks, HTTP behavior across local Node and Workers, and the Worker build. The test runner starts disposable local PostgreSQL instances, so development does not require Cloudflare, PlanetScale or WorkOS credentials. [API workspace](../../../api/README.md)
