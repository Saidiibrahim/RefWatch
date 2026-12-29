# Diagnostics Runbook

Use this guide when a build, test, or runtime issue needs structured triage.

## Before You Start
- [ ] Capture the git SHA and branch.
- [ ] Note Xcode + macOS versions (`xcodebuild -version`, `sw_vers`).
- [ ] Record physical-device availability separately from installed simulators. Use `xcrun simctl list devices available` to select a simulator.
- [ ] Record SwiftLint/SwiftFormat versions if linting is involved.

## Quick Triage (Local)
- [ ] Re-run the failing step locally with the same scheme and destination.
- [ ] Confirm the linter config files are present: `.swiftlint.yml` and `.swiftformat`.
- [ ] Give a reproducibility run its own temporary DerivedData directory with `-derivedDataPath`.
- [ ] For a clean-install comparison, use a dedicated simulator without existing test data.

## CI-Specific Checks
- [ ] Check [API CI](../../../.github/workflows/api.yml) for the source revision and the failing HTTP or database suite.
- [ ] For Apple tests, capture the Xcode version, destination, and result bundle from the actual run. [Verification matrix](../testing/strategy.md)

## Common Failure Patterns

### SwiftLint / SwiftFormat
- [ ] Verify binaries are installed and on PATH.
- [ ] From the repository root, run `./scripts/check-swift-changes.py RefWatchiOS/Core/Platform/Auth/WorkOSAuthError.swift` with the Swift files under review. It runs SwiftLint and SwiftFormat in check mode.
- [ ] A CI caller that supplied `SWIFT_LINT_FILELIST` to Xcode should run `SWIFT_LINT_FILELIST="$list" ./scripts/check-swift-changes.py` once before `xcodebuild`. Use Python 3.9 or newer and list one existing repository-relative or absolute Swift source path per line. Omit deletions and use the destination of a rename. An empty list skips both tools. The old target phases could silently succeed after the underlying checker failed. Normal Xcode builds have no lint phase.
- [ ] To isolate a failure, run `swiftlint lint --config .swiftlint.yml --force-exclude <file>` or `swiftformat --lint --config .swiftformat <file>`. Record the tool versions and distinguish earlier findings from new failures.

### Build or Test Failures
- [ ] Re-run with a local result bundle to capture details:
  - `xcodebuild test -project RefWatch.xcodeproj -scheme "RefWatchiOS" -destination "<dest>" -resultBundlePath /tmp/RefWatch.xcresult`
- [ ] Open the result bundle in Xcode. Review the failed assertion, selected configuration, and test attachments. Export an allowlisted excerpt when sharing.

### Simulator Pairing (watchOS)
- [ ] Ensure a watchOS simulator exists and is available.
- [ ] If watchOS tests fail to boot, restart the paired test simulator and retry the same destination.

### Runtime/Sync Issues (iOS ↔ watchOS)
- [ ] Verify pairing and account assignment. Check `WCSession` activation and whether the watch is waiting for a durable iPhone receipt.
- [ ] For a stale iPhone session or missing admission, check sanitized HTTP status and active release. [Account access](../../product-specs/account-access.md)
- [ ] Use the [release procedure](../refwatch-release.md) to diagnose WorkOS delivery, database readiness, and deployment routing.

## What to Share in a Bug Report
- [ ] Git SHA + branch
- [ ] Xcode + macOS versions
- [ ] Failing command(s) and destination(s)
- [ ] Relevant excerpts from the xcresult or simulator logs
- [ ] Steps to reproduce and expected vs actual behavior

## Security Note
Never include API keys, access tokens, or personal data in shared logs or screenshots.
