# Hybrid edge: home lab + Azure behind Cloudflare

A small production website served from **two origins**, a Proxmox container at home and a VM in Azure, behind Cloudflare. It fails over automatically when either origin goes down. The site's inquiry form is handled at the edge by a **Cloudflare Worker** that writes to a **self-hosted PostgreSQL database at home** over Cloudflare Tunnel, and queues submissions when home is unreachable so nothing is lost.

Everything is built with **Terraform** (Proxmox, Azure, Cloudflare), configured with **Ansible**, and tested in **CI**.

> All addresses, names and IDs in this repository are documentation placeholders (`example.com`, RFC 5737 and private ranges). Real values live in git-ignored `terraform.tfvars`, Ansible Vault files and generated inventories.

## Architecture

```mermaid
flowchart LR
    V([Visitors]) --> CF{{"Cloudflare<br/>proxied DNS · 2 A records<br/>retries the other origin on failure"}}

    subgraph HOME["Home network 10.10.0.0/24"]
        direction TB
        RT[Router] --> CH["caddy-home<br/>Proxmox LXC"]
        OVS["OpenVPN server"]
        DB[("inquiries-db (LXC)<br/>PostgreSQL · NocoDB<br/>cloudflared")]
    end

    subgraph AZ["Azure hub VNet 10.20.0.0/22"]
        direction TB
        CA["caddy-azure VM<br/>snet-caddy 10.20.2.0/24"]
        GW["vpn-gw-vm<br/>OpenVPN client · IP forwarding"]
    end

    CF -- "HTTPS (origin 1)" --> RT
    CF -- "HTTPS (origin 2)" --> CA
    OVS <-. "site-to-site tunnel 10.99.0.0/24<br/>(management only)" .-> GW
    GW -. "UDR: home ranges → 10.20.1.4" .- CA

    V -. "POST /api/inquiry" .-> W["Cloudflare Worker<br/>Turnstile · validation"]
    W -- "Hyperdrive → Workers VPC → Tunnel" --> DB
    W -. "home down" .-> KV[("Workers KV outbox<br/>cron retry every 10 min")]
    W -. push .-> N[ntfy]
```

| Layer | What | Where |
|---|---|---|
| Edge | Proxied DNS with two origins; failover by Cloudflare retrying the other A record | Cloudflare |
| Origins | Caddy with Cloudflare DNS-01 certificates, compression, cache headers; nftables allows 80/443 **only from Cloudflare** | `terraform/proxmox-caddy`, `terraform/azure-origin`, `ansible/caddy` |
| Home DNS | Dynamic-DNS updater that only edits *its own* record (identified by record comment) | `ansible/caddy/files/cf-ddns.sh` |
| Hybrid network | Site-to-site OpenVPN; Azure route table sends home-bound replies through the tunnel VM | `terraform/azure-origin`, [runbook](docs/runbook.md) |
| Form backend | Worker → Hyperdrive → Workers VPC → Cloudflare Tunnel → PostgreSQL (TLS, private CA, insert-only role); KV outbox for outages; NocoDB for triage | `cloudflare/inquiry-worker`, `terraform/proxmox-inquiries-db`, `ansible/inquiries-db` |

## Highlights

- **Origin failover without a paid load balancer.** Two proxied A records; Cloudflare retries the other origin when one is unreachable. Verified by stopping the home origin and watching `x-served-by` switch.
- **Nothing exposed that doesn't need to be.**
  - Origins accept web traffic only from Cloudflare's published ranges, fetched at deploy time.
  - The database has no inbound path at all; `cloudflared` dials out.
  - Azure SSH is reachable only across the tunnel.
- **Least privilege in the database.** The Worker's role can `INSERT` seven columns and read only `submission_id` (needed for `ON CONFLICT`). It can't read inquiries, change status or touch the schema. Verified against a real PostgreSQL.
- **No lost leads.** If home is down, the Worker still answers the visitor, queues the inquiry in KV and notifies "queued". A cron trigger replays it idempotently (`submission_id` + `ON CONFLICT DO NOTHING`) once home is back.
- **Secrets never in git.**
  - Ansible Vault for host secrets; `make-vault.sh` generates random ones.
  - `wrangler secret` for Worker secrets.
  - Git-ignored tfvars.
  - gitleaks in CI over the full history.

## Repository layout

```
terraform/
  proxmox-caddy/          home origin (LXC) + Ansible inventory
  azure-origin/           Azure VM, subnet, route table, NSG, Cloudflare A record
  proxmox-inquiries-db/   PostgreSQL/NocoDB container
ansible/
  caddy/                  one playbook for both origins (Caddy, nftables, DDNS on home)
  inquiries-db/           PostgreSQL + private CA, schema/roles, NocoDB, cloudflared, backups
cloudflare/
  inquiry-worker/         Worker source, tests, wrangler config
docs/
  decisions.md            design choices and trade-offs
  runbook.md              operations, out-of-band settings, troubleshooting
  setup-inquiry-form.md   step-by-step build of the form pipeline
  incidents/              short postmortems from building this
```

## Deploying

Order matters; the [runbook](docs/runbook.md#rebuild-order) has the full sequence. In short:

1. **Cloudflare:** zone active, API token (DNS edit) created.
2. **Home origin:** `terraform/proxmox-caddy`, then the `ansible/caddy` playbook with `--limit caddy_home`.
3. **Network:** tunnel routing per the [runbook](docs/runbook.md#out-of-band-settings) (router routes, OpenVPN `iroute`, IP forwarding).
4. **Azure origin:** `terraform/azure-origin` (with `publish_dns = false`), then the playbook with `--limit caddy_azure`. Then set `publish_dns = true` and apply again.
5. **Inquiry form:** [docs/setup-inquiry-form.md](docs/setup-inquiry-form.md).

Each Terraform folder has a `terraform.tfvars.example`, and each Ansible folder has `inventory.ini.example` and `vault.yml.example`.

## CI

`.github/workflows/ci.yml` runs on every push:
- gitleaks over the full history.
- `terraform fmt -check` and `validate` for each stack.
- `ansible-playbook --syntax-check` for both playbooks.
- The Worker test suite: 15 tests covering validation, spam handling, storage, outage queueing, idempotent replay and DB timeouts. It uses Node's built-in test runner and module mocks, with no network access.

## Incident write-ups

Real problems hit while building this, written up as short postmortems:

1. [Azure origin returned 521: Caddy was on the wrong VM](docs/incidents/01-521-caddy-on-wrong-host.md)
2. [Azure silently dropped replies to the home network](docs/incidents/02-azure-return-route.md)
3. [Routing loop between the home router and the OpenVPN server](docs/incidents/03-routing-loop.md)
4. [Tunnel VM discarded forwarded traffic: leftover nftables policy](docs/incidents/04-forward-drop-on-tunnel-vm.md)
5. [Certificates failed on the new origin: revoked API token](docs/incidents/05-revoked-cloudflare-token.md)
