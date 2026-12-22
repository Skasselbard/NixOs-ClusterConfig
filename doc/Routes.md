# Routes

> **Status:** implemented in Phase 8 of the [migration plan](NetworkModelMigrationPlan.md).
> Routes are a **network-type property**, not a framework-global `network.routes` concept. The
> built-in `subnet` network type owns gateways and routes; the framework retains a reusable
> route-realization engine and a low-level node `hostRoutes` escape hatch. This design supersedes
> the Phase 7 cluster/node route model and minimal cluster-network model.

A **route** is an entry in a node's forwarding table: a destination prefix, a next hop, and
attributes that influence selection. A **gateway** is the next hop of a route, usually the
router address on the local subnet/segment. A gateway is not a service cluster address and is
not a property of the destination network.

Routes answer “how does this node reach a prefix it is not attached to?”. Addresses answer
“which IP exists on this node or cluster?”, endpoints answer “where is this service?”, and names
answer “what is this thing called?”.

## Terminology

| Term | Meaning |
| --- | --- |
| **subnet** | one L3 prefix and one address family; the built-in `subnet` network type |
| **segment** | L2 link/broadcast domain; in the common case one subnet maps to one segment |
| **gateway** | router IP on a subnet, used as a route next hop |
| **route** | destination + gateway + attributes, owned by a network type |
| **membership** | nodes attached to a network; receives that network's routes |

A gateway must be on-link in the subnet where the route is declared. The subnet therefore owns
the gateways and routes; the cluster does not declare a global gateway.

## Ownership: routes belong to network types

The framework has no intrinsic cluster `network.routes` schema. Network types are extension
points; the built-in `subnet` type declares `gateways` and `routes` as its payload options and
resolves them per node. Other network types may omit routes or define their own routing model.

The framework supplies the reusable **route-realization engine**:

- a systemd oneshot (`Type = oneshot`, `RemainAfterExit = true`) wanted by
  `multi-user.target` and ordered after `network-pre.target` and before
  `network.target`, so it starts both on boot and when newly added by `nixos-rebuild switch`,
- a private `proto` ownership marker and scoped pre-flush,
- an on-link/device readiness gate with bounded retries,
- independent per-route application with collection of failures,
- quoted argument rendering and pattern validation,
- own-subnet, duplicate `(destination, metric)`, and framework-vs-NixOS default-gateway guards.

A network type produces normalized route records and asks the engine to realize them on the
nodes participating in that network. The engine does not define how routes are declared; the
network type does.

## Subnet gateways and routes

Built-in `subnet` network declaration (see also [Cluster Networks](ClusterNetworks.md)):

```nix
clusters.example.network.networks.subnet.lan = {
  addressType = "ipv4";
  cidr = "192.168.122.0/24";

  gateways = {
    default = { ip = "192.168.122.1"; };
    router = { address = "router-vip"; };
    backup = { tags = [ "uplink-router" ]; };
  };

  routes = {
    default = {
      destination = "0.0.0.0/0";
      gateway = "default";
    };

    default-backup = {
      destination = "0.0.0.0/0";
      gateway = "backup";
      metric = 200;
    };

    storage = {
      destination = { network = "storage"; };
      gateway = "default";
    };
  };
};

clusters.example.network.networks.subnet.storage = {
  addressType = "ipv4";
  cidr = "10.50.0.0/16";
  tags = [ "storage" ];
};
```

### Gateways

A subnet gateway is a named next-hop router. Forms:

| Form | Meaning |
| --- | --- |
| `{ ip = "192.168.122.1"; }` | literal host IP; must lie inside the subnet CIDR and match its address type |
| `{ address = "router-vip"; }` | address name in the same network (node or cluster address) |
| `{ tags = [ "uplink-router" ]; }` | tag selector in the same network; must resolve to exactly one address |

Address/tag gateway selectors are resolved **per node** against addresses belonging to that
network:

- node-scope addresses on the node being configured,
- cluster-scope addresses in the network (for example a keepalived router VIP),
- excluding standalone/external addresses and addresses of another network.

A node-scope gateway name can therefore select different router addresses on different nodes;
a cluster address selects the same address on every member. A keepalived VIP is usable as a
gateway when a router service actually forwards traffic. ClusterConfig does not enable IP
forwarding, NAT, firewall policy, or health checking and does not verify that the gateway is a
router.

A gateway selector that does not resolve on a node using the route is an error, unless that node
disables or overrides the route in its membership. Multiple gateways are simply multiple named
entries. Route `metric` expresses preference; route `nexthops` express load sharing. Metrics are
not liveness monitoring or automatic failover.

### Destinations

A subnet route destination is:

- a CIDR literal matching the subnet's address type/family (`0.0.0.0/0` for IPv4 default,
  `::/0` for IPv6 default), or
- `{ network = "storage"; }` / `{ network = { tags = [ ... ]; }; }` selecting subnet networks of
  the same address type. Each selected subnet contributes its CIDR as a route destination.
  Destination tags are the framework-managed network `tags`, so they are consistent across
  network types.

A bare cluster name is not a destination. A destination CIDR outside the cluster can be written
literally; a named subnet must exist. Routes on an IPv4 subnet use IPv4 destinations and
gateways; IPv6 routes belong to IPv6 subnets. Dual-stack nodes have two subnets and declare v4
and v6 routes independently.

### Route fields and validation

- `destination` required; CIDR literal or subnet selector; family must match the subnet
  address type.
- `gateway` required unless `nexthops` is used. `nexthops` entries reference named gateways; the
  realized route is one multipath route.
- `metric` optional; distinct metrics express default-route preference.
- `type` is `unicast` only; other route types are out of scope.
- `options` is an allowlist (for example `scope`, `src`, `mtu`, `advmss`); `table`,
  `onlink`, `via`, `dev`, `nexthop`, and `proto` are rejected. `table`/policy routing stays
  deferred with `rules`.
- A route cannot capture one of the node's own connected prefixes unless explicitly allowed at
  node scope; two realized routes with the same `(destination, metric)` are rejected.
- Literal gateway must be a host address inside the subnet CIDR; address/tag gateway must be a
  member address of the same network and type; exactly one match per node.

## Network membership binding

A route declared on a subnet is realized on every node that is a member of that network:

```nix
machines.vm0.network.networks.lan = {
  interface.eth0.addresses.primary = {
    address = "192.168.122.200";
  };

  routes = {
    default = null;                  # do not inherit the subnet default route
    storage = { metric = 300; };     # patch the inherited route for this node
  };
};
```

Rules:

- Declaring `network.networks.<name>` attaches the node to the network even if it declares no
  address (DHCP/SLAAC/route-only cases).
- A node receives all routes defined by every network it is a member of.
- `routes.<name> = null` disables that inherited route on this node.
- `routes.<name> = { ... }` shallow-patches the inherited route declaration for this node.
- A node in multiple networks with default routes must disable or patch the extra default route
  (for example because DHCP already supplies one); otherwise the duplicate-route guard errors.
- A network with no members realizes no routes; a route with no matching gateway on a member is
  an error unless overridden.

## Node-local route escape hatch

Routes that are genuinely host-local and do not fit the subnet model use a separate low-level
`hostRoutes` surface:

```nix
machines.vm0.network.hostRoutes.offlink = {
  destination = "203.0.113.0/24";
  via = {
    ip = "198.51.100.1";
    device = "eth0";
  };
};

machines.vm0.network.hostRoutes.local = {
  destination = "10.60.0.0/16";
  via = { device = "eth0"; }; # link-scope, local reachability, not a gateway
};
```

`hostRoutes` is node-scope only and explicitly outside the network-type abstraction. It supports
literal `via.ip`, optional `device`, link-scope `device`-only routes, off-link `via.ip` +
`device` with derived `onlink`, `metric`, `nexthops`, `type = "unicast"`, the allowlisted
`options`, and `allowConnected` for intentional own-subnet captures. It does not support
address/tag next-hop selectors; those belong to subnet gateways. It shares the framework
realization engine and guards with network routes, so conflicts between inherited and host
routes are still detected.

Off-link and link-scope routes are deliberately not modeled as cluster routes: cluster routes
are network-type routes using gateways on the local subnet.

## Realization and safety

- One framework-owned systemd oneshot realizes all framework routes for a node; it writes neither
  `networking.interfaces` nor `systemd.network.networks`.
- On networkd, `systemd.network.config.networkConfig.ManageForeignRoutes = false` is set so
  networkd does not flush framework routes; this is a documented global side effect.
- **Ownership:** routes carry a private `proto` marker; the pre-flush deletes only framework
  routes in the main table (`proto`, `table` scoped). Foreign/operator/keepalived/routing-daemon
  routes survive. A renamed/removed declaration is cleaned up on activation; stop is idempotent.
- **Failure isolation:** a faulty route must not remove or prevent the default route. The unit
  waits within a bounded window for on-link resolvability or device existence, pre-flushes only
  its own routes, applies each route independently, and exits non-zero if anything failed.
- **Values:** all values are rendered with `lib.escapeShellArgs` and pattern-constrained; no
  values are spliced into the script.
- **Guards:** own-subnet capture (unless `allowConnected`), duplicate `(destination, metric)`,
  and framework default route vs `networking.defaultGateway`/`defaultGateway6` are rejected.
- **IPv6:** `ip -6 route` is selected from the destination family; the off-link device+onlink
  path is verified for IPv6 as well as IPv4.

## What routes do not do

- A route does not create an address, name, endpoint, or network; it does not configure NAT or
  DNS resolvers. A default route alone does not provide internet access.
- A route does not prove that a gateway exists, responds, or forwards; the readiness gate only
  checks on-link reachability (or device existence) and the runtime kernel reports failures.
- A route does not re-resolve its device after insertion; the kernel fixes the device when the
  route is inserted.
- `metric` preference is not health-based failover; HA routers need an explicit mechanism such as
  a keepalived VIP referenced as a gateway plus a service that actually forwards traffic.
- `table` and policy rules are deferred; protocol routing (FRR/BIRD/etc.) is out of scope.
- Segment-level routing across multiple subnets on one L2 link and dynamic routing protocols are
  out of scope for this phase.

## See also

- [Cluster Networks](ClusterNetworks.md) — network types, subnet memberships, gateways.
- [Node Addresses](NodeAddresses.md) — typed addresses, network membership, references.
- [Address Providers](AddressProviders.md) — provider contract; routes add no provider field.
- [Service Endpoints](ServiceEndpoints.md) — endpoint selectors and binds.
- [Decisions](Decisions.md) — D39–D67 and the Phase 8 supersession decisions.
