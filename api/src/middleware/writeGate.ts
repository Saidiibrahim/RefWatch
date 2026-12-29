import { createMiddleware } from "hono/factory";
import type { Env, Variables } from "../types";

const readOnlyMethods = new Set(["GET", "HEAD", "OPTIONS"]);

export function writeGate() {
  return createMiddleware<{ Bindings: Env; Variables: Variables }>(async (c, next) => {
    if (c.env.writesEnabled !== true && !readOnlyMethods.has(c.req.method.toUpperCase())) {
      c.header("Retry-After", "300");
      return c.json({ error: "writes_temporarily_disabled" }, 503);
    }
    await next();
  });
}

export function lifecycleGate() {
  return createMiddleware<{ Bindings: Env; Variables: Variables }>(async (c, next) => {
    if (c.env.lifecycleEnabled !== true) {
      c.header("Retry-After", "300");
      return c.json({ error: "lifecycle_temporarily_disabled" }, 503);
    }
    await next();
  });
}
