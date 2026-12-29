export class PayloadTooLargeError extends Error {}

// Preserve each route's validation response for malformed JSON. Handle size
// errors centrally, including streamed bodies without a Content-Length.
export async function readSyncJson(request: Request): Promise<unknown> {
  try {
    return await readBoundedJson(request, 2 * 1024 * 1024);
  } catch (error) {
    if (error instanceof PayloadTooLargeError) throw error;
    return null;
  }
}

export async function readBoundedJson(source: Request | Response, limit: number): Promise<unknown> {
  const bytes = await readBoundedBody(source, limit);
  return bytes ? JSON.parse(new TextDecoder("utf-8", { fatal: true }).decode(bytes)) : null;
}

export async function readBoundedBody(source: Request | Response, limit: number): Promise<Uint8Array<ArrayBuffer> | null> {
  if (!source.body) return null;
  // Content-Length allows early rejection. Count actual bytes below even when the header is missing or inaccurate.
  const declaredLength = Number(source.headers.get("content-length"));
  if (declaredLength > limit) {
    await source.body.cancel().catch(() => undefined);
    throw new PayloadTooLargeError();
  }

  const reader = source.body.getReader();
  const chunks: Uint8Array[] = [];
  let totalBytes = 0;
  try {
    while (true) {
      const { done, value } = await reader.read();
      if (done) break;
      totalBytes += value.byteLength;
      if (totalBytes > limit) {
        await reader.cancel().catch(() => undefined);
        throw new PayloadTooLargeError();
      }
      chunks.push(value);
    }
  } finally {
    reader.releaseLock();
  }
  const bytes = new Uint8Array(totalBytes);
  let offset = 0;
  for (const chunk of chunks) {
    bytes.set(chunk, offset);
    offset += chunk.byteLength;
  }
  return bytes;
}
