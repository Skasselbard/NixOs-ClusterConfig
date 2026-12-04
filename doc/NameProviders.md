# Name Providers

> **Status:** design implemented through Phase 5. Name types, endpoint and node
> name aggregation, `network.names`/`network.nameProviders`, and the built-in
> `simple-dns` name provider are implemented. Broader cluster networks are
> deferred; see [Cluster Networks](ClusterNetworks.md).

Addresses answer “which IP does this node have”. Names answer “what is this thing called, and
who makes that name resolvable”. They are separate concerns: a name may exist for a node whose
address is only known at runtime, and a name may be published by a system NixOs ClusterConfig does
not manage.

Names matter for three reasons:

- clients and TLS certificates prefer stable hostnames over IPs;
- DHCP and SLAAC nodes have no evaluable address, so a name is the only usable handle;
- a cluster may publish names through hosts files, an internal DNS zone, or a DNS server fed by
  DHCP/DDNS.

This document is for cluster users who customize names and for authors of name providers.
Service implementers only need the endpoint result: an `ip` target carries an optional `name`,
while a `hostname` target carries `hostname`; see
[Service Endpoints](ServiceEndpoints.md#resolved-targets).

## Lifecycle

| Layer | Who | Location | Purpose |
| --- | --- | --- | --- |
| derive endpoint names | service maintainer | endpoint type and `ip.name`/`hostname` settings | give endpoints stable names |
| derive node names | cluster user | `machines.<n>.network.name.<type>` / `vms.<n>.network.name.<type>` | give nodes an intrinsic name |
| customize | cluster user | `clusters.<c>.services.<svc>.endpoints.exposes.<type>.<name>` | override endpoint name settings or visibility |
| aggregate | framework | `clusterConfig.clusters.<c>.network.names` | complete endpoint and node name → addresses view |
| configure a provider | cluster user | `clusters.<c>.services.<name>` | configure the provider service like any other service |
| publish | name-provider service | `network.nameProviders.<service>` | filtered names exposed to the provider module |
| realize | name provider | node modules or deployment artifacts | make names resolvable |
| resolve | runtime | clients, resolvers | the actual lookup |

Name providers are ordinary cluster services with an optional `names.provide` registration.

## Names are typed

Names live under a name type:

```text
network.names.<nameType>.<fqdn>
```

The current built-in endpoint types produce `dns` names:

```nix
network.names.dns."api.kubernetes.lab.example.com" = { ... };
```

A name type is not an endpoint type. Future endpoint types can return other name types without
changing DNS name providers.

An endpoint resolver returns type-specific names keyed by name type and FQDN. Endpoint
resolution adds framework metadata; the resolver itself does not set `managed`, `visibility`,
`addresses`, or `endpoints`:

```nix
names = {
  dns = {
    "api.kubernetes.lab.example.com" = {
      canonical = true;
      aliases = [ "k8s-api.lab.example.com" ];
      aliasOf = null;
      managed = true;
      visibility = "cluster";
      addresses = [ <target address object> ];
    };

    "k8s-api.lab.example.com" = {
      canonical = false;
      aliases = [ ];
      aliasOf = "api.kubernetes.lab.example.com";
      managed = true;
      visibility = "cluster";
      addresses = [ <target address object> ];
    };
  };
};
```

Endpoint name entries do **not** contain `endpoints`. The endpoint is their context, and a
back-reference would make the structure recursive. Only the aggregate adds that field.

`hostname` endpoints return `dns` names with `managed = false`.

## Name types

Name types are extension points. The built-in name type is `dns`:

```nix
config.extensions.nameTypes.dns = {
  description = "DNS names.";
  validateName = helpers.validateDnsName;

  endpoints.options = {
    canonical = mkOption { type = bool; };
    aliases = mkOption { type = listOf str; default = [ ]; };
    aliasOf = mkOption { type = nullOr str; default = null; };
  };

  node.options = {
    canonical = mkOption { type = bool; default = true; };
    aliases = mkOption { type = listOf str; default = [ ]; };
  };
};
```

`validateName` is optional and receives the FQDN key. It must return the name or throw.

`endpoints.options` defines the **type-specific** fields of endpoint name entries and the flat resolved `network.names` entries. `node.options` defines the type-specific fields users may configure for node names. A `null` options tree means the name type does not support that source; an empty attribute set means the source is supported but has no type-specific fields. A name type must declare at least one source.

`network.names.<nameType>` exists when either source is supported. `network.name.<nameType>` exists only when `node.options` is declared. An endpoint resolver that returns a name type without `endpoints.options` fails during evaluation.

Resolved entries are **flat**: the fields are inserted directly into `network.names.<nameType>.<name>`.

| Field | Owner | Endpoint `names` result | `network.names` aggregate |
| --- | --- | --- | --- |
| `canonical`, `aliases`, `aliasOf` | name type | yes | yes |
| `cluster` | framework | no | yes |
| `managed` | framework | yes | yes |
| `visibility` | framework | yes | yes |
| `addresses` | framework | yes | yes |
| `endpoints` | framework aggregate | no | yes |
| `nodes` | framework aggregate | no | yes |

`managed` is common framework metadata, not a `dns`-specific option. Endpoint types declare
`expose.names.managed` (default `true`; `hostname` sets `false`); the framework injects the
value and strips any resolver-supplied copy. `visibility` is derived from the **effective**
endpoint visibility, which the endpoint type owns: an explicit `intents.visibility` wins;
otherwise `ip` uses the minimum target address visibility, `hostname` falls back to
`"cluster"`, and `unix` falls back to `"node"`. Extension types supply their own fallback,
defaulting to `"cluster"`. `addresses` contains target addresses, never per-node bind values.
The aggregate's `endpoints` contains full resolved endpoint objects; endpoint-level entries
omit it.

`network.names.<nameType>` are generated only for registered
name types. Unknown name types fail during evaluation. A future name type can define different
type-specific fields; for example, a Unix socket name type need not have `aliases`.

## Exposed names

Endpoint names are derived from endpoints, not declared separately. For `ip`:

```nix
name = {
  canonical = true;     # false: no derived canonical name
  prefix = "api";       # null: service FQDN; default: endpoint name
  aliases = [ "k8s-api.lab.example.com" ];
};
```

- `canonical = true` creates `<prefix>.<service>.<cluster>.<suffix>`.
- `prefix = null` gives `<service>.<cluster>.<suffix>`.
- `canonical = false` removes the canonical name but keeps aliases.
- `canonical = false` with `aliases = []` means no names at all.
- Aliases are full DNS names and resolve to the same endpoint set.
- Aliases have no chains.
- Every canonical name and alias must be a valid DNS name.
- `hostname` endpoints use literal `hostname` and `aliases`; they are unmanaged.

Names are aggregated per type as a complete flat list:

```nix
network.names.dns."api.kubernetes.lab.example.com" = {
  cluster = "lab";
  canonical = true;
  managed = true;
  visibility = "cluster";
  endpoints = [ <full resolved endpoint object> ];
  addresses = [ <target address object> ];
  aliases = [ "k8s-api.lab.example.com" ];
  aliasOf = null;
  nodes = [ ];
};

network.names.dns."k8s-api.lab.example.com" = {
  cluster = "lab";
  canonical = false;
  managed = true;
  visibility = "cluster";
  endpoints = [ <full resolved endpoint object> ];
  addresses = [ <target address object> ];
  aliases = [ ];
  aliasOf = "api.kubernetes.lab.example.com";
  nodes = [ ];
};
```

- `canonical` is `true` for a canonical name and `false` for an alias or standalone alias.
- `aliasOf` points at the canonical FQDN for aliases.
- Canonical entries keep `aliases` as a navigation aid.
- Name providers process the managed flat list and ignore the `aliases` field. Each alias is
  realized once from its own entry.
- `endpoints` contains full resolved endpoint objects.
- `addresses` contains the endpoints’ **target addresses**. Unmanaged `hostname` names have `addresses = [ ]`.
- `visibility` is the **minimum** across contributing endpoints.
- A managed and unmanaged endpoint claiming the same FQDN is a conflict.
- External dependency bindings are not aggregated.

## Node names

Nodes contribute intrinsic names to the same aggregate. They are not endpoints and do not use `endpoints`.

```nix
machines.node1.network.name.dns = {
  canonical = true;
  aliases = [ "node1" ];
  addresses = null; # all eligible IP addresses
  managed = true;
};
```

- The canonical name is the node FQDN.
- `aliases` become separate alias entries with `aliasOf` pointing at the canonical FQDN.
- `addresses = null` selects all node `ip` addresses.
- `addresses = [ "primary" ]` selects by address name.
- `loopback` and `node` visibility addresses are excluded.
- An address named `primary` is ordered first.
- `managed = true` by default and uses the normal provider filter and warning behavior.
- `managed = false` keeps the entries in `network.names` but excludes them from provider views and warnings.
- Node entries carry `nodes = [ "node1" ]`, `endpoints = [ ]`, and `cluster`.

Node names are an intrinsic source, not an address-provider feature.

The minimum uses the order:

```text
loopback < node < cluster < site < public
```

Endpoint effective visibility is owned by the endpoint type. An explicit
`intents.visibility` wins; otherwise `ip` inherits the minimum visibility of its target
addresses, `hostname` falls back to `"cluster"`, and `unix` falls back to `"node"`. Extension
types default to `"cluster"` unless they provide their own fallback.

## Registering a name provider

A service becomes a name provider by declaring `names.provide.<nameType>`:

```nix
config.extensions.clusterServices.hosts = {
  defaultModule = import ./hosts.nix;
  roles = [ "hosts" ];

  options = {
    includeNodeNames = lib.mkOption {
      type = lib.types.bool;
      default = true;
    };
  };

  names.provide.dns = {
    name,
    entry,
    settings,
    clusterConfig,
  }: entry.addresses != [ ];
};
```

`names.provide.<nameType>` defaults to `null`. A service with one or more non-null entries in
`names.provide` is a name provider for those name types. `names.provide` itself defaults to
`{ }`, and only registered name types have an option path.

This reuses all normal service behavior:

- `serviceSelection` and `node.services`;
- `defaultModule`, `definition`, and `extraConfig`;
- `selectors` and roles;
- `packages` and `late.config`;
- normal user configuration under `clusters.<c>.services.<name>`.

### Filter signature

```nix
names.provide.dns = {
  name,           # the FQDN key
  entry,          # the full network.names.dns aggregate entry
  settings,       # the provider service's resolved service configuration
  clusterConfig,  # the endpoint-resolved cluster view
}: bool;
```

The filter must return a boolean. It should use `entry` for the current name and
`clusterConfig` only for additional policy. It must not read its own
`network.nameProviders.<self>` output, which would recurse.

The cluster view passed to a filter is the resolved view at the endpoint stage:
addresses and endpoints are populated, but `network.names` and
`network.nameProviders` are not. The two main concepts are the **cluster definition**
(the declaration tree under `config.domain`) and the **resolved view** (the result of
`eval.clusterConfig`); stages are sub-qualifiers of the resolved view.

### Cluster-network view

The framework generates a minimal read-only view:

```nix
clusterConfig.clusters.lab.network.nameProviders.hosts = {
  service = <full resolved hosts service object>;
  names = {
    dns = {
      # filtered network.names.dns entries
    };
  };
};
```

Selectors, roles, and user settings are read through `service`; they are not copied into
the provider view. A service with no non-null `names.provide` entry is absent.

The provider module reads:

```nix
config.clusterConfig.clusters.this.network.nameProviders.hosts.names.dns
```


A service can provide several name types:

```nix
names.provide.dns = { ... };
names.provide.other = { ... };
```

The filters do not need to be the same.

Rules:

- `names.provide.<type>` receives the full, flat aggregate entry for that type, including
  `cluster`, `managed`, `visibility`, `endpoints`, `nodes`, and `addresses`.
- Filters are invoked only for managed entries, so `managed` is always `true` in the entry they
  receive; unmanaged entries and `managed = false` node names are excluded before filtering and
  never appear in `network.nameProviders`.
- The filter must return a boolean.
- A provider must not mutate `clusterConfig`.
- A provider must not read its own `network.nameProviders.<self>` output.
- Provider output must be deterministic and idempotent.
- Name filtering runs after endpoint resolution and name aggregation, before final node
  evaluation.
- A provider must not read service declarations directly when the name aggregate is enough.
- Every error names the FQDN and the provider.

## Hosts provider

The built-in `simple-dns` module registers a service named `dns` and writes `/etc/hosts`
entries on selected nodes. It is a normal service with `names.provide.dns`.

```nix
config.extensions.clusterServices.dns = {
  defaultModule = import ./staticDns.nix;
  roles = [ "hosts" ];

  options = {
    includeNodeNames = lib.mkOption {
      type = lib.types.bool;
      default = true;
    };
  };

  names.provide.dns = { entry, settings, ... }:
    let
      roleNodeNames = map (node: node.name) settings.roles.hosts;
      nodeAllowed =
        roleNodeNames == [ ]
        || lib.all (nodeName: builtins.elem nodeName roleNodeNames) entry.nodes;
    in
    entry.addresses != [ ]
    && (entry.nodes == [ ] || settings.includeNodeNames && nodeAllowed);
};
```

```nix
clusters.lab.services.dns = {
  selectors = [ filters.clusterNodes ];
  roles.hosts = [ filters.clusterNodes ];
  includeNodeNames = true;
};
```

The DNS module reads:

- `network.nameProviders.dns.names.dns` for managed endpoint and node names with addresses;
- `network.nameProviders.dns.service.roles.hosts` to optionally restrict node names;
- `network.nameProviders.dns.service.includeNodeNames` to include or omit node names.

Contract:

1. Write only managed names that have at least one address.
2. Unmanaged `hostname` entries and `managed = false` node names are excluded before filtering.
3. Write one entry per FQDN. Do not expand the canonical `aliases` field.
4. Include IPv4 and IPv6 entries.
5. Merge with existing `networking.extraHosts`; never modify `localhost`.
6. Emit deterministic ordering; node addresses are ordered with `primary` first.
7. Apply only on nodes matched by `selectors`.
8. Include managed node names when `includeNodeNames = true`; when `roles.hosts` is non-empty,
   only node names whose `nodes` source is in that role are published.
9. Report duplicate or conflicting names at aggregation time; do not silently overwrite.

## Static DNS records

The built-in DNS service also accepts provider-specific static records:

```nix
services.dns.records = {
  "example.com" = {
    addresses = [ "127.0.0.1" ];
    aliases = [ "example.test" ];
  };
};
```

These are written directly by the DNS provider. They are not endpoint names and do not appear in
`network.names`; use addresses and endpoints when a name should participate in the network model.

## Evaluation

The layers below are dependency relationships, not a fixed execution schedule. Nix laziness
decides when they are forced; `eval.clusterConfig` resolves addresses from the current cluster
definition.

| Layer | Depends on | Produces |
| --- | --- | --- |
| service selection | initial evaluation | selected services on nodes |
| address resolution | current cluster definition | resolved address view |
| endpoint resolution | selected services and address view | resolved endpoints |
| name aggregation | resolved endpoints and node addresses | `network.names` |
| name filtering | managed aggregate entries | provider-specific filtered names |
| provider view | filtered names | `network.nameProviders` |
| final node evaluation | all of the above | final node configuration |

Nix lazy evaluation is enough; no fixpoint is required. The key restriction is that a
name-provider filter must not read its own provider output. A filter may read the
endpoint-resolved cluster view for complex policy. A managed name whose name type has no
configured provider service produces a warning; unmanaged names do not.

## Unmanaged names

A `hostname` endpoint is a literal name managed outside ClusterConfig. It is part of
`network.names.dns` with `managed = false`:

```nix
network.names.dns."db.example.com" = {
  canonical = true;
  managed = false;
  visibility = "cluster";
  endpoints = [ <full resolved hostname endpoint object> ];
  addresses = [ ];
  aliases = [ "db-read.example.com" ];
  aliasOf = null;
};
```

- It is never realized by a name provider.
- It is excluded from `names.provide` filtering and from `network.nameProviders`.
- It never produces an unrealized-name warning.
- It has no addresses, so a hosts provider cannot write an entry for it.
- A managed and unmanaged endpoint claiming the same FQDN is a conflict.
- External dependency bindings are not endpoints and are not aggregated.

The name must resolve through external DNS, a DHCP/DDNS-fed DNS server, or another system.

## Name aliases

Aliases are extra names for the same endpoint set. For an `ip` endpoint they are part of
`ip.name`; a `hostname` endpoint carries literal `aliases` instead.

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
- They inherit the effective minimum visibility of their endpoints.
- They have no provider-specific overrides.
- They cannot collide with another name.
- Every alias is a complete entry in `network.names.dns`.
- Name providers process managed alias entries directly; they do not expand the canonical
  `aliases` field.
- If the canonical name is disabled, alias entries have `canonical = false` and
  `aliasOf = null`.

`hostname` aliases are literal and unmanaged. They are aggregated, but name providers do not
realize them.

## Names for non-IP endpoints

Names are an endpoint-type capability, not an `ip` feature. An endpoint resolver returns a
`names` attrset keyed by name type. Built-in `ip` and `hostname` return `dns`; built-in `unix`
returns no names. A future endpoint type can return another name type or no names at all.

Name providers select the name types they handle through `names.provide.<type>`, so future
types do not affect DNS providers unless they opt in.

## Names are not role-scoped

Endpoint [`servingRoles`](ServiceEndpoints.md#serving-nodes-and-role-affinity) selects which
nodes run an endpoint; it does not partition names.

- `network.names` contains a cluster-wide entry for each FQDN, regardless of which roles serve
  the contributing endpoints.
- A `hostname` endpoint can be restricted to a role for its listener, but its name remains
  cluster-scoped and unmanaged.
- Name-provider filters select name types and entries; endpoint serving roles are not part of
  name identity or automatic provider eligibility.
- A name provider service may have roles of its own; those roles belong to the provider, not to
  the endpoints whose names it publishes.
- If `servingRoles` leaves an endpoint without serving nodes, endpoint resolution fails and the
  endpoint contributes no name.

Names have no per-role scope. A role-specific alias would still be a global name; use endpoint
visibility or a separate endpoint when different audiences are intended. See
[D36](Decisions.md#d36-endpoint-serving-roles-are-optional-and-maintainer-owned).

## Non-goals

- No runtime service discovery.
- No automatic DNS, load balancing, or failover from a name declaration.
- No runtime address observation feeding back into evaluation.

## Open questions

1. How a dynamic name provider associates service-selected nodes with runtime addresses;
   `hostname` endpoints are literal and external until that exists.

## See also

- [Service Endpoints](ServiceEndpoints.md#exposed-names) — where names come from.
- [Service Endpoints](ServiceEndpoints.md#hostname-endpoints) — literal names.
- [Node Addresses](NodeAddresses.md) — evaluable addresses behind names.
- [Address Providers](AddressProviders.md) — why DHCP is neither an address nor a name provider.
- [Cluster Networks](ClusterNetworks.md) — deferred network concept.
- [Decisions](Decisions.md) — D7, D23, D24, D25, D27, D28, D30–D36.
