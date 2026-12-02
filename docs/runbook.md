# Runbook

All values here are examples. They map consistently throughout the repo:

| Example | Meaning |
|---|---|
| `10.10.0.0/24` | home LAN (router `10.10.0.1`, OpenVPN server `10.10.0.123`) |
| `10.10.0.130` | home Caddy container (`caddy-home`) |
| `10.10.0.132` | inquiries database container (`inquiries-db`) |
| `10.99.0.0/24` | OpenVPN tunnel network (server `.1`, Azure client `.3`) |
| `10.20.0.0/22` | Azure hub VNet (`vnet-hub` in `rg-network`) |
| `10.20.1.4` | Azure tunnel endpoint VM (`vpn-gw-vm`) in `snet-vpn` `10.20.1.0/24` |
| `10.20.2.4` | Azure Caddy VM (`caddy-azure`) in `snet-caddy` `10.20.2.0/24` |

## Everyday commands

From `ansible/caddy`:

```bash
ansible-playbook -i inventory.ini -i inventory_azure.ini install_caddy_ubuntu.yml --ask-vault-pass
#   ... --limit caddy_home | caddy_azure       one origin only
#   ... -e caddy_upgrade=true                   pull the latest Caddy build
```

Which origin answered:

```bash
curl -sI https://example.com | grep -iE '^HTTP|x-served-by'
curl -sI --resolve example.com:443:10.20.2.4 https://example.com    # Azure origin directly, via the tunnel
```

Failover test: stop the home container, wait about 30 s, curl again. Expect `200` and `x-served-by: caddy-azure`.

## Out-of-band settings

These are required for the tunnel and aren't managed by this repo.

1. **Home router: static routes** on the LAN interface.
   - `10.99.0.0/24` via `10.10.0.123`
   - `10.20.0.0/22` via `10.10.0.123`
2. **OpenVPN server (home).**
   - In `server.conf`: `route 10.20.0.0 255.255.252.0`, plus a `client-config-dir`.
   - In the Azure client's ccd file (readable by the unprivileged OpenVPN user):
     ```
     iroute 10.20.0.0 255.255.252.0
     push-remove redirect-gateway
     push-remove "route 10.20.0.0"
     ```
     The `push-remove` lines stop global pushes meant for road-warrior clients from hijacking the Azure client's own routes.
   - Restart fully (`systemctl restart openvpn-server@server`): routes are added before privileges drop.
3. **Azure tunnel endpoint VM (`vpn-gw-vm`).**
   - NIC IP forwarding on: `az network nic update --ids <nic-id> --ip-forwarding true`.
   - OS forwarding on: `net.ipv4.ip_forward = 1` in `/etc/sysctl.d/`.
   - **No forward-dropping firewall.** Never run the Caddy playbook against this VM; see [incident 04](incidents/04-forward-drop-on-tunnel-vm.md).
4. **Cloudflare:** SSL/TLS mode Full (strict).

Managed by `terraform/azure-origin`, listed here for context:
- **Route table `rt-caddy-azure`:** sends `10.10.0.0/24` and `10.99.0.0/24` to `VirtualAppliance 10.20.1.4`. Without it, Azure drops replies to private ranges outside the VNet; see [incident 02](incidents/02-azure-return-route.md).
- **NSG:** 80/443 from Cloudflare, 22/80/443 from `admin_source_cidrs`, everything else denied. Rules added in the portal are removed on the next apply.

## Rebuild order

1. Cloudflare zone active. Create an API token (Zone/DNS Edit + Zone Read), put it in `ansible/caddy/group_vars/caddy/vault.yml`, and export `CLOUDFLARE_API_TOKEN` for Terraform.
2. `terraform/proxmox-caddy`: `terraform init && terraform apply`.
3. Router port-forward 443 to `10.10.0.130`. Playbook with `--limit caddy_home`.
4. Out-of-band tunnel settings above.
5. `terraform/azure-origin` with `publish_dns = false`. Check `ssh azureuser@10.20.2.4` over the tunnel.
6. Playbook with `--limit caddy_azure`. Check the `--resolve` curl returns 200 and `caddy-azure`.
7. `publish_dns = true`, then `terraform apply`. Run the failover test.
8. Inquiry form: [setup-inquiry-form.md](setup-inquiry-form.md).

## Troubleshooting

- **Cloudflare 5xx codes:**
  - **521:** origin refused the connection (nothing listening).
  - **522:** timed out.
  - **523:** origin unreachable.
  - **525/526:** TLS problem on the origin.
- **No certificate:** check `journalctl -u caddy`. `403 / 9109 Invalid access token` means the token is wrong or revoked; verify it with `/client/v4/user/tokens/verify`.
- **Can't reach `10.20.2.x` from home:** follow one packet.
  1. `traceroute -n 10.20.2.4` should go router → `10.10.0.123` → `10.99.0.3`. The last hop ignores UDP probes; use `ping` or `traceroute -T -p 22`.
  2. On `vpn-gw-vm`, `tcpdump -ni any host 10.20.2.4` should show `tun0 In` followed by `eth0 Out`.
  3. Without SSH on the target: `az vm run-command invoke ... --scripts "timeout 25 tcpdump -ni eth0 icmp -c 10"`.
  4. `nstat` on the forwarding VM shows whether packets are forwarded or discarded.
- **Locked out by nftables:**
  - LXC: `pct enter <id>`, then delete the table.
  - Azure: `az vm run-command` with `nft flush ruleset`.
