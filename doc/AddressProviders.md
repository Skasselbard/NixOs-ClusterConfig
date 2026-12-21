# Address Providers

> **Status:** implemented in Phase 8 of the [migration plan](NetworkModelMigrationPlan.md).
> Address declarations live inside node network memberships for network-bound addresses or under
> standalone `network.<addressType>` roots. Built-in address types are `ipv4` and `ipv6`, with no
> family/prefix wrapper on the address.

An **address provider** turns a declaration into addresses. Most providers also configure the
node as a side effect: `interface` assigns a static address, `bridge` creates a bridge and adds
addresses, and `keepalived` configures VRRP. `inference` reads what exists, `reference` aliases
it, and `known` records an address without configuring or reading it.

Providers produce [addresses](NodeAddresses.md); [services](ServiceEndpoints.md) consume them.
Providers never read service roles, selectors, endpoints, or routes. A provider declaration lives
either inside a node network membership (network-bound address) or under a standalone address
type root (`network.<addressType>.<provider>...`).

This document is for provider authors and for readers who need the built-in catalogue. The
network/subnet model is described in [Cluster Networks](ClusterNetworks.md); address declaration
rules are in [Node Addresses](NodeAddresses.md).

## What providers produce

| Concept | Scope | Produced by |
| --- | --- | --- |
| address | node or cluster | an address provider |
| network membership | node | declaring `network.networks.<name>` |
| network | cluster | a registered `extensions.networkTypes` type |
| name | cluster | a name-provider service consuming endpoint names |

## Built-in address provider catalogue

Address types are registered under `extensions.addressTypes`; built-ins are `ipv4` and `ipv6`.
`placements` declares where an address type may occur: IP types allow `["network" "standalone"]`.
Providers declare which concrete address types they support; the framework validates the
concrete type from the membership network or standalone type root.

| Provider | Scopes | Input | Supported address types | Produces |
| --- | --- | --- | --- | --- |
| `interface` | node | device name | `ipv4`, `ipv6` | addresses on an existing interface |
| `match` | node | logical name + match criteria | `ipv4`, `ipv6` | addresses on a systemd-networkd matched interface |
| `bridge` | node | bridge name | `ipv4`, `ipv6` | bridge device and its addresses |
| `inference` | node | interface | `ipv4`, `ipv6` | one address adopted from evaluated configuration |
| `known` | node, cluster | — | `ipv4`, `ipv6` | address declared as existing; nothing configured |
| `reference` | node, cluster | address name | target type | alias in the same network/scope |
| `keepalived` | node, cluster | VRRP instance | `ipv4`, `ipv6` | cluster VIP and node VRRP configuration |
| `nodeAddress` | cluster | node name | target type | copy of one named node address |

`known` is inputless. Every other provider uses an input. Node scope includes machines and VMs.
See [Writing an address provider](#writing-an-address-provider) for the contract.

Every provider is registered under `extensions.addressProviders`. Built-in providers are normal
cluster modules; `clusterConfigModules.addressProviders.default` includes them and the built-in
address types. Registering the same provider name twice is an error. A network-bound provider
requires the network type's address type to be in its supported types; a standalone provider
requires the root address type to be supported. All built-in providers have a standalone mode;
configured interface providers require an explicit standalone `prefixLength`, while `known`,
external keepalived VIPs, and `inference` may omit one (inference reads the existing interface
prefix).

## Placement paths

Network-bound node address:

```nix
machines.vm0.network.networks.lan4 = {
  interface.eth0.addresses.primary = {
    address = "192.168.122.200";
  };
};
```

Standalone node address:

```nix
machines.vm0.network.ipv4.known.addresses.management = {
  address = "10.0.0.50";
};
```

Cluster address in a network:

```nix
clusters.lab.network.networks.subnet.lan4 = {
  addressType = "ipv4";
  cidr = "192.168.122.0/24";

  keepalived.api.addresses.vip = {
    address = "192.168.122.100";
    tags = [ "api" ];
  };
};
```

Cluster standalone address:

```nix
clusters.lab.network.ipv4.known.addresses.externalVip = {
  address = "203.0.113.10";
};
```

Provider declarations from multiple memberships or standalone roots are flattened into one node
or cluster view. Same provider/input declarations merge using the provider's declared Nix option
types: attrsets recurse, lists follow their option type merge (for example a unique-list merge
for bridge members), and conflicting scalar definitions error. A provider may add a merge
validation/customization hook. Address names remain unique per scope. Provider names inside a
membership or network block must not collide with block options (for instance `routes`). See
[provider input merging](ClusterNetworks.md#node-membership-and-interface-placement).

## `interface`

Configures addresses on an existing interface. Input: kernel device name.

```nix
machines.vm0.network.networks.lan4.interface.eth1.addresses.kubeapi = {
  address = "10.0.0.5";
  tags = [ "kube-api" ];
  intents.visibility = "cluster";
};
```

- **Writes:** `networking.interfaces.<input>.ipv4.addresses` / `.ipv6.addresses` using the
  address plus the prefix derived from the membership subnet, or an explicit standalone
  `prefixLength`.
- **Resolved:** `provider = "interface"`, `input = "<device>"`, network membership metadata
  where applicable.
- **Validation:** family matches the concrete address type and, in a network, subnet
  `addressType`/CIDR. A standalone configured interface address requires explicit
  `prefixLength`.

## `match`

Configures addresses on an interface selected by stable systemd-networkd criteria.

```nix
machines.vm0.network.networks.lan4.match.uplink.addresses.primary = {
  address = "10.0.0.6";
};
```

Provider input is a logical name, not a kernel interface name. Input options support `mac`,
`permanentMac`, `path`, `driver`, `type`, `kind`. Writes
`systemd.network.networks.<input>.matchConfig` and addresses. Requires systemd-networkd. Network
membership supplies address type/CIDR validation. A matched kernel interface name is not known at
evaluation time.

## `bridge`

Creates a bridge and hosts addresses on it.

```nix
machines.vm0.network.networks.lan4.bridge.br0 = {
  members = [ "eth0" ];
  addresses.podman = {
    address = "10.0.0.20";
    tags = [ "podman" ];
    intents.visibility = "node";
  };
};
```

- Input: bridge name; input option `members`.
- Writes `networking.bridges.<input>.interfaces = members` and nested interface addresses using
  the membership subnet prefix or explicit standalone prefix.
- Resolved per address with `provider = "bridge"`, `input = "<bridge>"`.
- A bridge input may appear in several memberships or standalone roots (for example addresses in
  `lan4`, `lan6`, and a standalone loopback-style address). Its input options merge through the
  provider's option merge (bridge `members` uses unique-list semantics); address entries stay
  distinct with their network context.
- Address type/CIDR validation comes from the membership network when network-bound; standalone
  configured addresses require explicit `prefixLength`.

## `inference`

Adopts an address already present in evaluated configuration, without configuring it.

Standalone node address (no cluster network required):

```nix
machines.vm0.network.ipv4.inference.eth0.addresses.primary = {
  cidr = "192.168.122.0/24"; # optional candidate filter
  index = 0;                 # optional tiebreaker
  tags = [ "web" ];
};
```

Network-bound node address:

```nix
machines.vm0.network.networks.lan4.inference.eth0.addresses.primary = {
  index = 0; # optional tiebreaker
};
```

- The framework supplies the concrete address type/family: a network membership supplies the
  network's `addressType` and CIDR; a standalone declaration gets its type/family from the
  `network.<addressType>` root (`ipv4`/`ipv6`). Inference has no `family` option and never
  infers family from `cidr`.
- In standalone placement, `cidr` is an optional candidate filter. Without it, every evaluated
  interface address of the concrete family is a candidate. In a network membership the network
  CIDR is used and a leaf `cidr` is rejected because the network is the single source of truth.
- `index` is an optional zero-based tiebreaker; without it exactly one candidate is required.
  A missing candidate is an error listing candidates and pointing at names for DHCP/dynamic
  addresses.
- Standalone resolved `prefixLength` comes from the selected evaluated interface address;
  network-bound resolved `prefixLength` comes from the network-derived address field.
- Inference leaves declare only selection fields (`cidr`, `index`) and framework metadata;
  the IP address payload (`address`, `prefixLength`) is not a declaration field for inference.

## `known`

Records an address that exists without configuring it. Inputless.

```nix
machines.vm0.network.networks.lan4.known.addresses.reserved = {
  address = "10.0.0.50";
  tags = [ "reserved" ];
};

clusters.lab.network.ipv4.known.addresses.externalVip = {
  address = "203.0.113.10";
  tags = [ "external" ];
};
```

- Node or cluster scope; may be network-bound or standalone (`placements` includes both).
- Writes nothing. In a network membership it is validated against the subnet/type; standalone it
  records an external/unmanaged address (VIP/load balancer/DHCP reservation).
- Resolved `provider = "known"`, `input = null`; standalone has `network = null` and no prefix.
- Standalone is not a gateway definition; gateways belong to subnet network declarations.

## `reference`

Aliases an address in the same scope and network.

```nix
machines.vm0.network.networks.lan4.reference.primary.addresses.public = {
  intents.visibility = "public";
  tags = [ "ingress" ];
};
```

- Resolves in the same network as its target; if declared inside the same membership the network
  is inherited. An explicit different network is an error.
- Standalone references target standalone addresses of the same concrete address type.
- One level only: targets must be concrete providers; alias chains/cycles are not allowed.
- Resolved inherits target `type`, payload, and network; adds its own `provider = "reference"`,
  `input = "<target>"`, `tags`, and `intents`.
- Missing target errors list available names. Ambiguous concrete/alias names error.

## `keepalived`

Keepalived implements VRRP virtual routers and cluster-address VIPs. Network-bound VIPs belong
to a subnet network so the prefix is derived; a standalone VIP requires an explicit prefix.
Node participation is declared in the node's matching network membership, or in the matching
standalone address-type root when the VIP is standalone.

```nix
clusters.lab.network.networks.subnet.lan4.keepalived.api.addresses.vip = {
  address = "10.0.0.100";
  tags = [ "api" ];
};

machines.cp1.network.networks.lan4.keepalived.api = {
  interface = "eth0";
  priority = 255;
};
```

- Node input options: `interface`, `priority`, `state`, `trackInterfaces`, `nopreempt`,
  `useVmac`, `vmacInterface`, `vmacXmitBase`, `unicastSrcIp`, `unicastPeers`, `trackScripts`,
  `extraConfig`.
- Cluster input options: `virtualRouterId`, `authPass`, `advertInterval`, and VIP addresses.
  Cluster VIP addresses in a network use the subnet type/prefix; standalone VIPs require
  explicit `prefixLength`. The same keepalived input can span networks; its shared input
  options merge and each VIP retains its network context.
- Node participation uses the matching network membership, or the matching standalone
  address-type root when the VIP is standalone; the cluster VIP and node router share the input
  name and placement network context.
  
## `nodeAddress`

Promotes one named node address to cluster scope by copying it. Input: node name.

```nix
clusters.lab.network.networks.subnet.lan4.nodeAddress.cp1.addresses.api = {
  address = "primary";    # node address name
  tags = [ "single-node-api" ];
};
```

- Preserves the target address's concrete type and network; the target must belong to the same
  cluster network when cluster address declaration is network-bound; standalone target stays
  standalone.
- One level only; no load balancing or failover.
- Resolved copies payload/type/network, sets `provider = "nodeAddress"`, `input = "<node>"`.

## Writing an address provider

See [Extensions](Extensions.md#4-address-providers-extensionsaddressproviders) for the complete
registration schema and merge-hook details. In summary, providers register under
`extensions.addressProviders.<name>` with:

- supported concrete `addressTypes` (each must be registered; provider is validated against
  them and the placement/network type);
- optional node/cluster scope branches, each with input options, address options, node modules,
  and `resolve`;
- `resolve` returns concrete address entries/payloads; the framework validates placement, network
  membership, address type, and payload schema.
- Node modules receive enough resolved context (network/subnet prefix or standalone explicit
  prefix, concrete address) to generate NixOS/networkd config.
- Shared input options across network/standalone placements merge using provider-declared Nix
  option types; an optional merge hook can validate or customize merged inputs.
- Optional `validateDeclaration = { providerName, scope, placement, addressType, network,
  networkDefinition, input, declaration }: ...` validates a placement-enriched address
  declaration before modules/resolvers run. Configured-interface providers use this generic hook
  to require a manual standalone prefix; the generic provider schema has no IP-specific fields.
- Providers do not own routes; route/gateway ownership belongs to network types such as `subnet`.
  The framework owns the reusable route-realization engine.

**Rules:**

- Produce evaluable addresses only; runtime data belongs to names.
- Use current-stage node configuration, never a frozen initial snapshot.
- Never read `clusterConfig.network.addresses`, service roles/selectors/endpoints, or routes.
- Inputless providers declare addresses directly under the provider; they must not expect input.
- Errors name declaration location, input, concrete address type, network, and candidates.
- Alias providers copy type/payload/network only; framework metadata comes from the alias.
- No provider gains a route/gateway contract field. Routes are a network-type property.

## Namespace, addresses, and names

- Framework network namespaces at cluster/node root: `networks`, `routes`, `hostRoutes`, `names`,
  `name`, `nameProviders`, `addresses`, `endpoints`, and registered address-type roots. Provider
  names live under memberships or address-type roots, avoiding root collisions.
- Provider names are not root keys: `network.ipv4` is an address-type root, not a provider;
  address-type names are reserved and validated against framework namespaces.
- Address providers stop at evaluable addresses; DNS/hosts are name providers. DHCP leases are
  runtime facts/names, not evaluable addresses.

## See also

- [Cluster Networks](ClusterNetworks.md) — network types, subnets, memberships.
- [Node Addresses](NodeAddresses.md) — declarations, resolved view, references.
- [Routes](Routes.md) — subnet routes and host-route escape.
- [Service Endpoints](ServiceEndpoints.md) — endpoint consumers.
- [Decisions](Decisions.md).
