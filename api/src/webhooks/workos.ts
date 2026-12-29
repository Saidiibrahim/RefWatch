import { WorkOS } from "@workos-inc/node/worker";
import { Hono } from "hono";
import { applyIdentityEvent, identityConfig, workosEvent } from "../services/workosIdentity";
import type { Env } from "../types";
import { PayloadTooLargeError, readBoundedBody } from "../utils/boundedJson";

export const workosWebhookRoutes = new Hono<{ Bindings: Env }>();

workosWebhookRoutes.post("/", async (c) => {
  const secret = c.env.workosWebhookSecret;
  if (!secret) return c.json({ error: "webhook_not_configured" }, 503);
  const signature = c.req.header("WorkOS-Signature");
  if (!signature || !/^t=\d+,\s*v1=[0-9a-f]{64}$/.test(signature)) {
    return c.json({ error: "invalid_webhook_signature" }, 400);
  }
  const config = identityConfig(c.env);
  let bytes;
  try {
    bytes = await readBoundedBody(c.req.raw, 256 * 1024);
    if (!bytes) return c.json({ error: "invalid_webhook_payload" }, 422);
    const workos = new WorkOS({ clientId: config.clientId });
    await workos.webhooks.verifyHeader({ payload: bytes, sigHeader: signature, secret });
  } catch (error) {
    if (error instanceof PayloadTooLargeError) return c.json({ error: "payload_too_large" }, 413);
    return c.json({ error: "invalid_webhook_signature" }, 400);
  }

  let body: unknown;
  try {
    body = JSON.parse(new TextDecoder("utf-8", { fatal: true }).decode(bytes));
  } catch {
    return c.json({ error: "invalid_webhook_payload" }, 422);
  }
  const parsed = workosEvent.safeParse(body);
  if (!parsed.success) return c.json({ error: "invalid_webhook_payload" }, 422);
  const clientId = parsed.data.context?.client_id;
  if (clientId !== undefined && clientId !== config.clientId) {
    return c.json({ error: "unexpected_webhook_client" }, 403);
  }
  const digest = new Uint8Array(await crypto.subtle.digest("SHA-256", bytes));
  const hash = Array.from(digest, (byte) => byte.toString(16).padStart(2, "0")).join("");
  const result = await c.env.withDb((db) => applyIdentityEvent(db, config, parsed.data, hash));
  return result === "conflict"
    ? c.json({ error: "webhook_delivery_conflict" }, 409)
    : c.json({ received: true });
});
