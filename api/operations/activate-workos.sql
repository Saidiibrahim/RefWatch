-- Operator only, after independent branch and registry checks. Bind the
-- marker, branch ID, environment, public application client ID and issuer.
-- Use READ COMMITTED with no concurrent marker/schema maintenance.
-- Require one returned row before committing.
INSERT INTO public.workos_activation (client_id, issuer, environment)
SELECT $4, $5, m.environment
FROM public.runtime_database_markers AS m
WHERE m.marker = $1 AND m.branch_id = $2 AND m.environment = $3
  AND m.environment IN ('staging', 'production')
  AND NOT EXISTS (SELECT FROM public.runtime_database_markers WHERE marker <> m.marker)
FOR SHARE OF m
RETURNING activated_at;
