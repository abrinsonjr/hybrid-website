// Run: npm test   (node --experimental-test-module-mocks --test)
// The Worker is exercised end to end with stand-ins for PostgreSQL (pg), Workers KV,
// Turnstile and ntfy. No network access or Cloudflare account needed.

import { test, mock, beforeEach } from "node:test";
import assert from "node:assert/strict";

// ---- fake PostgreSQL --------------------------------------------------------
const db = { rows: new Map(), down: false, hang: false };
class FakeClient {
  async connect() {
    if (db.down) throw new Error("connect ECONNREFUSED");
    if (db.hang) await new Promise(() => {});
  }
  async query(sql, params) {
    assert.match(sql, /ON CONFLICT \(submission_id\) DO NOTHING/);
    if (!db.rows.has(params[0])) db.rows.set(params[0], params);
  }
  async end() {}
}
mock.module("pg", { namedExports: { Client: FakeClient } });
const { default: worker } = await import("../src/index.js");

// ---- fake KV, fetch (Turnstile + ntfy) --------------------------------------
const kv = new Map();
const OUTBOX = {
  put: async (k, v) => void kv.set(k, v),
  get: async (k) => kv.get(k) ?? null,
  delete: async (k) => void kv.delete(k),
  list: async ({ prefix }) => ({
    keys: [...kv.keys()].filter((k) => k.startsWith(prefix)).map((name) => ({ name })),
    list_complete: true,
  }),
};
let sent = [];
let ntfyStatus = 200;
globalThis.fetch = async (url, init) => {
  sent.push({ url, init });
  if (url.includes("siteverify")) {
    return new Response(JSON.stringify({ success: init.body.get("response") === "good-token" }));
  }
  return new Response(ntfyStatus === 200 ? "ok" : '{"error":"limit reached"}', { status: ntfyStatus });
};

const baseEnv = {
  HYPERDRIVE: { connectionString: "postgres://test" },
  OUTBOX,
  ALLOWED_ORIGINS: "https://example.com",
  TURNSTILE_SECRET: "test-secret",
  NTFY_TOPIC: "test-topic",
};

function request({ method = "POST", origin = "https://example.com", fields = {} } = {}) {
  const fd = new FormData();
  const base = {
    name: "Jane Smith",
    email: "Jane@Example.com",
    service: "Not sure — let's talk",
    message: "Need help with a migration",
    "cf-turnstile-response": "good-token",
    website: "",
  };
  for (const [k, v] of Object.entries({ ...base, ...fields })) if (v !== undefined) fd.append(k, v);
  const headers = origin ? { Origin: origin } : {};
  return new Request("https://example.com/api/inquiry", { method, headers, body: method === "POST" ? fd : undefined });
}

async function call(req, env = baseEnv) {
  const pending = [];
  const res = await worker.fetch(req, env, { waitUntil: (p) => pending.push(p) });
  await Promise.all(pending);
  return { status: res.status, body: await res.json() };
}

async function runCron(env = baseEnv) {
  const pending = [];
  await worker.scheduled({}, env, { waitUntil: (p) => pending.push(p) });
  await Promise.all(pending);
}

const lastRow = () => [...db.rows.values()].at(-1);

beforeEach(() => {
  db.rows.clear(); db.down = false; db.hang = false;
  kv.clear(); sent = []; ntfyStatus = 200;
});

// ---- request filtering ------------------------------------------------------
test("rejects non-POST", async () => {
  assert.equal((await call(request({ method: "GET" }))).status, 405);
});

test("rejects foreign or missing Origin", async () => {
  assert.equal((await call(request({ origin: "https://evil.example" }))).status, 403);
  assert.equal((await call(request({ origin: null }))).status, 403);
});

test("honeypot: reports success but stores nothing", async () => {
  const r = await call(request({ fields: { website: "http://spam.example" } }));
  assert.equal(r.status, 200);
  assert.equal(r.body.ok, true);
  assert.equal(db.rows.size, 0);
  assert.equal(kv.size, 0);
});

test("validation errors return 400", async () => {
  for (const fields of [
    { email: "not-an-email" },
    { service: "Something else" },
    { message: "x".repeat(5001) },
    { name: "   " },
    { message: "" },
  ]) {
    assert.equal((await call(request({ fields }))).status, 400, JSON.stringify(fields));
  }
  assert.equal(db.rows.size, 0);
});

test("failed or missing Turnstile returns 403", async () => {
  assert.equal((await call(request({ fields: { "cf-turnstile-response": "bad" } }))).status, 403);
  assert.equal((await call(request({ fields: { "cf-turnstile-response": undefined } }))).status, 403);
  assert.equal(db.rows.size, 0);
});

// ---- happy path -------------------------------------------------------------
test("valid submission is stored and normalised", async () => {
  const r = await call(request());
  assert.deepEqual([r.status, r.body.ok], [200, true]);
  assert.equal(db.rows.size, 1);
  const row = lastRow();
  assert.equal(row[2], "Jane Smith");
  assert.equal(row[3], "jane@example.com");          // lower-cased
  assert.equal(row[4], "Not sure — let's talk");
});

test("empty service is stored as NULL", async () => {
  await call(request({ fields: { service: "" } }));
  assert.equal(lastRow()[4], null);
});

test("ntfy gets name and service only, never the email or message", async () => {
  await call(request());
  const n = sent.find((s) => s.url.startsWith("https://ntfy.sh/"));
  assert.equal(n.url, "https://ntfy.sh/test-topic");
  assert.equal(n.init.body, "Jane Smith: Not sure — let's talk");
  assert.ok(!n.init.body.includes("@"));
  assert.ok(!n.init.body.includes("migration"));
});

test("optional NTFY_TOKEN is sent as a bearer token", async () => {
  await call(request(), { ...baseEnv, NTFY_TOKEN: "tk_test" });
  const n = sent.find((s) => s.url.startsWith("https://ntfy.sh/"));
  assert.equal(n.init.headers.Authorization, "Bearer tk_test");
});

test("ntfy rejection doesn't affect the visitor", async () => {
  ntfyStatus = 429;
  const r = await call(request());
  assert.equal(r.status, 200);
  assert.equal(db.rows.size, 1);
});

// ---- outage handling --------------------------------------------------------
test("database down: visitor still succeeds, inquiry queued in KV", async () => {
  db.down = true;
  const r = await call(request({ fields: { name: "Queued Person" } }));
  assert.equal(r.status, 200);
  assert.equal(kv.size, 1);
  assert.ok(sent.some((s) => String(s.init.body).includes("queued")));
});

test("cron keeps queued items while the database is still down", async () => {
  db.down = true;
  await call(request());
  await runCron();
  assert.equal(kv.size, 1);
});

test("cron delivers queued items once the database is back", async () => {
  db.down = true;
  await call(request({ fields: { name: "Queued Person" } }));
  db.down = false;
  await runCron();
  assert.equal(kv.size, 0);
  assert.equal(lastRow()[2], "Queued Person");
});

test("replaying the same submission stores it once", async () => {
  const rec = {
    submission_id: "dup-1", received_at: new Date().toISOString(),
    name: "D", email: "d@example.com", service: "", message: "m", source_country: null,
  };
  kv.set("outbox:dup-1", JSON.stringify(rec));
  kv.set("outbox:dup-1-again", JSON.stringify(rec));
  await runCron();
  assert.equal(db.rows.size, 1);
  assert.equal(kv.size, 0);
});

test("a hung database times out into the outbox", { timeout: 20000 }, async () => {
  db.hang = true;
  const r = await call(request());
  assert.equal(r.status, 200);
  assert.equal(kv.size, 1);
});
