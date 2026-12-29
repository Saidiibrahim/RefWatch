-- Template for a new, empty application role on a reviewed target.
-- Replace __RUNTIME_ROLE__ with the verified, quoted role identifier.
-- Do not extend the old read-all/write-all migration roles.
GRANT USAGE ON SCHEMA public TO __RUNTIME_ROLE__;
GRANT SELECT ON public.runtime_database_markers, public.workos_activation,
  public.reference_competitions, public.reference_teams TO __RUNTIME_ROLE__;
GRANT SELECT, INSERT ON public.match_deletion_intents, public.workos_events TO __RUNTIME_ROLE__;
GRANT SELECT (id, workos_client_id, workos_user_id, display_name, email,
  workos_profile_updated_at, access_revoked_at, deleted_at), UPDATE (display_name, email, email_verified,
  workos_profile_updated_at, deleted_at, updated_at) ON public.app_users TO __RUNTIME_ROLE__;
GRANT SELECT, INSERT, UPDATE ON public.teams, public.competitions, public.venues,
  public.scheduled_matches, public.matches, public.match_assessments, public.idempotency_keys
  TO __RUNTIME_ROLE__;
GRANT SELECT, INSERT, UPDATE, DELETE ON public.team_members, public.team_officials, public.team_tags,
  public.match_periods, public.match_events, public.match_metrics TO __RUNTIME_ROLE__;
GRANT SELECT, INSERT (app_user_id) ON public.account_deletion_requests TO __RUNTIME_ROLE__;
