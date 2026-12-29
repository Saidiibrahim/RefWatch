-- Operator-only pilot procedure. See evidence/deletion.md for prerequisites.
-- Execute inside a new read-committed transaction with the exact reviewed
-- refwatch.deletion_target JSON set transaction-locally. The caller commits.
DO $$
DECLARE
  target record;
  owned_tables CONSTANT regclass[] := ARRAY[
    'public.ai_attachments'::regclass, 'public.ai_messages', 'public.ai_threads',
    'public.ai_usage_daily', 'public.competitions', 'public.idempotency_keys',
    'public.match_assessments', 'public.match_deletion_intents', 'public.match_events',
    'public.match_metrics', 'public.match_periods', 'public.matches', 'public.pages',
    'public.scheduled_matches', 'public.team_members', 'public.team_officials', 'public.team_tags',
    'public.teams', 'public.user_devices', 'public.venues', 'public.workout_presets',
    'public.workout_sessions'
  ];
BEGIN
  SELECT * INTO target
  FROM jsonb_to_record(nullif(current_setting('refwatch.deletion_target', true), '')::jsonb) AS input(
    database_name text, operator_role text, environment text, branch_id text, marker text,
    client_id text, issuer text, user_id text, app_user_id uuid, requested_at timestamptz,
    deletion_event_id text
  );
  IF num_nulls(target.database_name, target.operator_role, target.environment, target.branch_id,
      target.marker, target.client_id, target.issuer, target.user_id, target.app_user_id,
      target.requested_at, target.deletion_event_id) <> 0
    OR target.database_name <> current_database()
    OR target.operator_role <> current_user
    OR NOT has_column_privilege(current_user, 'public.account_deletion_requests', 'completed_at', 'update')
    OR current_setting('transaction_isolation') <> 'read committed'
    OR current_setting('session_replication_role') <> 'origin'
    OR current_setting('row_security') <> 'off'
  THEN
    RAISE EXCEPTION 'account deletion requires an exact target and the audited operator session';
  END IF;

  -- Protect locks and verified state from concurrent lifecycle or product changes.
  IF NOT pg_try_advisory_xact_lock(593105010451970337::bigint)
    OR NOT pg_try_advisory_xact_lock(hashtextextended('workos:' || target.client_id || ':' || target.user_id, 0))
  THEN
    RAISE EXCEPTION 'account deletion target is busy' USING ERRCODE = '55P03';
  END IF;
  LOCK TABLE public.runtime_database_markers, public.workos_activation, public.workos_events,
    public.identity_reconciliation_legacy_mappings, public.mutation_ledger_epochs,
    public.mutation_entity_revisions, public.mutation_outbox_events, public.mutation_outbox_deliveries
    IN SHARE MODE NOWAIT;
  LOCK TABLE public.account_deletion_requests, public.app_users,
    public.ai_attachments, public.ai_messages, public.ai_threads, public.ai_usage_daily,
    public.competitions, public.idempotency_keys, public.match_assessments, public.match_deletion_intents,
    public.match_events, public.match_metrics, public.match_periods, public.matches, public.pages,
    public.scheduled_matches, public.team_members, public.team_officials, public.team_tags,
    public.teams, public.user_devices, public.venues, public.workout_presets, public.workout_sessions
    IN SHARE ROW EXCLUSIVE MODE NOWAIT;

  IF (SELECT count(*) FROM public.runtime_database_markers) <> 1 OR NOT EXISTS (
    SELECT FROM public.runtime_database_markers m JOIN public.workos_activation a USING (environment)
    WHERE (m.marker, m.branch_id, m.environment, a.client_id, a.issuer)
      = (target.marker, target.branch_id, target.environment, target.client_id, target.issuer)
  ) THEN
    RAISE EXCEPTION 'account deletion target does not match the database marker and activation';
  END IF;

  IF NOT EXISTS (
    SELECT FROM public.account_deletion_requests
    WHERE app_user_id = target.app_user_id AND requested_at = target.requested_at
  ) OR NOT EXISTS (
    SELECT FROM public.workos_events
    WHERE (client_id, subject, event_id, kind)
      = (target.client_id, target.user_id, target.deletion_event_id, 'user.deleted')
  ) OR NOT EXISTS (
    SELECT FROM public.app_users
    WHERE (id, workos_client_id, workos_user_id) = (target.app_user_id, target.client_id, target.user_id)
      AND deleted_at IS NOT NULL AND clerk_user_id IS NULL
      AND num_nonnulls(email, display_name, avatar_url, email_verified, workos_profile_updated_at,
        clerk_profile_updated_at, last_sign_in_at, raw_app_metadata, raw_user_metadata, primary_provider,
        email_confirmed_at) = 0
      AND NOT is_sso_user AND NOT is_anonymous AND provider_list = '{}'::text[]
  ) THEN
    RAISE EXCEPTION 'account deletion requires the exact request, WorkOS deletion event and scrubbed identity';
  END IF;

  IF EXISTS (
    SELECT FROM public.identity_reconciliation_legacy_mappings WHERE app_user_id = target.app_user_id
  ) OR NOT EXISTS (
    SELECT FROM pg_constraint WHERE conrelid = 'public.mutation_ledger_epochs'::regclass
      AND conname = 'mutation_ledger_epochs_capture_retired_check' AND contype = 'c' AND convalidated
  ) OR EXISTS (
    SELECT FROM public.mutation_ledger_epochs WHERE status IN ('preparing', 'open') OR capture_enforced
  ) OR EXISTS (SELECT FROM public.mutation_entity_revisions)
    OR EXISTS (SELECT FROM public.mutation_outbox_events)
    OR EXISTS (SELECT FROM public.mutation_outbox_deliveries)
  THEN
    RAISE EXCEPTION 'account deletion requires separate review of retained identity or capture history';
  END IF;

  -- Fail closed on new references to an owned table or the identity registry.
  -- Reviewed cascades delete same-account descendants, checked below where
  -- the descendant has an independent owner. Other reviewed FKs restrict.
  IF EXISTS (
    SELECT FROM pg_constraint
    WHERE contype = 'f' AND (confrelid = 'public.app_users'::regclass OR confrelid = ANY (owned_tables))
      AND (NOT convalidated OR NOT (conrelid = ANY (owned_tables) OR conrelid IN (
        'public.account_deletion_requests'::regclass, 'public.identity_reconciliation_legacy_mappings'::regclass
      )))
  ) OR EXISTS (
    WITH reviewed_fk(child, parent, col, del) AS (VALUES
      ('public.ai_attachments'::regclass, 'public.ai_messages'::regclass, 'message_id', 'c'),
      ('public.ai_messages', 'public.ai_threads', 'thread_id', 'c'),
      ('public.match_assessments', 'public.matches', 'match_id', 'c'),
      ('public.match_events', 'public.matches', 'match_id', 'c'),
      ('public.match_events', 'public.team_members', 'team_member_id', 'n'),
      ('public.match_events', 'public.teams', 'team_id', 'n'),
      ('public.match_metrics', 'public.matches', 'match_id', 'c'),
      ('public.match_periods', 'public.matches', 'match_id', 'c'),
      ('public.matches', 'public.scheduled_matches', 'scheduled_match_id', 'n'),
      ('public.pages', 'public.matches', 'match_id', 'n'),
      ('public.team_members', 'public.teams', 'team_id', 'c'),
      ('public.team_officials', 'public.teams', 'team_id', 'c'),
      ('public.team_tags', 'public.teams', 'team_id', 'c')
    ), physical_fk AS (
      SELECT fk.conrelid::regclass AS child, fk.confrelid::regclass AS parent,
        a.attname::text AS col,
        CASE WHEN p.attname IS NOT NULL AND EXISTS (
          SELECT FROM pg_trigger
          WHERE tgconstraint = fk.oid AND tgrelid = fk.confrelid AND (tgtype & 8) <> 0
            AND tgenabled IN ('O', 'A')
        ) THEN fk.confdeltype::text ELSE 'unverified' END AS del
      FROM pg_constraint fk
      LEFT JOIN pg_attribute a ON a.attrelid = fk.conrelid AND fk.conkey = ARRAY[a.attnum]
      LEFT JOIN pg_attribute p ON p.attrelid = fk.confrelid AND fk.confkey = ARRAY[p.attnum] AND p.attname = 'id'
      WHERE fk.contype = 'f' AND fk.confrelid = ANY (owned_tables) AND fk.confdeltype NOT IN ('a', 'r')
    )
    (SELECT * FROM reviewed_fk EXCEPT ALL SELECT * FROM physical_fk)
    UNION ALL
    (SELECT * FROM physical_fk EXCEPT ALL SELECT * FROM reviewed_fk)
  ) THEN
    RAISE EXCEPTION 'account deletion found an unreviewed foreign key';
  END IF;

  IF EXISTS (
    SELECT FROM pg_trigger WHERE NOT tgisinternal AND (
      (tgrelid = ANY (owned_tables) AND
        tgfoid IS DISTINCT FROM to_regprocedure('public.refwatch_capture_mutation()')::oid)
      OR tgrelid = 'public.account_deletion_requests'::regclass
    )
  ) THEN
    RAISE EXCEPTION 'account deletion found an unreviewed trigger';
  END IF;

  IF EXISTS (
    SELECT FROM public.matches m JOIN public.scheduled_matches s ON m.scheduled_match_id = s.id
    WHERE m.owner_id <> s.owner_id AND target.app_user_id IN (m.owner_id, s.owner_id)
  ) OR EXISTS (
    SELECT FROM public.matches m
    JOIN LATERAL (
      SELECT owner_id FROM public.match_metrics WHERE match_id = m.id
      UNION ALL SELECT owner_id FROM public.match_assessments WHERE match_id = m.id
      UNION ALL SELECT owner_id FROM public.pages WHERE match_id = m.id
    ) AS child ON child.owner_id <> m.owner_id
    WHERE target.app_user_id IN (m.owner_id, child.owner_id)
  ) OR EXISTS (
    SELECT FROM public.match_events e JOIN public.matches m ON m.id = e.match_id
    LEFT JOIN public.teams t ON t.id = e.team_id
    LEFT JOIN public.team_members tm ON tm.id = e.team_member_id
    LEFT JOIN public.teams member_team ON member_team.id = tm.team_id
    WHERE (m.owner_id <> t.owner_id AND target.app_user_id IN (m.owner_id, t.owner_id))
       OR (m.owner_id <> member_team.owner_id AND target.app_user_id IN (m.owner_id, member_team.owner_id))
  ) OR EXISTS (
    SELECT FROM public.workout_sessions s JOIN public.workout_presets p ON p.id = s.preset_id
    WHERE s.owner_id <> p.created_by AND target.app_user_id IN (s.owner_id, p.created_by)
  ) THEN
    RAISE EXCEPTION 'account deletion requires separate review of cross-account references';
  END IF;
  IF EXISTS (
    SELECT FROM public.ai_attachments a
    JOIN public.ai_messages m ON m.id = a.message_id
    JOIN public.ai_threads t ON t.id = m.thread_id
    WHERE t.owner_id = target.app_user_id AND a.storage_key IS NOT NULL
  ) THEN
    RAISE EXCEPTION 'account deletion requires verification of external object removal';
  END IF;

  DELETE FROM public.ai_threads WHERE owner_id = target.app_user_id;
  DELETE FROM public.ai_usage_daily WHERE owner_id = target.app_user_id;
  DELETE FROM public.idempotency_keys WHERE owner_id = target.app_user_id;
  DELETE FROM public.match_deletion_intents WHERE owner_id = target.app_user_id;
  DELETE FROM public.pages WHERE owner_id = target.app_user_id;
  DELETE FROM public.matches WHERE owner_id = target.app_user_id;
  DELETE FROM public.scheduled_matches WHERE owner_id = target.app_user_id;
  DELETE FROM public.teams WHERE owner_id = target.app_user_id;
  DELETE FROM public.competitions WHERE owner_id = target.app_user_id;
  DELETE FROM public.venues WHERE owner_id = target.app_user_id;
  DELETE FROM public.user_devices WHERE user_id = target.app_user_id;
  DELETE FROM public.workout_sessions WHERE owner_id = target.app_user_id;
  DELETE FROM public.workout_presets WHERE created_by = target.app_user_id;

  -- Preserve the first completion timestamp. Reapplying a recorded deletion
  -- to a restored target runs the same cleanup before reopening traffic.
  UPDATE public.account_deletion_requests SET completed_at = clock_timestamp()
  WHERE app_user_id = target.app_user_id AND completed_at IS NULL;
END;
$$;
