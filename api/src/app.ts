import { Hono } from "hono";
import { workosAuth } from "./middleware/auth";
import { lifecycleGate, writeGate } from "./middleware/writeGate";
import { AccountClosedError } from "./routes/accountWrite";
import { assistantRoutes } from "./routes/assistant";
import { libraryRoutes } from "./routes/library";
import { matchAssessmentRoutes } from "./routes/matchAssessments";
import { matchRoutes } from "./routes/matches";
import { matchSheetParseRoutes } from "./routes/matchSheetParse";
import { meRoutes } from "./routes/me";
import { referenceCatalogRoutes } from "./routes/referenceCatalog";
import { scheduledMatchRoutes } from "./routes/scheduledMatches";
import { verifyIdentityTarget } from "./services/workosIdentity";
import { TargetUnavailableError } from "./runtime/contracts";
import { PayloadTooLargeError } from "./utils/boundedJson";
import type { Env, Variables } from "./types";
import { workosWebhookRoutes } from "./webhooks/workos";

export function createApp() {
  const app = new Hono<{ Bindings: Env; Variables: Variables }>();

  app.use("*", async (c, next) => {
    c.header("Cache-Control", "no-store");
    await next();
  });
  app.get("/health", (c) => c.json({
    status: "ok",
    environment: c.env.environment,
    worker_version_id: c.env.releaseId,
  }));
  app.get("/health/ready", async (c) => {
    try {
      await c.env.withDb((db) => verifyIdentityTarget(db, c.env));
      const serving = c.env.lifecycleEnabled && Boolean(c.env.workosWebhookSecret?.trim());
      return c.json({
        status: serving ? "ready" : "not_ready",
        access_mode: !serving ? "closed" : c.env.writesEnabled ? "read_write" : "read_only",
        database: "reachable",
        database_identity: c.env.environment === "local" ? "not_required" : "verified",
        worker_version_id: c.env.releaseId,
      }, serving ? 200 : 503);
    } catch {
      console.warn("Database readiness check failed");
      return c.json({
        status: "not_ready",
        access_mode: "closed",
        database: "unavailable",
        worker_version_id: c.env.releaseId,
      }, 503);
    }
  });
  app.use("/webhooks/*", lifecycleGate());
  app.route("/webhooks/workos", workosWebhookRoutes);
  app.use("/api/*", writeGate());
  app.use("/api/*", workosAuth());
  app.route("/api/me", meRoutes);
  app.route("/api/matches", matchRoutes);
  app.route("/api/scheduled-matches", scheduledMatchRoutes);
  app.route("/api/match-assessments", matchAssessmentRoutes);
  app.route("/api/reference-catalog", referenceCatalogRoutes);
  app.route("/api", libraryRoutes);
  app.route("/api/assistant", assistantRoutes);
  app.route("/api/match-sheet", matchSheetParseRoutes);

  app.notFound((c) => c.json({ error: "not_found" }, 404));
  app.onError((error, c) => {
    if (error instanceof PayloadTooLargeError) return c.json({ error: "payload_too_large" }, 413);
    if (error instanceof AccountClosedError) {
      return error.requestedAt
        ? c.json({ error: "account_deletion_pending", requestedAt: error.requestedAt.toISOString() }, 403)
        : c.json({ error: "account_disabled" }, 403);
    }
    if (error instanceof TargetUnavailableError) {
      c.header("Retry-After", "300");
      return c.json({ error: "service_unavailable" }, 503);
    }
    console.error("Unhandled API error", { releaseId: c.env.releaseId });
    return c.json({ error: "internal_error" }, 500);
  });

  return app;
}
