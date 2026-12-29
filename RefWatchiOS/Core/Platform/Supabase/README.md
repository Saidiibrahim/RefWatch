# Historical Supabase migrations

This directory preserves the original SQL history for audit. The iPhone app has no Supabase client, credentials or function deployments.

The active [sync repositories and payloads](../Backend/Sync/) use the [RefWatch HTTP client](../Backend/BackendAPIClient.swift). The [current migrations](../../../../api/src/db/migrations/) run on PostgreSQL. The [release procedure](../../../../docs/references/refwatch-release.md) covers WorkOS, admission and recovery.

Some SwiftData and Watch transfer fields retain the name `ownerSupabaseId` for storage and wire compatibility. Its current value is an internal RefWatch account UUID. The app never uses a matching email to recover a historical store. Preserve the field until a separately tested model and transfer migration replaces it.

Use Git revision `9241a79` to inspect the former functions and file names.
