# RefWatch account access

This pilot supports fresh accounts for a new season. One sign-in screen introduces the iPhone and Watch roles. It explains which email to use and has a single accessible **Sign In** button. Large text can scroll to every action. An invited referee opens WorkOS AuthKit in the system browser. Canceling leaves the same screen ready for another attempt. Errors never expose provider messages or tokens. RefWatch offers no self-registration or automatic account linking.

## Identity and local data

- On first use, require a verified WorkOS session and a matching, explicitly admitted RefWatch account. Accept only the registered callback and a complete PKCE exchange. A matching email, a webhook or a successful browser sign-in alone gives no access to match data.
- On return, an already verified account may use its own local data during a network outage. A new account cannot use a previous account’s cache. Revocation, deletion and rejected credentials close the current account. Ignore late replies from an older session. A rejected session needs an explicit tap to sign in again.
- Sign Out clears this phone’s session. WorkOS access tokens may remain valid until expiry. An operator can revoke access independently. The app keeps local stores separate by server, WorkOS application and internal RefWatch account. Never attach old beta stores or unassigned Watch results to the next person who signs in.
- A Watch can time and record a match offline. Pair the Watch and sign in on iPhone before kickoff to sync that account’s results. A Watch result without a known owner stays local. The phone must commit the result and acknowledge its owner before the Watch releases its delivery copy.

## Account deletion

An authenticated user can request deletion from Settings. Cancel has no effect. Confirming records the request for this account, ends access, and shows the original request date and seven-day completion window. A lost response can be retried safely. The [operator procedure](../exec-plans/active/backend-simplification/evidence/deletion.md) covers WorkOS, owned cloud data, retention and completion. Explain device-local history and exported copies separately. Copies saved to Files remain under the user’s control.

See the [release and acceptance checklist](../references/refwatch-release.md) and [implementation plan](../exec-plans/active/backend-simplification/PLAN_backend-simplification.md).
