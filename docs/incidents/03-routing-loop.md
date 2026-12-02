# 03: Routing loop between the home router and the OpenVPN server

**Impact:** traffic from home to the Azure VNet never entered the tunnel.

## Detection
`traceroute` to the new Azure subnet bounced between two LAN hosts until TTL expiry:

```
 1  10.10.0.1     (router)
 2  10.10.0.123   (OpenVPN server)
 3  10.10.0.1
 4  10.10.0.123
 ...
```

## Root cause
Three gaps, found one at a time:
1. **The router's static route pointed at the wrong place.** The tunnel network's route used gateway `10.99.0.1` on the **WAN** interface, an address only reachable inside the tunnel. So the router sent that traffic to the ISP.
2. **The OpenVPN server had no `route` for the VNet.** It knew only its own tunnel network. So it sent VNet-bound traffic back to its default gateway, the router, which sent it back again. That's the loop.
3. **Global `push` options hit the Azure client too.**
   - `push "route 10.20.0.0 255.255.252.0"` and `redirect-gateway` were meant for road-warrior clients.
   - On the Azure client, they routed the VNet's own addresses back *into* the tunnel. Traffic would have looped the other way once it got there.

## Fix
- **Router:** `10.99.0.0/24` and `10.20.0.0/22` via `10.10.0.123`, on the LAN interface.
- **OpenVPN `server.conf`:** `route 10.20.0.0 255.255.252.0`.
- **The Azure client's ccd file:**
  ```
  iroute 10.20.0.0 255.255.252.0
  push-remove redirect-gateway
  push-remove "route 10.20.0.0"
  ```
- **A full service restart.** The server drops to `nobody` after start, so routes are only installed at startup.

Afterwards: `10.10.0.1 → 10.10.0.123 → 10.99.0.3 → 10.20.2.4`.

## Lessons
- **Site-to-site OpenVPN needs both halves.** `route` puts the prefix in the server's kernel; `iroute` tells OpenVPN which client owns it.
- **Use `push-remove` in ccd** when one client's role differs from the rest. It beats `push-reset`, which also drops `topology` and `route-gateway`.
- **The default traceroute sends UDP.** A silent last hop behind a TCP-only firewall is expected; use `-T -p 22` or ICMP instead.
