# Installation and Tooling

Use Xcode 27.3 for the simulator configuration verified with the WorkOS candidate. Its native WorkOS package requires Swift tools 6.2 or newer. The app targets iOS 17.0 and watchOS 11.2 or later. A signed physical-device build requires an Apple Developer team.

## Apple apps

1. Clone the repository and run `./scripts/setup.sh` to create the ignored `RefWatchiOS/Config/Config.xcconfig`.
2. Open `RefWatch.xcodeproj`. Xcode resolves the checked-in Swift package versions on first build. If resolution is stuck, use **File → Packages → Reset Package Caches** and resolve again.
3. For physical Watch or widget builds, ensure both app group entitlements match the group registered for the chosen development team.
4. Use the shared **RefWatchiOS** or **RefWatch Watch App** scheme. [Running the apps](running.md)

## Local sign-in configuration

The Watch app can run offline. For the hosted iPhone sign-in flow in Debug, set `WORKOS_STAGING_CLIENT_ID` and `BACKEND_STAGING_API_BASE_URL` in the ignored `RefWatchiOS/Config/WorkOS.Staging.local.xcconfig`. Use the two values from the same RefWatch staging environment. The native callback is `ai.ibby.refwatch://auth/callback`. The operator issues invitations and admits the exact WorkOS subject to the API.

For Release, the signed bundle must provide `WORKOS_CLIENT_ID` and `BACKEND_API_BASE_URL` together. Release ignores process settings and Debug staging overrides. Keep WorkOS server and webhook secrets, database credentials, and OpenAI keys outside Xcode app configuration. [xcconfig template](../../../RefWatchiOS/Config/Secrets.example.xcconfig) · [Release procedure](../refwatch-release.md)

## API development

Install Node.js 26 and PostgreSQL command-line tools. From `api/` run `npm ci` and `npm run check` to verify migrations, unit checks, HTTP behavior across local Node and Workers, and the Worker build. The test runner starts disposable local PostgreSQL instances, so development does not require Cloudflare, PlanetScale or WorkOS credentials. [API workspace](../../../api/README.md)
