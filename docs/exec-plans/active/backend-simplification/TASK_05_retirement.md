---
task_id: "05"
plan_id: PLAN_backend-simplification
plan_file: ./PLAN_backend-simplification.md
title: Delete obsolete migration tools and simplify identity
phase: Phase 5 - Delete obsolete migration tools and simplify identity
---

# Delete obsolete migration tools and simplify identity

**Source retirement complete. Remote resources retained.** Use the [inventory and replacements](evidence/retirement.md) and [baseline dependency map](evidence/dependencies.md) to trace former files.

- [x] Retire import, encryption bundle, mapping, cutover, rollback and dedicated one-time migration operators, their package commands, isolated runners and obsolete operator pages. Keep the previous source in Git.
- [x] Replace Clerk routes, secret bindings and native controls with hosted WorkOS sign-in, explicit admission, signed lifecycle handling and per-account storage. Keep historical columns, migration history and receipts.
- [x] Remove duplicate Supabase execution paths. Move the maintained Swift adapters into [Backend/Sync](../../../../RefWatchiOS/Core/Platform/Backend/Sync). Remove the unused fallback connectivity implementation and merge collection queues.
- [x] Replace operator-specific CI steps with the product and migration test suites. Preserve dated history with source pins.
- [ ] At retirement, re-inventory predecessor deployments, credentials, queues, live consumers and storage. Resolve support, retention and fallback obligations before removing anything from a provider. Coordinate with [task 06](TASK_06_ledger.md).

The fresh-season decision avoids a historical account import. If any live user or owned record is found, stop and plan for continuity before changing that target.
