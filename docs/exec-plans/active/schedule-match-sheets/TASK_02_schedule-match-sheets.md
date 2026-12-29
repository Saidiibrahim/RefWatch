---
task_id: TASK_02_schedule-match-sheets
plan_id: PLAN_schedule-match-sheets
plan_file: ./PLAN_schedule-match-sheets.md
title: Add shared models and persistence/sync transport for match sheets
phase: Phase 2 - Data model and transport
---

> Historical plan and test record. Read the source and command paths at baseline `9241a79`. For WorkOS candidate operations, use the [release procedure](../../../references/refwatch-release.md).

- [x] Add shared match-sheet models, readiness helpers, and lineup resolution in `RefWatchCore`.
- [x] Extend live `Match` plus active-match snapshot persistence with frozen home/away match sheets.
- [x] Extend iPhone SwiftData, Supabase schedule DTOs, and aggregate payloads with optional home/away match sheets.
- [x] Extend watch aggregate storage and hydration to preserve schedule-owned match sheets.
