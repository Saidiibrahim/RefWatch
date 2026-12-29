CREATE TABLE "workos_activation" (
	"singleton" boolean PRIMARY KEY DEFAULT true NOT NULL,
	"client_id" text NOT NULL,
	"issuer" text NOT NULL,
	"environment" text NOT NULL,
	"activated_at" timestamp with time zone DEFAULT now() NOT NULL,
	CONSTRAINT "workos_activation_client_id_unique" UNIQUE("client_id"),
	CONSTRAINT "workos_activation_singleton" CHECK ("workos_activation"."singleton" is true),
	CONSTRAINT "workos_activation_environment" CHECK ("workos_activation"."environment" in ('local', 'staging', 'production')),
	CONSTRAINT "workos_activation_client" CHECK ("workos_activation"."client_id" ~ '^client_[a-zA-Z0-9]+$'),
	CONSTRAINT "workos_activation_issuer" CHECK ("workos_activation"."issuer" ~ '^https://api[.]workos[.]com/user_management/client_[a-zA-Z0-9]+$')
);
--> statement-breakpoint
CREATE TABLE "workos_events" (
	"client_id" text NOT NULL,
	"event_id" text NOT NULL,
	"subject" text NOT NULL,
	"kind" text NOT NULL,
	"payload_hash" text NOT NULL,
	"processed_at" timestamp with time zone DEFAULT now() NOT NULL,
	CONSTRAINT "workos_events_client_id_event_id_pk" PRIMARY KEY("client_id","event_id"),
	CONSTRAINT "workos_events_kind" CHECK ("workos_events"."kind" in ('user.created', 'user.updated', 'user.deleted')),
	CONSTRAINT "workos_events_hash" CHECK ("workos_events"."payload_hash" ~ '^[0-9a-f]{64}$')
);
--> statement-breakpoint
ALTER TABLE "app_users" ALTER COLUMN "clerk_user_id" DROP NOT NULL;--> statement-breakpoint
ALTER TABLE "app_users" ADD COLUMN "workos_client_id" text;--> statement-breakpoint
ALTER TABLE "app_users" ADD COLUMN "workos_user_id" text;--> statement-breakpoint
ALTER TABLE "app_users" ADD COLUMN "workos_profile_updated_at" timestamp with time zone;--> statement-breakpoint
ALTER TABLE "app_users" ADD COLUMN "access_revoked_at" timestamp with time zone;--> statement-breakpoint
ALTER TABLE "workos_events" ADD CONSTRAINT "workos_events_client_id_workos_activation_client_id_fk" FOREIGN KEY ("client_id") REFERENCES "public"."workos_activation"("client_id") ON DELETE no action ON UPDATE no action;--> statement-breakpoint
CREATE INDEX "workos_events_deletion_idx" ON "workos_events" USING btree ("client_id","subject") WHERE "workos_events"."kind" = 'user.deleted';--> statement-breakpoint
ALTER TABLE "app_users" ADD CONSTRAINT "app_users_workos_client_id_workos_activation_client_id_fk" FOREIGN KEY ("workos_client_id") REFERENCES "public"."workos_activation"("client_id") ON DELETE no action ON UPDATE no action;--> statement-breakpoint
CREATE UNIQUE INDEX "app_users_workos_subject_uq" ON "app_users" USING btree ("workos_client_id","workos_user_id");--> statement-breakpoint
ALTER TABLE "app_users" ADD CONSTRAINT "app_users_exactly_one_provider" CHECK ((
    "app_users"."clerk_user_id" is not null and "app_users"."workos_client_id" is null and "app_users"."workos_user_id" is null
  ) or (
    "app_users"."clerk_user_id" is null and "app_users"."workos_client_id" is not null
    and "app_users"."workos_user_id" is not null and "app_users"."workos_user_id" ~ '^user_[a-zA-Z0-9]+$'
  ));
--> statement-breakpoint
-- An operator activates a single application on an empty target, after the
-- capture seal has been installed. Migration alone never activates WorkOS.
CREATE FUNCTION refwatch_guard_workos_activation() RETURNS trigger
LANGUAGE plpgsql SET search_path = pg_catalog, public AS $$
BEGIN
  IF TG_OP <> 'INSERT' THEN
    RAISE EXCEPTION 'WorkOS activation is immutable';
  END IF;
  IF current_setting('transaction_isolation') <> 'read committed' THEN
    RAISE EXCEPTION 'activation requires read committed isolation';
  END IF;
  LOCK TABLE public.app_users, public.identity_reconciliation_legacy_mappings,
    public.clerk_user_deletion_tombstones, public.clerk_webhook_delivery_receipts
    IN SHARE ROW EXCLUSIVE MODE NOWAIT;
  IF EXISTS (SELECT FROM public.app_users)
    OR EXISTS (SELECT FROM public.identity_reconciliation_legacy_mappings)
    OR EXISTS (SELECT FROM public.clerk_user_deletion_tombstones)
    OR EXISTS (SELECT FROM public.clerk_webhook_delivery_receipts)
    OR EXISTS (SELECT FROM public.identity_reconciliation_receipts WHERE legacy_mapping_count <> 0)
  THEN
    RAISE EXCEPTION 'WorkOS activation requires a greenfield identity registry';
  END IF;
  IF NOT EXISTS (
    SELECT FROM pg_constraint
    WHERE conrelid = 'public.mutation_ledger_epochs'::regclass
      AND conname = 'mutation_ledger_epochs_capture_retired_check'
      AND contype = 'c' AND convalidated
  ) THEN
    RAISE EXCEPTION 'WorkOS activation requires the capture seal';
  END IF;
  IF NEW.environment <> 'local' AND NOT EXISTS (
    SELECT FROM public.runtime_database_markers WHERE environment = NEW.environment
  ) THEN
    RAISE EXCEPTION 'WorkOS environment does not match the database marker';
  END IF;
  RETURN NEW;
END;
$$;
--> statement-breakpoint
CREATE TRIGGER workos_guard_activation BEFORE INSERT OR UPDATE OR DELETE ON workos_activation
FOR EACH ROW EXECUTE FUNCTION refwatch_guard_workos_activation();
--> statement-breakpoint
CREATE FUNCTION refwatch_protect_workos_event() RETURNS trigger
LANGUAGE plpgsql AS $$
BEGIN
  RAISE EXCEPTION 'WorkOS event receipts are immutable';
END;
$$;
--> statement-breakpoint
CREATE TRIGGER workos_event_immutable BEFORE UPDATE OR DELETE ON workos_events
FOR EACH ROW EXECUTE FUNCTION refwatch_protect_workos_event();
--> statement-breakpoint
-- Leave 0016's receipt and bootstrap checks in place. The two providers
-- cannot claim the same row, even if the email address or user IDs match.
CREATE FUNCTION refwatch_guard_app_identity() RETURNS trigger
LANGUAGE plpgsql SET search_path = pg_catalog, public AS $$
BEGIN
  IF TG_OP = 'DELETE' THEN
    IF OLD.workos_user_id IS NOT NULL THEN
      RAISE EXCEPTION 'WorkOS accounts must be tombstoned';
    END IF;
    RETURN OLD;
  END IF;
  IF TG_OP = 'UPDATE' THEN
    IF (NEW.id, NEW.clerk_user_id, NEW.workos_client_id, NEW.workos_user_id)
      IS DISTINCT FROM (OLD.id, OLD.clerk_user_id, OLD.workos_client_id, OLD.workos_user_id)
    THEN
      RAISE EXCEPTION 'app identity is immutable';
    END IF;
    IF OLD.workos_user_id IS NOT NULL AND OLD.deleted_at IS NOT NULL THEN
      RAISE EXCEPTION 'deleted WorkOS account is immutable';
    END IF;
    -- Scrub even historical profile fields before making a tombstone
    -- immutable. The Worker never needs write access to legacy metadata.
    IF OLD.workos_user_id IS NOT NULL AND NEW.deleted_at IS NOT NULL THEN
      NEW.email := NULL;
      NEW.display_name := NULL;
      NEW.avatar_url := NULL;
      NEW.email_verified := NULL;
      NEW.email_confirmed_at := NULL;
      NEW.workos_profile_updated_at := NULL;
      NEW.clerk_profile_updated_at := NULL;
      NEW.last_sign_in_at := NULL;
      NEW.raw_app_metadata := NULL;
      NEW.raw_user_metadata := NULL;
      NEW.primary_provider := NULL;
      NEW.provider_list := '{}'::text[];
      NEW.is_sso_user := false;
      NEW.is_anonymous := false;
    END IF;
    RETURN NEW;
  END IF;
  IF current_setting('transaction_isolation') <> 'read committed' THEN
    RAISE EXCEPTION 'identity admission requires read committed isolation';
  END IF;
  IF NEW.workos_user_id IS NULL THEN
    IF EXISTS (SELECT FROM public.workos_activation) THEN
      RAISE EXCEPTION 'historical identity admission is closed';
    END IF;
    RETURN NEW;
  END IF;
  IF NEW.deleted_at IS NOT NULL THEN
    RAISE EXCEPTION 'cannot admit a deleted WorkOS account';
  END IF;
  PERFORM pg_advisory_xact_lock(hashtextextended(
    'workos:' || NEW.workos_client_id || ':' || NEW.workos_user_id, 0));
  IF EXISTS (
    SELECT FROM public.workos_events WHERE client_id = NEW.workos_client_id
      AND subject = NEW.workos_user_id AND kind = 'user.deleted'
  ) THEN
    RAISE EXCEPTION 'previously deleted WorkOS subject cannot be admitted';
  END IF;
  RETURN NEW;
END;
$$;
--> statement-breakpoint
CREATE TRIGGER app_users_identity_guard BEFORE INSERT OR UPDATE OR DELETE ON app_users
FOR EACH ROW EXECUTE FUNCTION refwatch_guard_app_identity();
