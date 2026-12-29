# OpenAI Responses API Integration

The iPhone sends assistant and match-sheet requests through its active RefWatch account to Hono on Workers. The API checks the WorkOS session and admission before calling OpenAI. The OpenAI key stays on the Worker.

| Flow | RefWatch route | Upstream response |
| --- | --- | --- |
| Assistant | `POST /api/assistant/responses` | SSE, default `gpt-5.4-mini`, with `stream: true` and `store: false`. |
| Match-sheet import | `POST /api/match-sheet/parse` | One strict JSON response, with `stream: false` and `store: false`. |

Both routes use `POST https://api.openai.com/v1/responses`. The iPhone assistant uses `AssistantProviding` and `BackendAssistantAPI`. Match-sheet import can send multiple screenshot images and gets `parsedSheet`, `warnings`, `extractedTeamName`, and `terminalStatus`. Preserve visible shirt numbers and order when legible and flag ambiguous or unreadable entries. Keep the parsed result transient until the referee saves the draft.

[iPhone assistant spec](../product-specs/assistant.md) · [Match-sheet spec](../product-specs/scheduled-match-sheets.md) · [Backend proxy](../../api/README.md)

## Request Construction

The Worker route forwards multimodal turns using the Responses `input` array. Local Photos attachments are normalized to JPEG and encoded as a base64 data URL before the request is sent upstream.

```jsonc
{
  "model": "gpt-5.4-mini",
  "stream": true,
  "store": false,
  "instructions": "You are RefWatch's helpful football referee assistant on iOS.",
  "input": [
    {
      "role": "user",
      "content": [
        { "type": "input_text", "text": "How do I signal offside?" },
        { "type": "input_image", "image_url": "data:image/jpeg;base64,..." }
      ]
    }
  ]
}
```

Implementation notes:

- The `input` array is built from the current assistant history plus the in-flight user turn.
- Empty text is allowed when an image is attached; empty text with no image remains invalid.
- RefWatch sends the current turn and conversation context with each request.

## Streaming Events

The current Responses parser should handle the following events:

| Event | Action |
|-------|--------|
| `response.output_text.delta` | Append incremental text to the active assistant message |
| `response.completed` | Terminate the stream cleanly and capture usage when available |
| `response.incomplete` | Terminate the stream and surface that the upstream answer stopped early |
| `response.failed` | Terminate the stream and surface the upstream failure |
| `error` | Terminate the stream and surface the transport failure |

The parser skips unhandled lifecycle events and closes on a known terminal event. The Worker releases its database connection before streaming and cancels the upstream response on disconnect.

## Diagnostics

Capture the status, stage, and upstream request ID where available. Keep bearer tokens, image contents, prompts, and raw provider error bodies out of logs and screenshots. A 401 calls for sign-in again. A 403 may indicate missing admission, revocation, or pending account deletion. A 503 can mean a closed write gate, unavailable identity or database services, or missing server-side AI configuration. [Release and staging checks](refwatch-release.md)

## Testing

Unit coverage should live in `RefWatchiOSTests/OpenAIAssistantServiceTests.swift` and related view-model tests:

- Payload generation trims whitespace and preserves roles.
- Multimodal encoding covers text-only, text-plus-image, and image-only turns.
- SSE parser tests validate delta accumulation, completion, failure, and unknown-event handling.

When running `xcodebuild test`, use an available iOS simulator runtime for the RefWatchiOS scheme. The exact simulator name may differ across machines.

Across both local hosts, tests inject AI responses to check the first SSE chunk, cancellation, request limits, safe error responses, and the match-sheet contract. An authenticated live image request is a separate pilot check. [Testing strategy](testing/strategy.md)
