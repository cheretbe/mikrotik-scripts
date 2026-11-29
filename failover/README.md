### TODO

* Review how settings are applied. Settings are globals that outlive `failover_settings`: a
  setting removed from it keeps its old value until reboot or
  `/system script environment remove [find name~"^failover"]`, so the new default never applies.
* Review installation. `install.yml` needs a local checkout of this repo on the Ansible host, but
  downloads the script files from GitHub (`ms_install_branch`), so local changes can't be installed
  without pushing them first.
* `failover_check.rsc` reads its version from `[flash/]failover/version.txt`, but the installer puts
  files in `[flash/]scripts/failover/` and writes `git_commit_sha.txt`, so installed routers show
  `Version UNKNOWN`.

### Maintenance

```
:put [/file get scripts/failover/git_commit_sha.txt contents]
/log print where (topics="script;warning" or topics="script;info") and message~"Failover"

:global failoverWan1PrevState -1
:global failoverWan2PrevState -1
```

### Tests

```shell
task test
```

#### Router setup

RouterOS 7 syntax. Interfaces are assumed to be named `wan1` and `wan2`.

##### Required

Each WAN gets a loopback address that is always routed through that WAN. The script pings from
these addresses.

```
/interface bridge
add name=loopback-force-wan1
add name=loopback-force-wan2
/ip address
add address=172.19.10.1/32 interface=loopback-force-wan1
add address=172.19.10.2/32 interface=loopback-force-wan2

/routing table
add name=wan1 fib
add name=wan2 fib
# gateway is an IP address for Ethernet WANs, the interface name for PPPoE/LTE
/ip route
add dst-address=0.0.0.0/0 gateway=wan1 routing-table=wan1 distance=30 comment="Force wan1"
add dst-address=0.0.0.0/0 gateway=wan2 routing-table=wan2 distance=30 comment="Force wan2"
/routing rule
add action=lookup-only-in-table routing-mark=wan1 table=wan1
add action=lookup-only-in-table routing-mark=wan2 table=wan2

/ip firewall mangle
add chain=output src-address=172.19.10.1 action=mark-routing new-routing-mark=wan1 passthrough=no comment="Force wan1 test connections to be routed through wan1"
add chain=output src-address=172.19.10.2 action=mark-routing new-routing-mark=wan2 passthrough=no comment="Force wan2 test connections to be routed through wan2"
/ip firewall nat
add chain=srcnat src-address=172.19.10.1 out-interface=wan1 action=masquerade comment="NAT wan1 test connections"
add chain=srcnat src-address=172.19.10.2 out-interface=wan2 action=masquerade comment="NAT wan2 test connections"
```

##### Optional: reply through the WAN a connection came in on

Without these rules, connections that arrive on the non-default WAN are answered through the
default one. The first four rules cover connections to the router itself, the last four cover
port forwards (replace `lan-bridge` with the LAN interface). They reuse the tables, routes and
routing rules from above.

```
/ip firewall mangle
add chain=input in-interface=wan1 connection-state=new action=mark-connection new-connection-mark=wan1-input comment="Mark input connections from WAN1"
add chain=input in-interface=wan2 connection-state=new action=mark-connection new-connection-mark=wan2-input comment="Mark input connections from WAN2"
add chain=output connection-mark=wan1-input action=mark-routing new-routing-mark=wan1 passthrough=no comment="Force output connections originated from WAN1 to be routed through WAN1"
add chain=output connection-mark=wan2-input action=mark-routing new-routing-mark=wan2 passthrough=no comment="Force output connections originated from WAN2 to be routed through WAN2"
add chain=forward in-interface=wan1 out-interface=lan-bridge connection-state=new action=mark-connection new-connection-mark=wan1-pfw passthrough=no comment="Mark connections forwarded from WAN1"
add chain=forward in-interface=wan2 out-interface=lan-bridge connection-state=new action=mark-connection new-connection-mark=wan2-pfw passthrough=no comment="Mark connections forwarded from WAN2"
add chain=prerouting in-interface=lan-bridge connection-mark=wan1-pfw action=mark-routing new-routing-mark=wan1 passthrough=no comment="Force connections originated from WAN1 to be routed through WAN1"
add chain=prerouting in-interface=lan-bridge connection-mark=wan2-pfw action=mark-routing new-routing-mark=wan2 passthrough=no comment="Force connections originated from WAN2 to be routed through WAN2"
```

* Keep them above any other `mark-routing` rules in the mangle table.
* Fasttrack bypasses the prerouting pair, so port-forward replies would follow the default route.
* WireGuard is not covered, see below.

##### Optional: pin WireGuard to one WAN

WireGuard takes the route and the source address of its packets from the main table, before
mangle can mark them. A listener that peers reach on the non-default WAN (wan1 in this example)
replies from the other WAN's address; the peers roam to it and the tunnel flaps.

```
/routing rule
add src-address=<wan1 address>/32 action=lookup table=main min-prefix=1 comment="WG on wan1: specific routes in main first"
add src-address=<wan1 address>/32 action=lookup table=wan1 comment="WG on wan1: packets from the wan1 address leave through wan1"
/ip firewall filter
add chain=output protocol=udp src-port=<WG listen ports> out-interface=wan2 action=drop comment="Output - Never send Wireguard through WAN2"
```

* The `min-prefix=1` rule has to be above the `table=wan1` one. Without it LAN clients can't
  reach the router's wan1 address.
* The output drop keeps peers from roaming to the wan2 address while wan1 is down. Without it
  the tunnel needs up to 1.5 minutes to recover after wan1 comes back.

If wan1 is PPPoE with a dynamic address, a dedicated PPP profile keeps the rules current
(switching the client to it reconnects wan1 once):

```
/ppp profile add name=wan1-wg-rules change-tcp-mss=yes on-up=":local addr (\$\"local-address\" . \"/32\"); :foreach r in=[/routing rule find comment~\"^WG on wan1\"] do={ :if ([:tostr [/routing rule get \$r src-address]] != \$addr) do={ /routing rule set \$r src-address=\$addr } }"
/interface pppoe-client set wan1 profile=wan1-wg-rules
```

#### Installation

```shell
# For 'develop' branch
# -e ms_install_branch=develop
ansible-playbook ~/mikrotik-scripts/failover/install.yml -l router
```

Ansible-managed settings example:
```yaml
ms_failover_script_settings:
  failoverWan1PingSrcAddress: '"172.19.10.1"'
  failoverWan2PingSrcAddress: '"172.19.10.2"'
  # failoverPingTargets: ""
  failoverRecoverCount: 5
```

```shell
# Apply settings
ansible-playbook ~/mikrotik-scripts/failover/update_settings.yml -l router
```

#### Configuration options

A check stops pinging as soon as its result is known: a host after `failoverMinPingReplies` replies
(or once it can no longer get them), a route after `failoverMaxFailedHosts` failed hosts (or once
the remaining hosts can no longer reach that number).

```
:global failoverWan1DefaultRoute [/ip route find dst-address=0.0.0.0/0 and gateway="wan" and !routing-mark]
:global failoverWan2DefaultRoute [/ip route find dst-address=0.0.0.0/0 and gateway=192.168.7.6 and !routing-mark]
:global failoverSwitchRoutes true
```

| Option                     | Required  | Default<br>Value   | Description |
| -------------------------- | --------- | ------------------ | ----------- |
| failoverWan1PingSrcAddress | yes       |                    | Source IP address to use as packets<br>source for wan1 tests |
| failoverWan2PingSrcAddress | yes       |                    | Source IP address to use as packets<br>source for wan2 tests |
| failoverSwitchRoutes       | no        | `false`            | Automatically swap distances for routes,<br>specified in `failoverWan1DefaultRoute`<br>and `failoverWan1DefaultRoute` variables<br>when one of gateways go down or up |
| failoverPreferWan2         | no        | `false`            | Use wan2 as main route and wan1 as a<br>backup (used only when<br>`failoverSwitchRoutes=true`) |
| failoverWan1DefaultRoute   | no        |                    | Search query that unambiguously identifies<br>default route via wan1 gateway<br>(required when `failoverSwitchRoutes=true`)|
| failoverWan2DefaultRoute   | no        |                    | Search query that unambiguously identifies<br>default route via wan2 gateway<br>(required when `failoverSwitchRoutes=true`)|
| failoverPingTargets        | no        | {"`1.1.1.1`";<br>"`1.0.0.1`";<br>"`8.8.8.8`";<br>"`8.8.4.4`";<br>"`77.88.8.8`";<br>"`77.88.8.1`";<br>"`9.9.9.9`";<br>"`149.112.112.112`";<br>"`208.67.222.222`";<br>"`208.67.220.220`";<br>"`198.41.0.4`";<br>"`193.0.14.129`";<br>"`199.7.83.42`";<br>"`192.5.5.241`"} | List of IP addresses to ping during test: Cloudflare, Google, Yandex, Quad9 and OpenDNS public DNS, root servers a, k, l and f |
| failoverPingTries          | no        | `5`                | Number of packets to send during single host test |
| failoverMinPingReplies     | no        | `2`                | Minimal number of ping replies for a single<br>host to consider it up |
| failoverMaxFailedHosts     | no        | `5`                | Number of failed hosts at which<br>a route is considered down |
| failoverRecoverCount       | no        | `30`               | Minimal successive count of successful<br>test after a fail to consider<br>a route as up again |
| failoverWan1PingTimeout    | no        | `00:00:00.500`     | If no responce is received within specified<br>time, single ping attempt<br>is considered failed for wan1 |
| failoverWan2PingTimeout    | no        | `00:00:00.500`     | If no responce is received within specified<br>time, single ping attempt<br>is considered failed for wan2 |
