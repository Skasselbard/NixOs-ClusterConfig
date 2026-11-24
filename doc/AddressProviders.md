# Address Providers

> **Status:** design draft. No provider in this document is implemented yet. The catalogue is
> written first so that behaviour and resolved shapes can be reviewed before code exists.

An **address provider** turns a declaration into addresses. Most providers also configure the
node as a side effect: `interface` assigns a static address, `bridge` creates a bridge and
adds addresses, and `keepalived` configures VRRP. `inference` only reads what exists,
`reference` aliases it, and `known` records an address without configuring or reading it.

Providers produce [addresses](NodeAddresses.md); [services](ServiceEndpoints.md) consume
them. The dependency never runs the other way: an address provider does not read service
roles, selectors, or endpoints.

This document is for provider authors and for readers who need the builtin catalogue. The
declaration shape itself is described in [Node Addresses](NodeAddresses.md#using-addresses);
every provider section here shows a concrete example.

## What providers produce

The network namespace contains related but distinct things:

| Concept | Scope | Produced by |
| --- | --- | --- |
| address | node or cluster | an address provider |
| name | cluster | a name-provider service consuming endpoint names |


## Builtin address provider catalogue

The table lists what ships with ClusterConfig, which scopes each provider supports, and what
its input means. Detailed sections follow.

| Provider | Scopes | Input | Produces |
| --- | --- | --- | --- |
| `interface` | node | device name | addresses on an existing interface |
| `bridge` | node | bridge name | bridge device and its addresses |
| `inference` | node | interface | one address adopted from the initial configuration |
| `known` | node, cluster | — | address declared as existing; nothing configured |
| `reference` | node, cluster | address name | alias with its own fields |
| `keepalived` | node, cluster | VRRP instance | cluster VIP and node VRRP configuration |
| `nodeAddress` | cluster | node name | copy of one named node address |

`known` is inputless: its addresses live directly under `network.known.addresses`. Every
other provider uses an input. See [Writing an address provider](#writing-an-address-provider)
for the contract.

## `interface`

Configures addresses on an interface that already exists. Hardware interfaces do not need a
declaration; the input is a device name, not a reference to another block.

```nix
machines.node1.network.interface.eth1 = {
  addresses.kubeapi = {
    ipv4 = { address = "10.0.0.5"; prefixLength = 24; };
    tags = [ "kube-api" ];
    intents.visibility = "cluster";
  };
};
```

- **Address options:** the family payloads, `ipv4` and `ipv6`.
- **Writes:** `networking.interfaces.<input>.ipv4.addresses` and the IPv6 equivalent.
- **Resolved:** `provider = "interface"`, `interface = "<input>"`.
- **Validation:** at least one family payload; a prefix length is required with an address.
  Conflicting declarations on the same device are left to the NixOS module system.

## `bridge`

Creates a bridge device and hosts addresses on it. Shared bridge configuration is declared
once at the input level instead of being repeated per address.

```nix
machines.node1.network.bridge.br0 = {
  members = [ "eth0" ];

  addresses = {
    podman = {
      ipv4 = { address = "10.0.0.20"; prefixLength = 24; };
      tags = [ "podman" ];
      intents.visibility = "node";
    };
    libvirt = {
      ipv4 = { address = "10.0.0.30"; prefixLength = 24; };
      tags = [ "libvirt" ];
      intents.visibility = "node";
    };
  };
};
```

- **Input options:** `members`, the interfaces enslaved to the bridge, plus further device
  options mirrored onto `networking.interfaces.<input>.bridge`.
- **Writes:** the bridge device and the address entries of every nested address.
- **Resolved:** one address per nested name, with `provider = "bridge"` and
  `interface = "<input>"`. Consumers see ordinary addresses.
- **Later:** `bond`, `vlan`, and `tap` follow the same shape without becoming a new kind of
  provider.

## `inference`

Adopts an address that is already configured, without configuring anything itself.

```nix
machines.node1.network.inference.eth0.addresses = {
  primary = { cidr = "10.0.0.0/24"; };      # family inferred: ipv4
  ula     = { cidr = "fd00:1234::/64"; };  # family inferred: ipv6
  mgmt    = { family = "ipv4"; };          # no cidr: unique-match rule
};
```

**Input:** interface name. It does not have to be declared; hardware interfaces are looked up
in the **initial** node configuration.

**Address options:**

| Option | Meaning |
| --- | --- |
| `family` | `ipv4` or `ipv6`; inferred from `cidr` when omitted, and an explicit mismatch is an error |
| `cidr` | restricts candidates to addresses inside the CIDR |
| `index` | explicit tiebreaker when several candidates remain |

**Selection rules:**

1. Candidates are the interface's configured addresses of the family.
2. `cidr` containment is decided by the address, not by the address's own prefix length:
   `10.0.0.20/24` is inside `10.0.0.0/16`. A host-form value such as `10.0.0.20/24` is
   normalized to its network.
3. After family and CIDR filtering, `index` selects an element in configuration order.
   Without `index`, exactly one candidate is required. There is no first-match fallback.
4. An interface with only DHCP has no candidates: error, pointing at
   [name providers](NameProviders.md).

Errors list every candidate with its index, so the fix is one line:

```text
inference.eth0.addresses.primary: expected exactly one ipv4 address within 10.0.0.0/24,
found 2: [0] 10.0.0.20/24, [1] 10.0.0.21/24
```

**CIDR matching** supports arbitrary prefix lengths for both families, including `/20`, `/56`,
and `/120`. IPv4 uses numeric masking; IPv6 masks the boundary hextet. The parser expands
`::`, ignores case, and rejects zone IDs and IPv4-mapped forms in the first version. Tests
cover `/0`, `/32`, `/127`, host-form input, DHCP, zero matches, and multiple matches.

**Limits:** inference reads **evaluated configuration**, not runtime state. SLAAC, temporary
privacy addresses, and DHCP leases are invisible; those use [names](NameProviders.md).

## `known`

Records an address that exists but is not configured by ClusterConfig. It is useful when the
address is stable but invisible to evaluation: a DHCP reservation, a cloud-assigned address,
an external VIP, or an address set by another tool.

Use [`inference`](#inference) when the address is part of the evaluated configuration. Use
`known` when it is not.

The provider is **inputless**; addresses are declared directly under the provider.

```nix
machines.node1.network.known.addresses.primary = {
  interface = "eth0";   # optional metadata, node scope only
  ipv4 = { address = "10.0.0.50"; prefixLength = 24; };
  tags = [ "primary" ];
};

clusters.lab.network.known.addresses.api = {
  ipv4 = { address = "10.0.0.100"; prefixLength = 24; };
  tags = [ "api" ];
};
```

- **Scope:** node and cluster. Cluster scope covers addresses such as an external VIP or a
  cloud load balancer that no single node owns.
- **Address options:** `ipv4`, `ipv6`, and an optional `interface` for node scope only.
- **Writes:** nothing.
- **Resolved:** `provider = "known"`, `input = null`, `interface` as declared or `null`.
- **Validation:** at least one family payload; a prefix length with every address; an
  `interface` in a cluster declaration is an error.
- **Limits:** the declaration is an assertion. ClusterConfig cannot verify the address, and a
  stale declaration fails at runtime. Use it only for stable addresses. A dynamic DHCP lease
  is not an address; use a [hostname endpoint](ServiceEndpoints.md#hostname-endpoints).
- **Not in the initial configuration:** a `known` address exists only in the resolved address
  view, so selectors and `inference` that read the initial node configuration do not see it.

## `reference`

Aliases an address in the same scope, with its own tags and intents, without touching node
configuration.

```nix
machines.node1.network.reference.primary.addresses.public = {
  intents.visibility = "public";
  tags = [ "ingress" ];
};
```

- **Input:** the target address name.
- A node reference resolves inside that node's `network` block; a cluster reference resolves
  inside the cluster's `network` block. Cross-scope lookup does not happen; use
  [`nodeAddress`](#nodeaddress) for that.
- **Resolved:** the same kind and family payloads as the target, with
  `provider = "reference"` and `input = "<target>"`, plus the alias's own tags and intents.
- **One level only:** the target must be produced by a concrete provider (`interface`,
  `bridge`, `inference`, `known`, `keepalived`). A missing target is an error listing the
  available names. Because chains are not allowed, cycles cannot occur and no detection is
  required.

## `keepalived`

[keepalived](https://www.keepalived.org/) implements VRRP. A group of nodes forms a **virtual
router**: one node is master and owns one or more virtual IPs, and another takes over when it
fails. The provider input names that virtual router, for example `api`. It is a local name,
not a service reference.

**Node scope** — participation is declared per node:

```nix
machines.cp1.network.keepalived.api = {
  interface = "eth0";
  priority = 255;
};
```

A node joins the virtual router by declaring the input. No service role or selector is
consulted.

**Cluster scope** — the virtual IPs, using the same input name:

```nix
clusters.lab.network.keepalived.api = {
  authPass = "…";
  advertInterval = 1;

  addresses.vip = {
    ipv4 = { address = "10.0.0.100"; prefixLength = 24; };
    tags = [ "api" ];
  };
};
```

The shared input name is what links the cluster VIP to the participating nodes.

- **Input options, node:** `interface`, `priority`, `virtualRouterId`, `trackInterfaces`,
  `nopreempt`.
- **Input options, cluster:** `authPass`, `advertInterval`, and further VRRP settings shared
  by the virtual router.
- **Address options:** the VIP family payloads.
- **Writes:** `services.keepalived.vrrpInstances.<input>` on participating nodes.
- **Priority:** explicit, or assigned deterministically from sorted node names. Nix attribute
  order is not source order, so declaration order is never used.
- **Virtual router ID:** explicit per instance and in the VRRP range. It is never derived from
  the input name or from the priority.
- **Resolved:** the VIP becomes a cluster address with `provider = "keepalived"`. The node
  branch produces no address; it makes the VIP work.

**Timing:** node configuration is contributed during cluster transformations, before the
first node evaluation, because participation is declared. VIP values resolve in the address
phase. Services only consume the resulting cluster address. See
[D18](Decisions.md#d18-keepalived-is-service-independent).

## `nodeAddress`

Exposes one named address of a single node at cluster scope. It is the trivial bridge between
scopes: no load balancing, no failover, no grouping.

```nix
clusters.lab.network.nodeAddress.cp1.addresses.api = {
  address = "primary";
  tags = [ "single-node-api" ];
};
```

- **Input:** node name.
- **Address option:** `address`, the name of the address on that node.
- **Resolved:** `provider = "nodeAddress"`, `input = "<node>"`, with the target's family
  payloads copied. The copy follows later changes such as inference or a node reference.
- **Fields:** the cluster address has its own `tags` and `intents`. Visibility defaults to
  the target's visibility unless set.
- **Validation:** the node must exist and must define the named address after node
  resolution. Errors list the node and its available names.
- **Scope:** cluster only. On a node, use [`reference`](#reference).
- **No redundancy:** if the node is down, the address is down. See
  [D17](Decisions.md#d17-nodeaddress-promotes-one-node-address).

## Resolution

Providers contribute at two points: node modules before the first evaluation, and address
entries in a single resolution phase.

1. **Provider node modules** — during cluster transformations, before the first node
   evaluation. NixOS configuration is added to the nodes that declare the provider, so
   downstream phases all see it.
2. **Address entries** — after the initial evaluation. Node and cluster addresses, are resolved and added to the `clusterConfig` viewed by service modules.

References copy the target's resolved value; they do not re-resolve it or create a different
address. `nodeAddress` copies one node address into cluster scope. Because neither chains nor
cycles exist, no ordered sub-pass is required.

## Writing an address provider

A provider implements a small contract: the options users write, the node configuration it
contributes, the address entries it resolves, and the validation that keeps bad declarations
out.

```nix
config.extensions.addressProviders.keepalived = {
  kind = "ip";

  inputOptions = { ... };      # options at <provider>.<input>; null = inputless
  addressOptions = { ... };    # options at <provider>.<input>.addresses.<name>

  node = {
    modules = { clusterConfig, nodeName, providerConfig }: [ ... ];
    resolve = {
      clusterConfig,
      nodeName,
      nodeConfig,
      providerConfig,
    }: {
      addresses = { ... };
    };
  };

  cluster = {
    resolve = { clusterConfig, providerConfig }: {
      addresses = { ... };
    };
  };
};
```

| Part | Purpose |
| --- | --- |
| `inputOptions` | options for one input; `null` makes the provider inputless |
| `addressOptions` | options specific to one address leaf |
| `node.modules` | NixOS modules for nodes that use the provider, before the first evaluation |
| `node.resolve` | address entries for one node and one provider input, in the single resolution phase |
| `cluster.resolve` | address entries for the cluster and one provider input, in the same phase |

`resolve` runs **once per provider input**, not once per address. `providerConfig` contains
the input-level options and its `addresses` attribute. For an inputless provider such as
`known`, it is the provider root config. The provider iterates its addresses and returns an
`addresses` attrset keyed by address name.

**Input is optional.** `inputOptions` defaults to `{}`: the provider keeps an input level with
no provider-specific options. Setting it to `null` makes the provider **inputless**; addresses
are then declared at `network.<provider>.addresses.<name>`, the resolved entry has
`input = null`, and `providerConfig` is the provider root. `known` is the first such provider.
Omitting `inputOptions` never means inputless.

**Scope is inferred** from the branches. A `node` branch supports node scope, a `cluster`
branch supports cluster scope; `keepalived` has both, `interface` has only `node`, and
`nodeAddress` has only `cluster`.

**Participation is declared, not derived.** `node.modules` applies to the nodes that
declare the provider. A provider that needs configuration on a subset of nodes must expose a
node branch and let the user declare it there, as `keepalived` does. It must not derive
participation from services or roles.

**Resolved entries are produced by the framework.** Each `resolve` returns an `addresses`
attrset keyed by address name. The framework adds `provider`, merges `tags` and `intents` from
the declaration, groups by kind, and validates namespace uniqueness (per node or per cluster).
Providers never write into `clusterConfig` directly.

**Rules:**

- Produce only evaluable addresses; runtime data is not an address.
- `node.resolve` receives the **initial** node configuration. Never read the final
  configuration; the modules that produce it consume the addresses.
- Never read service roles, selectors, or endpoints.
- An inputless provider declares addresses directly under the provider; its `providerConfig`
  is the provider root and it must not expect an input name.
- Every error names the declaration location and the candidates that caused it.
- References are framework-owned and one level only. A provider that aliases addresses does
  not implement chains or cycle handling.

Documentation checklist for every provider: scopes, input or inputless, options, what it
writes, resolved output, validation, failure modes, one example, and interactions with other
providers.

## Address providers and name providers

Address providers stop at evaluable addresses. Naming is a separate concern:

- DNS and hosts are [name-provider services](NameProviders.md), not address providers.
- DHCP assigns runtime addresses and may feed a DNS provider through DDNS; it is neither an
  address provider nor a config-time name provider.
- A DHCP reservation with a stable address can be a `known` address; a dynamic lease is a
  runtime fact and belongs to names.
- Names are derived from [endpoints](ServiceEndpoints.md#exposed-names), and a name without a
  provider is inert.

## See also

- [Node Addresses](NodeAddresses.md) — the declaration and resolved shapes.
- [Service Endpoints](ServiceEndpoints.md) — the consumer side.
- [Name Providers](NameProviders.md) — names for endpoints and runtime-addressed nodes.
- [Decisions](Decisions.md) — D7, D10, D13–D18, D22, D26, D30, D34.
