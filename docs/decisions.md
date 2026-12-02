# Design decisions

## Load balancing at Cloudflare, not in Caddy

**Choice:** two proxied A records for the same name, one per origin. Each Caddy serves the site directly.

**Why:**
- A single Caddy load balancer would itself be a single point of failure; if it lived at home, a home outage would take the site down regardless of Azure.
- Cloudflare already terminates every request, and with multiple proxied records it spreads requests and retries the other address when one fails to connect.

**Trade-off:** no active health checks. Failover depends on connection failures, so an origin that accepts TCP but serves errors (e.g. a broken certificate) won't be skipped. Cloudflare Load Balancing (paid) or Cloudflare Tunnel replicas would add real health checks.

## Origins only accept Cloudflare

**Choice:** nftables on each origin (and the Azure NSG) allow 80/443 only from Cloudflare's published ranges, fetched from `cloudflare.com/ips-v4` and `/ips-v6` at deploy time; admin networks get SSH.

**Why:** prevents bypassing Cloudflare (and its WAF/DDoS protection) by hitting origin IPs directly. Caddy is told to trust `CF-Connecting-IP` only from those ranges, so logs show real visitor IPs.

## Certificates via DNS-01 on every origin

**Choice:** each Caddy obtains its own Let's Encrypt certificate using the Cloudflare DNS challenge. Cloudflare SSL mode is Full (strict).

**Why:** works identically on both origins, needs no inbound port 80, and keeps end-to-end TLS verified between Cloudflare and origin.

## Home DDNS edits only its own record

**Choice:** the updater finds its A record by **record comment** (`caddy-home`), not just by name. On first run it adopts an *uncommented* record instead of creating a duplicate. It never touches records commented for another origin.

**Why:** with two A records on the same name, a name-based updater would overwrite the Azure record. This was caught by a test case before deployment.

## The tunnel is for management only

**Choice:** visitors never cross the OpenVPN tunnel; it carries SSH/Ansible to Azure.

**Why:** if the tunnel drops, the site stays up and only management is affected. The Azure VM sits in its own subnet with a route table that sends home-bound replies to the tunnel VM, so the existing subnet (and the tunnel VM itself) are left untouched.

## Inquiry form at the edge, database at home

**Choice:** Worker → Hyperdrive → Workers VPC → Cloudflare Tunnel → PostgreSQL in a home container. KV outbox + cron for outages.

**Why:**
- Requests can land on either origin, so per-origin storage would split data. The Worker is a single front for all of them.
- The data stays on owned hardware at no cost, and `cloudflared` only dials out: no port forwards, and no public database endpoint.
- The KV outbox makes a home outage invisible to visitors. `submission_id` with `ON CONFLICT DO NOTHING` makes replays idempotent.

**Alternatives considered:**
- Hosted form services: fastest, but third-party data.
- Azure Database for PostgreSQL: managed backups and TLS, but a monthly cost for a table with a few hundred rows a year.
- PostgreSQL on the Azure web VM: mixes a public web server with lead data.

## Database security

- **Network:** PostgreSQL listens on `localhost` only. The tunnel and NocoDB run on the same host.
- **TLS:** required for the Worker's role (`hostssl` in `pg_hba`). Certificates come from a private CA generated on the host; only the CA certificate leaves it, uploaded to Cloudflare for `verify_full`.
- **Roles:**
  - `inquiry_writer`: `INSERT` on seven columns, plus `SELECT (submission_id)` for conflict detection. Nothing else.
  - `nocodb_app`: read, update and delete rows. No DDL.
  - `PUBLIC`: nothing on either database.

## Notifications carry minimal data

ntfy messages contain the visitor's name and chosen service only; the email address and message body never leave Cloudflare/home. Topic names are long random strings, with optional token auth (which also moves rate limits from Cloudflare's shared egress IPs to the account).
