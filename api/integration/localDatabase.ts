// Only the disposable cluster created by scripts/run-local-route-matrix.sh.
// Never fall back to a developer's DATABASE_URL or a remote connection.
function isolatedDatabaseURL(): string {
  const url = process.env.REFWATCH_LOCAL_ROUTE_DATABASE_URL;
  const match = /^postgresql:\/\/postgres@127\.0\.0\.1:(\d{5})\/refwatch_local_routes\?sslmode=disable$/.exec(url ?? "");
  const port = Number(match?.[1]);
  if (process.env.REFWATCH_ALLOW_LOCAL_ROUTE_TESTS !== "1" || !url || !match || port < 49152 || port > 65535) {
    throw new Error("Use the disposable local PostgreSQL test runner");
  }
  return url;
}

export const localDatabaseURL = isolatedDatabaseURL();
