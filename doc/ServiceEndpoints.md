# Service Endpoints

> **Status:** design draft. Endpoints are not implemented yet. They replace `serviceAddresses`
> and are written before the implementation so the contract can be reviewed on its own.

An **endpoint** is the addressable surface a service offers. Endpoints serve several purposes:

- declaring what a service offers and making that catalogue visible to users and tooling;
- showing what is actually realized for a service;
- formally binding a listener, an address, and a port;
- wiring communication inside a service, for example a Kubernetes API server to etcd;
- linking one service to another service.

An endpoint is address-backed (`ip`, `unix`), name-backed (`hostname`), or service-defined
(`custom`). It is not a load balancer, a DNS record, a firewall rule, or a guarantee that
traffic flows.

Two audiences write endpoints:

- a **service maintainer** registers the catalogue: what the service can expose and which
  endpoints it needs from others;
- a **cluster user** configures the catalogue for a cluster: enables optional endpoints,
  overrides configurable values, and binds dependencies.

The **consumer** is a service implementation. It reads resolved endpoints and dependency
bindings; those are described under
[authoring](#resolved-view-for-implementations).

Endpoints consume [node and cluster addresses](NodeAddresses.md) and produce
[names](NameProviders.md). The dependency is one-directional: endpoints read addresses; name
providers read endpoints. Neither addresses nor names read services.

## Lifecycle

| Layer | Who | Location | Purpose |
| --- | --- | --- | --- |
| register the catalogue | service maintainer | `extensions.clusterServices.<svc>.endpoints` | declare what the service exposes and needs |
| configure a cluster | cluster user | `clusters.<c>.services.<svc>.endpoints` | enable optional endpoints, override values, and bind dependencies |
| resolve | framework | after service selection | derive targets from addresses, names, paths, and custom resolvers |
| publish | other services and tooling | `clusterConfig.clusters.<c>.network.endpoints` | discover what the cluster exposes |
| aggregate names | framework | after endpoint resolution | build `network.names` from resolved `ip` and `hostname` endpoints |
| consume | service implementation | `clusterConfig.clusters.<c>.services.<svc>.endpoints` | configure listeners and dependencies |
| realize | runtime and operator | listeners, firewall, DNS | the actual service |

## Endpoint types

Endpoints are **type-keyed**:

```nix
exposes.db = {
  description = "PostgreSQL listener";
  required = true;
  cardinality = "one";
  intents.visibility = "cluster";

  ip = {
    address = { node = "primary"; };
    protocol = "tcp";
    defaultPort = 5432;
  };
};
```

| Branch | Backed by | Target contents |
| --- | --- | --- |
| `ip` | addresses, plus an optional derived name | resolved address, optional name, port |
| `hostname` | a literal name managed elsewhere | hostname, port |
| `unix` | a filesystem path | node name, path |
| `custom` | service-defined data | opaque targets returned by a resolver |

Every exposed endpoint also has these common fields:

| Field | Meaning |
| --- | --- |
| `description` | documentation for users and tooling |
| `required` | whether the service can run without this exposed endpoint; unrelated to the `requires` block |
| `cardinality` | `"one"` or `"many"` for `ip`, `unix`, and `custom`; `hostname` is fixed to one and forbids the field |
| `intents.visibility` | intended audience, using the address visibility vocabulary |

## `ip` endpoints

`ip` is the normal network-service endpoint. It selects addresses and optionally derives a
name.

```nix
exposes.api = {
  description = "Vault API and UI listener";
  required = true;
  cardinality = "many";
  intents.visibility = "cluster";

  ip = {
    address = { node = "primary"; };   # what consumers connect to
    bind = "any";                      # what the serving node configures
    name = {
      canonical = true;
      prefix = "vault";
      aliases = [ "k8s-api.lab.example.com" ];
    };
    protocol = "tcp";
    scheme = "https";
    defaultPort = 8200;
    openFirewall = true;
  };
};
```

| Field | Meaning |
| --- | --- |
| `address` | node or cluster address selector used to build targets |
| `bind` | what the serving node configures; defaults to the selected node address; required for a cluster address |
| `name` | derived name controls; see [Exposed names](#exposed-names) |
| `protocol` | `"tcp"` or `"udp"` |
| `scheme` | RFC 3986 scheme used in URLs and documentation |
| `defaultPort` | service default, overridable per cluster |
| `openFirewall` | open the port on serving nodes |

## `hostname` endpoints

`hostname` is for a service that consumers reach by name only. It has no address selector and
no address target. The name is literal and managed outside ClusterConfig (external DNS, a
DHCP/DDNS-fed DNS server, or another system).

```nix
exposes.db = {
  description = "External PostgreSQL";
  required = true;
  intents.visibility = "cluster";

  hostname = {
    hostname = "db.example.com";
    aliases = [ "db-read.example.com" ];
    protocol = "tcp";
    defaultPort = 5432;
    bind = "any";                  # "any" or "loopback"
    openFirewall = false;
  };
};
```

- `hostname` and `defaultPort` are required; `aliases` is optional and literal.
- `address`, `name`, and `path` are forbidden.
- `bind` accepts only `"any"` or `"loopback"`; the default is `"any"`.
- Cardinality is fixed to `"one"` and has no declaration field.
- The serving nodes are the nodes selected for the service. `openFirewall = true` opens the
  port on those nodes and is an error with `bind = "loopback"`.
- The literal name is aggregated as an **unmanaged** name. Name providers do not realize it
  and do not warn about it. See [Exposed names](#exposed-names).

## `unix` endpoints

`unix` is a local socket on each serving node.

```nix
exposes.socket = {
  description = "Local admin socket";
  required = false;
  cardinality = "one";
  intents.visibility = "node";

  unix = {
    path = "/run/example/admin.sock";
  };
};
```

The target is `{ node; path; }`. There is no separate address, name, port, protocol, or bind:
the path is the socket and the bind at the same time. `openFirewall` does not apply.

## `custom` endpoints

`custom` is an escape hatch for service-defined data. The service maintainer registers an
option tree and a resolver; the cluster user configures the declared options.

### Registration

```nix
config.extensions.clusterServices.foo.endpoints.exposes.metrics = {
  description = "Opaque metrics descriptor";
  required = false;
  cardinality = "one";
  intents.visibility = "cluster";

  custom = {
    options = {
      path = lib.mkOption {
        type = lib.types.str;
        default = "/metrics";
      };
      format = lib.mkOption {
        type = lib.types.str;
        default = "prometheus";
      };
    };

    resolve = { config, endpoint, clusterConfig }: {
      targets = [
        {
          path = config.path;
          format = config.format;
        }
      ];
    };
  };
};
```

`custom.options` defines exactly what the cluster user may configure under `custom`.
`custom.resolve` is registration-side code and is not user-facing.

### Cluster declaration

```nix
services.foo.endpoints.exposes.metrics = {
  custom = {
    path = "/custom-metrics";
  };
};
```

### Resolution

`resolve` returns an attrset containing `targets`; the framework validates that `targets` is a
list and that its length matches `cardinality`. Additional fields returned by `resolve` are
passed through under `custom`.

```nix
clusterConfig.clusters.lab.network.endpoints.foo.metrics = {
  service = "foo";
  endpoint = "metrics";
  description = "Opaque metrics descriptor";
  required = false;
  cardinality = "one";
  intents.visibility = "cluster";
  custom = {
    targets = [
      { path = "/custom-metrics"; format = "prometheus"; }
    ];
  };
};
```

Custom target data must be finite and serializable: no functions, derivations, or runtime
state. The framework does not interpret it and does not create addresses or names from it. A
service that needs an address or a name uses `ip` or `hostname` instead.

A `custom` endpoint is exposed and consumed like any other endpoint, but external custom
bindings are not supported: the framework cannot construct an unknown custom target.

## Registering endpoints (service maintainers)

Endpoints are declared as part of a service definition, like
[roles](ClusterServices.md#service-configuration-attributes):

```nix
config.extensions.clusterServices.postgresql.endpoints = {
  exposes.db = { ... };
  requires.database = { network = { }; };
  wants.cache = { network = { }; };
};
```

`exposes` is the catalogue of endpoints the service offers. `requires` and `wants` are the
endpoints it consumes. The framework generates per-cluster configuration options from
`exposes`, under `services.<service>.endpoints.exposes.<name>`.

An exposed endpoint is **required** or **optional**:

- required endpoints are always resolved and cannot be disabled;
- optional endpoints are unset by default. Configuring one, even as `{}`, enables it; setting
  it to `null` disables it explicitly. There is no `null` default.

An unknown name under `exposes` is an error listing the endpoints the service declares. See
[D8](Decisions.md#d8-optional-endpoints-are-enabled-by-presence).

`custom` is the only type whose registration differs from its cluster declaration: the
registration contains `options` and `resolve`, while the cluster declaration contains values
for those options.



## Configuring endpoints (cluster users)

```nix
services.vault.endpoints.exposes.ui = {
  defaultPort = 8443;
};
```

Setting the endpoint enables it. Setting it to `null` disables it. Values a service does not
expose as configurable stay fixed in the catalogue. A `custom` endpoint exposes exactly the
options declared by its registration.

## Registering requirements (service maintainers)

A requirement is a consumer-side declaration. It says which kind of endpoint the service can
use, not which service provides it. The cluster user binds it later.

```nix
config.extensions.clusterServices.vault.endpoints = {
  exposes.api = { ip = { ... }; };

  requires.database = { network = { }; };
  wants.cache = { network = { }; };
};
```

| Requirement | Accepts |
| --- | --- |
| `network` | an `ip` or `hostname` endpoint, or an external name/address target |
| `unix` | a `unix` endpoint |
| `custom` | a `custom` endpoint |

`network` deliberately makes IP and name interchangeable at the dependency boundary. The
consumer reads a target and uses either its address/name or its hostname.

A requirement may optionally constrain cardinality:

```nix
requires.database = {
  network = { cardinality = "one"; };
};
```

Without a constraint, the producer's cardinality is accepted.

`requires` and `wants` contain no `service`, `endpoint`, `name`, `address`, or port fields.
Those are binding decisions. A `custom` requirement is a marker only:

```nix
requires.metrics = { custom = { }; };
```

The consumer knows the expected custom shape; the framework cannot validate an opaque custom
contract.

The difference from `exposes` matters: `exposes` defines how to produce an endpoint;
`requires`/`wants` define what a consumer accepts. Only an exposed `custom` endpoint has
`options` and `resolve`.

## Binding requirements (cluster users)

```nix
services.vault.endpoints.requires.database = {
  service = "postgresql";
  endpoint = "db";
};

services.vault.endpoints.wants.cache = {
  external = { name = "cache.example.com"; port = 6379; };
};

services.vault.endpoints.wants.metrics = null;
```

- An **internal binding** selects an exposed endpoint with `service` and `endpoint`.
- An **external binding** supplies a literal name or address and a port.
- `requires` must be bound; it cannot be `null`.
- `wants` may be bound or set to `null`.
- External bindings only satisfy a `network` requirement.
- External bindings have cardinality one, are never published, and never warn.
- `wants` degrades to `null` only when it is unbound or the producer endpoint is absent; a
  bound but broken endpoint is an error.

Type compatibility is checked when the binding resolves:

| Requirement | Internal producer | External binding |
| --- | --- | --- |
| `network` | `ip` or `hostname` | name or address plus port |
| `unix` | `unix` | not supported |
| `custom` | `custom` | not supported |

## Consuming dependencies (service implementations)

Every dependency resolves to the same envelope:

```nix
requires.database = {
  source = { service = "postgresql"; endpoint = "db"; };
  endpoint = <full resolved endpoint object>;
  targets = [ ... ];
};
```

External dependency:

```nix
wants.cache = {
  source = { external = { name = "cache.example.com"; port = 6379; }; };
  endpoint = null;
  targets = [ { hostname = "cache.example.com"; port = 6379; } ];
};
```

A service module reads `.targets` and does not care whether the producer was internal or
external:

```nix
let
  db = config.clusterConfig.clusters.this.services.vault.endpoints.requires.database;
  target = builtins.head db.targets;
  host =
    if target ? hostname then target.hostname
    else if target ? name && target.name != null then target.name
    else if builtins.isAttrs target.address then target.address.ipv4.address
    else target.address;
in
{
  services.vault.settings.storage.postgresql.connection_url =
    "postgresql://vault@${host}:${toString target.port}/vault";
}
```

A `hostname` producer contributes `{ hostname; port; }`. An external address contributes
`{ address; port; }`. An `ip` producer contributes the full resolved address object plus
`port` and an optional `name`.

Dependencies are lookups into the exposed catalogue. They do not participate in endpoint
resolution, so two services may require each other without creating an evaluation cycle.

## Address and bind selectors

Two selectors answer two different questions and are evaluated independently. Both live
inside an `ip` endpoint.

**`address` — what consumers connect to:**

```nix
address = { node = "primary"; };             # one target per selected node
address = { node = { tags = [ "svc" ]; }; }; # one target per selected node, by tag
address = { cluster = "vip"; };              # one target from a cluster address
```

- A node selector resolves the named or tag-selected address on every node selected for the
  service. A node without the address is an error naming both.
- A cluster selector resolves one cluster address, produced by `known`, `keepalived`, or
  `nodeAddress`.
- Tag selectors require all listed tags to match and must leave exactly one address per node.

**`bind` — what the serving node configures:**

```nix
bind = "any";                    # wildcard
bind = "loopback";
bind = "primary";                # node address by name
bind = { tags = [ "svc" ]; };    # exactly one matching node address
```

Bind is resolved per node, because the endpoint is declared once for the cluster.

| Endpoint | `bind` default |
| --- | --- |
| `ip` with a node `address` selector | the same node address |
| `ip` with a cluster `address` selector | **required** |
| `hostname` | `"any"` (default); only `"any"` or `"loopback"` |
| `unix` | the `path`; no separate bind |
| `custom` | not interpreted by the framework |

Defaulting to the endpoint's address is deliberately specific: a service listens on the
address it advertises, not on every interface, unless it asks for `"any"`. For a cluster
address there is no safe default, because a VIP exists only on one node; the service must
state whether it binds a node address or a wildcard.

Bind never creates targets. It may point at a different address than `address` when a proxy,
NAT, or VIP sits between the client and the service.

**One bind per serving node.** An endpoint selects one address per serving node. `cardinality
= "many"` means several serving nodes, not several bind addresses on one node. `bind = "any"`
is a wildcard over all local addresses, not a list of selected addresses. A service that needs
multiple listeners or multiple bound addresses declares multiple endpoints.

**Local targets constrain bind.** After targets and bind resolve, a local target requires a
local bind that covers it, per serving node:

| Target visibility | Allowed bind |
| --- | --- |
| `loopback` | the loopback address or `"loopback"` |
| `node` | the same node address (the default) |
| `cluster`, `site`, `public` | any valid bind |

`"any"` on a local target, a different address, or `"loopback"` on a `node` target is an
error. Mixed local and non-local targets on one node are errors because one bind cannot
satisfy both. The check applies only when visibility is explicitly local. See
[D29](Decisions.md#d29-local-target-visibility-constrains-bind).

**Endpoint visibility may exceed target visibility.** A public endpoint backed by a
cluster-only address through a proxy, NAT, or load balancer is a valid design. The model does
not error and does not shrink the endpoint visibility. Name providers use the endpoint
visibility, and the user is responsible for making the name resolve to a reachable target.
The local-target bind rule above remains the one narrow validation exception.


## Exposed names

Every `ip` endpoint exposes a name by default. The name is what TLS certificates, clients, and
[name providers](NameProviders.md) use; the address remains available for direct connections.

```nix
name = {
  canonical = true;     # false: no derived canonical name
  prefix = "api";       # default: the endpoint name
  aliases = [ "k8s-api.lab.example.com" ];
};
```

- The canonical name is `<prefix>.<service>.<cluster>.<suffix>`, for example
  `api.kubernetes.lab.example.com`.
- `prefix = null` gives `<service>.<cluster>.<suffix>`.
- `canonical = false` removes the canonical name but keeps any aliases.
- `canonical = false` with `aliases = []` means no names at all.
- Aliases are full DNS names and resolve to the same target set as the canonical name.
- Aliases have no chains. A provider may use CNAME when a canonical name exists, or direct
  A/AAAA records when it does not.
- The derived canonical value and every alias must be valid DNS names. Invalid labels or
  overlong names are evaluation errors that ask for an explicit prefix or alias.

Names are aggregated cluster-wide in `clusterConfig.clusters.<c>.network.names`:

```nix
network.names."api.kubernetes.lab.example.com" = {
  managed = true;
  visibility = "cluster";
  endpoints = [ <full resolved endpoint object> ];
  addresses = [ <full resolved address object> ];
  aliases = [ "k8s-api.lab.example.com" ];
};
```

- `endpoints` and `addresses` are the resolved objects themselves, not names or string keys.
- `visibility` is the **minimum** across contributing endpoints, i.e. the most restrictive
  audience. A public name must not publish a cluster-only address.
- A warning is appropriate when endpoints sharing a name have different visibilities or
  resolve to disjoint address sets; both usually indicate a prefix mistake.
- Alias entries use `managed = true` and `aliasOf = "<canonical-name>"`. If the canonical name
  is disabled, `aliasOf = null` and the alias stands on its own.

Two endpoints of one service may share a name, for example two ports under the service FQDN.
Their addresses are aggregated.

A `hostname` endpoint is an **unmanaged** name. It is still aggregated, so users and tooling
can see it, but name providers do not realize it and do not warn:

```nix
network.names."db.example.com" = {
  managed = false;
  visibility = "cluster";
  endpoints = [ <full resolved hostname endpoint object> ];
  addresses = [ ];
  aliases = [ "db-read.example.com" ];
};
```

A managed and unmanaged endpoint claiming the same FQDN is a conflict. External dependency
bindings are not endpoints and are not aggregated.

Name providers decide which managed names they realize. An unmatched managed name is inert and
produces a warning once per cluster. Unmanaged names never produce that warning.

## Resolved targets

Targets are a **resolved-only** concept. You never configure them; they are derived from the
endpoint declaration, the selected nodes, and the resolved addresses, names, or custom
resolver.

| Type | Target contents |
| --- | --- |
| `ip` | full resolved address object, optional derived name, port |
| `hostname` | literal hostname, port |
| `unix` | node name, path |
| `custom` | opaque target returned by the resolver |

- Member targets come from the `address` node selector, one per selected node.
- Shared targets come from the `address` cluster selector.
- `hostname` endpoints always have exactly one target; their serving nodes come from the
  service selection.
- A node without the referenced address is an error naming the node and the address.
- **An endpoint without a resolvable target is an error.** A wildcard bind is not a target.
- `targets` is always a list; `cardinality` says whether consumers must handle one or many.


## Resolved view (for implementations)

This section is for service implementations and tooling. Cluster users configure endpoints;
they do not read this view.

### What, where, when

| Question | Answer |
| --- | --- |
| What | the resolved endpoint catalogue, exposed endpoints, requirements, and dependency bindings |
| Where | catalogue: `clusterConfig.clusters.<c>.network.endpoints.<service>.<name>`; own endpoints: `...services.<svc>.endpoints.exposes`; dependencies: `...services.<svc>.endpoints.requires` and `.wants` |
| When | service modules during final evaluation, after endpoint resolution and before final node evaluation; tooling and info output after resolution |

`network.endpoints` is the public catalogue of everything exposed in the cluster.
`services.<service>.endpoints.exposes` is the same value, not a copy, so a service reads its
own endpoints without a second lookup path.

A resolved `ip` endpoint:

```nix
clusterConfig.clusters.lab.network.endpoints.kubernetes.api = {
  service = "kubernetes";
  endpoint = "api";
  description = "Kubernetes API";
  required = true;
  cardinality = "one";
  intents.visibility = "cluster";
  ip = {
    bind = { mode = "any"; };
    targets = [
      {
        providedBy = "keepalived";
        address = {
          provider = "keepalived";
          input = "api";
          ipv4 = { address = "10.0.0.100"; prefixLength = 24; };
          ipv6 = null;
          intents.visibility = "cluster";
          tags = [ "api" ];
        };
        name = "api.kubernetes.lab.example.com";
        port = 6443;
      }
    ];
  };
};
```

A resolved `hostname` endpoint:

```nix
clusterConfig.clusters.lab.network.endpoints.postgresql.db = {
  service = "postgresql";
  endpoint = "db";
  description = "External PostgreSQL";
  required = true;
  cardinality = "one";
  intents.visibility = "cluster";
  hostname = {
    bind = { mode = "any"; };
    targets = [
      { hostname = "db.example.com"; port = 5432; }
    ];
  };
};
```

An `ip` branch carries `bind`, and `targets`. A
`hostname` branch carries `bind` and targets. A `unix` branch carries
`path` and targets. A `custom` branch carries the resolver's extra fields and `targets`.
Member targets carry `node` instead of `providedBy`. `address` is the full resolved address
object, so consumers choose the family they can use.

## Cardinality

Every endpoint has a cardinality, and it is the contract consumers rely on. It is declared at
the endpoint level for `ip`, `unix`, and `custom`; `hostname` is fixed to `"one"` and forbids
the field.

| Value | Error when |
| --- | --- |
| `"one"` | zero targets or more than one |
| `"many"` | never; the consumer decides how to use the list |

For `custom`, the resolver's `targets` length must match the declared cardinality. A
requirement may optionally constrain the producer cardinality; without a constraint the
producer's value is accepted.

Validation runs once, after endpoint resolution and before names are aggregated. A violation
names the endpoint and the targets that caused it. Consumers use a shared helper for the same
check, so `nix repl` and evaluation agree. A `wants` binding fails on a cardinality violation
rather than degrading to `null`, because the endpoint exists and is broken. See
[D11](Decisions.md#d11-cardinality-is-required-and-selection-never-falls-back).

## Visibility

Endpoints carry the same `intents.visibility` vocabulary as
[addresses](NodeAddresses.md#intents-and-visibility): `loopback`, `node`, `cluster`, `site`,
`public`.

It is a structured semantic input, not proof of reachability. It drives bind validation,
name-provider eligibility, and future consumers such as DNS zone selection. It does not create
a firewall rule, a route, or a name by itself.

Address visibility and endpoint visibility may differ; a public endpoint can be backed by a
cluster-only address through a proxy or NAT. The model allows that and does not silently
shrink the endpoint. Local target visibility is the one place where bind is validated against
visibility; see [Address and bind selectors](#address-and-bind-selectors) and
[D6](Decisions.md#d6-visibility-is-intent-not-reachability),
[D29](Decisions.md#d29-local-target-visibility-constrains-bind).


## Evaluation order and limits

Endpoints resolve in **one phase**, after service selection and before the module
transformations that inject `clusterConfig` into node modules. Addresses are already resolved
at that point. Names are aggregated after endpoints; name providers resolve after names.

- Endpoints may read declared service options, resolved roles and selectors, addresses, and
  the initial node configuration.
- `hostname` endpoints resolve from the literal name and do not read addresses. Their serving
  nodes are the nodes selected for the service; `openFirewall` uses that association.
- `custom` resolvers receive the endpoint configuration and cluster context, but must not read
  the final node configuration.
- Endpoints may not depend on the final node configuration, because the modules that produce
  it consume the endpoints. This is why the endpoint is authoritative for its port: the
  service configures its listener from the endpoint, not the other way around. See
  [D9](Decisions.md#d9-endpoints-are-authoritative-and-resolved-before-final-evaluation).
- Every exposed endpoint is resolved before dependencies are bound, so `requires` and `wants`
  cannot create cycles. Mutual dependencies between services are fine.
- A service cannot use an endpoint it registers in the same evaluation. That is the same
  stage restriction [selectors](Concepts.md#filters) already have.

Limits:

- One bind per serving node. Multiple listeners require multiple endpoints.
- No endpoint tags; `intents.visibility` is the only endpoint intent.
- No external custom binding.
- No runtime discovery, health checking, load balancing, or failover.

Runtime caveats:

- An endpoint without a resolvable target is an evaluation error.
- A managed name without a [name provider](NameProviders.md) is inert and produces a warning.
- A `hostname` endpoint is aggregated as an unmanaged name and does not produce that warning.
- Reachability, health, and failover are runtime properties that configuration cannot assert.

## Worked example: a service and its dependency

```nix
# postgresql implementation
config.extensions.clusterServices.postgresql.endpoints = {
  exposes.db = {
    description = "PostgreSQL listener";
    required = true;
    cardinality = "one";
    intents.visibility = "cluster";

    ip = {
      address = { node = "primary"; };
      protocol = "tcp";
      defaultPort = 5432;
      # name defaults to db.postgresql.<cluster>.<suffix>
    };
  };
};

# vault implementation
config.extensions.clusterServices.vault.endpoints = {
  exposes.api = { /* ... */ };
  requires.database = { network = { }; };
};

# cluster configuration
services.vault.endpoints.requires.database = {
  service = "postgresql";
  endpoint = "db";
};

# vault NixOS module
let
  db = config.clusterConfig.clusters.this.services.vault.endpoints.requires.database;
  target = builtins.head db.targets;
  host =
    if target ? hostname then target.hostname
    else if target ? name && target.name != null then target.name
    else if builtins.isAttrs target.address then target.address.ipv4.address
    else target.address;
in
{
  services.vault.settings.storage.postgresql.connection_url =
    "postgresql://vault@${host}:${toString target.port}/vault";
}
```

The module reads a dependency instead of selecting an address itself. It prefers a hostname
or an exposed name when one exists and falls back to the address. Swapping the backend is a
cluster-level binding change, and the service module does not change.

## See also

- [Node Addresses](NodeAddresses.md) — the addresses endpoints consume.
- [Address Providers](AddressProviders.md) — how those addresses are produced.
- [Name Providers](NameProviders.md) — how exposed names are realized.
- [Cluster Services](ClusterServices.md) — selectors, roles, and service modules.
- [Decisions](Decisions.md) — D5, D8, D9, D11, D19–D24, D27–D33.
