# Node Addresses

> **Status:** design draft. Addresses are not implemented yet. They are the backing model for
> [service endpoints](ServiceEndpoints.md) and [names](NameProviders.md).

An **address** is a named, evaluable IP address that belongs to a node or to a cluster. It is
the stable handle a [service endpoint](ServiceEndpoints.md) uses instead of hard-coding an
interface or a literal IP.

Addresses exist because services need a provider-independent answer to “which IP does this
node have, and which one should I use?”.
This model separates the three:

| Concept | Question | Document |
| --- | --- | --- |
| address | which IP exists on this node or cluster? | this document |
| [endpoint](ServiceEndpoints.md) | what does a service offer, and where? | Service Endpoints |
| [name](NameProviders.md) | what is this thing called, and who resolves it? | Name Providers |

The document has two audiences. Cluster users declare addresses and need the declaration and
uniqueness rules. Provider and service authors need the resolved shape and the resolution
model; those parts are marked as authoring material.

Only **evaluable** addresses are in scope. DHCP leases, SLAAC, temporary IPv6 addresses, and
runtime discovery are not addresses; they are handled by [names](NameProviders.md).

## Lifecycle

| Layer | Who | Location | Purpose |
| --- | --- | --- | --- |
| register a provider | provider author | `extensions.addressProviders.<name>` | teach ClusterConfig how to produce addresses |
| declare a node address | cluster user | `machines.<n>.network.<provider>.<input>.addresses.<name>` | assign an address to a machine or VM |
| declare a cluster address | cluster user | `clusters.<c>.network.<provider>.<input>.addresses.<name>` | define an address not owned by one node |
| resolve | framework | after the initial node evaluation | build the provider-independent view |
| consume | service implementations and tooling | `clusterConfig.clusters.<c>…network.addresses` | select addresses for endpoints |
| realize | provider node modules | `networking.interfaces`, keepalived | configure the actual machine |

`<input>` is omitted for inputless providers such as `known`, which declare at
`network.known.addresses.<name>`.

Declaring a node address normally changes that node's NixOS configuration: the interface is
configured and the machine has to be rebuilt and redeployed. A cluster address, realized by e.g.
keepalived, changes the nodes that participate in the configuration. `known` is the exception:
it configures nothing and only records a stable address. Declarations are not free metadata.

The resolved view is not something a cluster user reads. It exists so that service
implementations and tooling can refer to addresses by name without knowing which provider
produced them. Its shape is documented under [authoring](#resolved-view-for-authors).

## Using addresses

Every address is declared under a [provider](AddressProviders.md) and a name. Most providers
add an input level for configuration shared by several addresses.

- **provider** — how the address is produced, for example `interface`, `bridge`, `inference`.
- **input** — optional. What the provider works from: a device name, an interface, a VRRP
  instance, or a node name. It is not always an interface and does not have to be declared, i.e.
  `known` is inputless.
- **name** — the address name, unique within its node or cluster scope.


```nix
machines.node1.network = {
  # Assign 10.0.0.5/24 to the existing interface eth1.
  interface.eth1.addresses.kubeapi = {
    ipv4 = { address = "10.0.0.5"; prefixLength = 24; };
  };

  # Create bridge br0 from eth0 and give it two addresses.
  # The bridge configuration is declared once; both addresses share it.
  bridge.br0 = {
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

  # Adopt the IPv4 address of eth0 that falls inside 10.0.0.0/24.
  # Useful when the address is configured elsewhere and must not be duplicated.
  inference.eth0.addresses.primary = {
    cidr = "10.0.0.0/24";
    tags = [ "primary" ];
  };

  # Publish the same address under a second name with a different intent.
  reference.primary.addresses.public = {
    intents.visibility = "public";
  };
};
```

Cluster addresses use the same shape one level up:

```nix
clusters.lab.network = {
  # `api` is the name of a VRRP virtual-router instance; the name is arbitrary.
  # The nodes that join the router declare the same input on their own side.
  keepalived.api.addresses.vip = {
    ipv4 = { address = "10.0.0.100"; prefixLength = 24; };
    tags = [ "api" ];
  };

  # Promote node cp1's primary address to cluster scope, without a VIP.
  nodeAddress.cp1.addresses.api = {
    address = "primary";
    tags = [ "single-node-api" ];
  };
};
```

When the address exists but ClusterConfig must not configure it, use the inputless `known`
provider: `machines.node1.network.known.addresses.<name>` for a node address, or
`clusters.lab.network.known.addresses.<name>` for a cluster address. `known` records a stable
address such as a DHCP reservation; it cannot verify it. See
[known](AddressProviders.md#known).

## Leaf options

Every leaf carries framework-owned fields and provider-owned options. The split matters
because consumers rely on the framework fields, while the provider knows how the address is
built.

| Field | Owner | Default | Meaning |
| --- | --- | --- | --- |
| `tags` | framework | `[ ]` | free-form classification used by endpoint selectors |
| `intents.visibility` | framework | `"cluster"` | structured semantics; see below |
| provider options | provider | provider-defined | everything else |

`ipv4` and `ipv6` are **provider options**, not part of the framework contract:

| Provider | Address options |
| --- | --- |
| `interface`, `bridge`, `keepalived` | `ipv4`, `ipv6` |
| `known` | `ipv4`, `ipv6`, optional `interface` (node scope) |
| `inference` | `family`, `cidr`, `index` |
| `reference` | none |
| `nodeAddress` | `address`, the name of the node address to copy |

A family payload is always an object, and the prefix length is a separate field:

```nix
ipv4 = { address = "10.0.0.20"; prefixLength = 24; };
```

Never write `"10.0.0.20/24"` as an address value. The prefix is part of routing, not of the
address string, and keeping it separate avoids ambiguous parsing.

## Uniqueness

Address names live in two independent namespaces:

| Scope | Namespace | Reuse |
| --- | --- | --- |
| node | one node | the same name may exist on other nodes |
| cluster | one cluster | independent of node names |

Within **one node**, names are unique across all providers, inputs, and kinds:

```nix
machines.node1.network.interface.eth1.addresses.primary = { ... };
machines.node1.network.inference.eth0.addresses.primary = { ... };
# error: node1 already defines the address 'primary'
#        (interface.eth1 and inference.eth0)
```

The same name on another node is allowed and expected:

```nix
machines.node1.network.interface.eth0.addresses.primary = { ... };
machines.node2.network.interface.eth0.addresses.primary = { ... };
# allowed: each node has its own primary
```

A node address `api` and a cluster address `api` may coexist, because node and cluster scopes
are independent. Kind grouping does not relax uniqueness: `ip` and a future `unix` cannot
both define `primary` on the same node. A bare name therefore always identifies exactly one
address in its scope, which is what `bind` and endpoint selectors rely on.

Reusing a name across nodes is a useful correlation:

- `address = { node = "primary"; }` means “the address named `primary` on every selected
  node”.
- The same name can express that each node has a link in the same role or network, for example
  `primary`, `kubernetes`, or `lan`.
- The name is a local selector, not a global identifier, and it does not prove that the links
  are connected.

Cluster networks may later use these conventions, but they do not introduce a third address
namespace in this model.

## `primary` is a convention

A node that wants a default address names one `primary`. It is usually a
[reference](AddressProviders.md#reference) to another address or an address declared directly
on an interface:

```nix
machines.node1.network = {
  interface.eth0.addresses.primary = {
    ipv4 = { address = "10.0.0.11"; prefixLength = 24; };
  };
};
```

Other nodes may also define `primary`. There is no cluster-wide primary; the name is local to
each node.

## References and `nodeAddress`

Two providers read other addresses instead of producing one from configuration:

- [`reference`](AddressProviders.md#reference) aliases an address in the **same** scope, with
  its own tags and intents. A node reference reads that node's addresses; a cluster reference
  reads the cluster's addresses.
- [`nodeAddress`](AddressProviders.md#nodeaddress) exposes **one named node address** at
  cluster scope. It adds no load balancing or failover.

References are **one level only**: the target must be an address produced by a concrete
provider (`interface`, `bridge`, `inference`, `known`, `keepalived`). A reference copies the
target's resolved value and adds its own tags and intents; it does not re-resolve or create a
different address. Chains are not part of the model, so a cycle cannot form and no cycle
detection is required. This keeps alias-of-alias indirection out of the configuration; if two
names are needed, both reference the concrete address.

## Resolution

Addresses resolve in **one phase**, after the initial node evaluation and during the `clusterConfig` assembly.

- `inference` reads the initial node configuration.
- `nodeAddress` copies one node address into cluster scope.
- A `reference` copies a concrete address in the same scope; references never chain.
- Provider node modules — interface configuration, bridges, and keepalived — are contributed
  earlier, during cluster transformations, so `networking.interfaces` and `node.ips` already
  contain them when the initial evaluation runs.

A lazy, one-pass implementation is valid. Declaration order and attribute order are not
semantic. Resolution is computed **once per cluster** and reused; it is not re-derived per
node or per package. See
[D14](Decisions.md#d14-addresses-resolve-in-one-phase-after-the-initial-evaluation).

Only evaluated configuration is visible. DHCP leases, SLAAC, temporary IPv6 addresses, and
runtime discovery are not addresses; a node reachable only through such a mechanism must be
consumed by [name](NameProviders.md).

## Intents and visibility

A node often has several addresses, and consumers need a structured way to choose between
them and to record what an address is for. `intents.visibility` is that structure. It is a
**semantic input**, not documentation-only metadata:

| Value | Intended audience |
| --- | --- |
| `loopback` | the node itself |
| `node` | the node's own interfaces |
| `cluster` | other nodes in the cluster |
| `site` | the local network |
| `public` | arbitrary external clients |

The ordering is `loopback < node < cluster < site < public`. The default is `"cluster"`.
Name aggregates use the minimum across contributing endpoints.

Consumers use it for selection and validation. Endpoint bind validation is the current narrow
exception: a target with `loopback` or `node` visibility constrains the bind, as described in
[Service Endpoints](ServiceEndpoints.md#address-and-bind-selectors). Name providers also use
endpoint visibility to decide where a name may be published. Future consumers may include DNS
zone selection.

An intent does not by itself open a firewall, create a route, publish a name, or prove that
traffic flows. Each consumer documents how it interprets the value. See
[D6](Decisions.md#d6-visibility-is-intent-not-reachability).

`tags` remain the free-form channel. Use a tag when nobody needs a fixed key, and an intent
when a consumer reads a specific value. [Service endpoints](ServiceEndpoints.md#exposed-names)
use the same visibility vocabulary for the names they expose.

## Resolved view (for authors)

This section is for provider and service authors. Cluster users do not need it.

### What, where, when

| Question | Answer |
| --- | --- |
| What | a provider-independent resolved address object |
| Where | node: `clusterConfig.clusters.<c>.machines.<n>.network.addresses.<kind>.<name>`; cluster: `clusterConfig.clusters.<c>.network.addresses.<kind>.<name>` |
| When | after address resolution and before endpoint resolution; for provider/service authors and tooling, not cluster-user declarations |

The object is data, not a declaration: changing it does nothing.

```nix
clusterConfig.clusters.lab.machines.node1.network.addresses.ip.podman = {
  provider = "bridge";
  input = "br0";
  interface = "br0";
  ipv4 = { address = "10.0.0.20"; prefixLength = 24; };
  ipv6 = null;
  intents.visibility = "node";
  tags = [ "podman" ];
};
```

- `provider` and `input` record how the address was produced; `input` is `null` for an
  inputless provider such as `known`.
- `interface` is the device the address belongs to, when the provider has one.
- `ipv4` and `ipv6` are family payloads; at least one is non-null.
- `kind` and `name` are not repeated: they are the path.

The object is deliberately provider-independent. A service selects an address by name and
reads the same shape whether it came from an interface, a bridge, inference, or a copy.

## See also

- [Address Providers](AddressProviders.md) — how each address is produced.
- [Service Endpoints](ServiceEndpoints.md) — the consumer side.
- [Name Providers](NameProviders.md) — names for endpoints and runtime-addressed nodes.
- [Decisions](Decisions.md) — D6, D10, D14, D17, D22, D26, D29, D30, D31, D34.
