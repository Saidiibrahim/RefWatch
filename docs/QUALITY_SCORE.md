# QUALITY_SCORE

## WorkOS pilot status · 29 December 2026

Scope covers iPhone account access, Watch match delivery, the portable backend, and pilot readiness. Evidence is current for the candidate branch. Overall pilot ratings remain open until the managed and physical-device checks run.

| Dimension | Candidate evidence | Open pilot check |
| --- | --- | --- |
| Correctness | Cross-host API tests cover match round trips, replay, ordering, tombstones, and account isolation. | Verify sync and receipt from a signed, paired device after an interruption. |
| Reliability | The local database suite verifies fresh install, upgrade, backup restore, and point-in-time recovery with the source stopped. | Measure managed recovery and verify post-backup identity and match reconciliation. |
| Test coverage | The API suite uses synthetic signed events and disposable PostgreSQL. iPhone and Watch simulator coverage includes recovery and blocked access. | Verify real WorkOS delivery and the target physical-device flow. |
| UX quality | The iPhone account gate, deletion request, and Watch save retry have simulator evidence. | Exercise the invitation, first sign-in, account switch, and post-match recovery on target hardware. |
| Security and privacy | Tests cover owner scope, account revocation, redirects, denied mutations, and deletion fulfillment on local fixtures. | Verify live secret delivery, DB role and routing, and actual account deletion. |
| Maintainability | One Hono app runs on local Node and Workers. Historical launch tooling is documented in the retirement inventory. | Exercise the steady-state release and fallback on the intended target. |

[Pilot plan and evidence](exec-plans/active/backend-simplification/PLAN_backend-simplification.md) · [Release procedure](references/refwatch-release.md)

## Rubric (0-5 each)
- Correctness: behavior matches product spec.
- Reliability: handles failure modes and recovery.
- Test Coverage: meaningful automated + manual validation.
- UX Quality: clarity, consistency, and accessibility.
- Security & Privacy: safe handling of data and auth.
- Maintainability: clear structure, docs, and operability.

## Action Item Expectations
- Any dimension scored `<= 3` requires at least one tracked action item.
- Each action item must include owner, due date, and linked exec plan (or rationale for no plan).
- Action items remain open until verified by test evidence or documented operational proof.
