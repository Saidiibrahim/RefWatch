# Phase 06 local ledger retirement proof

29 December 2026 · PostgreSQL 18.7, Node 26.13.1, macOS development host

## Migration and retention

Drizzle applied all 23 migrations through `0022_match_deletion_intents` at candidate commit `492b98b` to an empty disposable loopback database. Migration 0020 installed the validated check constraint that prohibits new preparing or open epochs and any epoch with capture enforcement enabled.

At `492b98b`, `npm run test:db` passed **20 tests across seven files**, including all six [ledger retirement tests](../../../../../api/integration/ledger-seal.database.test.ts). The ledger suite creates a second isolated database from migrations 0000–0017 and exercises the seal and optional contraction on an archived epoch with synthetic captured events and delivery envelopes. There were 23 capture triggers before contraction and zero after it. Ledger and Clerk receipt records matched before and after. Ordinary team updates committed, failed transactions rolled back, and the retained immutability triggers rejected edits. The seal rejected active state and a busy writer. Contraction stopped for both pending delivery rows and retained events with missing delivery rows. It rolled back every trigger drop when an unexpected function dependency was present.

## Mounted write comparison

Benchmarked the real Hono handlers and locked dependencies from baseline commit `9241a79` and candidate commit `492b98b` in separate disposable PostgreSQL clusters. Each scheduled-match insert referenced two existing teams, a competition and a venue. Each team insert supplied empty members, officials and tags. Both versions used a fresh database connection per request. The baseline used its local Clerk session verifier fixture with an already mapped account. The candidate verified signed WorkOS fixture tokens with a local synthetic JWKS, loaded the admitted account and applied both account guards inside the transaction.

| Mounted POST | Commit and capture state | Client statements | Median | p95 |
| --- | --- | ---: | ---: | ---: |
| Scheduled match | `9241a79` inactive triggers | 22 | 13.941 ms | 30.533 ms |
| Scheduled match | `492b98b` sealed, triggers present | 12 | 8.347 ms | 12.175 ms |
| Scheduled match | `492b98b` after trigger removal | 12 | 5.998 ms | 7.248 ms |
| Team | `9241a79` inactive triggers | 21 | 7.852 ms | 14.820 ms |
| Team | `492b98b` sealed, triggers present | 11 | 6.730 ms | 8.772 ms |
| Team | `492b98b` after trigger removal | 11 | 7.363 ms | 13.376 ms |

Each sampled request made the same number of statements for its route and configuration. In both routes the removed wrapper accounted for 12 statements, one shared advisory lock and 11 transaction-local settings. The candidate added two statements for its shared account-row lock and deletion-request check. Each version used one account lookup per request. The scheduled match used four reference lookups in each version.

To reproduce, use the archived commit and package lock for each version in separate temporary directories. Seed a synthetic account and four reference rows through the mounted test setup. Use a fresh UUID per write. Run schedules first and teams second, with 50 warmups and then 250 serial inserts per route and schema. In the candidate process, apply the optional trigger-removal script and repeat both routes. Time from before request serialization through response JSON parsing, require HTTP 200, and count calls to `pg.Client.query` including transaction boundaries. PostgreSQL statements internal to triggers are outside the client count. The sample uses nearest-rank median and p95.

## Earlier SQL-only transaction timing

One PostgreSQL client stayed connected on loopback throughout. Each operation began a transaction, acquired the same team advisory lock, read the current version, updated the same synthetic team, and committed. For the old wrapper comparison, the transaction also acquired the shared ledger advisory lock and executed the same 11 transaction-local context statements as `withMutation` in baseline commit `9241a79`. Capture was inactive in both interleaved cases. The third case used the same client after applying [the optional contraction](../../../../../api/operations/retire-capture.sql).

| Transaction | Client statements | Median | p95 |
| --- | ---: | ---: | ---: |
| Old wrapper and inactive capture triggers | 17 | 0.694 ms | 0.901 ms |
| Plain transaction and sealed capture triggers | 5 | 0.214 ms | 0.322 ms |
| Plain transaction after trigger contraction | 5 | 0.148 ms | 0.227 ms |

To reproduce, use one connected `pg.Client` on a disposable database and seed a synthetic owner and team. For each transaction, count one statement per query, including `BEGIN` and `COMMIT`. Time the complete transaction using a monotonic clock. Interleave 50 warmups and then 500 samples per variant before contraction, alternating which variant runs first. Apply contraction, then repeat 50 warmups and 500 samples of the plain transaction. Compute percentiles by nearest rank.

The earlier timings isolate the ledger wrapper and trigger costs. The mounted comparison and [Phase 01 HTTP timing](phase-01.md) include request handling, a new connection and response decoding. WorkOS and Clerk used different local authentication fixtures, and the mounted runs were sequential on a shared development machine. Trigger removal had mixed latency results across the two routes. Hyperdrive, managed traffic and live provider behavior require separate evidence.
