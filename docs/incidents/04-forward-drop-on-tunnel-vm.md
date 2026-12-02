# 04: Tunnel VM discarded forwarded traffic; leftover nftables policy

**Impact:** with routing fixed on both ends, pings from home to the Azure VM still vanished at the tunnel VM.

## Detection
`tcpdump` on the tunnel VM showed requests arriving on `tun0`, with nothing leaving on `eth0`:

```
tun0  In  IP 10.10.0.111 > 10.20.2.4: ICMP echo request, seq 1
tun0  In  IP 10.10.0.111 > 10.20.2.4: ICMP echo request, seq 2
```

## Investigation
Ruled out in turn:
- **`net.ipv4.ip_forward`:** it was `0`. Fixed and made persistent, but the packets still disappeared.
- **Per-interface forwarding and reverse-path filtering:** `rp_filter=2`, forwarding `1` on both interfaces. Fine.
- **Policy routing:** Tailscale is installed on the VM. `ip rule` showed no extra tables.
- **Routing:** `ip route get` showed the right egress for both directions.

The ruleset then showed a firewall table with **`hook forward ... policy drop`**:

```
table inet filter {
  chain forward { type filter hook forward priority filter; policy drop; }
```

## Root cause
That table came from this repo's own Caddy playbook. It ran against the tunnel VM during [incident 01](01-521-caddy-on-wrong-host.md). Dropping forwarded packets is correct for a web origin, but fatal on a router.

## Fix
- Deleted only that table (`nft delete table inet filter`), not `flush ruleset`. Other tables belonged to `iptables-nft` and the Azure guest agent.
- Disabled `nftables.service` on the tunnel VM, and removed the leftover Caddy and its environment file. That file held an API token.

## Lessons
- **A playbook run against the wrong host leaves state behind** that surfaces much later, as a different symptom.
- **Use `nstat` counters and the ruleset, not guesswork.** They show whether the kernel forwards or discards.
- **Firewall templates should replace only the table they own.** The inquiries database playbook now uses `table x; delete table x; table x {…}` instead of `flush ruleset`, so it can't clobber Docker or anything else.
