# Addresses, Providers, HA, and Routes Example

This example replaces hand-written NixOS networking from the earlier examples
with the ClusterConfig network model: a declared subnet, interface addresses, a
keepalived VIP, subnet-owned gateways and routes, membership route overrides, and
node-local `hostRoutes`.

The earlier examples kept `networking.defaultGateway` from plain NixOS modules;
here the default route is a subnet route owned by the `lan` network.

## Prerequisites

- A Linux host with Nix and flakes enabled.
- Three VMs that you can deploy to:
  - vm0: `192.168.122.200`
  - vm1: `192.168.122.201`
  - vm2: `192.168.122.202`
- An `eth0` interface per VM on the libvirt default NAT network (`virbr0`).
- Host NAT, so the VMs can download packages during deployment. See the
  [Simple Cluster example](../01-simpleCluster/readme.md#host-nat).
- The test SSH private key added to your SSH agent:

  ```bash
  ssh-add ../00-exampleConfigs/secrets/sshKey
  ```

## What You Will Learn

- How to declare a subnet network and attach nodes to it
- How to declare addresses with the `interface` provider instead of writing
  `networking.interfaces` by hand
- How cluster-scope addresses differ from node addresses
- What a gateway is and how literal gateways, named addresses, and tag selectors
  differ
- How subnet gateways and routes are declared once and inherited by members
- Where per-node route overrides live and how to disable or patch a route
- How `deployment.targetHost` can be a literal hostname/IP or a node address
  selector
- What keepalived, VRRP, and a virtual IP (VIP) provide for a service
- When node-local `hostRoutes` are appropriate for advanced routing cases

## Concepts you will meet

| Concept | Meaning in this example |
| --- | --- |
| **subnet network** | One L3 prefix and one address family, declared as the built-in `subnet` network type. `lan` is a local subnet; `storage` is destination-only. |
| **membership** | A node's declaration under `network.networks.<name>`. It attaches the node to the network and holds its addresses, keepalived participation, and route overrides. |
| **address provider** | The provider that supplies an address. `interface` writes interface configuration; `known` records an address without configuring an interface; `keepalived` manages a moving VIP. |
| **gateway** | The next-hop router address on a subnet, used by a route to reach another prefix. A gateway can be a literal router IP or selected from network addresses by name or tag. |
| **route** | A destination prefix plus a gateway and optional attributes such as `metric`. Subnet routes are inherited by network members and can be disabled or patched per membership. |
| **keepalived / VRRP / VIP** | keepalived uses the VRRP protocol to elect one active node for a virtual IP. If that node fails, another node takes the VIP over. It provides an address, not routing or forwarding. |
| **tags / visibility** | Tags are selectors used by gateways, routes, endpoints, and other references. `intents.visibility` is semantic metadata about the expected audience; it does not create firewall or routing rules. |
| **deployment target** | `deployment.targetHost` is the SSH target used by deploy/create/format tooling. It can be a literal hostname/IP or a selector against this node's own resolved addresses; it is not an address declaration itself. |

## The network model

Declare the subnet once at cluster scope. Providers at cluster scope live inside
the network declaration, so bookkeeping addresses and the VIP belong to the same
network as the routes that use them:

```nix
# Full path inside the `clusterConfig` configuration: the `example` cluster.
domain.clusters.example.network.networks.subnet = {
  lan = {
    addressType = "ipv4";
    cidr = "192.168.122.0/24";

    gateways = {
      # A literal router address on the LAN. This is a routing next hop, not a
      # service address; no cluster address is required for it.
      default = { ip = "192.168.122.1"; };

      # A tag selector. It resolves to the cluster address below with matching
      # tag. `{ address = "gateway-backup"; }` would select the same address.
      backup = { tags = [ "uplink-backup" ]; };
    };

    routes = {
      default = {
        destination = "0.0.0.0/0";
        gateway = "default";
      };

      # Higher metric means less preferred. Metrics are route preference, not
      # health-based failover.
      default-backup = {
        destination = "0.0.0.0/0";
        gateway = "backup";
        metric = 200;
      };

      # Destination selectors can name another subnet and use its CIDR.
      storage = {
        destination = { network = "storage"; };
        gateway = "default";
      };
    };

    # This is a cluster-scope address: with `known` it is recorded in `lan` but is not
    # configured on any interface. Here it backs the `backup` gateway selector.
    known.addresses.gateway-backup = {
      address = "192.168.122.2";
      tags = [ "uplink-backup" ];
      intents.visibility = "node"; # semantic metadata, not a firewall rule
    };

    keepalived.api = {
      authPass = "example"; # demo shared VRRP secret
      addresses.vip = {
        address = "192.168.122.100";
        tags = [ "api" ];
      };
    };
  };

  # Destination-only subnet: no members, gateways, or routes of its own.
  # The `storage` route above uses this CIDR through { network = "storage"; }.
  storage = {
    addressType = "ipv4";
    cidr = "10.50.0.0/16";
    tags = [ "storage" ];
  };
};
```

Each node joins `lan` by declaring a membership with the same network name.
The membership path is important: it lives under
`network.networks.lan`, not directly under `network`:

```nix
domain.clusters.example.machines.vm0.network.networks.lan = {
  interface.eth0.addresses.primary = {
    address = "192.168.122.200";
  };

  keepalived.api = {
    interface = "eth0";
  };
};
```

The `interface` provider writes `networking.interfaces.eth0` for you. The
network supplies the address type and `prefixLength = 24`; the declaration must
not repeat them. The presence of `network.networks.lan` is what attaches the
node to `lan`.

## Gateways: literal, address name, or tag selector

A route needs a **gateway**: the next-hop router that can forward traffic for
the route's destination. The gateway must be reachable on the route's subnet.
The `subnet` network type accepts three gateway forms:

| Form | Example | Meaning |
| --- | --- | --- |
| Literal IP | `default = { ip = "192.168.122.1"; };` | A fixed router address on the subnet. It must lie inside the subnet CIDR. It does not need a cluster address entry. |
| Address name | `router = { address = "gateway-backup"; };` | Selects a named address in the same network. It may be a node address or a cluster-scope address such as a keepalived VIP. |
| Tag selector | `backup = { tags = [ "uplink-backup" ]; };` | Selects the address in the same network that carries all listed tags. It must resolve to exactly one address on each node using the route. |

Gateways are routing concepts, not service addresses. It is normal for a router
to be a literal IP such as `192.168.122.1` and to have no ClusterConfig address
declaration at all. In this example the `backup` gateway uses a tag selector and
a `known` address only to demonstrate how a gateway can reference an address
owned by the cluster; declaring every gateway as a cluster address is not
required.

ClusterConfig records and resolves gateways, but it does not configure the
router, enable IP forwarding or NAT, or check whether a router is alive. A
route's `metric` expresses preference between routes; it is not health-based
failover.

## The VIP, keepalived, and the API endpoint

keepalived is a daemon that implements the VRRP protocol. For a
**virtual IP (VIP)**, the nodes running keepalived elect one active owner while
the others stay ready as backups. If the owner fails, another node takes over
the VIP. In this example, `keepalived.api` is declared once on the `lan` subnet
with the VRRP password and the VIP address; each node opts into the VRRP
instance inside its `lan` membership:

```nix
domain.clusters.example = {
  network.networks.subnet.lan.keepalived.api = {
    authPass = "example"; # demo secret; use a real secret in production
    addresses.vip = { address = "192.168.122.100"; };
  };

  # vm0 opts in as VRRP instance
  machines.vm0.network.networks.lan.keepalived.api = {
    interface = "eth0";
  };
};
```

The VIP becomes a cluster address in the `lan` network. The API endpoint
selects that address and binds a wildcard listener because the VIP can move
between nodes:

```nix
domain.clusters.example = {
  services.api.endpoints.exposes.ip.http = {
    address = { cluster = "vip"; };
    bind = "any";
  };
};
```

The endpoint catalogue in the flake (`extensions.clusterServices.api`) defines
the port (`8443`), protocol, names, and serving roles. `bind = "any"` is
normalized to a family map with `ipv4.address = "0.0.0.0"`; `apiHttpModule`
reads that resolved bind and the endpoint port when it starts the HTTP server.
The service is therefore ready on every node and serves traffic when a node
owns the VIP. keepalived moves the address; it does not proxy or forward the
API traffic itself.

## Node names and `/etc/hosts`

The `simple-dns` service in this example turns the cluster's managed names into
`networking.extraHosts`, so every node gets static `/etc/hosts` entries for:

- each node's canonical FQDN, such as `vm2.example.com`;
- each node's declared short alias (`vm0`, `vm1`, `vm2`) from
  `network.name.dns.aliases`; and
- endpoint names, such as canonical `api.example.com` and alias `api.internal`.

A typical snippet on `vm0` is:

```text
127.0.0.1 localhost
::1 localhost
127.0.0.2 vm0.example.com vm0
192.168.122.100 api.example.com
192.168.122.100 api.internal
192.168.122.200 vm0
192.168.122.200 vm0.example.com
192.168.122.201 vm1
192.168.122.201 vm1.example.com
192.168.122.202 vm2
192.168.122.202 vm2.example.com
```

The `127.0.0.2` line is NixOS's local hostname entry. Because the `files` NSS
source runs before DNS, `getent hosts vm2` or `ping vm2` resolves from
`/etc/hosts` to `192.168.122.202` even when another NIC has a DHCP lease and the
DHCP DNS server also knows the machine by its short name. Without the alias,
bare `vm2` would fall through to DNS and could resolve to that DHCP address
instead. Short node aliases are opt-in; the flake declares them with
`network.name.dns.aliases = [ "vmN" ]`.

## Routes

Routes are owned by the subnet network type. A route declaration has a
destination and a gateway; it is declared in the subnet's `routes` map and is
then inherited by every node that joins that network.

The two route locations used in this example are:

| What | Full path |
| --- | --- |
| Subnet route declaration | `domain.clusters.example.network.networks.subnet.lan.routes.<routeName>` |
| Per-node membership override | `domain.clusters.example.machines.<node>.network.networks.lan.routes.<routeName>` |

Route destinations can be a CIDR literal or a subnet selector:

```nix
domain.clusters.example.network.networks.subnet.lan.routes = {
  # Exact destination prefix using the subnet's gateway.
  external = {
    destination = "203.0.113.0/24";
    gateway = "default";
  };

  # Select the CIDR of the `storage` subnet by name.
  storage = {
    destination = { network = "storage"; };
    gateway = "default";
  };
};
```

The `lan` routes from the earlier snippet (`default`, `default-backup`, and
`storage`) are inherited by vm0, vm1, and vm2 because each joins `lan`. The
framework realizes them through a generated systemd oneshot and marks them with
its private `proto` value; it does not set NixOS `networking.defaultGateway`.

The `proto 240` marker also isolates the framework's routes from other routing
sources. For example, a DHCP lease on another NIC may add a `proto dhcp` default
route with a higher metric. The framework flushes only `proto 240`, so those
routes survive, while `ip -4 route show proto 240` shows only the routes declared
here. Because the framework primary default route has metric `0` and the backup
has metric `200`, both take precedence over a DHCP fallback at metric `1003`.

### Overriding routes on one node

A membership can disable or shallow-patch an inherited route. The override
belongs inside the node's network membership, not at the node's `network.routes`
or as a new cluster-level network declaration. The full shape is
`machines.<node>.network.networks.lan.routes.<name>`:

```nix
# The membership block is the parent; route overrides are inside it.
domain.clusters.example.machines.vm0.network.networks.lan = {
  interface.eth0.addresses.primary = {
    address = "192.168.122.200";
  };

  keepalived.api = {
    interface = "eth0";
  };

  routes = {
    # Disable the inherited backup default route on this node only.
    default-backup = null;

    # Shallow-patch the inherited storage route for this node.
    storage = { metric = 300; };
  };
};
```

The example flake uses this mechanism on vm2: inside
`domain.clusters.example.machines.vm2.network.networks.lan` it sets
`routes.default-backup = null;`, so vm2 keeps only the primary default route
while vm0 and vm1 inherit both default routes. The same override can also be
written with a nested attribute path:

```nix
domain.clusters.example.machines.vm1.network.networks.lan.routes.storage = {
  metric = 300;
};
```

Route validation rejects duplicate `(destination, metric)` pairs, routes that
capture a node's own connected prefix unless explicitly allowed, and a
framework default route combined with NixOS `networking.defaultGateway`.
Keepalived VIPs and metrics do not change those rules. See
[Routes](../../doc/Routes.md) for the complete field and guard reference.

## Node-local routes with `hostRoutes`

`hostRoutes` is an advanced, node-local escape hatch for routing cases that do
not fit the subnet route model. It is aimed at readers who are comfortable with
Linux routing tables and `ip route` semantics. For ordinary destinations reached
through a gateway on a declared subnet, use subnet routes instead; `hostRoutes`
is for cases that need host-specific literal next hops, explicit devices, or
link-scope behavior.

Use `hostRoutes` when you need one of these forms:

- a literal next hop on the local link for a prefix managed outside
  ClusterConfig;
- an off-link literal next hop plus an explicit egress device (the framework
  derives `onlink`); or
- a link-scope route with only a device and no gateway.

`hostRoutes` is declared per machine at
`machines.<node>.network.hostRoutes`, alongside `network.networks`, and is
node-scope only. It does not support the address-name or tag next-hop selectors
used by subnet gateways. The framework still realizes it through the same route
engine and guards as subnet routes, so duplicate destinations/metrics and
conflicts with network routes are still detected. Dynamic routing protocols and
policy-routing tables are outside this example's scope.

```nix
domain.clusters.example.machines.vm0.network.hostRoutes = {
  # Literal on-link next hop on the LAN for a prefix managed outside
  # ClusterConfig.
  lab = {
    destination = "10.99.0.0/16";
    via = { ip = "192.168.122.1"; };
  };

  # Off-link next hop (not in 192.168.122.0/24) plus an explicit device.
  # `onlink` is derived so the kernel can reach the next hop through eth0.
  offlink = {
    destination = "10.9.0.0/16";
    via = {
      ip = "203.0.113.9";
      device = "eth0";
    };
  };

  # Link-scope route with no gateway: 10.60.0.0/16 is directly reachable
  # through eth0.
  local = {
    destination = "10.60.0.0/16";
    via = { device = "eth0"; };
  };
};
```

The flake declares the same `hostRoutes` on each VM to keep each node
self-contained. In a real cluster these routes are often host-specific; declare
only the routes that the particular machine needs. See
[Routes: node-local escape hatch](../../doc/Routes.md#node-local-route-escape-hatch)
for the full `hostRoutes` contract.

## Deployment

The three VMs from the previous example are already installed. Deploy the new
configuration to them:

```bash
nix run .#example.vm0.deploy
nix run .#example.vm1.deploy
nix run .#example.vm2.deploy
```

Or use the helper script: `bash deploy.sh`

`deploy` runs `nixos-rebuild switch` on each existing target.

`deployment.targetHost` configures the SSH target used by `deploy`, `create`,
and `format`. It accepts a literal hostname/IP, a node-scope address selector,
or `null` to disable remote deployment:

```nix
domain.clusters.example.machines.vm0.deployment.targetHost = { address = "primary"; };
domain.clusters.example.machines.vm1.deployment.targetHost = { tags = [ "deploy" ]; };
domain.clusters.example.machines.vm2.deployment.targetHost = "192.168.122.202";
# domain.clusters.example.machines.someNode.deployment.targetHost = null;
```

Address selectors resolve against the node's own resolved addresses and must
match exactly one IP address. Cluster/VIP addresses and addresses belonging to
other nodes are not eligible because a deployment target must identify one
concrete node. Literals remain useful for explicit hostnames/IPs or
external/bastion aliases. `deployment.targetHost` is a deployment setting that
consumes the network model; it is not itself an address declaration. The flake
demonstrates all three forms: vm0 selects its primary address by name, vm1 tags
its primary address `deploy` and selects it by tag, and vm2 keeps a literal.

## Test

Verify the framework routes, default routes, VIP ownership, short names, and
API:

```bash
# The framework-owned routes on vm0
ssh root@192.168.122.200 "ip -4 route show proto 240"

# The framework default routes only (proto 240)
ssh root@192.168.122.200 "ip -4 route show default proto 240"

# The VIP is owned by exactly one node
ssh root@192.168.122.200 "ip -4 addr show eth0 | grep 192.168.122.100 || echo 'vm0 does not own the VIP'"
ssh root@192.168.122.201 "ip -4 addr show eth0 | grep 192.168.122.100 || echo 'vm1 does not own the VIP'"
ssh root@192.168.122.202 "ip -4 addr show eth0 | grep 192.168.122.100 || echo 'vm2 does not own the VIP'"

# Short node name resolves through /etc/hosts
ssh root@192.168.122.200 "getent hosts vm2"

# The API answers on its endpoint name
ssh root@192.168.122.202 "curl -sS -o /dev/null -w '%{http_code}\n' http://api.example.com:8443/"
```

Expected results:

- The first command prints the two default routes plus four non-default routes:

  ```text
  default via 192.168.122.1 dev eth0
  default via 192.168.122.2 dev eth0 metric 200
  10.9.0.0/16 via 203.0.113.9 dev eth0 onlink
  10.50.0.0/16 via 192.168.122.1 dev eth0
  10.60.0.0/16 dev eth0 scope link
  10.99.0.0/16 via 192.168.122.1 dev eth0
  ```

  Because the command filters by `proto 240`, every shown line is
  framework-owned; `iproute2` omits the matching `proto` field from the output.
  The exact order and optional `scope link` wording can vary by `iproute2`
  version.

- The second command prints only the two framework default routes shown above.
  Without the filter, `ip -4 route show default` shows those lines with
  `proto 240` and may also show a `proto dhcp` route with a higher metric such
  as `1003` if another NIC uses DHCP; that is foreign state and is intentionally
  not managed by this example.
- Exactly one of the three VIP commands prints an `inet 192.168.122.100/24`
  line. The others print `does not own the VIP`; keepalived elects one owner and
  moves the VIP on failover.
- `getent hosts vm2` prints `192.168.122.202 vm2`.
- The curl command prints `200`.

Or run all tests with readable output and assertions: `bash test.sh`

## What's Next

- [Example 07](../07-kubernetes/) — Kubernetes (deferred to a later phase)
- [Example 05](../05-serviceEndpoints/) — the previous example

## Further Reading

- [Routes](../../doc/Routes.md)
- [Node addresses](../../doc/NodeAddresses.md)
- [Address providers](../../doc/AddressProviders.md)
- [Cluster networks](../../doc/ClusterNetworks.md)
- [Service endpoints](../../doc/ServiceEndpoints.md)
