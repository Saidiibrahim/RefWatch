import { describe, expect, it, vi } from "vitest";
import { assistantRoutes } from "../src/routes/assistant";
import { snakeCaseJSON } from "../src/utils/json";
import { testRuntime } from "./helpers/runtime";

describe("JSON response casing", () => {
  it("snake-cases database columns without rewriting JSONB domain keys", () => {
    const value = snakeCaseJSON({
      updatedAt: new Date("2026-07-14T00:00:00.000Z"),
      finalScore: { homeYellowCards: 2, nestedValue: { playerDisplayName: "A" } },
      payload: { eventType: "yellowCard", playerName: "A" },
      wrapper: { createdAt: new Date("2026-07-14T00:00:00.000Z") },
    });
    expect(value).toEqual({
      updated_at: "2026-07-14T00:00:00.000Z",
      final_score: { homeYellowCards: 2, nestedValue: { playerDisplayName: "A" } },
      payload: { eventType: "yellowCard", playerName: "A" },
      wrapper: { created_at: "2026-07-14T00:00:00.000Z" },
    });
  });
});

describe("assistant proxy constraints", () => {
  it("rejects unapproved models before calling OpenAI", async () => {
    const fetchMock = vi.fn();
    const response = await assistantRoutes.request("/responses", {
      method: "POST", headers: { "Content-Type": "application/json" }, body: JSON.stringify({ model: "arbitrary-model", messages: [{ role: "user", content: "hello" }] }),
    }, testRuntime({ openAIAPIKey: "test-openai", fetch: fetchMock }));
    expect(response.status).toBe(422);
    expect(fetchMock).not.toHaveBeenCalled();
  });

  it("whitelists the upstream payload and forces safe streaming options", async () => {
    let upstreamBody = ""; let authorization = "";
    const fetchMock: typeof fetch = vi.fn(async (_url, init) => {
      upstreamBody = String(init?.body); authorization = new Headers(init?.headers).get("Authorization") ?? "";
      return new Response("data: done\n\n", { status: 200, headers: { "Content-Type": "text/event-stream", "x-request-id": "req_1" } });
    });
    const response = await assistantRoutes.request("/responses", {
      method: "POST", headers: { "Content-Type": "application/json" }, body: JSON.stringify({ model: "gpt-5.4-mini", messages: [{ role: "user", content: "hello" }] }),
    }, testRuntime({ openAIAPIKey: "test-openai", fetch: fetchMock }));
    expect(response.status).toBe(200);
    expect(authorization).toBe("Bearer test-openai");
    expect(JSON.parse(upstreamBody)).toMatchObject({ model: "gpt-5.4-mini", stream: true, store: false });
    expect(response.headers.get("Cache-Control")).toBe("no-store");
    expect(response.headers.get("Content-Type")).toContain("text/event-stream");
  });

  it("accepts and normalizes the active Swift structured payload", async () => {
    let upstreamBody: Record<string, unknown> = {};
    const fetchMock: typeof fetch = vi.fn(async (_url, init) => {
      upstreamBody = JSON.parse(String(init?.body)) as Record<string, unknown>;
      return new Response("data: done\n\n", {
        status: 200,
        headers: { "Content-Type": "text/event-stream" },
      });
    });
    const messages = [{
      role: "user",
      content: [
        { type: "input_text", text: "Review this decision" },
        { type: "input_image", image_url: "data:image/jpeg;base64,ZmFrZQ==", detail: "high" },
      ],
    }, {
      role: "assistant",
      content: [{ type: "output_text", text: "Previous response" }],
    }];

    const response = await assistantRoutes.request("/responses", {
      method: "POST",
      headers: { "Content-Type": "application/json" },
      body: JSON.stringify({
        model: "gpt-5.4-mini",
        instructions: "Be concise.",
        messages,
        stream: false,
        store: true,
      }),
    }, testRuntime({ openAIAPIKey: "test-openai", fetch: fetchMock }));

    expect(response.status).toBe(200);
    expect(upstreamBody).toEqual({
      model: "gpt-5.4-mini",
      instructions: "Be concise.",
      input: messages,
      stream: true,
      store: false,
    });
    expect(upstreamBody).not.toHaveProperty("messages");
    expect(response.headers.get("Cache-Control")).toBe("no-store");
  });

  it("bounds oversized input and cancels its body before the upstream request", async () => {
    const cancel = vi.fn();
    const fetchMock = vi.fn();
    const source = new ReadableStream<Uint8Array>({
      start(controller) { controller.enqueue(new Uint8Array(1_000_001)); },
      cancel,
    });
    const request = new Request("http://localhost/responses", {
      method: "POST",
      headers: { "Content-Type": "application/json" },
      body: source,
      duplex: "half",
    } as RequestInit);

    const response = await assistantRoutes.fetch(
      request,
      testRuntime({ openAIAPIKey: "test-openai", fetch: fetchMock }),
    );

    expect(response.status).toBe(422);
    await expect(response.json()).resolves.toMatchObject({ error: "payload_too_large" });
    expect(cancel).toHaveBeenCalledOnce();
    expect(fetchMock).not.toHaveBeenCalled();
  });
});
