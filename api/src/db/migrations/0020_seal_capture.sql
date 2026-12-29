DO $$
BEGIN
  -- Use the same transaction lock as epoch activation and capture.
  IF NOT pg_try_advisory_xact_lock(593105010451970337::bigint) THEN
    RAISE EXCEPTION 'mutation ledger is busy; retry after writers have stopped'
      USING ERRCODE = '55P03';
  END IF;

  LOCK TABLE public.mutation_ledger_epochs IN ACCESS EXCLUSIVE MODE NOWAIT;

  IF EXISTS (
    SELECT 1 FROM public.mutation_ledger_epochs
    WHERE status IN ('preparing', 'open') OR capture_enforced
  ) THEN
    RAISE EXCEPTION 'cannot retire capture with a preparing, open or enforced mutation ledger epoch'
      USING ERRCODE = '55000';
  END IF;

  -- The validated constraint also guards direct writes, independent of the
  -- application and of whether a session runs normal row triggers.
  ALTER TABLE public.mutation_ledger_epochs
    ADD CONSTRAINT mutation_ledger_epochs_capture_retired_check
    CHECK (status NOT IN ('preparing', 'open') AND capture_enforced IS FALSE);
END;
$$;
