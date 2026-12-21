# Node Addresses

> **Status:** implemented in Phase 8 of the [migration plan](NetworkModelMigrationPlan.md).
> The single `ip` type and address-level `ipv4`/`ipv6` payload are replaced by the network-type
> model described here and in [Cluster Networks](ClusterNetworks.md); this document is authoritative.

An **address** is a named, evaluable IP or other address-type value that belongs to a node or
cluster. It is the stable handle a [service endpoint](ServiceEndpoints.md) uses instead of
hard-coding an interface or literal IP.

An address may belong to a **network** (for example an IPv4 subnet) or be **standalone**
(external or network-independent). The address value and its provider are one concern; network
membership and prefix validation are another.

## Concepts and terminology

| Concept | Meaning |
| --- | --- |
| **address type** | schema of an address value, e.g. `ipv4`, `ipv6`, or a Unix socket |
| **network type** | schema of a network, e.g. `subnet`; owns one address type per network instance |
| **network** | named cluster network instance (`<cluster>.network.networks.subnet.lan`) |
| **membership** | a node's attachment to a network (`<cluster>.machines.<n>.network.networks.lan`) |
| **standalone address** | address declared outside memberships under `<cluster>.machines.<n>.network.<addressType>` |
| **subnet** | built-in network type: one CIDR and one address type |
| **segment** | L2 link/broadcast domain; see [Cluster Networks](ClusterNetworks.md#terminology) |

## Lifecycle

| Layer | Who | Location | Purpose |
| --- | --- | --- | --- |
| register address type | type author | `extensions.addressTypes.<name>` | define payload, placement rules, validation |
| register network type | network author | `extensions.networkTypes.<name>` | define network payload, allowed address types, membership validation, optional routes/gateways |
| declare cluster network | cluster user | `network.networks.<type>.<name>` | declare a network once |
| join network | cluster user | `machines.<n>.network.networks.<name>` / `vms.<n>.network.networks.<name>` | attach a node, declare member addresses, set route overrides |
| declare standalone address | cluster user | `network.<addressType>.<provider>...` | declare an external or network-independent address |
| resolve | framework | from the current stage in `eval.clusterConfig` | validate network/address membership and build resolved views |
| consume | services/tooling | `clusterConfig.clusters.<c>.network.addresses.<addressType>.<name>`; node paths | select addresses for endpoints/names/routes |
| realize | provider modules | NixOS networking, keepalived | configure interfaces/VRRP |

## Address types and placements

Built-in address types are `ipv4` and `ipv6`, each with a single-address payload and no family or
prefix wrapper:

```nix
machines.vm0.network.networks.lan4.interface.eth0.addresses.primary = {
  address = "192.168.122.200";
  tags = [ "web" ];
};
```

For a network member, the network supplies the concrete address type and prefix length. For a
standalone address, the address-type root supplies the concrete type.

Address types declare where declarations may appear:

```nix
extensions.addressTypes.ipv4.placements = [ "network" "standalone" ];
extensions.addressTypes.ipv6.placements = [ "network" "standalone" ];
extensions.addressTypes.unix.placements = [ "standalone" ];
```

- `"network"` — declaration inside a network membership; network type validates membership.
- `"standalone"` — declaration outside membership under `network.<addressType>...`.
- Both allowed for IP types (a known external/VIP address can be standalone).
- Only `standalone` for node-local/network-independent types such as Unix sockets.
- A future network-only type can use `placements = [ "network" ]`.

## Network membership and provider placement

### Network declaration

Networks are registered types, one address type per network instance. The built-in `subnet`
declaration is described in [Cluster Networks](ClusterNetworks.md#built-in-subnet-network-type).

### Node member addresses

Provider declarations for network-bound addresses live inside the node membership block:

```nix
machines.vm0.network.networks.lan4 = {
  # interface provider: device input
  interface.eth0.addresses.primary = {
    address = "192.168.122.200";
  };

  # match provider: logical input + match criteria
  match.uplink.addresses.matched = {
    address = "192.168.122.201";
  };

  # bridge provider
  bridge.br0 = {
    members = [ "eth0" ];
    addresses.podman = {
      address = "192.168.122.220";
      tags = [ "podman" ];
      intents.visibility = "node";
    };
  };

  # reference must stay in the same network
  reference.primary.addresses.public = {
    intents.visibility = "public";
  };
};

machines.vm0.network.networks.lan6 = {
  interface.eth0.addresses.primary6 = {
    address = "fd00:1234::200";
  };
};
```

- The presence of `network.networks.<name>` means the node is attached to that network. An empty
  membership is valid for route-only or DHCP/SLAAC nodes.
- The same provider input may occur in multiple memberships (for example `interface.eth0` in
  `lan4` and `lan6`); framework merges provider/input declarations across memberships.
- Shared input options must agree; address names remain unique per node across all memberships
  and standalone declarations.
- `reference` aliases resolve in the same network as their target and inherit its network when
  omitted. `nodeAddress` preserves the source address's network and type.

### Standalone addresses

Addresses outside memberships are standalone/external. The concrete address type is the root
key:

```nix
machines.vm0.network.ipv4.known.addresses.management = {
  address = "10.0.0.50";
  tags = [ "management" ];
};

clusters.example.network.ipv4.known.addresses.externalVip = {
  address = "203.0.113.10";
  tags = [ "external" ];
};

# network-independent address type
machines.vm0.network.unix.socket.addresses.control = {
  path = "/run/example/control.sock";
};
```

Standalone addresses are for external/VIP/load-balancer/endpoint-only/unmanaged values,
node-local interface addresses, inferred addresses, or network-independent address types. A
configured interface address may be standalone when it supplies its prefix manually; a
read-only provider such as `inference` adopts the existing interface prefix:

```nix
machines.vm0.network.ipv4.interface.lo.addresses.loopback = {
  address = "127.0.0.1";
  prefixLength = 8;
  intents.visibility = "loopback";
};

# reads the existing interface address and prefix; no network required
machines.vm0.network.ipv4.inference.eth0.addresses.primary = {
  cidr = "192.168.122.0/24";
};
```

Unconfigured standalone addresses (`known`/VIP/endpoint-only) and inferred addresses may omit
the prefix. A provider that configures an interface requires one when standalone; in a network
placement the prefix is linked from the network and a manual prefix is forbidden.

## Leaf options and payload

Every address leaf has framework fields and address-type/provider options:

| Field | Owner | Meaning |
| --- | --- | --- |
| `tags` | framework | classification for selectors |
| `intents.visibility` | framework | semantic audience |
| address payload | address type/provider | for `ipv4`/`ipv6` literal providers: `{ address = "..."; prefixLength? = ...; }`; read-only providers such as `inference` expose only their selection fields |

For a network-bound address, the network supplies family and linked fields such as
`prefixLength`; the declaration must not set linked fields. The standalone
`network.<addressType>` root supplies family/type, so `inference` needs no network to know it. For a standalone address, family
comes from the address-type root and a configured provider requires explicit `prefixLength`;
unconfigured addresses may omit it.

Network-linked fields are declared by the address type (`networkLinkedFields`) and derived by
the network type (`deriveAddress`). See
[Network-linked address fields](ClusterNetworks.md#network-linked-address-fields).

Provider concrete-type validation: the provider declares which address types it supports and the
framework chooses/validates the concrete type from the network membership or the standalone
`network.<addressType>` root. A provider supporting both `ipv4` and `ipv6` appears under both
roots/memberships as needed. Provider input options across placements merge using the
provider's Nix option types; see
[provider input merging](ClusterNetworks.md#node-membership-and-interface-placement).

## Uniqueness

Address names are unique within a node across all providers, memberships, and standalone roots;
cluster address names are unique within a cluster across all networks and standalone roots. The
same name may exist on different nodes and in independent node/cluster scopes. Network names are
unique within a cluster across all network types.

## `primary` is a convention

A node may name one of its addresses `primary`. It is a local convention, not a cluster-wide
inferred default. In a dual-stack node, names such as `primary4` and `primary6` are a useful
convention because one address belongs to one subnet family.

## Addresses in deployment targets

`deployment.targetHost` on a machine accepts a literal hostname/IP or a node address selector
resolved against that node's own addresses:

```nix
machines.vm0.deployment.targetHost = "192.168.122.200";
machines.vm0.deployment.targetHost = { address = "primary4"; };
machines.vm0.deployment.targetHost = { tags = [ "deploy" ]; };
```

Rules:

- A selector resolves exactly one node-scope address; multiple matches are an error listing
  candidates.
- The address must belong to the node being deployed (not another node and not a cluster
  address).
- Cluster/VIP addresses are not valid node deployment targets because they can move between
  nodes; use a literal hostname/IP for an explicit external/bastion alias instead.
- Future VM/container deployment backends that deploy through a host define their own explicit
  host/proxy target rather than letting a machine's `targetHost` select another node.
- `targetHost = null` means no remote deployment target.

## References and `nodeAddress` providers

- `reference` aliases an address in the same scope and **same network**. If network context is
  omitted, it inherits the target's network; an explicit different network is an error.
- References are one level only and target concrete providers; alias chains and cycles are not
  part of the model.
- `nodeAddress` promotes one named node address to cluster scope, preserving the address type
  and network reference.
- Aliases copy the target payload/type but add their own `provider`, `input`, `tags`, and
  `intents`. They must not copy the target's framework metadata.

## Resolution

- Network declarations resolve to typed network objects with membership validation.
- Node memberships resolve member addresses with derived family/prefix from the network; provider
  declarations from multiple membership blocks and standalone roots are merged into one node
  provider view.
- Standalone addresses resolve under `network.addresses.<addressType>`; the network field is
  absent/null, network linking does not run, and a manual `prefixLength` (if provided) is
  preserved.
- Address view is built lazily from the current stage. Providers never read
  `clusterConfig.network.addresses` or service roles/endpoints.
- Resolution is strict: every declared address resolves exactly once; missing/extra names and
  config conflicts are errors.

## Resolved view (for authors)

Resolved addresses are grouped by concrete address type:

```nix
clusterConfig.clusters.lab.machines.node1.network.addresses.ipv4.primary = {
  provider = "interface";
  input = "eth0";
  network = "lan4";
  address = "192.168.122.200";
  prefixLength = 24; # derived from subnet network, or manual for standalone
  tags = [ "web" ];
  intents.visibility = "cluster";
};
```

Paths:

- cluster: `clusterConfig.clusters.<c>.network.addresses.<addressType>.<name>`
- node: `clusterConfig.clusters.<c>.{machines,vms,nodes}.<n>.network.addresses.<addressType>.<name>`

Fields:

- `provider`, `input`, `network` (network name or null for standalone), address payload
  (`address` for IP types), and network-derived `prefixLength` where applicable.
- `tags` and `intents` are framework metadata from the declaration.
- `type` and `name` are path keys, not repeated fields.
- The object is data, not a declaration.

## Intents and visibility

`intents.visibility` keeps the existing ordering `loopback < node < cluster < site < public` and
defaults to `"cluster"`. Endpoint effective visibility is owned by the endpoint type; `ip` uses
the minimum across resolved target addresses, `hostname` uses `"cluster"`, `unix` uses `"node"`.
An intent does not create a route, firewall rule, name, or proof of reachability.

## See also

- [Cluster Networks](ClusterNetworks.md) — network/subnet types and memberships.
- [Address Providers](AddressProviders.md) — provider catalogue and contract.
- [Service Endpoints](ServiceEndpoints.md) — typed target/bind selection.
- [Name Providers](NameProviders.md) — typed name aggregation and DNS.
- [Routes](Routes.md) — subnet network routes and node host-route escape hatch.
- [Decisions](Decisions.md).
