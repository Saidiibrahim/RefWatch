import { spawn } from "node:child_process";
import { randomBytes } from "node:crypto";
import { once } from "node:events";
import { readFile } from "node:fs/promises";
import { Client } from "pg";
import { grants, role } from "./fixtures/workos.ts";
import { startWorkerHost, workerDatabaseTarget as target } from "./hosts/worker.ts";
import { localDatabaseURL } from "./localDatabase.ts";
import { pilotSettings, publicKeysOnly } from "./pilotSettings.ts";

const ios = process.argv[2] === "--ios";
const stop = new AbortController();
let phase = "reading the sandbox settings";
for (const signal of ["SIGINT", "SIGTERM", "SIGHUP"]) process.once(signal, () => stop.abort());

async function run(program: string, args: string[], extraEnv = {}, signal: AbortSignal | undefined = stop.signal) {
  const child = spawn(program, args, { signal, stdio: "ignore", env: { ...process.env, ...extraEnv } });
  const [code] = await once(child, "close");
  if (code !== 0) throw new Error("Local pilot command failed");
}

async function installPhone(id: string) {
  const dir = "../.derivedData-pilot";
  console.log("Building the isolated Debug app for the pilot simulator…");
  await run("xcrun", ["simctl", "bootstatus", id, "-b"]);
  await run("xcodebuild", [
    "-quiet", "-project", "../RefWatch.xcodeproj", "-scheme", "RefWatchiOS", "-configuration", "Debug",
    "-destination", "platform=iOS Simulator,id=" + id, "-derivedDataPath", dir, "-jobs", "5",
    "CODE_SIGNING_ALLOWED=YES", "CODE_SIGN_IDENTITY=-", "BUNDLE_ID_PREFIX=ai.ibby.refwatchpilot",
    "BACKEND_STAGING_API_BASE_URL=", "WORKOS_STAGING_CLIENT_ID=", "BACKEND_API_BASE_URL=", "WORKOS_CLIENT_ID=", "build",
  ]);
  await run("xcrun", ["simctl", "install", id, dir + "/Build/Products/Debug-iphonesimulator/RefWatchiOS.app"]);
}

async function main() {
  const settings = pilotSettings.parse(JSON.parse(await readFile(".pilot.local.json", "utf8")));
  const { client, issuer, subject, simulatorId } = settings;
  if (process.argv.length !== (ios ? 3 : 2) || (ios && !simulatorId)) throw new Error("Invalid pilot arguments");
  const password = process.env.PGPASSWORD;
  phase = "connecting to disposable PostgreSQL";
  delete process.env.PGPASSWORD;
  if (!password || !/^[0-9a-f]{64}$/.test(password)) throw new Error("Missing disposable database");
  const database = new URL(localDatabaseURL);
  database.password = password;
  const db = new Client({ connectionString: database.href, connectionTimeoutMillis: 5000 });
  const runtimePassword = randomBytes(32).toString("hex");
  try {
    await db.connect();
    phase = "provisioning the local runtime role";
    await db.query(`create role ${role} login password '${runtimePassword}'`);
    await db.query(grants);
    phase = "admitting the test identity";
    await db.query("insert into runtime_database_markers (marker, branch_id, environment) values ($1,$2,$3)",
      [target.marker, target.branchId, target.environment]);
    const params = [target.marker, target.branchId, target.environment, client, issuer];
    const activate = await readFile(new URL("../operations/activate-workos.sql", import.meta.url), "utf8");
    const admit = await readFile(new URL("../operations/admit-subject.sql", import.meta.url), "utf8");
    if ((await db.query(activate, params)).rowCount !== 1 ||
        (await db.query(admit, [...params, subject])).rowCount !== 1) {
      throw new Error("Local sandbox identity does not match the target");
    }
  } finally {
    await db.end();
  }

  phase = "bundling and starting the local Worker";
  const worker = await startWorkerHost({
    databaseURL: localDatabaseURL, runtimePassword, workosClientId: client, workosIssuer: issuer,
    // No provider endpoint points to this disposable database. Real lifecycle delivery is a separate test.
    lifecycleEnabled: true, workosWebhookSecret: randomBytes(32).toString("hex"),
    writesEnabled: true, intercepts: publicKeysOnly(client),
  });
  let launchAttempted = false;
  try {
    phase = "checking Worker readiness";
    const ready = await fetch(worker.url + "/health/ready", { redirect: "error", signal: AbortSignal.timeout(8000) });
    if (!ready.ok || (await ready.json() as { access_mode: string }).access_mode !== "read_write") {
      throw new Error("Local pilot failed its target check");
    }
    if (ios && simulatorId) {
      phase = "building and launching the iPhone simulator";
      stop.signal.throwIfAborted();
      await installPhone(simulatorId);
      stop.signal.throwIfAborted();
      launchAttempted = true;
      // Only this process gets the URL. A later launch must never reuse the port.
      await run("xcrun", ["simctl", "launch", "--terminate-running-process", simulatorId, "ai.ibby.refwatchpilot.RefWatch"], {
        SIMCTL_CHILD_BACKEND_STAGING_API_BASE_URL: worker.url, SIMCTL_CHILD_WORKOS_STAGING_CLIENT_ID: client,
      });
    }
    console.log("Pilot ready at " + worker.url + " (one sandbox account, disposable data, no live webhooks or AI).");
    console.log("Press Ctrl+C to stop and discard the local database.");
    if (!stop.signal.aborted) await once(stop.signal, "abort");
  } finally {
    if (launchAttempted && simulatorId) {
      await run("xcrun", ["simctl", "terminate", simulatorId, "ai.ibby.refwatchpilot.RefWatch"], {}, AbortSignal.timeout(5000))
        .catch(() => console.warn("Close the pilot simulator app if it is still open."));
    }
    await worker.close();
  }
}

main().catch((error: unknown) => {
  if (!stop.signal.aborted) {
    const code = (error as { code?: unknown })?.code;
    const reason = typeof code === "string" && /^[0-9A-Z_]{4,24}$/.test(code) ? " (" + code + ")" : "";
    console.error("Pilot setup failed while " + phase + reason + ". See api/README.md.");
    process.exitCode = 1;
  }
});
