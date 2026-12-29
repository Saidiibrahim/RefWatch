# Glossary

- **Match face** displays live match state in `TimerView`.
- **Period time remaining** counts down within one period and resets for the next.
- **Stoppage time** accounts for interruptions during a period.
- **Penalty window** is the interval in which a recorded suspension remains active.
- **Assistant feed** displays chat messages and streamed responses on iPhone.
- **WorkOS subject** is the opaque account identifier in a verified AuthKit session.
- **App user ID** is the internal UUID returned by `/api/me`. The backend uses it as the owner and iPhone uses it to partition offline stores.
- **Admission** is the operator’s explicit mapping of a verified WorkOS subject to a RefWatch account.
- **Backend sync** sends account-owned changes from iPhone SwiftData to Hono on Workers and PlanetScale Postgres.
- **Watch delivery receipt** confirms that the phone has durably saved a result for the matching owner. The watch retains the pending transfer until it receives this receipt.
- **Saved for Recovery** lists local match drafts with unresolved remote conflicts. An export preserves a copy of the recorded match without its owner ID.
- **Legacy Supabase** is the former backend. Its SQL and migration evidence are historical. Some persisted or wire fields retain their original names for compatibility.
