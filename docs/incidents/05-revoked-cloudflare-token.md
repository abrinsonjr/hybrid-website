# 05: Certificates failed on the new origin; revoked API token

**Impact:** the new Azure origin had no certificate, so HTTPS handshakes failed. Caught before it was added to DNS.

## Detection
A direct test over the tunnel returned nothing. `curl -s` hid the TLS error. The Caddy journal showed:

```
could not get certificate from issuer ... presenting for challenge: adding temporary record
for zone "example.com.": got error status: HTTP 403: [{Code:9109 Message:Invalid access token}]
```

## Root cause
The Cloudflare API token in Ansible Vault had been rotated in the dashboard but not updated in the vault. The home origin didn't notice, because it already held a valid certificate. The new origin had to obtain one from scratch, so it hit the dead token straight away.

## Fix
- Created a new scoped token (Zone → DNS → Edit, Zone → Zone → Read).
- Updated the vault, and re-ran the playbook against **both** origins so the home DDNS updater got it too.
- Updated the separate copy Terraform uses for the Cloudflare provider.

## Lessons
- **Tokens used in several places need a rotation checklist.** This one lives in the vault (Caddy and DDNS) and in the Terraform environment. The runbook now lists both.
- **`curl -s | grep` can hide the error you need.** Drop `-s` when a test prints nothing.
- **Verify a token in one call:** `GET /client/v4/user/tokens/verify`. It separates "bad token" from "missing permission" or "IP-restricted".
