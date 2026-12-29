# PostgreSQL upgrade rehearsal

Two fixtures exercised migrations through 0022 on disposable PostgreSQL 18.7. The tests built 0017 from the original SQL and the matching portion of the Drizzle journal, then applied the full journal in place. A third database applied the full journal from empty. All database names were generated inside the loopback test cluster. Run the rehearsal with `cd api && npm run test:db`. [Upgrade tests](../../../../../api/integration/upgrade.database.test.ts)

| Scenario | Result |
| --- | --- |
| Greenfield production shape at 0017 | The 18 migration rows matched the published full-history digest. The test recreated the verified Clerk receipt and activation with the original provenance and a synthetic production marker. The receipt, activation and marker retained identical canonical UTF-8 row bytes after the upgrade and after WorkOS admission. All five reference competitions and 54 reference teams retained identical row values. |
| WorkOS activation after upgrade | Applying the migrations left the new activation table empty. The historical marker rejected an attempted staging activation. Explicit production activation succeeded after the validated capture seal was present. A provisioned WorkOS subject received its own app UUID, and the database rejected a subsequent Clerk identity insert. |
| Populated historical database | The upgrade preserved the historical owner, match and event. The old event kept a null sequence and the historical identity retained null WorkOS fields. The database refused WorkOS activation and admission. |
| Fresh install and repeat migration | Fresh and upgraded targets had identical inspected table, column, constraint, index, trigger, trigger function and enum definitions. The 23 history rows matched the journal timestamps and SQL file hashes exactly, and the first 18 remained unchanged. Reapplying the full journal added no migration rows and changed neither the inspected catalog nor the historical row snapshots. |

| Catalog objects | 0017 | 0022, before optional trigger removal |
| --- | ---: | ---: |
| Public tables | 36 | 40 |
| Public columns | 383 | 405 |
| Constraints including PostgreSQL 18 catalog entries for `NOT NULL` | 353 | 387 |
| Public indexes | 77 | 85 |
| User-defined triggers | 32 | 35 |
| Mutation capture triggers within that total | 23 | 23 |
| Trigger functions | 10 | 13 |
| Enum labels | 27 | 27 |

The integrated database suite passed all 18 tests across five files. A focused run repeated both upgrade tests after adding the published history digest assertion. TypeScript and the runtime boundary check passed. In that focused loopback run, applying 0018 through 0022 took 13 ms, applying all 23 migrations took 151 ms, and checking the up-to-date journal took 3 ms.

These timings cover small local fixtures. Managed branch execution, production lock duration and live role grants still require target-specific verification. The optional capture-trigger removal and backup recovery have separate evidence. [Capture measurements](phase-06-measurements.md) · [Recovery rehearsal](recovery.md)
