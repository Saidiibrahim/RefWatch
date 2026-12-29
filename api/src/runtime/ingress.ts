/** Obsolete version-selection and acceptance headers may never select a successor release. */
export function rejectLegacyOverride(request: Request): Response | undefined {
  if (request.headers.has("Cloudflare-Workers-Version-Overrides") ||
      request.headers.has("X-RefWatch-Cutover-Token")) {
    return Response.json(
      { error: "cutover_version_override_forbidden" },
      { status: 403, headers: { "Cache-Control": "no-store" } },
    );
  }
}
