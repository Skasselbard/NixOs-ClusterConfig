# Address Providers

> **Status:** design draft. The Phase 1 providers `interface`, `match`, `bridge`, `inference`,
> and `known` and the built-in `ip` address type are implemented. The Phase 2 alias and
> complex providers `reference`, `nodeAddress`, and `keepalived` are implemented and covered
> by the evaluation suite.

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
its input means. `type` is a registered address type under `extensions.addressTypes`; the only
current built-in type is `ip`. Address types are distinct from endpoint types. Alias providers
inherit the target type. Detailed sections follow.

| Provider | Scopes | Input | Type | Produces |
| --- | --- | --- | --- | --- |
| `interface` | node | device name | `ip` | addresses on an existing interface |
| `match` | node | logical name + match criteria | `ip` | addresses on a systemd-networkd matched interface |
| `bridge` | node | bridge name | `ip` | bridge device and its addresses |
| `inference` | node | interface | `ip` | one address adopted from the current configuration |
| `known` | node, cluster | — | `ip` | address declared as existing; nothing configured |
| `reference` | node, cluster | address name | target type | alias with its own fields |
| `keepalived` | node, cluster | VRRP instance | `ip` | cluster VIP and node VRRP configuration |
| `nodeAddress` | cluster | node name | target type | copy of one named node address |

`known` is inputless: its addresses live directly under `network.known.addresses`. Every
other provider uses an input. Node scope includes both machines and VMs. See
[Writing an address provider](#writing-an-address-provider) for the contract.

Every provider in the table is an ordinary registration under
`extensions.addressProviders`. Built-in providers are normal cluster-config modules registered
under `clusterConfigModules`; `clusterConfigModules.addressProviders.default` includes them and
`clusterConfigModules.default` includes that bundle. A deployment can omit the default module
and import different provider modules instead. Registering the same provider name twice is an
error.

Address types are registered under `extensions.addressTypes`. The built-in `ip` type owns the
closed `ipv4`/`ipv6` payload schema and its validation. `clusterConfigModules.addressTypes.default`
contains it, and `clusterConfigModules.addressProviders.default` imports that bundle. A deployment
that imports an individual provider module must also import the address type its `type` references.

## `interface`

Configures addresses on an interface that already exists. Hardware interfaces do not need a
declaration; the input is a device name, not a reference to another block. Use [`match`](#match)
when the interface must be selected by MAC address, path, driver, or another stable hardware
property instead of a kernel name.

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
- **Resolved:** `provider = "interface"`, `input = "<input>"`.
- **Validation:** at least one family payload; a prefix length is required with an address.
  Conflicting declarations on the same device are left to the NixOS module system.

## `match`

Configures addresses on an interface selected by stable match criteria instead of an
evaluation-time device name. This is the MAC/path/driver alternative to `interface`.

```nix
machines.node1.network.match.uplink = {
  match.mac = "52:54:00:12:34:56";

  addresses.primary = {
    ipv4 = { address = "10.0.0.5"; prefixLength = 24; };
  };
};
```

**Input:** a logical name, for example `uplink`. It is not an evaluation-time device name and
does not have to match the kernel name.

**Input options:** `match`, with at least one stable criterion. The first version supports:

| Option | systemd `[Match]` key |
| --- | --- |
| `mac` | `MACAddress` |
| `permanentMac` | `PermanentMACAddress` |
| `path` | `Path` |
| `driver` | `Driver` |
| `type` | `Type` |
| `kind` | `Kind` |

Further systemd match criteria, such as udev properties or wireless SSID/BSSID, can be added
without changing the address model.

- **Address options:** the family payloads, `ipv4` and `ipv6`.
- **Writes:** `systemd.network.networks.<input>.matchConfig` and the declared addresses under
  `systemd.network.networks.<input>.addresses`.
- **Requires:** systemd-networkd (`systemd.network.enable` or `networking.useNetworkd`). The
  provider validates this; it does not silently switch the node's network backend.
- **Resolved:** `provider = "match"`, `input = "<input>"`. The matched kernel interface name is
  not known at evaluation time and is not part of the resolved object.
- **Validation:** at least one match criterion; at least one family payload; a prefix length
  with every address. The match is realized at runtime, so a criterion that matches no interface
  is a runtime failure, not an evaluation error.
- **Limits:** do not configure the same interface through both `interface` and `match`.
  `interface` remains the simple name-based provider; `match` is for hardware identity that is
  only available from user input.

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

- **Input options:** `members`, the interfaces enslaved to the bridge. Bridge options are
  bridge-specific; there is no generic mirroring of device options.
- **Writes:** `networking.bridges.<input>.interfaces = members` and the address entries of every
  nested address under `networking.interfaces.<input>.ipv4.addresses` and the IPv6 equivalent.
- **Resolved:** one address per nested name, with `provider = "bridge"` and
  `input = "<input>"`. Consumers see ordinary addresses.
- **Later:** `bond`, `vlan`, and `tap` follow the same shape without becoming a new provider
  family.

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
in the node configuration of the current stage.

**Address options:**

| Option | Meaning |
| --- | --- |
| `family` | `ipv4` or `ipv6`; inferred from `cidr` when omitted, and an explicit mismatch is an error. Required when `cidr` is absent. |
| `cidr` | restricts candidates to addresses inside the CIDR |
| `index` | zero-based explicit tiebreaker when several candidates remain |

**Selection rules:**

1. Candidates are the interface's configured addresses of the family. If neither `family` nor
   `cidr` is present, resolution is an error.
2. `cidr` containment is decided by the address, not by the address's own prefix length:
   `10.0.0.20/24` is inside `10.0.0.0/16`. A host-form value such as `10.0.0.20/24` is
   normalized to its network.
3. After family and CIDR filtering, `index` selects an element in the evaluated
   interface-address order. `index` is zero-based. Without `index`, exactly one candidate is
   required. There is no first-match fallback.
4. An out-of-range `index` is an error. An interface with only DHCP has no candidates: error,
   pointing at [name providers](NameProviders.md).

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
- **Address options:** `ipv4` and `ipv6`.
- **Writes:** nothing.
- **Resolved:** `provider = "known"`, `input = null`.
- **Validation:** at least one family payload; a prefix length with every address.
- **Limits:** the declaration is an assertion. ClusterConfig cannot verify the address, and a
  stale declaration fails at runtime. Use it only for stable addresses. A dynamic DHCP lease
  is not an address; use a [hostname endpoint](ServiceEndpoints.md#hostname-endpoints).
- **Not in the evaluated configuration:** a `known` address exists only in the resolved address
  view, so selectors and `inference` do not see it as an interface address.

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
- `reference` is a normal alias provider with `type = null`. Its resolver uses the
  framework-provided `resolveAddress` helper to resolve the target’s concrete provider.
  External modules may implement alias providers through the same null-type contract; no
  other use of a null type is supported.
- **Resolved:** the target’s type and address payload, with `provider = "reference"` and
  `input = "<target>"`, plus the alias’s own `tags` and `intents`. The target’s `provider`,
  `input`, `tags`, and `intents` are not copied. Internally `resolveAddress` returns
  `{ type, payload; }`; the alias resolver does not copy the target’s framework metadata.
- **One level only:** `resolveAddress` accepts only concrete providers (`interface`, `bridge`,
  `inference`, `known`, `keepalived`). A target that is another `reference` or a
  `nodeAddress` is an error. A missing target is an error listing the available names.
  Because chains are not allowed, cycles cannot occur and no cycle detection is required.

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

- **Input options, node:** `interface` (required), `priority`, `state`, `trackInterfaces`,
  `nopreempt`, `useVmac`, `vmacInterface`, `vmacXmitBase`, `unicastSrcIp`, `unicastPeers`,
  `trackScripts`, and `extraConfig`. The node scope has no VIP address leaves.
- **Input options, cluster:** `virtualRouterId`, `authPass`, `advertInterval`, and
  `extraConfig`.
- **Address options:** the VIP family payloads, declared only at cluster scope.
- **Writes:** `services.keepalived.enable`, `services.keepalived.openFirewall`, and
  `services.keepalived.vrrpInstances.<input>` on participating nodes.
- **Priority:** explicit, or assigned deterministically from sorted participating node names.
  Explicit values are reserved; omitted nodes receive descending free values from `255`.
  Duplicate priorities are errors. Nix attribute order is not source order, so declaration
  order is never used.
- **Virtual router ID:** cluster-scoped per virtual router, explicit or assigned from sorted
  input names in the VRRP range `1..255`. Explicit IDs are reserved; duplicates are errors.
  It is never derived from the input name or from the priority.
- **Tracking:** `trackInterfaces = null` defaults to the VRRP interface; an explicit empty list
  disables tracking.
- **Resolved:** the VIP becomes a cluster address with `provider = "keepalived"` and
  `input = "<input>"`, type `ip`. The node branch produces no address; it makes the VIP work.
- **Validation:** a cluster `keepalived.<input>` must have at least one participating node
  declaring the same input; a node input must have a matching cluster input with at least one
  address. An external VIP that needs no VRRP is a [`known`](#known) cluster address.
- **Participating nodes** are machines and VMs; both are valid node scopes.

**Timing:** node configuration is contributed during cluster transformations, before the
first node evaluation, because participation is declared. VIP values resolve in
`eval.clusterConfig` from the current stage. Services only consume the resulting cluster
address. See [D18](Decisions.md#d18-keepalived-is-service-independent).

The node module realizes the shared cluster input as:

```nix
services.keepalived = {
  enable = true;
  openFirewall = true;

  vrrpInstances.<input> = {
    interface = "...";
    priority = 0..255;
    virtualRouterId = 1..255;
    trackInterfaces = [ "..." ];
    noPreempt = false;
    virtualIps = [ { addr = "10.0.0.100/24"; } ];
    extraConfig = ''
      advert_int 1
      authentication {
        auth_type PASS
        auth_pass "..."
      }
    '';
  };
};
```

`openFirewall` is set by the provider because VRRP traffic is otherwise blocked by the default
NixOS firewall. The `virtualIps` entries are generated from the cluster VIP declarations and
are not declared separately on the node.

## `nodeAddress`

Exposes one named address of a single node at cluster scope. It is the trivial bridge between
scopes: no load balancing, no failover, no grouping.

```nix
clusters.lab.network.nodeAddress.cp1.addresses.api = {
  address = "primary";
  tags = [ "single-node-api" ];
};
```

- **Input:** node name. The input is a machine or VM name; names are unique across both.
- **Address option:** `address`, the name of the concrete address on that node.
- **Resolved:** `provider = "nodeAddress"`, `input = "<node>"`, with the target’s type and
  address payload copied. The target’s `provider`, `input`, `tags`, and `intents` are not
  copied. `nodeAddress` is a normal provider definition; its resolver uses `resolveAddress`
  against the source node.
- **Fields:** the cluster address has its own `tags` and `intents`. Visibility defaults to
  `"cluster"` like every address leaf; it does not inherit the target’s visibility.
- **Validation:** the node must exist and must define the named **concrete** address after node
  resolution. A `reference` or another `nodeAddress` is not a valid target. Errors list the
  node and its available names.
- **Scope:** cluster only. On a node, use [`reference`](#reference).
- **No redundancy:** if the node is down, the address is down. See
  [D17](Decisions.md#d17-nodeaddress-promotes-one-node-address).

## Resolution

Providers contribute at two points: node modules before the first evaluation, and address
entries when `eval.clusterConfig` builds the current stage view.

1. **Provider node modules** — during cluster transformations, before the first node
   evaluation. A provider's `node.modules` are copied into a node's `nixosModules` only when
   that node declares at least one input for the provider; a provider with no node declaration
   contributes no node modules. Downstream phases all see the modules.
2. **Address entries** — in `eval.clusterConfig`, from the current stage configuration.
   Node-scope providers contribute only to the node resolved view under
   `clusterConfig.clusters.<c>.machines.<n>.network.addresses`, `...vms.<n>...`, and
   `...nodes.<n>...`. Cluster-scope providers contribute only to
   `clusterConfig.clusters.<c>.network.addresses`. The cluster view never contains node
   configuration or node-scope addresses. Neither resolved view contains provider declaration
   subtrees. Later stages may observe addresses added by later stages.

`resolve` runs once per declared provider input and receives the whole provider root plus the
current `input`. Resolvers must not read `clusterConfig.network.addresses`, because that would
make address resolution depend on its own output. `reference` and `nodeAddress` use
`resolveAddress` for their target, which resolves only concrete providers and therefore keeps
the graph one level deep. `resolveAddress` returns `{ type, payload; }`: the target entry's
type and payload only, without the target's framework metadata. An alias resolver maps every
declared alias name to that wrapper; the framework then adds the alias declaration's own
`provider`, `input`, `tags`, and `intents`.

Resolution is strict. For each declared input, `resolve` must return exactly the declared
address names: missing names, extra names, and unknown payload fields are errors. For `ip`, the
payload contains `ipv4` and `ipv6`, with at least one non-null; every non-null family requires
`address` and `prefixLength`.

## Writing an address provider

A provider implements a small contract: the options users write, the node configuration it
contributes, the address entries it resolves, and the validation that keeps bad declarations
out.

```nix
config.extensions.addressProviders.keepalived = {
  type = "ip";          # concrete providers only; aliases inherit the target type

  node = {
    inputOptions = { ... };    # default { }; null makes this scope inputless
    addressOptions = { ... };  # default { }

    modules = { clusterConfig, nodeName, providerConfig, input }: [ ... ];

    resolve = {
      clusterConfig,
      nodeName,
      nodeConfig,
      providerConfig,
      input,
      resolveAddress,
    }: {
      addresses = { ... };
    };
  };

  cluster = {
    inputOptions = { ... };    # node and cluster schemas may differ
    addressOptions = { ... };

    resolve = {
      clusterConfig,
      providerConfig,
      input,
      resolveAddress,
    }: {
      addresses = { ... };
    };
  };
};
```

| Part | Purpose |
| --- | --- |
| `type` | registered address type for concrete providers; `null` only for alias/reference providers, which inherit the target type |
| `node.inputOptions` | options for one node input; default `{ }`; `null` makes node scope inputless |
| `cluster.inputOptions` | options for one cluster input; default `{ }`; `null` makes cluster scope inputless |
| `node.addressOptions` | options specific to one node address leaf; default `{ }` |
| `cluster.addressOptions` | options specific to one cluster address leaf; default `{ }` |
| `node.modules` | NixOS modules for machines and VMs that declare the provider; optional, default `[ ]`; copied only for declared node inputs |
| `node.resolve` | node address entries; optional, default `{ addresses = { }; }` |
| `cluster.resolve` | cluster address entries; optional, default `{ addresses = { }; }` |
| `packages` | provider-root package declarations, same shape as service packages |

At least one of `node` or `cluster` is required. `type` is required for concrete providers.
Alias providers use `type = null` and return `{ type, payload; }` entries from their resolvers;
an alias may not be used for any other purpose. External modules may register alias providers
under the same contract.

Provider `packages` live at the provider root and use the same declaration contract as service
packages: `description`, `longDescription`, `action`, `destructive`, and a
`package = { clusterConfig }: drv` closure. They are exposed as
`packages.<system>.<cluster>.<provider>.<package>` and indexed with kind `addressProvider`.
A provider package path that collides with a cluster, service, machine, or VM package path is
an error.

`resolve` runs **once per declared provider input**, not once per address. `providerConfig` is
the complete `network.<provider>` root containing all inputs, options, and `addresses`.
`input` is the current input key, or `null` for an inputless provider. For an inputless
provider such as `known`, there is no input level: addresses are declared at
`network.<provider>.addresses.<name>`, `providerConfig` is that provider root, and `input` is
`null`. Omitting `inputOptions` never means inputless. An inputless scope has exactly one
invocation with `input = null`; a scope with no branch is not invoked at all; an inputful scope
is invoked once per declared input.

The framework processes the inputs of each declared scope. `node.modules` and `node.resolve`
run for each node input; `cluster.resolve` runs for each cluster input. A provider that needs
configuration on a subset of machines or VMs must expose a `node` branch and let the user
declare the input there, as `keepalived` does. Scope is implicit in the selected branch.

`resolveAddress` is available to alias providers:

```nix
resolveAddress {
  scope,          # "node" or "cluster"
  nodeName ? null,
  addressName,
}
```

It resolves one address by name in the requested scope by calling that provider’s
`node.resolve` or `cluster.resolve`.

`node.resolve` receives the node configuration of the **current stage**. It must not read
`clusterConfig.network.addresses`, `network.endpoints`, or `network.names`; those would make
address resolution depend on its own consumers. `cluster.resolve` receives the pre-address
cluster configuration for the current stage. Address providers never read service roles,
selectors, or endpoints.

**Resolved entries are produced by the framework.** Each `resolve` returns an `addresses`
attrset keyed by address name. The framework adds `provider`, `input`, `tags`, and `intents`
from the declaration, stores the entry under the provider’s type, and validates namespace
uniqueness per node or cluster. Providers never write into `clusterConfig` directly. The
resolved object has two layers:

- framework metadata: `provider`, `input`, `tags`, and `intents`;
- address payload: type-defined resolved fields, currently `ipv4` and `ipv6`.

`providerConfig` passed to a provider callback is the complete declaration root; it is not a
`clusterConfig` view. The resolved cluster and node views contain no provider declaration
subtrees.

`type` and `name` are path coordinates, not object fields. A concrete provider supplies the
payload; the framework supplies metadata from the declaration. `ipv4` and `ipv6` are declared
through provider options, but in the resolved view they are the `ip` address payload. Provider
options such as `inference.family`, `cidr`, `index`, and `match.*` are not resolved payload and
are never copied by an alias.

An alias inherits the target’s `type` and copies only the target’s payload. It never copies
the target’s `provider`, `input`, `tags`, or `intents`; those come from the alias declaration.
Payload schemas are closed: a provider must only emit fields defined by the address type.

`input` is the provider input for concrete providers, the target name for `reference`, the
source node for `nodeAddress`, and `null` for `known`. The object has no `interface` field.

**Framework namespace collisions:** `addresses`, `endpoints`, `names`, `nameProviders`, `routes`,
and `networks` are framework-owned paths under `network`. A provider with one of those names would
collide with a framework namespace and is rejected. This is a path collision, not a reserved
built-in provider name.

### Routes are not a provider concern

[Routes](Routes.md) are framework-owned ([D39](Decisions.md#d39-routes-are-framework-owned-not-an-address-provider))
and add **no** field to the provider contract
([D45](Decisions.md#d45-routes-add-no-field-to-the-address-provider-contract)). A provider does
not declare whether its input is a device, and it does not realize routes.

Realization is a framework-owned systemd oneshot that runs `ip route`
([D46](Decisions.md#d46-routes-are-realized-by-a-systemd-oneshot)). That decision exists because
the alternatives are unsafe or insufficient:

- writing `networking.interfaces.<dev>.ipv{4,6}.routes` emits a `40-<dev>` unit that sorts before
  a `match` provider's `.network` unit and shadows it, so the provider's addresses are never
  applied;
- the same option needs a kernel device name, which `match` deliberately does not have;
- `systemd.network.networks.<input>.routes` is equally device-bound;
- the nixpkgs option rejects `metric` on networkd.

Because realization is device-independent, a provider that owns a device needs to do nothing
special, and a route may target a device no provider declares.

**Rules:**

- Produce only evaluable addresses; runtime data is not an address.
- Use the node configuration of the current stage, not a frozen initial copy. Later stages may
  add configuration; this is intentional stage drift.
- Never read `clusterConfig.network.addresses`, service roles, selectors, or endpoints.
- An inputless provider declares addresses directly under the provider; it must not expect an
  input name.
- Every error names the declaration location, the input, and the candidates that caused it.
- Aliases use `resolveAddress` and may target only concrete providers. Chains and cycle
  detection are not part of the model.
- Alias providers copy the target’s type and payload only; `provider`, `input`, `tags`, and
  `intents` come from the alias declaration.

Documentation checklist for every provider: scopes, input or inputless, options, what it
writes, resolved output, validation, failure modes, one example, and interactions with other
providers. A provider never documents route realization; routes are framework-owned.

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
- [Routes](Routes.md) — why routes add no field to this contract.
- [Decisions](Decisions.md) — D7, D10, D13–D18, D22, D26, D30, D34, D37, D39, D45, D46.
