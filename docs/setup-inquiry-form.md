# Inquiry form: setup

Visitor → `example.com/api/inquiry` (Cloudflare Worker) → Hyperdrive → Cloudflare Tunnel → PostgreSQL on the `inquiries-db` container (home).
If home is unreachable, the inquiry is queued in Workers KV and retried every 10 minutes. NocoDB (same container) is the UI.

Folders:
- `terraform/proxmox-inquiries-db`: the container
- `ansible/inquiries-db`: PostgreSQL, TLS, NocoDB, cloudflared, firewall, backups
- `cloudflare/inquiry-worker`: the Worker (run all `npx wrangler` commands from here)
- `ansible/caddy/files/site/index.html`: the form

Needs Node.js 20+ on the machine you run wrangler from (Arch: `sudo pacman -S nodejs npm`).

---

## 1. Container (terraform/proxmox-inquiries-db)

Confirm 10.10.0.132 is free (`ping 10.10.0.132` should fail). The container ID is picked automatically (next free one); `terraform output vm_id` shows it. Then:

```bash
terraform init
terraform apply
```

## 2. Database, NocoDB, firewall, backups (ansible/inquiries-db)

```bash
ansible-galaxy collection install -r requirements.yml
bash make-vault.sh                      # creates + encrypts group_vars/inquiries_db/vault.yml
ansible-playbook -i inventory.ini install_inquiries_db.yml --ask-vault-pass
```

cloudflared is skipped on this first run (no tunnel token yet). The run leaves `pki/inquiries-db-ca.crt` in this folder for step 4.

## 3. Tunnel

1. Cloudflare dashboard → **Workers VPC** → **Tunnels** → **Create**. Name: `inquiries-db`. Save.
2. The install command it shows contains the token: the long string after `cloudflared service install`. Copy **only the token**; Ansible installs cloudflared.
3. Note the **Tunnel ID** (a UUID) for step 5.
4. Add the token to the vault and rerun the playbook:
   ```bash
   EDITOR=nano ansible-vault edit group_vars/inquiries_db/vault.yml    # vault_cloudflared_token: "..."
   ansible-playbook -i inventory.ini install_inquiries_db.yml --ask-vault-pass
   ```
   The tunnel should show **Healthy** in the dashboard within a minute.

## 4. Upload the database's CA certificate

```bash
npx wrangler login
npx wrangler cert upload certificate-authority \
  --ca-cert ../../ansible/inquiries-db/pki/inquiries-db-ca.crt \
  --name inquiries-db-ca
```
Note the certificate ID.

## 5. VPC service (tunnel → PostgreSQL on the container's localhost)

```bash
npx wrangler vpc service create inquiries-db \
  --type tcp \
  --tcp-port 5432 \
  --app-protocol postgresql \
  --tunnel-id <TUNNEL_ID> \
  --ipv4 127.0.0.1 \
  --certificate-authority <CA_CERT_ID> \
  --cert-verification-mode verify_full
```
Note the service ID. The server certificate covers `127.0.0.1` and `localhost`, so `verify_full` should pass.


## 6. Hyperdrive

Get the writer password: `ansible-vault view group_vars/inquiries_db/vault.yml` (in the Ansible folder), value of `vault_pg_writer_password`.

```bash
npx wrangler hyperdrive create inquiries-db \
  --service-id <SERVICE_ID> \
  --database inquiries \
  --user inquiry_writer \
  --password '<vault_pg_writer_password>' \
  --scheme postgresql
```
Put the returned ID into `wrangler.jsonc` → `hyperdrive[0].id`.
(The password lands in your shell history. Run `history -d $((HISTCMD-1))` afterwards if that bothers you.)

## 7. KV outbox

```bash
npx wrangler kv namespace create inquiry-outbox
```
Put the returned ID into `wrangler.jsonc` → `kv_namespaces[0].id`.

## 8. Turnstile

Dashboard → **Turnstile** → **Add widget**: name `example.com inquiry`, hostname `example.com`, mode **Managed**.
- **Site key** (public): replace `REPLACE_WITH_TURNSTILE_SITE_KEY` in `index.html`.
- **Secret key**: used in step 10.

## 9. Deploy the Worker

```bash
npm install
npx wrangler deploy
```

## 10. Secrets

```bash
npx wrangler secret put TURNSTILE_SECRET     # paste the Turnstile secret key
echo "inquiries-$(openssl rand -hex 12)"        # make a private ntfy topic name
npx wrangler secret put NTFY_TOPIC           # paste that topic name
```
On your phone: install **ntfy**, tap **+**, subscribe to the same topic (server: ntfy.sh).
Test the phone side on its own: `curl -d "test" https://ntfy.sh/<topic>` should buzz your phone.

Optional, if notifications get rate-limited: create a free ntfy.sh account, make an access token (Account > Access tokens), and run `npx wrangler secret put NTFY_TOKEN`.

## 11. Publish the updated form

From `ansible/caddy`:
```bash
ansible-playbook -i inventory.ini -i inventory_azure.ini install_caddy_ubuntu.yml --ask-vault-pass
```

## 12. NocoDB

Open `http://10.10.0.132:8080` (LAN or VPN). The first visit creates the admin account.
Then add a data source: **PostgreSQL**, host `127.0.0.1`, port `5432`, database `inquiries`, user `nocodb_app`, password `vault_pg_nocodb_password` from the vault, SSL off. Keep schema editing off.
Use the `status` column (new / contacted / qualified / closed / spam) and `notes` for follow-up.

## 13. Test

1. Submit the form on example.com. Expect "Thanks, your inquiry was sent", an ntfy push, and a row in NocoDB.
2. Outage test: on the inquiries-db container run `systemctl stop cloudflared`. Submit again: the visitor still sees success, and ntfy says "queued". Then `systemctl start cloudflared`; the row appears within 10 minutes.
3. Logs: `npx wrangler tail` while submitting.

---

## Operations

- **Backups:** nightly `pg_dump` of `inquiries` and `nocodb` to `/var/backups/postgresql` on the container, kept 14 days. Check with `systemctl list-timers pg-backup*`. Restore with `pg_restore -d inquiries --clean <file>`. Also include the container in Proxmox backups (vzdump) so the dumps leave the container.
- **Firewall:** SSH and NocoDB (8080) are open to `10.10.0.0/24` and `10.99.0.0/24` only. PostgreSQL listens on localhost only.
  - Locked out: `pct enter <id>` (`terraform output vm_id`), then `nft delete table inet inquiries_fw`.
- **Upgrades:**
  - cloudflared: `-e cloudflared_upgrade=true`.
  - NocoDB: pin `nocodb_image` in `group_vars/inquiries_db/vars.yml` to a release tag, then rerun.
- **Server certificate:** valid 825 days. A playbook run after it expires issues a new one, signed by the same CA, so Cloudflare needs no change.

## Troubleshooting

- **Form says "Verification failed":** the Turnstile site key in `index.html` and the `TURNSTILE_SECRET` secret must come from the same widget, and `example.com` must be in the widget's hostnames.
- **Inquiries always "queued":** check the tunnel is Healthy, and `journalctl -u cloudflared` on the container.
  - TLS errors in `wrangler tail`: delete the VPC service (`npx wrangler vpc service delete <SERVICE_ID>`) and recreate it with `--cert-verification-mode verify_ca`.
- **NocoDB won't start:** check `journalctl -u nocodb`.
  - "permission denied" errors about sysctl or AppArmor are a known Docker-in-unprivileged-LXC problem on some Proxmox versions. The fix is on the Proxmox host: update Proxmox (`apt full-upgrade`), or as a last resort add `lxc.apparmor.profile: unconfined` to `/etc/pve/lxc/<id>.conf` and restart the container.

## Notes from the first build

- **npm on a network share:** run `npm install` from a local working copy. SMB/CIFS mounts don't support the symlinks npm creates in `node_modules/.bin`.
- **npm 12 blocks install scripts:** approve wrangler's own dependencies with `npm install-scripts approve esbuild workerd`.
- **`wrangler login` on a headless machine:** forward the OAuth callback port first, with `ssh -L 8976:localhost:8976 <host>`. Also unset `CLOUDFLARE_API_TOKEN`, or wrangler uses that token instead.
- **NocoDB refuses `127.0.0.1`:** NocoDB blocks local data sources by default; the playbook sets `NC_ALLOW_LOCAL_EXTERNAL_DBS=true`.
- **Newer `community.postgresql` releases** renamed `db` to `login_db` in `postgresql_script`. The playbook uses the new name.
