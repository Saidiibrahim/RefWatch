# RefWatch

[![License: MIT](https://img.shields.io/badge/License-MIT-yellow.svg)](LICENSE)
[![Platform](https://img.shields.io/badge/platform-watchOS%20%7C%20iOS-blue.svg)](https://developer.apple.com/watchos/)
[![Swift](https://img.shields.io/badge/Swift-5.9-orange.svg)](https://swift.org/)
[![Xcode](https://img.shields.io/badge/Xcode-27.3-147EFB.svg?logo=xcode&logoColor=white)](https://developer.apple.com/xcode/)
[![Cloudflare Workers](https://img.shields.io/badge/Cloudflare-Workers-F38020.svg?logo=cloudflare&logoColor=white)](https://developers.cloudflare.com/workers/)
[![WorkOS](https://img.shields.io/badge/WorkOS-AuthKit-6C47FF.svg)](https://workos.com/docs/sdks/ios)
[![PlanetScale](https://img.shields.io/badge/PlanetScale-Postgres-000000.svg?logo=planetscale&logoColor=white)](https://planetscale.com/docs/postgres)
[![OpenAI](https://img.shields.io/badge/OpenAI-Responses_API-412991.svg?logo=openai&logoColor=white)](https://platform.openai.com/docs/api-reference/responses)

<table align="center">
  <tr>
    <td><img src="docs/images/screenshots/iphone/iphone-3.png" alt="iPhone App" height="400"></td>
    <td><img src="docs/images/screenshots/watch/refzone-watch.png" alt="Watch App" height="400"></td>
  </tr>
</table>

RefWatch helps football referees time matches and record incidents on Apple Watch. The companion iPhone app handles planning, match history, and post-match review.

## Table of Contents

- [RefWatch](#refwatch)
  - [Table of Contents](#table-of-contents)
  - [Features](#features)
    - [Match Timer Management](#match-timer-management)
    - [Match Events Recording](#match-events-recording)
    - [Match Configuration](#match-configuration)
    - [Match Library (iOS)](#match-library-ios)
  - [Tech Stack](#tech-stack)
  - [Quick Start](#quick-start)
    - [Prerequisites](#prerequisites)
    - [Apple apps](#apple-apps)
    - [API](#api)
  - [Architecture](#architecture)
  - [Documentation](#documentation)
  - [Contributing](#contributing)
  - [Security](#security)
  - [License](#license)

## Features

### Match Timer Management
- Start/pause/resume match timing with haptic feedback
- Automatic period tracking with configurable durations
- Half-time countdown
- Extra time and stoppage time support
- Penalty shootout mode

### Match Events Recording
- Goals (with goal type: open play, penalty, own goal)
- Yellow and red cards with reason tracking
- Substitutions
- Team-specific event attribution

### Match Configuration
- Customizable match duration (e.g., 45, 40, 35 min halves)
- Adjustable number of periods
- Half-time length settings
- Extra time and penalties options
- Save match templates for quick setup

### Match Library (iOS)
- Team management
- Competition/league organization
- Venue tracking
- Match history with full event logs

## Tech Stack

| Layer | Technology | Purpose |
|-------|-----------|---------|
| UI Framework | SwiftUI | Declarative UI for watchOS and iOS |
| Local Storage | SwiftData | On-device persistence |
| Backend API | [Cloudflare Workers](https://developers.cloudflare.com/workers/) + Hono | Authenticated sync and server-side integrations |
| Cloud Database | [PlanetScale Postgres](https://planetscale.com/docs/postgres) via Hyperdrive, queried with Drizzle | Match sync, team library, user data |
| Authentication | [WorkOS AuthKit](https://workos.com/docs/sdks/ios) | Hosted sign-in for invited iPhone users |
| AI Assistant | [OpenAI Responses API](https://platform.openai.com) | Match analysis and referee assistance |

Apple Watch records matches offline. On iPhone, **Sign In** opens WorkOS AuthKit. Use the email address on your invitation. The API admits approved WorkOS subjects and assigns ownership from RefWatch’s internal account ID. Pair and sign in before kickoff to sync results. A watch result recorded without an assigned account stays on the watch.

The WorkOS candidate is in closed preparation for an invited pilot. Live WorkOS lifecycle delivery, managed PlanetScale recovery, and signed iPhone–Watch transfer are separate release checks. [Pilot plan](docs/exec-plans/active/backend-simplification/PLAN_backend-simplification.md) · [Release procedure](docs/references/refwatch-release.md)

## Quick Start

### Prerequisites

- Xcode 27.3 was used to verify the current simulator builds. The app targets iOS 17.0 and watchOS 11.2 or later.
- Use an Apple Developer team for signed physical-device builds. The priority devices are iPhone 15 Pro Max and Apple Watch Series 9 (45 mm).
- API development uses Node.js 26 and local PostgreSQL command-line tools.

### Apple apps

1. Open `RefWatch.xcodeproj`, select **RefWatchiOS** or **RefWatch Watch App** and choose an installed simulator. [Base.xcconfig](RefWatchiOS/Config/Base.xcconfig) supplies simulator defaults. The Watch can time a match offline. The iPhone shows a setup message until sign-in is configured.
2. For iPhone sign-in in Debug, use the [sandbox launcher](api/README.md#sign-in-with-the-sandbox-account) on a configured Mac or set `WORKOS_STAGING_CLIENT_ID` and `BACKEND_STAGING_API_BASE_URL` together in the ignored `RefWatchiOS/Config/WorkOS.Staging.local.xcconfig`. The callback is `ai.ibby.refwatch://auth/callback`. Keep simulator signing enabled for Keychain access.
3. For physical devices, run `./scripts/setup.sh` to supply the team, bundle prefix and registered App Group. The Watch and widget use the same group for signing and storage. Preserve the installed group during upgrades. See [installation](docs/references/getting-started/installation.md).

Production iPhone configuration supplies only the public `WORKOS_CLIENT_ID` and `BACKEND_API_BASE_URL`. See the [xcconfig example](RefWatchiOS/Config/Secrets.example.xcconfig) for URL syntax. Keep database credentials, WorkOS keys and webhook secrets, and OpenAI keys outside iOS configuration.

### API

For an interactive pilot on the configured development Mac, run `cd api && npm run dev:pilot -- --ios`. The [sandbox instructions](api/README.md#sign-in-with-the-sandbox-account) cover setup, temporary data and cleanup. The closed staging Worker cannot yet serve synced accounts.

From `api/`, install from the lockfile with `npm ci` and run `npm run check`. The database and HTTP suites use disposable loopback databases and synthetic accounts. They exercise the same Hono app through Node and local Workers. [API setup and tests](api/README.md)

## Architecture

RefWatch follows a feature-first MVVM architecture with clear separation between platforms:

```
RefWatch/
├── api/                 # Cloudflare Worker/Hono API and Drizzle schema
├── RefWatchWatchOS/     # watchOS app (match timer and events)
│   ├── App/             # App entry point, navigation
│   ├── Core/            # Watch services and components
│   └── Features/        # Feature modules (Timer, Events, etc.)
├── RefWatchiOS/         # iOS companion app
│   ├── App/             # App entry, tabs, routing
│   ├── Core/            # Platform services, persistence
│   └── Features/        # Feature modules
├── RefWatchCore/        # Shared match domain and services
├── RefWatchWidgets/     # watchOS complications
└── docs/                # Documentation
```

See [Architecture Overview](docs/design-docs/architecture/overview.md) for detailed documentation.

## Documentation

- [Installation and tooling](docs/references/getting-started/installation.md)
- [Running the Apple apps](docs/references/getting-started/running.md)
- [Architecture Overview](docs/design-docs/architecture/overview.md)
- [API development and testing](api/README.md)
- [Pilot release and recovery](docs/references/refwatch-release.md)
- [Retired migration tooling](docs/exec-plans/active/backend-simplification/evidence/retirement.md)
- [Testing Strategy](docs/references/testing/strategy.md)
- [Contributing Guide](docs/references/process/contributing.md)

## Contributing

We welcome contributions! Please see our [Contributing Guide](docs/references/process/contributing.md) for details on:

- Branch naming conventions
- Development workflow
- Code review process
- Testing requirements

Before contributing, please read our [Code of Conduct](CODE_OF_CONDUCT.md).

## Security

See [security architecture](docs/SECURITY.md) and [responsible disclosure](SECURITY.md).

## License

This project is licensed under the MIT License - see the [LICENSE](LICENSE) file for details.
