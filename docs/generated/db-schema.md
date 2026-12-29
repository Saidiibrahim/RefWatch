# Database Schema Snapshot

## WorkOS candidate catalog · 29 December 2026

Source of truth for this candidate is the [Drizzle schema](../../api/src/db/schema.ts), the [migration journal and SQL](../../api/src/db/migrations), and the effective catalog inspected by the [local upgrade test](../../api/integration/upgrade.database.test.ts). PostgreSQL 18.7 produced identical definitions from a fresh database and an upgrade from `0017`. Repeating the migration changed neither history nor the catalog. [Upgrade evidence](../exec-plans/active/backend-simplification/evidence/upgrade.md)

| Migration | Change |
| --- | --- |
| `0018` | WorkOS activation and immutable lifecycle receipts, plus provider-specific app-user fields and identity admission guards. |
| `0019` | Explicit match-event sequence and uniqueness within each match. Historical events can retain a null sequence. |
| `0020` | Validated constraint sealing ledger capture. |
| `0021` | Account deletion requests and completion receipts. |
| `0022` | Owner-scoped match deletion intents that survive a late upload. |

| Catalog object | Previous live readback at `0017` | WorkOS candidate rehearsed locally at `0022` |
| --- | ---: | ---: |
| Public tables | 36 | 40 |
| Public columns | 383 | 405 |
| Migration history rows | 18 | 23 |
| Mutation capture triggers before optional removal | 23 | 23 |

The rehearsal preserved all 18 historical migration rows, the prior identity receipt and activation, and the 5 competition and 54 team reference rows. The WorkOS activation guard refused a database with historical accounts. The optional capture-trigger removal has its own rehearsal and retains archived ledger tables and records. [Capture retirement evidence](../exec-plans/active/backend-simplification/evidence/phase-06-measurements.md)

Run `npm run test:db` from `api/` to regenerate the inspected counts from disposable PostgreSQL. Compare the catalog and migration history printed by the upgrade test. An isolated live readiness check must separately verify the intended schema, database marker, branch, grants, and WorkOS environment. [Release procedure](../references/refwatch-release.md)

## PlanetScale production check · 29 December 2026

The [Phase 01 primary readback](../exec-plans/active/backend-simplification/evidence/phase-01.md#live-readback) found 36 public tables, 383 columns, 18 migration records and the expected 0017 SQL hash at ID 18. The nullable profile timestamp and 23 enabled mutation capture triggers were present. Zero epochs were recorded. The production marker, branch and verified greenfield activation matched. These targeted checks do not replace the July full catalog verification.

## Historical Supabase and rehearsal snapshot · 14 July 2026

The following records describe the source and rehearsal examined before the [greenfield decision](../exec-plans/active/backend-platform-migration/evidence/2026-07-20-greenfield-cutover-authorization.md). That decision excluded these historical records from import. [Retirement inventory](../exec-plans/active/backend-simplification/evidence/retirement.md)

Source for the historical inventory was a live Supabase MCP readback on 14 July 2026.

- Provider: the live RefWatch Supabase project
- Evidence method: MCP-backed schema/column, row-count, and RLS introspection
- Read back on: `2026-07-14`
- Schema: `public`

The July source catalog gave `public.users` an internal UUID `id` and had no `clerk_user_id` column. The observed provider schema differed from some repository migration assumptions.

### Historical live row counts

All preliminary live row counts were captured in one SQL statement on 2026-07-14. The
cutover-critical non-zero counts are:

| Table | Rows |
| --- | ---: |
| `users` | 42 |
| `matches` | 62 |
| `match_periods` | 119 |
| `match_events` | 579 |
| `match_metrics` | 62 |
| `match_assessments` | 6 |
| `scheduled_matches` | 38 |
| `teams` | 77 |
| `competitions` | 3 |
| `venues` | 3 |
| `pages` | 2 |
| `reference_competitions` | 5 |
| `reference_teams` | 54 |
| `reference_disciplinary_codes` | 30 |
| `reference_disciplinary_rules` | 3 |
| `workout_presets` | 20 |
| `workout_sessions` | 1 |

The remaining 22 public tables were empty. Supabase Auth contained 43 users, one without a `public.users` profile.

Nine live public tables had RLS disabled:

- `match_officials`
- `match_assessments`
- `trend_snapshots`
- `workout_session_metrics`
- `workout_intensity_profile`
- `workout_segments`
- `coaches`
- `feedback_attachments`
- `ai_usage_daily`

Any still-reachable legacy table with RLS disabled remains an exposure. [Security risk](../SECURITY.md#historical-supabase-exposure)

### Reference catalog

The historical source contained four `reference_*` tables. The Drizzle schema retains those tables and seeds the global competition and team catalog. The catalog is read-only through authenticated endpoints.

### Public enums in the historical Supabase catalog
- `ai_message_role`
- `assessment_mood`
- `coaching_session_type`
- `match_event_type`
- `match_status`
- `match_team_side`
- `official_role`
- `page_status`
- `page_type`
- `report_status`
- `session_context`
- `shared_resource_kind`
- `team_official_role`
- `workout_intensity_zone`
- `workout_kind`
- `workout_metric_kind`
- `workout_metric_unit`
- `workout_segment_purpose`
- `workout_state`

### Public tables in the historical Supabase catalog
- `ai_attachments`
- `ai_messages`
- `ai_threads`
- `ai_usage_daily`
- `coaches`
- `coaching_sessions`
- `competitions`
- `feedback_attachments`
- `feedback_items`
- `feedback_threads`
- `match_assessments`
- `match_events`
- `match_metrics`
- `match_officials`
- `match_periods`
- `match_reports`
- `matches`
- `pages`
- `reference_competitions`
- `reference_disciplinary_codes`
- `reference_disciplinary_rules`
- `reference_teams`
- `resource_shares`
- `scheduled_matches`
- `team_members`
- `team_officials`
- `team_tags`
- `teams`
- `trend_snapshots`
- `user_devices`
- `users`
- `venues`
- `wellness_check_ins`
- `workout_events`
- `workout_intensity_profile`
- `workout_presets`
- `workout_segments`
- `workout_session_metrics`
- `workout_sessions`

### July PlanetScale rehearsal

The isolated `cutover-rehearsal-20260714` branch applied the first six migrations and had 26 public tables. Its reference hashes matched for five competitions, 54 teams, 30 disciplinary codes, three disciplinary rules, and 20 creator-free workout presets. The staging Worker reached that branch through Hyperdrive. The production historical marker and the independent candidate rehearsal are recorded above.
