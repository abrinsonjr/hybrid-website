#!/usr/bin/env bash
# Creates group_vars/inquiries_db/vault.yml with fresh random secrets and encrypts it.
# Run once: bash make-vault.sh
set -euo pipefail
cd "$(dirname "$0")"

f=group_vars/inquiries_db/vault.yml
if [[ -e $f ]]; then
  echo "$f already exists. Edit it with: EDITOR=nano ansible-vault edit $f" >&2
  exit 1
fi

umask 077
# Hex only: these go into connection strings, where symbols would need escaping
cat > "$f" <<EOF
---
# Password for the Worker's insert-only database user. Also needed once for:
#   npx wrangler hyperdrive create ... --password <this>
vault_pg_writer_password: "$(openssl rand -hex 24)"

# NocoDB's database user and its login-token signing secret
vault_pg_nocodb_password: "$(openssl rand -hex 24)"
vault_nocodb_jwt_secret: "$(openssl rand -hex 32)"

# Paste the tunnel token from Cloudflare (Workers VPC > Tunnels > your tunnel) between the quotes.
# Until it's filled in, the playbook skips cloudflared.
vault_cloudflared_token: ""
EOF

ansible-vault encrypt "$f"
echo
echo "Created and encrypted $f"
echo "Add the tunnel token later with: EDITOR=nano ansible-vault edit $f"
