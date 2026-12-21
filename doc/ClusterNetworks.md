# Cluster Networks and Network Types

> **Status:** implemented in Phase 8 of the [migration plan](NetworkModelMigrationPlan.md).
> The network-type/subnet model below replaces the Phase 7 minimal `network.networks`
> prefix-set model and the framework-global route model; this document remains authoritative.

A **cluster network** is a named network environment shared by nodes. Network declarations are
registered extension types under `extensions.networkTypes`; the built-in network type is
`subnet`, an L3 IP subnet with exactly one CIDR and one address type.

## Terminology

| Term | Meaning |
| --- | --- |
| **subnet** | An L3 IP prefix: network address plus prefix length, one address family |
| **segment** | An L2 link or broadcast domain where neighbours can reach one another without a router |
| **network** | A broad logical/routing group; in this model a network is an instance of a registered network type |
| **gateway** | A router IP on a network; the next hop of a route belonging to that network |

A subnet is the L3 addressing unit and the natural scope for on-link gateway reachability. In
the common case one local subnet corresponds to one segment. A segment grouping over multiple
subnets is not a separate configuration object in this phase; it can be added later without
changing the subnet/gateway/route model.

## Extension model

Network types are registered under `extensions.networkTypes`, alongside `addressTypes`,
`addressProviders`, `endpointTypes`, and `nameTypes`. A network type owns:

- the named address types it can contain (`addressTypes`, a list of registered
  `extensions.addressTypes` names);
- its declaration and resolved schema (type-specific payload only; framework-owned network tags,
  type, members, and address grouping are not redeclared by network types);
- validation of the network payload (for `subnet`: CIDR parsing and family);
- validation of a member address (for `subnet`: containment and concrete address type);
- optional network capabilities such as gateways and routes. Only network types that declare
  those capabilities expose them; routes are not a framework-global configuration concept.

Every name in `addressTypes` must be registered when the type is used; an unloaded address-type
module is an error naming the missing type and the loaded address types. A network instance
declares exactly one `addressType` chosen from the type's `addressTypes` list. One address type
per network instance is sufficient and keeps family, prefix, gateway, and route-family
validation unambiguous. Dual-stack is two networks/subnets (for example `lan4` and `lan6`),
not one mixed-family network.

Address types declare where they may be declared using `placements`:

```nix
extensions.addressTypes.ipv4.placements = [ "network" "standalone" ];
extensions.addressTypes.ipv6.placements = [ "network" "standalone" ];
extensions.addressTypes.unix.placements = [ "standalone" ];
```

The network type depends on the address type it consumes. Address types do not depend on a
specific network type; they declare only the allowed placements (`"network"`, `"standalone"`,
or both). This avoids a circular dependency while allowing node-local address types such as
Unix sockets to live outside any cluster level network.

## Built-in `subnet` network type

```nix
clusters.example.network.networks.subnet.lan = {
  addressType = "ipv4";
  cidr = "192.168.122.0/24";

  gateways = {
    default = { ip = "192.168.122.1"; };
    router = { address = "router-vip"; };   # same-network address name
    backup = { tags = [ "uplink-router" ]; }; # same-network tag selector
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

- Network names are unique within a cluster across network types. Route destinations, addresses,
  and node memberships refer to a network by its name.
- `tags` are framework-managed network metadata shared by every network type and used by
  destination selectors. The framework merges them
  into the declaration and resolved view.
- A subnet has exactly one CIDR; tags group multiple subnet instances.
- A subnet network can be local (listed in node memberships, with gateways/routes) or
  destination-only (only referenced by a route destination).

### Gateways

Gateways are part of the `subnet` network type, not the address namespace.

- `{ ip = "..."; }` is a literal host address; it must lie inside the subnet CIDR and match the
  subnet's address type.
- `{ address = "name"; }` selects a named address in the same network, including a cluster
  address such as a keepalived VIP.
- `{ tags = [ ... ]; }` selects an address in the same network with all tags; it must resolve to
  exactly one address per node/network.
- Address/tag gateway selectors resolve per node against the node's addresses in the network
  and cluster-scope addresses of the network. Different nodes may resolve to different router
  addresses; shared cluster addresses resolve the same way on every node.
- A gateway reference cannot point to a standalone/external address or another network.
- If a route uses a gateway that does not resolve on a node attached to the network, evaluation
  fails unless that node disables or overrides the route in its membership.
- A keepalived VIP can be referenced as a gateway only when the owning service actually forwards
  traffic. ClusterConfig does not enable forwarding/NAT or verify router health.

Multiple gateways are separate named entries. Route `metric` selects preference, and multipath
routes can reference multiple gateway names; metrics are route preference, not health checking.

### Routes

Route declarations belong to the network type that defines them. `subnet` routes:

- use one of the subnet's named gateways as next hop;
- have a destination CIDR in the subnet's address family, or `{ network = ...; }` selecting subnet
  destinations of the same address type;
- are realized on every node that is a member of the subnet, subject to membership overrides;
- can be disabled or patched per node membership:

```nix
machines.vm0.network.networks.lan = {
  interface.eth0.addresses.primary = { address = "192.168.122.200"; };

  routes = {
    default = null;                  # do not inherit this subnet's default route
    storage = { metric = 300; };     # patch the inherited route
  };
};
```

[Membership](#node-membership-and-interface-placement) route overrides are shallow patches; `null` disables the inherited route. A node
that is a member of multiple networks with default routes must resolve the collision by
disabling or patching one of them, otherwise the duplicate-route guard errors.

Routes are not a framework-global `network.routes` option. The framework provides a reusable
route-realization engine (systemd oneshot, private `proto` ownership, scoped flush, on-link
readiness gate, failure isolation, quoted rendering, duplicate/own-subnet/default-gateway guards)
that network types use to realize their normalized routes.

Node-local special cases use a low-level escape hatch outside the network model (see
[Routes](Routes.md#node-local-route-escape-hatch)); it is not an intrinsic cluster-network route
feature.

## Node membership and interface placement

A node joins a network by declaring its membership block:

```nix
machines.vm0.network.networks.lan = {
  interface.eth0.addresses.primary = {
    address = "192.168.122.200";
  };
};
```

The membership block is the node's attachment to the network. Address-provider configuration
belongs inside it for network-bound addresses; the address type and prefix come from the
network. A membership may be empty for a route-only or DHCP/SLAAC node:

```nix
machines.vm0.network.networks.lan = { };
```

The same provider input may appear in several memberships (for example `interface.eth0` in
`lan4` and `lan6`) or standalone type roots. The framework flattens provider declarations from
all placements into one node/cluster provider view:

- Same provider/input declarations are merged by evaluating the provider's declared input
  option tree with normal Nix module merge semantics: attrsets recurse, lists follow their
  option type's merge (default concatenation unless the provider supplies a unique/custom
  merge), and conflicting scalar definitions error.
- Providers may validate the merged input or supply stricter merge behavior through an optional
  provider hook. For example, `bridge.br0.members` can use a unique-list merge so repeating
  `eth0` across memberships does not duplicate it; another provider may reject differing
  definitions.
- Address leaves are not merged by input merging. They stay distinct with their network
  context, and address names remain unique per node/cluster across all placements.
- Each address inherits the network from the membership block where it was declared.
- One provider resolve/module invocation receives the merged input plus all context-aware
  address entries and network-derived metadata.

Provider names inside a cluster network declaration or node membership cannot collide with the
block's own options (for example `cidr`, `addressType`, `gateways`, `routes`); validation reports
collisions by exact path.

## Cluster-level addresses in networks

Cluster addresses follow the same placement model as node addresses: network-bound cluster
providers live inside the cluster network declaration, and standalone cluster providers live
under `network.<addressType>...` at cluster scope.

```nix
clusters.example.network.networks.subnet.lan4 = {
  addressType = "ipv4";
  cidr = "192.168.122.0/24";

  # cluster-scope address provider inside the network
  keepalived.api.addresses.vip = {
    address = "192.168.122.100";
    tags = [ "api" ];
  };

  known.addresses.reserved = {
    address = "192.168.122.50";
  };
};

# standalone cluster address
clusters.example.network.ipv4.known.addresses.externalVip = {
  address = "203.0.113.10";
  tags = [ "external" ];
};
```

Rules for cluster scope:

- Network-bound cluster providers are validated against the network type/address type and
  receive derived fields (for a subnet: family/prefix).
- Standalone cluster providers have no network membership; configured providers may supply an
  explicit `prefixLength` manually where needed.
- `nodeAddress` promotes a node address to cluster scope and preserves its network/type: inside a
  network it must reference a node address in that same network; standalone it promotes a
  standalone node address.
- `reference` stays in the same network (or both standalone).
- Provider input declarations across networks (for example a keepalived instance with VIP
  addresses in `lan4` and `lan6`) merge using the provider input merge rules above; each VIP
  address retains the network in which it was declared.
- A cluster address has no separate node-membership block; its network context is the network
  declaration or the standalone address-type root.

## Standalone addresses

Address declarations outside memberships are standalone and have no network membership. They
live under the address-type name directly at the network root:

```nix
machines.vm0.network.ipv4.known.addresses.management = {
  address = "10.0.0.50";
};

clusters.example.network.ipv4.known.addresses.externalVip = {
  address = "203.0.113.10";
  tags = [ "external" ];
};

# a network-independent address type, if registered
machines.vm0.network.unix.socket.addresses.control = {
  path = "/run/example/control.sock";
};
```

The address-type root supplies the concrete address type. Address-provider names live inside the address-type or membership namespace, so they
do not collide at the `network` root. Framework namespaces (`networks`, `names`, `name`,
`nameProviders`, `addresses`, `endpoints`, `hostRoutes`, and route/network fields) still reserve
their names; address-type names are validated against those reserved names.

Standalone addresses are for addresses not managed as a member of a cluster network: external
VIPs, cloud/load-balancer addresses, endpoint-only addresses, node-local interface addresses,
inferred addresses, or network-independent types such as Unix sockets. A configured interface
address may be standalone, but it supplies its prefix manually; an inference declaration adopts
the existing interface address/prefix and needs no network:

```nix
machines.vm0.network.ipv4.interface.lo.addresses.loopback = {
  address = "127.0.0.1";
  prefixLength = 8;
  intents.visibility = "loopback";
};

# the ipv4 root supplies the type/family; cidr narrows existing interface candidates
machines.vm0.network.ipv4.inference.eth0.addresses.primary = {
  cidr = "192.168.122.0/24";
};
```

Unconfigured standalone addresses (known/VIP/endpoint-only) and inferred addresses may omit
the prefix. A provider that configures an interface requires a prefix when standalone; a
network placement forbids a manual prefix because it is linked from the network.

`reference` aliases must stay in the same network as their target (or both standalone); when
network context is omitted the provider inherits the target's network. `nodeAddress` preserves
the source node address's network/type.

## Network-linked address fields

Address types can declare fields that are supplied by a network type instead of by the address
declaration. This avoids duplicating shared facts such as prefix length.

```nix
extensions.addressTypes.ipv4 = {
  placements = [ "network" "standalone" ];
  declarationOptions = {
    address = ...;
    prefixLength = ...; # standalone use; optional/required per provider
  };
  networkLinkedFields = [ "prefixLength" ];
  ...
};

extensions.networkTypes.subnet = {
  addressTypes = [ "ipv4" "ipv6" ];
  deriveAddress = { network, address }: {
    prefixLength = network.prefixLength;
  };
  validateAddress = { network, address }: ...;
  ...
};
```

Rules:

- In a network placement, linked fields are forbidden in the address declaration. The network
  type's `deriveAddress` supplies them and the framework merges them into the resolved address.
- The derived values must validate against the address type's resolved schema.
- `validateAddress` still validates concrete type/family and containment (for a subnet: the
  address lies inside the CIDR and matches `addressType`).
- In standalone placement, no network derivation runs; the declaration may supply the fields
  manually where the address type/provider allows it.
- A network type may link only fields the address type declares as `networkLinkedFields`;
  unknown linked fields are registration/validation errors.
- The mechanism is generic: a future network type may derive other shared fields (for example
  MTU or network metadata) without hard-coding subnet details in the framework.

## Resolved network view

The resolved view contains networks by cluster-unique name with their network type and resolved
payload, plus membership and address grouping. It is derived data, not a declaration source.

```nix
clusterConfig.clusters.example.network.networks.lan = {
  type = "subnet";
  addressType = "ipv4";
  cidr = "192.168.122.0/24";
  tags = [ ];

  members = [ "vm0" "vm1" ];

  addresses = {
    cluster = {
      vip = <resolved address>;
    };
    nodes = {
      vm0 = { primary = <resolved address>; };
      vm1 = { primary = <resolved address>; };
    };
  };

  gateways = { ... }; # network-type-owned resolved data
  routes = { ... };   # network-type-owned resolved data
};
```

- `members` lists node names attached to the network.
- `addresses.cluster` groups resolved cluster-scope addresses declared in the network;
  `addresses.nodes.<node>` groups resolved member-node addresses declared in that node's
  membership for this network.
- The address objects are the same resolved objects exposed in the cluster/node address views;
  the network view provides convenient grouping rather than a second address source.
- Provider declaration subtrees are never copied into the resolved view.
- Gateways/routes are network-type-specific resolved data; subnet gateway resolution is per
  member node when routes are realized.

### Names in network views

A full name aggregate is not duplicated into each network view initially. A name can carry
addresses in multiple networks (for example IPv4 in `lan4` and IPv6 in `lan6`), so duplicating
an entry under each network would be ambiguous and would make the network view depend on later
endpoint/name resolution. Consumers can reverse-map names through the network metadata on
`names.<type>.<fqdn>.addresses`.

A future additive view can expose filtered name references, for example
`names = [ { type = "dns"; name = "api.example.com"; } ]`, without duplicating the aggregate
entries. This phase defines the addresses/members fields and leaves name references optional.

## Deferred / out of scope

- Segment grouping for multiple subnets on one L2 segment; a subnet is assumed to correspond to
  a local segment in this phase.
- Off-link gateways, link-scope routes, and device-specific routing in the cluster network model;
  these are node-local escape-hatch cases.
- Routing protocols, dynamic gateway discovery, NAT, DNS resolvers, and policy routing (`table`,
  `rules`).
- Verifying that a router/gateway actually forwards traffic; the framework records the next hop
  and realizes the route.

## See also

- [Node Addresses](NodeAddresses.md)
- [Address Providers](AddressProviders.md)
- [Routes](Routes.md)
- [Service Endpoints](ServiceEndpoints.md)
- [Name Providers](NameProviders.md)
- [Decisions](Decisions.md)
