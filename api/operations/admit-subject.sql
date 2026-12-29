-- Operator only. Verify the invited, active subject in WorkOS first. Use
-- the five activation parameters and the verified WorkOS subject as $6.
-- Use READ COMMITTED with no concurrent marker/schema maintenance.
-- Require one returned UUID. Only signed lifecycle updates supply profile data.
INSERT INTO public.app_users (workos_client_id, workos_user_id)
SELECT a.client_id, $6
FROM public.runtime_database_markers AS m
JOIN public.workos_activation AS a ON a.environment = m.environment
WHERE m.marker = $1 AND m.branch_id = $2 AND m.environment = $3
  AND m.environment IN ('staging', 'production')
  AND NOT EXISTS (SELECT FROM public.runtime_database_markers WHERE marker <> m.marker)
  AND a.client_id = $4 AND a.issuer = $5
  AND EXISTS (
    SELECT FROM pg_catalog.pg_constraint
    WHERE conrelid = 'public.mutation_ledger_epochs'::regclass
      AND conname = 'mutation_ledger_epochs_capture_retired_check'
      AND contype = 'c' AND convalidated
  )
FOR SHARE OF m
RETURNING id;
