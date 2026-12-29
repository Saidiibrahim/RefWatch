# Security

Keep ownership checks at the HTTP and database boundaries. Keep credentials in the configured service secret stores and record only sanitized release evidence.

## Identity and admission

- The iPhone holds the public WorkOS client ID and API origin. The SDK manages short-lived access and refresh credentials in Keychain. The app uses hosted AuthKit with PKCE, accepts only its registered callback, and rejects redirects from authenticated API requests.
- Release builds read the API URL and public client from their signed bundle. Only Debug builds can use the simulator launch environment, the UI test shell, a synthetic unfinished match or the simulated workout provider. Do not put real credentials into automated XCTest text-entry actions or exported diagnostics.
- The API accepts WorkOS tokens issued for the configured application and environment. It resolves the exact opaque subject to its operator-admitted `app_users.id`. An invitation or an installed pilot build alone grants no API access. Admission never links by email or claims historical on-device data.
- The Worker rejects requests for revoked, deleted, and pending-erasure accounts. A rejection for the current iPhone session closes its local account access. Network or temporary service failures preserve access to the existing account’s offline data.
- The lifecycle endpoint verifies original request bytes against the endpoint-specific secret. It accepts the configured WorkOS user events. Receipts guard against replay, old profile updates cannot overtake newer ones, and deletion wins.
- The runtime role may update a limited set of lifecycle fields. Activation, admission, role changes, and deletion fulfillment use separate operator permissions. Verify the environment, database marker, branch, and login role at the runtime boundary. Use cache-disabled Hyperdrive so access and write readbacks reflect current state.

## Application data

- Scope every user query, write, and idempotency key to the internal account ID. Check ownership of referenced fixtures and library records. Preserve reviewed historical references when an existing match is corrected. Reject newly introduced foreign or deleted references.
- Team updates bound and normalize child UUIDs, reject duplicates and references to other owners, and preserve old event attribution. Entity locks and strictly increasing versions keep updates and tombstones ordered.
- Separate local stores and retry queues by environment and account. Bind watch transfers to that account before acknowledging a durable phone save. Unassigned records stay local. Users control copies exported through Files.
- Keep WorkOS secrets, database credentials, OpenAI keys, and Cloudflare administrative tokens out of the iPhone bundle and diagnostic output. The AI routes require an admitted account, bound request size and accepted models, and send assistant requests with `store: false`.

## Pilot evidence

Before people entrust matches to RefWatch, verify real WorkOS lifecycle delivery and signed native sign-in, two-account isolation, and a least-privilege Hyperdrive connection on the intended target. Verify the exact serving Worker version, secret names, ingress routes, and safe telemetry. Managed recovery must restore the correct identity, deletion receipts, and match records within the measured recovery window. [Release procedure](references/refwatch-release.md) · [Deletion fulfillment](exec-plans/active/backend-simplification/evidence/deletion.md)

## Historical Supabase exposure

The 14 July 2026 live inventory found nine Supabase tables with row-level security disabled. Direct clients remain an exposure wherever old credentials or functions can still reach those tables. The greenfield decision excluded historical Supabase records from import. Provider-side data, credentials, and remaining resources require independent inventory and retirement verification. Current PlanetScale authorization rests on server-derived owner filtering and scoped database privileges. [Historical inventory](generated/db-schema.md#historical-supabase-and-rehearsal-snapshot--14-july-2026) · [Retirement evidence](exec-plans/active/backend-simplification/evidence/retirement.md)
