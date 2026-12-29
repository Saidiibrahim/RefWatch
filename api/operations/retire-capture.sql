-- Apply separately after the successor and fallback have passed acceptance,
-- ledger producers and consumers are stopped, and retained history is reviewed.
-- Keep this out of the automatic migration chain.
BEGIN;

DO $$
DECLARE
  capture_tables CONSTANT text[] := ARRAY[
    'ai_attachments', 'ai_messages', 'ai_threads', 'ai_usage_daily', 'app_users',
    'clerk_user_deletion_tombstones', 'clerk_webhook_delivery_receipts', 'competitions',
    'match_assessments', 'match_events', 'match_metrics', 'match_periods', 'matches',
    'pages', 'scheduled_matches', 'team_members', 'team_officials', 'team_tags',
    'teams', 'user_devices', 'venues', 'workout_presets', 'workout_sessions'
  ];
  capture_table text;
BEGIN
  IF NOT pg_try_advisory_xact_lock(593105010451970337::bigint) THEN
    RAISE EXCEPTION 'mutation ledger is busy; retry after writers have stopped'
      USING ERRCODE = '55P03';
  END IF;

  LOCK TABLE public.mutation_ledger_epochs, public.mutation_outbox_events, public.mutation_outbox_deliveries
    IN SHARE MODE NOWAIT;

  IF NOT EXISTS (
    SELECT 1 FROM pg_constraint
    WHERE conrelid = 'public.mutation_ledger_epochs'::regclass
      AND conname = 'mutation_ledger_epochs_capture_retired_check'
      AND contype = 'c'
      AND convalidated
  ) OR EXISTS (
    SELECT 1 FROM public.mutation_ledger_epochs
    WHERE status IN ('preparing', 'open') OR capture_enforced
  ) THEN
    RAISE EXCEPTION 'mutation ledger capture must be sealed before removing its triggers'
      USING ERRCODE = '55000';
  END IF;

  IF EXISTS (
    SELECT 1 FROM public.mutation_outbox_events event
    LEFT JOIN public.mutation_outbox_deliveries delivery ON delivery.event_id = event.event_id
    WHERE delivery.state IS DISTINCT FROM 'delivered'
  ) THEN
    RAISE EXCEPTION 'mutation ledger has outstanding deliveries'
      USING ERRCODE = '55000';
  END IF;

  FOREACH capture_table IN ARRAY capture_tables LOOP
    -- A writer that holds a table lock while waiting for the ledger lock
    -- causes this operation to fail promptly instead of creating a deadlock.
    EXECUTE format('LOCK TABLE public.%I IN ACCESS EXCLUSIVE MODE NOWAIT', capture_table);
    IF NOT EXISTS (
      SELECT 1 FROM pg_trigger
      WHERE tgrelid = format('public.%I', capture_table)::regclass
        AND tgname = capture_table || '_mutation_capture'
        AND tgfoid = 'public.refwatch_capture_mutation()'::regprocedure
        AND NOT tgisinternal
    ) THEN
      RAISE EXCEPTION 'unexpected capture trigger on public.%', capture_table
        USING ERRCODE = '55000';
    END IF;

    EXECUTE format('DROP TRIGGER %I ON public.%I RESTRICT',
      capture_table || '_mutation_capture', capture_table);
  END LOOP;
END;
$$;

-- Any extra dependency rolls back the whole contraction.
DROP FUNCTION public.refwatch_capture_mutation() RESTRICT;

COMMIT;
