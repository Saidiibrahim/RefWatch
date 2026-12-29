import { Hono } from "hono";
import type { Env, Variables } from "../types";
import { PayloadTooLargeError, readBoundedJson as readJson } from "../utils/boundedJson";
import {
  buildOpenAIRequest,
  matchSheetClientRequest,
  MAX_MATCH_SHEET_REQUEST_BYTES,
  parseOpenAIResult,
} from "./matchSheetContract";

const MAX_MATCH_SHEET_RESULT_BYTES = 2 * 1024 * 1024;

export const matchSheetParseRoutes = new Hono<{ Bindings: Env; Variables: Variables }>();

matchSheetParseRoutes.post("/parse", async (c) => {
  let body: unknown;
  try {
    body = await readBoundedJson(c.req.raw);
  } catch (error) {
    if (error instanceof PayloadTooLargeError) {
      return c.json({ error: "invalid_request", message: "Match-sheet request exceeds 25 MiB" }, 413);
    }
    body = null;
  }
  const parsed = matchSheetClientRequest.safeParse(body);
  if (!parsed.success) return c.json({ error: "validation_error", details: parsed.error.flatten() }, 422);
  if (!c.env.openAIAPIKey) return c.json({ error: "match_sheet_unavailable" }, 503);
  let upstream: Response;
  try {
    upstream = await c.env.fetch("https://api.openai.com/v1/responses", {
      method: "POST",
      headers: {
        Authorization: `Bearer ${c.env.openAIAPIKey}`,
        "Content-Type": "application/json",
        Accept: "application/json",
      },
      body: JSON.stringify(buildOpenAIRequest(parsed.data)),
      redirect: "error",
      signal: c.req.raw.signal,
    });
  } catch {
    return c.json({ error: "upstream_error", message: "OpenAI request failed" }, 502);
  }
  const requestId = upstream.headers.get("x-request-id");
  if (!upstream.ok) {
    await upstream.body?.cancel().catch(() => undefined);
    return c.json({ error: "upstream_error", message: "OpenAI request failed", upstreamStatus: upstream.status, requestId }, 502);
  }
  try {
    const result = parseOpenAIResult(await readJson(upstream, MAX_MATCH_SHEET_RESULT_BYTES), parsed.data.expected_team_name);
    const headers = new Headers({ "Content-Type": "application/json", "Cache-Control": "no-store" });
    if (requestId) headers.set("x-request-id", requestId);
    return new Response(JSON.stringify(result), { status: 200, headers });
  } catch {
    return c.json({ error: "invalid_model_output", message: "Invalid structured result", requestId }, 422);
  }
});

export function readBoundedJson(request: Request, limit = MAX_MATCH_SHEET_REQUEST_BYTES): Promise<unknown> {
  return readJson(request, limit);
}
