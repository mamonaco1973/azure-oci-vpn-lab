# Azure to OCI Site-to-Site VPN with BGP: Active-Active, Two Tunnels

A **site-to-site VPN** joins two private networks over the internet with
encrypted **IPsec** tunnels, so machines on each side reach each other by
private IP as if they were on one network. The usual tutorial needs a
firewall or router in a data centre to stand in for "on-premises". This lab
doesn't: **each cloud's managed VPN gateway is the other cloud's customer
device.**

| | Azure | OCI |
|---|---|---|
| Network | VNet **172.16.0.0/16** | VCN **10.0.0.0/16** |
| VM subnet | 172.16.1.0/24 | 10.0.1.0/24 |
| VPN endpoint | **active-active** VPN gateway, VpnGw1AZ, two public IPs (ASN 65515) | **dynamic routing gateway (DRG)** + **two** IPSec connections (Oracle ASN 31898) |
| The other side, as seen here | two local network gateways = Oracle's two headend IPs | two CPE objects = Azure's two gateway IPs |
| Routing | **BGP**, APIPA addresses 169.254.21.x / 169.254.22.x | **BGP** on each IPSec tunnel, learned routes in the DRG |
| Test VM | Ubuntu 26.04, private, reached with **Run Command** | Ubuntu 26.04, private, reached with **SSH through OCI Bastion** |

The address spaces are picked to be told apart at a glance: **anything
172.16.x is Azure, anything 10.x is OCI.**

Neither network has any other way out. The Azure VM subnet has **default
outbound access off and no NAT gateway**; Run Command reaches the VM through
the Azure VM agent. The OCI VCN has **no internet, NAT or service gateway**;
the scripts reach the VM with SSH through an OCI Bastion port-forwarding
session. Each VM answers on port 80 with one line, `Hello from Azure` or
`Hello from OCI`, served by the `python3` already on the Ubuntu image, so
nothing is installed.

It uses **Terraform** and a few shell scripts to build, prove and tear down
the lab.

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="architecture-dark.svg">
  <img alt="An Azure VNet, 172.16.0.0/16, and an OCI VCN, 10.0.0.0/16, each with one private Ubuntu VM serving a page on port 80. An active-active Azure VPN gateway and two OCI IPSec connections on a dynamic routing gateway are joined by two IPsec tunnels, Azure instance 0 to Oracle headend A and instance 1 to headend B, each carrying a BGP session. The workstation runs Terraform and validate.sh and reaches the VMs only through Azure Run Command and SSH through OCI Bastion." src="architecture-light.svg">
</picture>

Regenerate the diagrams with `python make_diagram.py`.

## Oracle's Azure guide ends at one tunnel

Oracle's own walkthrough,
[Site-to-Site VPN to Azure](https://docs.oracle.com/en-us/iaas/Content/Network/Tasks/vpn_to_azure.htm),
says to create the Azure gateway with **"Enable active-active mode: Leave
this option disabled."** That gives Azure **one** public IP, so OCI gets
**one** CPE object and **one** IPSec connection. The guide then configures
only that connection's Tunnel 1 for BGP; of Tunnel 2 it says it "by
default uses static routing and is unused in this scenario."

So the guide's layout carries everything on **one tunnel and one BGP
session**: one Azure gateway instance talking to one Oracle headend. If
either end of that tunnel goes, the VPN is down until it comes back.

This lab turns **active-active on** and gives each Azure instance its own
partner:

| Pair | Azure gateway instance | Its public IP is OCI's | OCI IPSec connection | Oracle headend | Azure local network gateway |
|---|---|---|---|---|---|
| 1 | instance 0 | CPE 1 | IPSec connection 1 | **A** (first IP in sort order) | LNG 1 = headend A |
| 2 | instance 1 | CPE 2 | IPSec connection 2 | **B** (second IP) | LNG 2 = headend B |

Two tunnels, on **two different Azure instances and two different Oracle
headends**, each with its own BGP session: lose either one and traffic
carries on over the other.

**Every IPSec connection on a DRG gets the same two Oracle headend IPs**,
A and B, which is why pair 1 takes the one that sorts first and pair 2 the
other.

**Tunnels that stay down by design.** Azure runs every connection from
both of its instances, and every OCI IPSec connection has a tunnel on both
headends. So each side also offers a tunnel nobody set up to match:

* Azure instance 1 → headend A (connection 1) and instance 0 → headend B
  (connection 2). OCI's tunnel for that combination is the *other* IPSec
  connection's second tunnel, left on OCI's own random key and static
  routing, so the IKE handshake fails.
* The second tunnel of each OCI IPSec connection (IPSec connection 1 on
  headend B, IPSec connection 2 on headend A): OCI shows them `DOWN`.

Azure still reports each connection `Connected`: it is, through its paired
instance.

**Why not all four (both instances to both headends)?** IPsec alone could
be stretched to four: set the spare OCI tunnels' keys to match. BGP can't
follow. An Azure local network gateway has **one** BGP peer address, so
both instances on a connection would have to peer with the same Oracle
address from their own APIPA /30s (169.254.21.x and 169.254.22.x). OCI
insists that a tunnel's two BGP addresses share one subnet, and says so
when asked (see the notes below). Two disjoint tunnels, each with its own
BGP session, is the redundant layout both clouds accept.

## How the two sides find each other

Each side needs the other side's public IP before it can be built. Azure
hands out its gateway's public IPs **before** the gateway exists (they are
separate Standard public IP resources), so there is no loop and no
placeholder:

1. **Azure public IPs** (seconds): one per gateway instance.
2. **OCI CPE objects → those IPs**, then an **IPSec connection** for each
   on the DRG. OCI hands out its two headend IPs.
3. **OCI tunnel settings**: BGP, IKEv2, the pre-shared key and the inside
   addresses, on the tunnel whose headend the pair uses.
4. **Azure VPN gateway**, active-active (20+ minutes, built alongside
   steps 2 and 3).
5. **Azure local network gateways → Oracle headends A and B**, with
   Oracle's ASN and BGP address, then the two **connections**.

`apply.sh` runs this as three `terraform apply` phases, so the long wait
stands alone: networks and VMs, then the Azure gateway (with OCI's side
alongside), then the connections and BGP.

Every tunnel's inside range is fixed in Terraform, so the BGP addresses
are the same on every build. Azure takes the first address of each /30,
Oracle the second:

| Tunnel | Inside range | Azure BGP (APIPA) | OCI BGP |
|---|---|---|---|
| 1 | 169.254.21.0/30 | .1 (instance 0) | .2 |
| 2 | 169.254.22.0/30 | .1 (instance 1) | .2 |

These ranges suit both clouds: Azure only takes custom APIPA BGP addresses
in 169.254.21.0–169.254.22.255, and OCI refuses inside addresses in
169.254.10.0–169.254.19.255 (and two other blocks).

Both ends pin one proposal, so they agree on the first try: **IKEv2,
AES-256, SHA-256, DH group 14** for both phases, with PFS. The pre-shared
keys are letters and digits only.

**Why BGP.** Neither side has a static route to the other. The Azure
gateway advertises the VNet (172.16.0.0/16); OCI's DRG advertises the
VCN's subnet. Each side learns the other's address space from BGP.

## Validate

`validate.sh` checks both tunnels and BGP sessions on both sides, what each
side learned over BGP, and sends traffic both ways by private IP, from
inside each VM. Real output:

```
============================================================
Azure <-> OCI Site-to-Site VPN Lab - Validation Output
============================================================

NOTE: Azure:  172.16.0.0/16  VM 172.16.1.4
NOTE: OCI:    10.0.0.0/16    VM 10.0.1.11
NOTE: 2 tunnels, BGP on each.

Check                    Result
-----                    ------
Azure connection 1       Connected                            PASS
Azure connection 2       Connected                            PASS
OCI tunnel 1             UP                                   PASS
OCI tunnel 2             UP                                   PASS
Azure BGP peer 1         169.254.21.2 Connected               PASS
Azure BGP peer 2         169.254.22.2 Connected               PASS
OCI BGP session 1        UP                                   PASS
OCI BGP session 2        UP                                   PASS
Azure learned via BGP    10.0.1.0/24                          PASS
OCI learned via BGP      172.16.0.0/16                        PASS
Azure -> OCI ping        3/3 replies, 20.512 ms               PASS
Azure -> OCI HTTP        Hello from OCI                       PASS
OCI -> Azure ping        3/3 replies, 4.256 ms                PASS
OCI -> Azure HTTP        Hello from Azure                     PASS

NOTE: All 14 checks passed.
```

* **Tunnels** come from each cloud's own view: Azure's status for each
  connection and OCI's IPsec status for the paired tunnel of each IPSec
  connection.
* **BGP** is Azure's state for each Oracle peer (the gateway's two
  instances also peer with each other; those are left out) and OCI's BGP
  state for each tunnel, plus the routes each side learned.
* **HTTP** is a `curl` to the other VM's private IP, which must answer
  `Hello from` the other cloud.
* **Ping** is a few to about 20 milliseconds (4 to 21 ms in testing):
  eastus and us-ashburn-1 are both in northern Virginia.

## Curl across the tunnel

```bash
./azure.sh  # on the Azure VM: curl http://<OCI VM IP>/    ->  Hello from OCI
./oci.sh    # on the OCI VM:   curl http://<Azure VM IP>/  ->  Hello from Azure
```

Each prints both VMs' private IPs, runs one `curl` on its VM across the
VPN, and shows the answer:

```
NOTE: Azure VM instance is 172.16.1.4.
NOTE: OCI VM instance is 10.0.1.11.
NOTE: On the Azure VM instance: curl http://10.0.1.11/

Hello from OCI
```

`azure.sh` runs it with Run Command, `oci.sh` with SSH through an OCI
Bastion session: neither VM has a public IP.

## Prerequisites

* [Terraform](https://developer.hashicorp.com/terraform/install) 1.5 or
  newer.
* The [Azure CLI](https://learn.microsoft.com/cli/azure/install-azure-cli)
  and a service principal that can create networks, VMs and VPN gateways,
  in `ARM_CLIENT_ID`, `ARM_CLIENT_SECRET`, `ARM_SUBSCRIPTION_ID` and
  `ARM_TENANT_ID`. `check_env.sh` logs the CLI in with it; Terraform's
  azurerm provider reads the same variables. The region is eastus
  (`azure_location` in `01-vpn/main.tf`).
* The [OCI CLI](https://docs.oracle.com/en-us/iaas/Content/API/SDKDocs/cliinstall.htm),
  configured in `~/.oci/config` (`oci setup config`). `oci iam region list`
  must work. Terraform's oci provider reads the same file. The region is
  us-ashburn-1 (`oci_region`). Everything goes in the compartment in
  `OCI_COMPARTMENT_ID`, or the tenancy's root compartment if that is unset.
* `jq` and `ssh`.

## Download

```bash
git clone https://github.com/mamonaco1973/azure-oci-vpn-lab.git
cd azure-oci-vpn-lab
```

## Deploy

```bash
./apply.sh
```

`apply.sh` runs `check_env.sh`, builds the lab in three Terraform phases,
waits for both VMs to serve their pages and for both tunnels and BGP
sessions to come up on both sides, then runs `validate.sh`.

**It takes about 40 minutes, and the Azure VPN gateway is most of it.**
The recorded build took 42m16s:

| Phase | What | Time |
|---|---|---|
| 1 | Both networks, both VMs, Azure's gateway IPs, OCI Bastion; both pages up | 4m07s |
| 2 | Azure VPN gateway (OCI's CPE objects, IPSec connections and tunnel settings finish in under a minute alongside it) | 29m58s |
| 3 | Azure local network gateways and connections, then both tunnels and BGP sessions up on both sides | 6m16s |

An earlier build's gateway took 24m55s; Azure quotes 20 to 45 minutes.
In phase 3, OCI showed both tunnels and BGP sessions up within a few
minutes, and Azure caught up a minute or two later.

## Teardown

```bash
./destroy.sh
```

One `terraform destroy` removes everything on both clouds, in about 13
minutes (12m36s and 12m37s in testing; the Azure gateway is most of it).
The script then
checks that nothing named `azure-oci-vpn` is left: the resource group on
Azure (everything Azure lives in it); the VM, IPSec connections, CPE
objects, DRG, VCN and bastion on OCI.

## Cost

About **$0.30 an hour** while it is up, roughly $7.20 a day: list prices,
December 2026.

| Item | Per hour |
|---|---|
| Azure VPN gateway, VpnGw1AZ (active-active included) | $0.21 |
| Azure VM, Standard_B2s | ~$0.04 |
| OCI VM, VM.Standard.E5.Flex, 1 OCPU, 4 GB | ~$0.04 |
| Azure Standard public IPs, 2 | ~$0.01 |
| OCI Site-to-Site VPN, DRG and Bastion | free |

Data across the tunnels is billed as internet egress on Azure (OCI's first
10 TB a month of egress is free), which is pennies for this lab. Destroy it
when you are done.

## Files

| File | What it does |
|---|---|
| `check_env.sh` | Checks the tools, the Azure service principal and the OCI config |
| `apply.sh` | Builds the lab in three phases, waits for the VMs, tunnels and BGP, runs `validate.sh` |
| `validate.sh` | Tunnels and BGP on both sides, learned routes, ping and HTTP both ways |
| `destroy.sh` | Tears it all down and checks for leftovers |
| `azure.sh` | From the Azure VM, curl the OCI VM |
| `oci.sh` | From the OCI VM, curl the Azure VM |
| `lab-common.sh` | Runs commands on the VMs (Run Command, SSH through OCI Bastion) and reads tunnel and BGP state |
| `01-vpn/main.tf` | Providers and variables (regions, address spaces, ASNs, sizes) |
| `01-vpn/azure.tf` | VNet, subnets, NSG, VM |
| `01-vpn/oci.tf` | VCN, subnet, security list, bastion, SSH key, VM |
| `01-vpn/vpn.tf` | Both sides of the VPN: Azure public IPs and active-active gateway, DRG, CPE objects, IPSec connections, tunnel settings, local network gateways and connections |
| `01-vpn/outputs.tf` | What the scripts read: VM IPs, connection names, tunnel IDs |
| `01-vpn/scripts/web.sh.tpl` | Startup script: "Hello from Azure / OCI" on port 80 |
| `make_diagram.py` | Draws `architecture-{light,dark}.svg` |

## Notes from building it

* **Oracle's guide is one tunnel by construction.** Active-active off
  means one Azure IP, so one CPE and one IPSec connection, whose second
  tunnel the guide leaves on static routing, unused. Redundancy needs a
  second Azure IP, which only active-active gives you.
* **No placeholder needed.** Azure's gateway public IPs are their own
  resources and exist in seconds, long before the gateway. OCI's CPE
  objects and IPSec connections are built from them while the gateway is
  still deploying, and OCI's tunnels are configured before Azure's first
  IKE packet arrives.
* **OCI checks a tunnel's two BGP addresses share a subnet.** Trying the
  addresses a full four-tunnel mesh would need (Oracle 169.254.21.2/30,
  Azure instance 1 at 169.254.22.1/30) on a spare tunnel fails with
  `169.254.21.2/30 is not in the same subnet as 169.254.22.1/30.` One Azure
  local network gateway has one BGP peer address, so two disjoint tunnels
  is as far as BGP goes.
* **Azure lags OCI by a minute or two.** OCI showed both tunnels and both
  BGP sessions UP while Azure still reported the connections `Unknown`;
  `apply.sh` waits for both sides.
* **Azure lists each Oracle BGP peer twice**, once per gateway instance:
  `Connected` from the paired instance, `Connecting` from the other one,
  which has no tunnel to that headend. `validate.sh` counts a peer as up
  when either line is `Connected`.
* **Teardown is about 13 minutes, and the gateway is most of it.** Two
  recorded runs took 12m36s and 12m37s for all 34 resources; deleting the
  Azure VPN gateway took 9m43s both times. Right after a destroy, Azure's
  tag search can still list the deleted VM's OS disk for a minute or so;
  the resource group is already gone, so it is index lag, not a leftover.
* **Azure locks the VNet while the gateway deploys.** A NIC or NSG change
  started alongside it waits the full 20+ minutes, so the VM side is built
  first (phase 1) and the gateway after it.
* **A targeted `terraform apply` skips outputs that reference no targeted
  resource.** `oci_region` was a plain variable, so phase 1 never wrote
  it and the first Bastion SSH failed. It now references the bastion.
* **OCI's Ubuntu images block port 80 on the VM itself.** They ship an
  iptables policy that rejects everything but SSH and ping, on top of the
  VCN's security list. The startup script opens port 80.
* **OCI tags every resource with its creator's login**
  (`Oracle-Tags.CreatedBy`). A printed destroy plan lists those tags, so
  `destroy.sh` saves the plan and applies it without printing it.
