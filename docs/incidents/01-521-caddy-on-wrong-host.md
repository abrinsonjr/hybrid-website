# 01: Azure origin returned 521; Caddy was on the wrong VM

**Impact:** pre-launch. With the home origin stopped, the site returned Cloudflare errors instead of failing over to Azure.

## Detection
- With both origins in DNS, every response came from the home origin (`x-served-by: caddy-home`), even though Cloudflare had a second A record for Azure.
- With home stopped, Cloudflare returned **523**. After temporarily removing the home record, it returned **521**: the connection to the Azure IP was *refused*.

## Investigation
- A 521 means TCP reached the address and was rejected. That ruled out the firewalls: the NSG and nftables drop silently, which would show as 522.
- On the VM I was logged into, Caddy was healthy: listening on `*:443` and holding a valid certificate.
- The shell prompt gave it away: that VM was `vpn-gw-vm`, the tunnel endpoint, not `caddy-azure`.
- Ansible's inventory had been pointed at the tunnel VM's address as a workaround, because the new VM's private IP wasn't reachable over the tunnel. So Caddy was installed on the wrong machine, and the real origin had nothing listening.

## Root cause
The Azure VM was unreachable over the tunnel ([incident 02](02-azure-return-route.md)). Working around that by editing the generated inventory sent the playbook to the wrong host.

## Fix
- Fixed the tunnel routing.
- Restored the Terraform-generated inventory, and ran the playbook against the real VM.
- Removed Caddy and its firewall from the tunnel VM, which caused [incident 04](04-forward-drop-on-tunnel-vm.md).

## Lessons
- **Read Cloudflare's 52x codes precisely:** 521 refused, 522 timed out, 523 unreachable. Each points at a different layer.
- **Generated inventories are outputs, not inputs.** Fix the cause instead of editing them. Terraform now rewrites `inventory_azure.ini` on every apply.
- **Check `hostname` before debugging a box.** It's cheap and would have found this in seconds.
