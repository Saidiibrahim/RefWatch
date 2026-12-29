# Assistant Feature Guide

## Overview
The Assistant tab is RefWatch's iOS-only multimodal assistant. Users can send text, attach one Photos-library image per turn, and receive streamed answers through the authenticated Cloudflare Workers/Hono API, which forwards to OpenAI's Responses API.

## Key Components
- `AssistantTabView`: SwiftUI entry point for chat, attachment picker, and send controls.
- `OpenAIAssistantService`: iOS transport adapter that streams assistant responses through the server proxy.
- `AssistantProviding`: protocol boundary used by the view model.
- `BackendAPIClient`: sends the WorkOS access token for the current verified RefWatch account.
- `ChatMessage`: multimodal message model that supports text plus one optional image attachment on user turns.

## Data Flow
1. User drafts a text prompt and optionally attaches one image from Photos.
2. The view model packages the current turn. The iPhone transport sends it to the Hono API with a WorkOS bearer token for the current account.
3. The API checks the WorkOS session and account admission. It defaults to `gpt-5.4-mini`, enforces the model allowlist and request bounds, and calls OpenAI’s Responses API with `store: false` and its server-side key.
4. The API releases its database connection before forwarding the stream. Text appears as SSE chunks arrive, and disconnecting cancels the upstream response.
5. The conversation remains on iPhone for the session. Changing accounts closes the active account transport. [Account access](account-access.md)

## Extension Points
- Add more prompt templates or quick actions in the view model.
- Add alternate attachment sources or more than one image only after product approval.
- Introduce persistence only if future product decisions require it.
- Keep the assistant and Photos attachment UI on iPhone.

## Testing
- Extend service tests for multimodal payload encoding, streaming event handling, and failure cases.
- Add view-model tests for attachment lifecycle and send enablement.
- Add UI tests for Photos picker attach/remove/send flows.
- Validate on iPhone 15 Pro Max with a real photo-library image before release.
