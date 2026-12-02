// Website inquiry form -> PostgreSQL at home (via Hyperdrive + Cloudflare Tunnel).
// If the database can't be reached, the inquiry goes to KV and a cron job retries it.

import { Client } from "pg";

const SERVICES = new Set([
  "",
  "Data Migration",
  "Cloud Infrastructure",
  "Backup & Disaster Recovery",
  "Security Hardening",
  "Identity Management",
  "Workflow Automation",
  "Not sure — let's talk",
]);
const LIMITS = { name: 200, email: 320, message: 5000 };
const MAX_BODY_BYTES = 32 * 1024;
const DB_TIMEOUT_MS = 8000;
const OUTBOX_PREFIX = "outbox:";

export default {
  async fetch(request, env, ctx) {
    if (request.method !== "POST") {
      return json({ ok: false, error: "Method not allowed" }, 405, { Allow: "POST" });
    }

    const origin = request.headers.get("Origin");
    if (!origin || !allowedOrigins(env).includes(origin)) {
      return json({ ok: false, error: "Forbidden" }, 403);
    }

    const length = Number(request.headers.get("Content-Length") || 0);
    if (length > MAX_BODY_BYTES) {
      return json({ ok: false, error: "Submission too large" }, 413);
    }

    let form;
    try {
      form = await request.formData();
    } catch {
      return json({ ok: false, error: "Invalid submission" }, 400);
    }

    // Honeypot: real people never see or fill this field. Pretend success so bots learn nothing.
    if (String(form.get("website") || "").trim() !== "") {
      return json({ ok: true });
    }

    const fields = readFields(form);
    const problem = validate(fields);
    if (problem) {
      return json({ ok: false, error: problem }, 400);
    }

    const ip = request.headers.get("CF-Connecting-IP") || "";
    const human = await verifyTurnstile(env.TURNSTILE_SECRET, form.get("cf-turnstile-response"), ip);
    if (!human) {
      return json({ ok: false, error: "Verification failed. Please refresh the page and try again." }, 403);
    }

    const record = {
      submission_id: crypto.randomUUID(),
      received_at: new Date().toISOString(),
      ...fields,
      source_country: (request.cf && request.cf.country) || null,
    };

    let queued = false;
    try {
      await insertInquiry(env, record);
    } catch (err) {
      console.error("Database insert failed; queuing in KV", err && err.message);
      await env.OUTBOX.put(OUTBOX_PREFIX + record.submission_id, JSON.stringify(record));
      queued = true;
    }

    ctx.waitUntil(notify(env, record, queued));
    return json({ ok: true });
  },

  // Cron: move anything queued in KV into the database once it's reachable again.
  async scheduled(event, env, ctx) {
    ctx.waitUntil(flushOutbox(env));
  },
};

// ALLOWED_ORIGINS (wrangler.jsonc "vars"): comma-separated, e.g. "https://example.com"
function allowedOrigins(env) {
  return String(env.ALLOWED_ORIGINS || "")
    .split(",")
    .map((s) => s.trim())
    .filter(Boolean);
}

function readFields(form) {
  const get = (k) => String(form.get(k) || "").replace(/\r\n/g, "\n").trim();
  return {
    name: get("name"),
    email: get("email").toLowerCase(),
    service: get("service"),
    message: get("message"),
  };
}

function validate(f) {
  if (!f.name || f.name.length > LIMITS.name) return "Please enter your name.";
  if (f.email.length > LIMITS.email || !/^[^\s@]+@[^\s@]+\.[^\s@]+$/.test(f.email)) {
    return "Please enter a valid email address.";
  }
  if (!SERVICES.has(f.service)) return "Please choose a service area from the list.";
  if (!f.message) return "Please tell me a little about the project.";
  if (f.message.length > LIMITS.message) return `Please keep the message under ${LIMITS.message} characters.`;
  return null;
}

async function verifyTurnstile(secret, token, ip) {
  if (!secret || !token) return false;
  const body = new FormData();
  body.append("secret", secret);
  body.append("response", String(token));
  if (ip) body.append("remoteip", ip);
  try {
    const res = await fetch("https://challenges.cloudflare.com/turnstile/v0/siteverify", {
      method: "POST",
      body,
    });
    const data = await res.json();
    return data.success === true;
  } catch (err) {
    console.error("Turnstile verification error", err && err.message);
    return false;
  }
}

async function insertInquiry(env, r) {
  const client = new Client({ connectionString: env.HYPERDRIVE.connectionString });
  const work = (async () => {
    await client.connect();
    await client.query(
      `INSERT INTO public.inquiries
         (submission_id, received_at, name, email, service, message, source_country)
       VALUES ($1, $2, $3, $4, $5, $6, $7)
       ON CONFLICT (submission_id) DO NOTHING`,
      [r.submission_id, r.received_at, r.name, r.email, r.service || null, r.message, r.source_country],
    );
  })();
  try {
    await withTimeout(work, DB_TIMEOUT_MS, "database timeout");
  } finally {
    client.end().catch(() => {});
  }
}

async function flushOutbox(env) {
  let cursor;
  do {
    const page = await env.OUTBOX.list({ prefix: OUTBOX_PREFIX, cursor });
    for (const { name: key } of page.keys) {
      const raw = await env.OUTBOX.get(key);
      if (!raw) continue;
      try {
        await insertInquiry(env, JSON.parse(raw));
        await env.OUTBOX.delete(key);
        console.log("Delivered queued inquiry", key);
      } catch (err) {
        console.warn("Database still unreachable; will retry", err && err.message);
        return; // stop this run; next cron run tries again
      }
    }
    cursor = page.list_complete ? undefined : page.cursor;
  } while (cursor);
}

async function notify(env, r, queued) {
  if (!env.NTFY_TOPIC) {
    console.warn("NTFY_TOPIC secret is not set; skipping notification");
    return;
  }
  const server = env.NTFY_SERVER || "https://ntfy.sh";
  // Name and service area only: no email address or message text leaves Cloudflare.
  const body = `${r.name.slice(0, 80)}: ${r.service || "no service selected"}` +
    (queued ? " (queued; database unreachable)" : "");
  const headers = { Title: env.NTFY_TITLE || "New website inquiry", Tags: "incoming_envelope" };
  // Optional ntfy account token: limits then apply to your account, not to Cloudflare's shared IPs
  if (env.NTFY_TOKEN) headers.Authorization = `Bearer ${env.NTFY_TOKEN}`;
  try {
    const res = await fetch(`${server}/${encodeURIComponent(env.NTFY_TOPIC)}`, {
      method: "POST",
      body,
      headers,
    });
    if (!res.ok) {
      const detail = (await res.text().catch(() => "")).slice(0, 300);
      console.error(`ntfy rejected the notification: HTTP ${res.status} ${detail}`);
    } else {
      console.log("ntfy notification sent");
    }
  } catch (err) {
    console.error("ntfy notification failed", err && err.message);
  }
}

function withTimeout(promise, ms, message) {
  let timer;
  const timeout = new Promise((_, reject) => {
    timer = setTimeout(() => reject(new Error(message)), ms);
  });
  return Promise.race([promise, timeout]).finally(() => clearTimeout(timer));
}

function json(data, status = 200, headers = {}) {
  return new Response(JSON.stringify(data), {
    status,
    headers: { "Content-Type": "application/json", "Cache-Control": "no-store", ...headers },
  });
}

// Exported for local tests only
export const _test = { validate, readFields, flushOutbox };
