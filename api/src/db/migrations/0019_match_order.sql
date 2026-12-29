ALTER TABLE "match_events" ADD COLUMN "sequence" integer;--> statement-breakpoint
ALTER TABLE "match_events" ADD CONSTRAINT "match_events_sequence_check" CHECK ("sequence" >= 0);--> statement-breakpoint
CREATE UNIQUE INDEX "match_events_match_sequence_uq" ON "match_events" USING btree ("match_id", "sequence");
