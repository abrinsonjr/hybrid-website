# inquiry-worker

Cloudflare Worker behind `POST /api/inquiry`. It:
- verifies Turnstile, a honeypot field and the inputs;
- writes the inquiry to PostgreSQL through Hyperdrive and a Cloudflare Tunnel;
- if the database is unreachable, queues the inquiry in Workers KV and replays it from a cron trigger;
- sends a minimal ntfy notification (name and service area only).

```bash
npm ci
npm test            # 15 tests; no network or Cloudflare account needed
npx wrangler deploy
```

Configuration lives in `wrangler.jsonc`: route, Hyperdrive and KV IDs, and `ALLOWED_ORIGINS`.
Secrets: `TURNSTILE_SECRET`, `NTFY_TOPIC`, and optionally `NTFY_TOKEN`.
Full build steps: [../../docs/setup-inquiry-form.md](../../docs/setup-inquiry-form.md).
