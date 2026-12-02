# 02: Azure silently dropped replies to the home network

**Impact:** the Azure VM couldn't be managed over the site-to-site tunnel: no SSH, no Ansible.

## Detection
- SSH from home to the VM's private IP timed out.
- `tcpdump` on the tunnel endpoint showed no packets arriving at all. That started a hop-by-hop hunt, since several independent problems were stacked here; see incidents [03](03-routing-loop.md) and [04](04-forward-drop-on-tunnel-vm.md).

## Root cause
The VM's effective routes contained Azure's default entry `10.0.0.0/8 → None`. The home LAN (`10.10.0.0/24`) and the tunnel network (`10.99.0.0/24`) both fall inside it, so even when a request arrived, **Azure discarded the reply**. Nothing told the platform those ranges sit behind the tunnel VM.

```
Default   10.20.0.0/22   VnetLocal
Default   0.0.0.0/0      Internet
Default   10.0.0.0/8     None        <- replies to home matched this
```

## Fix (in Terraform)
- **A dedicated subnet `snet-caddy`** for the Caddy VM, with its own route table:
  - `10.10.0.0/24 → VirtualAppliance 10.20.1.4`
  - `10.99.0.0/24 → VirtualAppliance 10.20.1.4`

  The tunnel VM's own subnet is untouched.
- **IP forwarding on the tunnel VM's NIC** (Azure-side). Without it, Azure won't deliver packets addressed to other hosts to that NIC, or accept packets it sends with a source that isn't its own.

Effective routes afterwards:
```
User      10.99.0.0/24   VirtualAppliance  10.20.1.4
User      10.10.0.0/24   VirtualAppliance  10.20.1.4
```

## Lessons
- **Check effective routes,** `az network nic show-effective-route-table`, before assuming the network is flat. Azure's implicit `None` routes are easy to miss.
- **A route table for a new workload belongs on its own subnet.** That avoids side effects on existing infrastructure in a shared VNet.
- **User-defined routes win over gateway-learned routes for the same prefix.** That made it safe to add them next to an (unused) VPN gateway.
