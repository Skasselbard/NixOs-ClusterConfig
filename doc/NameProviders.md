# Name Providers

> **Status:** design draft. Names and name providers are part of the target model, but not
> implemented yet. Broader cluster networks are deferred; see
> [Cluster Networks](ClusterNetworks.md).

Addresses answer “which IP does this node have”. Names answer “what is this thing called, and
who makes that name resolvable”. They are separate concerns: a name may exist for a node whose
address is only known at runtime, and a name may be published by a system NixOs ClusterConfig does
not manage.

Names matter for three reasons:

- clients and TLS certificates prefer stable hostnames over IPs;
- DHCP and SLAAC nodes have no evaluable address, so a name is the only usable handle;
- a cluster may publish names through hosts files, an internal DNS zone, or a DNS server fed by
  DHCP/DDNS.

This document is for cluster users who customize or disable names, and for authors of name
providers. Service implementers only need to know that an `ip` target carries an optional
`name`, while a `hostname` target carries only `hostname`; see
[Service Endpoints](ServiceEndpoints.md#resolved-targets).

## Lifecycle

| Layer | Who | Location | Purpose |
| --- | --- | --- | --- |
| derive a name | service maintainer | endpoint `ip.name` option | give an endpoint a stable default hostname |
| customize or disable | cluster user | `clusters.<c>.services.<svc>.endpoints.exposes.<name>.ip.name` | change the canonical name, add aliases, or opt out |
| aggregate | framework | `clusterConfig.clusters.<c>.network.names` | one cluster-wide name → endpoints/addresses view |
| configure a provider | cluster user | `clusters.<c>.network.nameProviders.<name>` | select nodes and set provider-specific options |
| realize | name provider | node modules or deployment artifacts | make managed names resolvable |
| resolve | runtime | clients, resolvers | the actual lookup |

`hostname` endpoints are aggregated as unmanaged names but are outside realization; see
[Unmanaged names](#unmanaged-names).

## Exposed names

Names are derived from `ip` endpoints, not declared separately. The canonical name is:

```text
<prefix>.<service>.<cluster>.<suffix>
```

`prefix` defaults to the endpoint name, so `kubernetes` with endpoint `api` in cluster `lab`
and suffix `example.com` produces `api.kubernetes.lab.example.com`.

The service maintainer sets the default; the cluster user can override it:

```nix
name = {
  canonical = true;     # false: no derived canonical name
  prefix = "api";       # null: minimal name, the service FQDN
  aliases = [ "k8s-api.lab.example.com" ];
};
```

- `canonical = true` creates `<prefix>.<service>.<cluster>.<suffix>`.
- `prefix = null` gives `<service>.<cluster>.<suffix>`.
- `canonical = false` removes the canonical name but keeps aliases.
- `canonical = false` with `aliases = []` means no names at all.
- Aliases are full DNS names. They resolve to the same target set as the canonical name.
- Aliases have no chains. A provider may use CNAME when a canonical name exists, or direct
  A/AAAA records when it does not.
- Every canonical name and alias must be a valid DNS name. Invalid labels or overlong names
  are evaluation errors.

The framework aggregates names cluster-wide:

```nix
network.names."api.kubernetes.lab.example.com" = {
  managed = true;
  visibility = "cluster";
  endpoints = [ <full resolved endpoint object> ];
  addresses = [ <full resolved address object> ];
  aliases = [ "k8s-api.lab.example.com" ];
};
```

- `endpoints` and `addresses` contain the resolved objects themselves, not names or string
  keys. A provider sees the actual data without a second lookup.
- `visibility` is the **minimum** across contributing endpoints: the most restrictive
  audience. A name publishes all its targets, so the highest visibility would leak a
  cluster-only address through a public name.
- A warning is appropriate when endpoints sharing a name differ in visibility or resolve to
  disjoint address sets; both usually indicate a prefix mistake.
- Alias entries use `managed = true` and `aliasOf = "<canonical-name>"`. If the canonical name
  is disabled, `aliasOf = null` and the alias stands on its own.

Two endpoints of one service may share a name, for example two ports under the service FQDN.
That aggregates their endpoints and addresses.

A `hostname` endpoint is aggregated as `managed = false`; see
[Unmanaged names](#unmanaged-names).

## Name providers

Name providers are first-class network providers under
`clusterConfig.clusters.<c>.network.nameProviders`. They are not registered under
`extensions.clusterServices`; they form a separate network-level registry whose option surface
mirrors cluster services where the two do not contradict.

A name provider may:

- filter which managed names it realizes;
- select nodes and use roles, exactly like a service;
- contribute NixOS modules to selected nodes;
- contribute packages or deployment artifacts;
- expose provider-specific options;
- use late-evaluated config.

## Registering a name provider

Register a name provider under `extensions.nameProviders.<name>`. Use the same shape as a
cluster service, plus `filter`:

```nix
config.extensions.nameProviders.hosts = {
  defaultModule = import ./hosts.nix;
  roles = [ "hosts" ];

  options = {
    includeNodeNames = lib.mkOption {
      type = lib.types.bool;
      default = true;
    };
  };

  filter = { name, entry, config, clusterConfig }: ...;

  packages = { ... };       # optional, same as a service
  late.config = { ... };    # optional, same as a service
};
```

| Field | Same as a cluster service? | Meaning |
| --- | --- | --- |
| `defaultModule` | yes | NixOS module applied to selected nodes |
| `roles` | yes | role names the provider supports |
| `options` | yes | options added to `network.nameProviders.<name>` |
| `packages` | yes | packages generated for the provider |
| `late.config` | yes | values computed after final evaluation |
| `filter` | name-provider-specific | which managed names the provider realizes |

## Configuring a name provider

A name provider is configured at the cluster level, using the service-like fields:

```nix
clusters.lab.network.nameProviders.hosts = {
  selectors = [ filters.clusterNodes ];
  roles.hosts = [ filters.clusterNodes ];

  includeNodeNames = true;
};
```

| Field | Same as a cluster service? | Meaning |
| --- | --- | --- |
| `selectors` | yes | nodes that receive the provider’s node modules; `[]` for artifact-only providers |
| `roles.<name>` | yes | filters resolved to nodes for that role |
| `definition` | yes | NixOS module, defaulting to `defaultModule` |
| `extraConfig` | yes | additional NixOS module |
| provider options | yes | options declared by `options` |

Provider-specific options live beside framework options and are useful for realization policy: included or
excluded suffixes, DNS zone and TTL, node-name inclusion, alias handling, and provider filters.
They do not change the framework contract.

Presence of `network.nameProviders.<name>` activates the provider. There is no separate
`enable` flag.

## Provider-local resolved view

The cluster-level provider object carries the resolved selectors, roles, the provider’s
options, and the names it realizes:

```nix
clusterConfig.clusters.lab.network.nameProviders.hosts = {
  selectors = [ <resolved nodes> ];
  roles = {
    hosts = [ <resolved nodes> ];
  };
  names = {
    # full network.names entries selected by the provider filter
  };
  includeNodeNames = true;
};
```

`names` is the filtered set of `network.names` entries:

```nix
config.clusterConfig.clusters.this.network.nameProviders.hosts.names
```

The filter also determines realization warnings: a managed name is realized when at least one
active provider’s filter selects it. If no provider selects it, it is inert and warned about
once per cluster.

## The hosts provider

The hosts provider is an instance of the name-provider interface. It writes `/etc/hosts`
entries on selected nodes. The current `simple-dns` service is the first implementation; its
target configuration moves to `network.nameProviders.hosts`.

```nix
config.extensions.nameProviders.hosts = {
  defaultModule = import ./hosts.nix;
  roles = [ "hosts" ];

  options = {
    includeNodeNames = lib.mkOption {
      type = lib.types.bool;
      default = true;
    };
  };

  filter = { name, entry, config, clusterConfig }:
    entry.managed && entry.addresses != [ ];
};
```

```nix
clusters.lab.network.nameProviders.hosts = {
  selectors = [ filters.clusterNodes ];
  roles.hosts = [ filters.clusterNodes ];
  includeNodeNames = true;
};
```

The hosts module reads:

- `network.nameProviders.hosts.names` for managed names with addresses;
- `roles.hosts` for node FQDNs to include;
- `selectors` to know which nodes receive entries;
- `includeNodeNames` to include or omit node FQDNs.

Contract:

1. Write only managed names that have at least one address.
2. Ignore unmanaged `hostname` entries: they have no address to write.
3. For each name/address pair, write `<ip> <fqdn> [aliases...]`.
4. Include IPv4 and IPv6 entries.
5. Merge with existing `networking.extraHosts`; never modify `localhost`.
6. Emit deterministic ordering: sort by FQDN, then address family and address.
7. Apply only on nodes matched by `selectors`.
8. Include node FQDNs selected by `roles.hosts` when `includeNodeNames = true`.
9. Report duplicate or conflicting names at aggregation time; do not silently overwrite.

The hosts provider is not a special cluster service. It is a name provider that happens to
configure nodes.

## Writing a name provider

A name provider implements a small contract:

```nix
config.extensions.nameProviders.<name> = {
  defaultModule = { ... }: { ... };   # optional if artifact-only
  roles = [ ... ];                     # optional
  options = { ... };                   # provider-specific options
  filter = { name, entry, config, clusterConfig }: ...;
  packages = { ... };                  # optional
  late.config = { ... };               # optional
};
```

Rules:

- `filter` receives the full `network.names` entry. It must return true only for names the
  provider can realize.
- The framework enforces `managed = true`; a provider must not claim unmanaged names.
- A provider must not mutate `clusterConfig`.
- A node-contributing provider uses `selectors`, `roles`, `definition`, and `extraConfig` like
  a service.
- Provider output must be deterministic and idempotent.
- Filtering and realization run after endpoint resolution and name aggregation. Node modules
  are contributed before final node evaluation.
- A provider must not read service declarations directly. It consumes the name aggregate and
  its own resolved view.
- Every error names the FQDN and the provider.

The `filter` function may read provider options through `config`, so a provider can expose
options such as included suffixes, excluded names, or DNS zones without changing the framework
contract.


## Unmanaged names

A `hostname` endpoint is a literal name managed outside ClusterConfig. It is still part of
`network.names`, so users and tooling can see it:

```nix
network.names."db.example.com" = {
  managed = false;
  visibility = "cluster";
  endpoints = [ <full resolved hostname endpoint object> ];
  addresses = [ ];
  aliases = [ "db-read.example.com" ];
};
```

- It is never realized by a name provider.
- It never produces an unrealized-name warning.
- It has no addresses, so a hosts provider cannot write an entry for it.
- A managed and unmanaged endpoint claiming the same FQDN is a conflict.
- External dependency bindings are not endpoints and are not aggregated.

The name must resolve through external DNS, a DHCP/DDNS-fed DNS server, or another system.

## Name aliases

Aliases are additional DNS names for the same endpoint set. For an `ip` endpoint they are part
of the `ip.name` block; a `hostname` endpoint carries literal `aliases` instead.

```nix
name = {
  canonical = false;
  aliases = [
    "api.lab.example.com"
    "k8s-api.lab.example.com"
  ];
};
```

- `canonical = false` with aliases means only the aliases exist.
- Aliases are full DNS names, not relative labels.
- They inherit the effective minimum visibility of the endpoints.
- They do not have their own provider overrides.
- They cannot collide with another name.
- Name providers may realize an alias as a CNAME to the canonical name, as duplicate A/AAAA
  records, or as additional hosts names. There are no alias chains.
- If the canonical name is disabled, an alias is realized directly from its endpoint set.

`hostname` aliases are literal/unmanaged and may be aggregated for tooling, but name providers
do not realize them.

## Node-level names

A node may eventually need more than its cluster FQDN. That would be a separate node-local
block, not a leaf in the address or endpoint tree, so address, endpoint, and name providers
keep independent shapes.

Until then, node names are exactly `<node>.<cluster>.<suffix>`. A hosts provider can include
them, but service endpoint names remain the primary managed names.

## Non-goals

- No runtime service discovery.
- No automatic DNS, load balancing, or failover from a name declaration.
- No runtime address observation feeding back into evaluation.
- No DHCP lease observation as an address or a service name source.

## Open questions

1. The exact syntax for per-name provider overrides and provider filters.
2. Whether the DNS provider is a deployment artifact, a node service, or both.
3. Whether hosts entries include aliases beyond the exposed name and node FQDN.
4. How a dynamic name provider associates service-selected nodes with runtime addresses;
   `hostname` endpoints are literal and external until that exists.
5. Whether a DNS provider should emit CNAMEs or duplicate A/AAAA records for aliases by
   default.
6. Whether node-level names need their own alias block.

## See also

- [Service Endpoints](ServiceEndpoints.md#exposed-names) — where names come from.
- [Service Endpoints](ServiceEndpoints.md#hostname-endpoints) — literal hostname endpoints.
- [Node Addresses](NodeAddresses.md) — evaluable addresses behind names.
- [Address Providers](AddressProviders.md) — why DHCP is neither an address nor a name provider.
- [Cluster Networks](ClusterNetworks.md) — deferred network concept.
- [Decisions](Decisions.md) — D7, D23, D24, D25, D27, D28, D30, D31, D33.
