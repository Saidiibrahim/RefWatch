CREATE TABLE "match_deletion_intents" (
	"owner_id" uuid NOT NULL,
	"match_id" uuid NOT NULL,
	"deleted_at" timestamp with time zone DEFAULT now() NOT NULL,
	CONSTRAINT "match_deletion_intents_owner_id_match_id_pk" PRIMARY KEY("owner_id","match_id")
);
--> statement-breakpoint
ALTER TABLE "match_deletion_intents" ADD CONSTRAINT "match_deletion_intents_owner_id_app_users_id_fk" FOREIGN KEY ("owner_id") REFERENCES "public"."app_users"("id") ON DELETE cascade ON UPDATE no action;