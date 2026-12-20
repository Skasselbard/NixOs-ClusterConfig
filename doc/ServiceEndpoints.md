# Service Endpoints

> **Status:** target design for Phase 8 of the [migration plan](NetworkModelMigrationPlan.md)
> (built on the Phase 6 endpoint/name implementation). The target model uses typed addresses
> (`ipv4`/`ipv6`, network membership), `ipFamily`, family-map targets/binds, and per-address-type
> local validation. Implementation is pending Phase 8; this document is authoritative for that
> phase.

An **endpoint** is the addressable surface a service offers. Endpoints serve several purposes:

- declaring what a service offers and making that catalogue visible to users and tooling;
- showing what is actually realized for a service;
- formally binding a listener, an address, and a port;
- wiring communication inside a service, for example a Kubernetes API server to etcd;
- linking one service to another service.

An endpoint is address-backed (`ip`, `unix`), name-backed (`hostname`), or defined by an
endpoint type extension. It is not a load balancer, a DNS record, a firewall rule, or a
guarantee that traffic flows.

Two audiences write endpoints:

- a **service maintainer** registers the endpoint type catalogue and the endpoints a service
  offers or consumes;
- a **cluster user** declares the cluster-specific parts of an endpoint and binds
  dependencies.

The **consumer** is a service implementation. It reads resolved endpoints and dependency
bindings; those are described under [authoring](#resolved-view-for-implementations).

Endpoints consume [node and cluster addresses](NodeAddresses.md) and produce
[names](NameProviders.md). The dependency is one-directional: endpoints read addresses; name
providers read endpoints. Neither addresses nor names read services.

## Lifecycle

| Layer | Who | Location | Purpose |
| --- | --- | --- | --- |
| register an endpoint type | module author | `extensions.endpointTypes.<type>` | teach ClusterConfig a new endpoint kind |
| register the catalogue | service maintainer | `extensions.clusterServices.<svc>.endpoints` | declare what the service exposes, needs, and wants |
| configure a cluster | cluster user | `clusters.<c>.services.<svc>.endpoints` | declare addresses, binds, overrides, and dependency bindings |
| resolve | framework | after service selection | derive targets and names from addresses, paths, and type resolvers |
| publish | other services and tooling | `clusterConfig.clusters.<c>.network.endpoints` | discover what the cluster exposes |
| aggregate names | framework | after endpoint resolution | build `network.names` from endpoint and node names |
| consume | service implementation | `clusterConfig.clusters.<c>.services.<svc>.endpoints` | configure listeners and dependencies |
| realize | runtime and operator | listeners, firewall, DNS | the actual service |

## Endpoint types

Endpoints are **type-first**:

```nix
# Service-maintainer registration
exposes.ip.api = {
  required = true;
  servingRoles = [ "controlPlane" ];

  protocol = "tcp";
  scheme = "https";
  port = 6443;
  name = {
    canonical = true;
    prefix = "api";
    aliases = [ "k8s-api.lab.example.com" ];
  };
};
```

```nix
# Cluster declaration
services.kubernetes.endpoints.exposes.ip.api = {
  address = { node = "primary"; };
  bind = "any";

  port = 8443;                    # shared override
  intents.visibility = "site";    # shared override
};
```

The type is part of the attribute path: `exposes.<type>.<name>`.
The framework and the endpoint type both contribute options to the same endpoint object.

Built-in endpoint types are registered through the same extension point:

```nix
config.extensions.endpointTypes.ip = { ... };
config.extensions.endpointTypes.hostname = { ... };
config.extensions.endpointTypes.unix = { ... };
```

A type that is not registered has no `exposes.<type>` path, so using it fails during
evaluation.

| Type | Backed by | Target contents |
| --- | --- | --- |
| `ip` | addresses, plus an optional derived name | resolved address, optional name, port |
| `hostname` | a literal name managed elsewhere | hostname, port |
| `unix` | a filesystem path | node name, path |
| extension type | type-defined | type-defined |

## Endpoint type interface

An endpoint type declares the shape of an exposed endpoint and the shape of a dependency
binding:

```nix
config.extensions.endpointTypes.ip = {
  expose = {
    names = {
      # Whether names returned by this endpoint type are managed by ClusterConfig.
      managed = true; # default; hostname sets false
    };

    options = {
      registration = {
        # service-maintainer-only fields
      };

      declaration = {
        # cluster-user-only fields
        address = mkOption { type = addressSelector; };
        bind = mkOption { type = nullOr bindSelector; default = null; };
      };

      shared = {
        # registration supplies defaults; the cluster user may override
        name = mkOption { type = nameOptions; default = { }; };
        protocol = mkOption { type = enum [ "tcp" "udp" ]; default = "tcp"; };
        scheme = mkOption { type = nullOr str; default = null; };
        port = mkOption { type = nullOr port; default = null; };
      };
    };

    resolve = {
      endpoint,       # merged common fields plus type options
      servingNodes,   # attrset: node name -> resolved node object
      service,        # resolved service; see Resolver inputs
      cluster,        # current cluster config
      clusterConfig,  # resolved view at the endpoint stage
    }: {
      targets = [ ... ];
      names = { ... }; # optional; omit or use { } for no names
      visibility = "..."; # optional; type fallback when endpoint.intents.visibility is null

      # Optional, type-defined per-node data. Shape:
      #
      #   nodeData.<nodeName> = <arbitrary attrset>;
      #
      # The framework validates the keys and creates an entry for every
      # serving node. It does not interpret the entry contents.
      nodeData = { ... };
    };
  };

  dependency = {
    # Fields allowed directly inside requires.<name>.<type> and
    # wants.<name>.<type>, besides the framework service/endpoint fields.
    options = {
      # type-specific dependency settings
    };

    # Shape of requires.<name>.<type>.external
    external = {
      options = {
        # Exactly one of name or address is set; port is required.
        name = mkOption { type = nullOr str; default = null; };
        address = mkOption { type = nullOr str; default = null; };
        port = mkOption { type = port; };
      };
    };
  };
};
```

| Namespace | Who sets it | Registration | User declaration |
| --- | --- | --- | --- |
| `expose.options.registration` | service maintainer | yes | no |
| `expose.options.declaration` | cluster user | no | yes |
| `expose.options.shared` | service maintainer sets defaults; user may override | yes | yes |
| `dependency.options` | cluster user, inside the selected type branch | no | yes |
| `dependency.external.options` | cluster user, inside `external` | no | yes |

Framework-owned fields are added around the type options:

| Field | Registration | User declaration | Meaning |
| --- | --- | --- | --- |
| `required` | required, no default | no | whether the service can run without this endpoint |
| `description` | default `""` | no | documentation for users and tooling |
| `servingRoles` | default `[ ]` | no | service roles allowed to serve the endpoint; empty means all selected nodes |
| `intents.visibility` | default `null`; explicit value wins, otherwise the endpoint type supplies the fallback | yes, override | intended audience |

### Resolver inputs

| Input | Contract |
| --- | --- |
| `endpoint` | merged common endpoint fields and the selected type options |
| `servingNodes` | attrset keyed by node name; values are the resolved node objects |
| `service` | the resolved service object; `name`, `selectors` (resolved node names), and `roles` (role name -> resolved node names) are guaranteed |
| `cluster` | the current cluster configuration |
| `clusterConfig` | the complete pre-resolution cluster configuration |

`servingNodes` is an attrset. Resolvers must not rely on declaration order. The values are the same resolved node objects used elsewhere in
ClusterConfig; `node.name` matches the attrset key.

The `addressSelector` and `bindSelector` types used by `ip` are the selectors described
under [Address and bind selectors](#address-and-bind-selectors); no separate selector
vocabulary is introduced here.

The endpoint type owns the effective-visibility fallback. An explicit `intents.visibility` on
the endpoint declaration wins. Otherwise the resolver's optional `visibility` is used; if the
resolver omits it, the framework falls back to `"cluster"`. The built-in types are:

| Type | Fallback visibility |
| --- | --- |
| `ip` | minimum visibility of resolved target addresses |
| `hostname` | `"cluster"` |
| `unix` | `"node"` |
| extension type | resolver-defined; `"cluster"` if omitted |

The resolved endpoint exposes the effective value as `intents.visibility`.

## `ip` endpoints

`ip` is the normal network-service endpoint. Its `address` and `bind` are cluster declarations;
the service maintainer supplies the port, name, and protocol defaults.

### Registration

```nix
exposes.ip.api = {
  required = true;
  servingRoles = [ "controlPlane" ];

  name = {
    canonical = true;
    prefix = "api";
    aliases = [ "k8s-api.lab.example.com" ];
  };
  protocol = "tcp";
  scheme = "https";
  port = 6443;
};
```

The service maintainer cannot declare `address` or `bind`; those depend on the cluster.
`servingRoles` restricts the endpoint to the selected nodes in those roles; see
[Serving nodes and role affinity](#serving-nodes-and-role-affinity).

### Cluster declaration

```nix
services.kubernetes.endpoints.exposes.ip.api = {
  address = { node = "primary"; };
  bind = "any";

  port = 6443;                 # optional override
  intents.visibility = "site"; # optional override
};
```

| `ip` field | Registration | Cluster declaration |
| --- | --- | --- |
| `address` | no | yes, required |
| `bind` | no | optional |
| `servingRoles` | default `[ ]`; role names | no |
| `name` | default | override |
| `protocol` | default | override |
| `scheme` | default | override |
| `port` | default | override |
| `required` | yes | no |
| `description` | yes | no |
| `intents.visibility` | default `null`; explicit override; otherwise inherits the minimum target address visibility | override |

## `hostname` endpoints

`hostname` is for a service that consumers reach by name only. It has no address selector and
no address target. The name is literal and managed outside ClusterConfig (external DNS, a
DHCP/DDNS-fed DNS server, or another system).

```nix
exposes.hostname.db = {
  required = true;
  aliases = [ "db-read.example.com" ];
  protocol = "tcp";
  port = 5432;
};
```

```nix
# cluster declaration
services.database.endpoints.exposes.hostname.db = {
  hostname = "db.example.com";
  bind = "loopback"; # optional; default "any"
};
```

- `hostname` is a required declaration and `port` is a required shared setting.
- `aliases` is optional and literal.
- `address`, `name`, and `path` are forbidden.
- `bind` is a cluster declaration with default `"any"` and accepts only `"any"` or `"loopback"`.
- The serving nodes are the service-selected nodes, optionally restricted by `servingRoles`.
- The name remains cluster-scoped even when only a subset of nodes serves the listener.
- The endpoint publishes unmanaged `dns` names. Name providers do not realize or warn about
  them.
- Its names use the endpoint's effective visibility; the `hostname` type fallback is
  `"cluster"`.

| `hostname` field | Registration | Cluster declaration |
| --- | --- | --- |
| `hostname` | no | yes, required |
| `aliases` | optional | override |
| `protocol` | default | override |
| `port` | yes, required | override |
| `bind` | no | optional; default `"any"` |
| `required` | yes | no |
| `description` | yes | no |
| `servingRoles` | default `[ ]`; role names | no |
| `intents.visibility` | default `null`; type fallback `"cluster"` | override |

## `unix` endpoints

`unix` is a local socket on each serving node.

```nix
exposes.unix.socket = {
  required = false;
  path = "/run/example/admin.sock";
};
```

- `path` is a required shared setting.
- `address`, `name`, `bind`, `port`, and `protocol` are forbidden.
- The target is `{ node; path; }`.
- There is no bind: the path is the socket.
- The endpoint type fallback visibility is `"node"`; an explicit `intents.visibility` overrides
  it.
- `unix` produces no names. The socket is created on each serving node; `servingRoles` may
  restrict that set.

## Adding an endpoint type

A custom endpoint can be provided with extensions. For example, an opaque metrics descriptor:

```nix
config.extensions.endpointTypes.metrics = {
  expose = {
    options = {
      registration = { };
      declaration = { };
      shared = {
        path = mkOption { type = str; default = "/metrics"; };
        format = mkOption { type = str; default = "prometheus"; };
      };
    };

    resolve = { endpoint, servingNodes, service, cluster, clusterConfig }: {
      targets = builtins.attrValues (builtins.mapAttrs (nodeName: node: {
        node = nodeName;
        path = endpoint.path;
        format = endpoint.format;
      }) servingNodes);
    };
  };

  dependency = {
    options = { };
    external = { options = { }; };
  };
};
```

Every resolver must use `servingNodes` for node-scoped targets. The target schema is
type-defined; built-in targets use serving-node names, while extension types own their target
shape and validation. `nodeData.<nodeName>` is the complete, type-defined per-node entry; its
contents are not interpreted by the framework. If the type has a per-node bind, its resolver
returns that value in `nodeData.<nodeName>` and validates it itself. The framework only checks
that node-data keys are serving-node names and creates `{ }` entries for omitted nodes. A type
without per-node data may omit `nodeData`. A resolver that produces no names may omit `names`
or return `{ }`; both are equivalent.

Use it like a built-in type:

```nix
# service definition
exposes.metrics.prometheus = {
  required = false;
  path = "/metrics";
};

# cluster declaration
services.foo.endpoints.exposes.metrics.prometheus = {
  intents.visibility = "cluster";
  path = "/custom-metrics";
};
```

## Registering endpoints (service maintainers)

Endpoints are declared as part of a service definition:

```nix
config.extensions.clusterServices.vault.endpoints = {
  exposes.ip.api = {
    required = true;
    protocol = "tcp";
    port = 8200;
  };

  requires.database = {
    types = [ "ip" "hostname" ];
    external = true;
  };

  wants.cache = {
    types = [ "ip" "hostname" ];
    external = true;
  };
};
```

`exposes.<type>.<name>` is the catalogue of endpoints the service offers.
`requires` and `wants` are the dependencies it consumes. The framework generates per-cluster
configuration options from the catalogue, under
`services.<service>.endpoints.exposes.<type>.<name>`.

An exposed endpoint is **required** or **optional**:

- required endpoints are always resolved and cannot be disabled;
- optional endpoints are unset by default. Presence enables the endpoint when the resulting
  declaration is valid; setting the endpoint to `null` disables it explicitly.

An unknown type path has no generated option, so it fails during evaluation. See
[D8](Decisions.md#d8-optional-endpoints-are-enabled-by-presence) and
[D19](Decisions.md#d19-endpoints-are-type-first).

## Configuring endpoints (cluster users)

```nix
services.kubernetes.endpoints.exposes.ip.api = {
  address = { node = "primary"; };
  port = 8443;
  intents.visibility = "site";
};
```

The cluster user can override:

- type fields in `expose.options.declaration`;
- type fields in `expose.options.shared` that the registration exposed as defaults;
- `intents.visibility`.

The cluster user cannot override:

- `required`;
- `description`;
- `servingRoles`;
- the endpoint type.

Setting the endpoint to `null` disables an optional endpoint. Required endpoints cannot be
disabled. A disabled optional endpoint does not resolve serving roles, targets, binds, or names;
an unknown role name in an endpoint registration is still a static error.

## Serving nodes and role affinity

Nodes that receive a service are determined by the service `selectors`. Nodes that actually
serve an endpoint can be a subset of them, selected by role:

```nix
# service definition
exposes.ip.api = {
  required = true;
  servingRoles = [ "controlPlane" ];
  port = 6443;
};
```

```nix
# cluster configuration
services.kubernetes = {
  selectors = [ filters.clusterNodes ];

  roles = {
    controlPlane = [ ... ];
    worker = [ ... ];
  };

  endpoints.exposes.ip.api = {
    address = { node = "primary"; };
  };
};
```

The framework validates roles and computes a serving-node set:

```text
servingRoles == [ ]:
  servingNodeNames = service-selected nodes

otherwise:
  roleNodeNames = union(service.roles.<role> for role in servingRoles)
  every node in roleNodeNames must be service-selected
  servingNodeNames = roleNodeNames

servingNodes = attrset keyed by servingNodeNames
```

- `servingRoles` defaults to `[ ]`, which means every service-selected node serves the endpoint.
  A service with no roles therefore needs no extra configuration.
- `servingRoles` is a list of service-declared role names. The cluster user populates the roles
  with filters; the service maintainer decides which roles an endpoint uses.
- Multiple roles are combined as a **union**. `[ "controlPlane" "etcd" ]` means nodes in either
  role, not nodes in both. Define a narrower role when an intersection is required.
- A role name that the service does not declare is a static error, even when the endpoint is
  disabled.
- A serving role containing a node that the service selectors do not select is an error. A node
  cannot serve an endpoint if it does not receive the service module.
- Every enabled endpoint must have at least one serving node. A non-empty `servingRoles` that
  produces no serving nodes is an error; an endpoint whose service selects no nodes is an error
  as well.
- Duplicate roles do not duplicate serving nodes.
- A disabled optional endpoint is not resolved, so it produces no serving nodes, targets, binds,
  or names.

The resolved `servingNodes` is an attrset keyed by node name. Each entry is the
type-defined `nodeData` for that node. For the built-in types:

```nix
servingNodes = {
  cp1 = { bind = <resolved cp1 bind>; };
  cp2 = { bind = <resolved cp2 bind>; };
};
```

A type resolver receives `servingNodes` as node objects keyed by node name and may return
`nodeData`. The framework copies each `nodeData.<node>` into the resolved map and creates
`{ }` for nodes the resolver omits. It validates only that supplied keys belong to the
serving-node set. The contents, including `bind`, are owned by the endpoint type.

The built-in `ip` and `hostname` resolvers resolve and validate their own per-node bind. The
`unix` resolver has no bind and returns empty entries. Extension types own any bind or node-data
validation they define. The endpoint-level `bind` remains the declaration; service
implementations read the local value from `servingNodes.<node>.bind` for the built-in types.

`servingNodes` is the common scope for endpoint resolution:

| Endpoint | Role restriction affects address targets | Role restriction affects bind |
| --- | --- | --- |
| `ip` with a node `address` selector | yes, one target per serving node | yes, `servingNodes.<node>.bind` |
| `ip` with a cluster `address` selector | no, the cluster address remains the target | yes, `servingNodes.<node>.bind` |
| `hostname` | no address target; the name remains cluster-scoped | yes, `servingNodes.<node>.bind` |
| `unix` | yes, one target per serving node | no bind; the path is the socket |
| extension type | resolver must use `servingNodes` for node-scoped targets | type-defined; may return arbitrary `nodeData` |

For a node-backed endpoint, restricting only the bind would advertise addresses on nodes that do
not listen. Targets and binds therefore use the same serving-node set. A cluster address is the
exception: its target is cluster-scoped, so `servingRoles` only limits which nodes configure the
listener.

Names are cluster-scoped. `servingRoles` does not partition `network.names` or automatically
filter name-provider selection; it only determines which endpoint instances contribute. See
[Name Providers](NameProviders.md#names-are-not-role-scoped) and
[D36](Decisions.md#d36-endpoint-serving-roles-are-optional-and-maintainer-owned).

## Registering requirements (service maintainers)

A requirement declares which endpoint types a service can use. It does not name a service,
endpoint, address, or port; the cluster user binds it later.

```nix
requires.database = {
  types = [ "ip" "hostname" ];
  external = true;
};

wants.cache = {
  types = [ "ip" "hostname" ];
  external = true;
};
```

Rules:

- `types` is required and non-empty.
- Every listed type must be a registered endpoint type.
- The maintainer sets no dependency options here. Options belong to the concrete binding
  shape defined by the endpoint type.
- An internal binding must use one of the listed types.
- `external = true` permits an external binding. `false` is the default.

`requires` and `wants` use the same dependency schema. The only difference is that a
`requires` dependency must be bound and a `wants` dependency may be unbound or `null`.

## Binding requirements (cluster users)

The binding is type-first. The selected type must be one of the maintainer's `types`:

```nix
services.vault.endpoints.requires.database = {
  ip = {
    service = "postgresql";
    endpoint = "db";
    # type-specific dependency options are flattened here
  };
};

services.vault.endpoints.wants.cache = {
  ip = {
    external = {
      name = "cache.example.com";
      port = 6379;
    };
  };
};

services.vault.endpoints.wants.metrics = null;
```

- An **internal binding** uses the selected type branch and sets `service` and `endpoint`.
- The type branch key must be in the requirement's `types` list.
- An **external binding** uses `external` inside the selected type branch. The external fields
  come from the endpoint type's `dependency.external.options` schema.
- An external binding is allowed only when the requirement has `external = true`.
- `requires` must be bound; it cannot be `null`.
- `wants` may be bound or set to `null`.
- External bindings resolve to one external target, are never published, and never warn.
- `wants` degrades to `null` only when it is unbound or the producer endpoint is absent; a
  bound but broken endpoint is an error.

For `ip`, an external target supplies **exactly one** of a literal `name` or a literal
`address`, plus a required `port`. The exact shape belongs to the endpoint type, not to the
framework binding wrapper.

- `name` is a literal hostname and resolves to `{ hostname = "<name>"; port = <port>; }`.
- `address` is a literal IP address string and resolves to
  `{ address = "<address>"; port = <port>; }`.
- Setting both or neither is an evaluation error.
- An external target is not resolved against `network.addresses` or `network.endpoints`.

## Consuming dependencies (service implementations)

Every dependency resolves to the same envelope:

```nix
requires.database = {
  source = {
    service = "postgresql";
    type = "ip";
    endpoint = "db";
  };
  endpoint = <full resolved endpoint object>;
  targets = [ ... ];
};
```

External dependency:

```nix
wants.cache = {
  source = {
    external = {
      name = "cache.example.com";
      port = 6379;
    };
  };
  endpoint = null;
  targets = [
    { hostname = "cache.example.com"; port = 6379; }
  ];
};
```

A service module reads `.targets` and does not care whether the producer was internal or
external:

```nix
let
  db = config.clusterConfig.clusters.this.services.vault.endpoints.requires.database;
  target =
    if builtins.length db.targets != 1 then
      throw "vault.database: expected exactly one target, got ${toString (builtins.length db.targets)}"
    else
      builtins.head db.targets;
  host =
    if target ? hostname then target.hostname
    else if target ? name && target.name != null then target.name
    else if target ? addresses && builtins.isAttrs target.addresses && (target.addresses.ipv4 or null) != null
      then target.addresses.ipv4.address
    else if target ? address && builtins.isAttrs target.address then target.address.address
    else target.address;
in
{
  services.vault.settings.storage.postgresql.connection_url =
    "postgresql://vault@${host}:${toString target.port}/vault";
}
```

A `hostname` producer contributes `{ hostname; port; }`. An external address contributes
`{ address; port; }`. An internal `ip` producer contributes one target with
`addresses = { ipv4 = <resolved address> | null; ipv6 = <resolved address> | null; }`, plus
`port` and an optional `name`. Each resolved address is single-family and carries its concrete
address type/network metadata.

Dependencies are lookups into the exposed catalogue. They do not participate in endpoint
resolution, so two services may require each other without creating an evaluation cycle.

## Address and bind selectors

After [serving nodes](#serving-nodes-and-role-affinity) are determined, the `ip` endpoint
resolves its target and listener per serving node. The endpoint type accepts the registered
address types `ipv4` and `ipv6`.

**`ipFamily` — which address types participate:**

```nix
ipFamily = "any" | "ipv4" | "ipv6"; # default "any"
```

`ipFamily` is an endpoint-level option owned by the built-in `ip` type. It applies to both
target address resolution and bind resolution so they cannot contradict each other:

- `"any"` allows both address types if addresses/targets exist;
- `"ipv4"` or `"ipv6"` restricts both target and bind resolution to that address type,
- `bind = "any"` with `ipFamily = "ipv4"` normalizes only `ipv4` and leaves `ipv6 = null`.

**`address` — what consumers connect to:**

```nix
address = { node = "primary4"; };
address = { node = { tags = [ "web" ]; }; };
address = { cluster = "vip"; };
address = { cluster = { tags = [ "api" ]; }; };
```

- Exactly one of `node` or `cluster` is set.
- A name selector resolves exactly one address (one concrete address type).
- A tag selector resolves matching addresses allowed by the `ipFamily` filter, requiring **at
  most one address per accepted address type** and **at least one address overall**.
  - tag matches one `ipv4` = one-family endpoint;
  - tag matches one `ipv4` and one `ipv6` = dual-family endpoint;
  - tag matches two addresses of one address type = error naming that type and candidates;
  - tag matches nothing = error.
- Both selectors support an explicit address name or tag selector.
- A node selector resolves one address map per serving node. A cluster selector resolves one
  target for the cluster regardless of `servingRoles`; roles still restrict bind/serving nodes.
- Target address maps contain exactly one resolved single-family address per selected type; missing
  permitted types are `null`.

A node `address` selector is evaluated only on serving nodes. A cluster `address` selector
produces one cluster target; roles still limit which serving nodes bind the listener.

**`bind` — what the serving node configures:**

```nix
bind = "any";                    # wildcard for permitted address types
bind = "loopback";
bind = { address = "primary4"; }; # local address by name (one address type)
bind = { tags = [ "web" ]; };    # at most one local address per permitted address type
```

`bind` never selects a cluster address, never selects a node target, and never creates targets.
An explicit address/tag selector on a serving node must resolve to at least one local address,
with at most one per address type; zero or multiple matches within a type are errors. `bind`
is evaluated independently per serving node and constrained by `ipFamily`.

`bind` resolves into the normalized listener map consumed by services:

```nix
servingNodes.<node>.bind = {
  mode = "any" | "loopback" | "address";
  ipv4 = { address = "..."; } | null;
  ipv6 = { address = "..."; } | null;
};
```

| Declaration | `mode` | `ipv4.address` | `ipv6.address` |
| --- | --- | --- | --- |
| `"any"` | `"any"` | `0.0.0.0` if IPv4 permitted | `::` if IPv6 permitted |
| `"loopback"` | `"loopback"` | `127.0.0.1` if IPv4 permitted | `::1` if IPv6 permitted |
| explicit address/tag selection | `"address"` | selected IPv4, or `null` | selected IPv6, or `null` |

`mode` preserves the semantic declaration for services that map it to their own syntax. The
family addresses are literal listener addresses without routing prefixes. Wildcard and loopback
are listener semantics, not cluster addresses; they are not added to `network.addresses`. See
[D68](Decisions.md#d68-resolved-binds-normalize-wildcard-and-loopback-to-family-addresses).

| Endpoint | Declaration `bind` default |
| --- | --- |
| `ip` with a node `address` selector | the same selected target address set (all permitted types) |
| `ip` with a cluster `address` selector | **required** |
| `hostname` | `"any"`; declaration-only; only `"any"` or `"loopback"` |
| `unix` | no bind; the path is the socket |
| extension type | type-defined; arbitrary `nodeData` |

Defaulting a node endpoint to its selected target addresses means a dual-stack endpoint binds
both selected addresses (one per address type). A cluster address has no safe default because
a VIP is owned by one or more nodes; the service states whether it binds node addresses or a
wildcard.

**One bind map per serving node.** An endpoint resolves at most one address per permitted
address type per serving node. `bind = "any"` is a wildcard, not a list of discrete listeners;
a service that needs additional listeners or addresses declares additional endpoints.

**Local targets constrain bind per address type.** Every selected local target address requires
a matching bind entry of the same address type on that node:

| Target address visibility | Required bind for that address type |
| --- | --- |
| `loopback` | the loopback address for that type, or `"loopback"` (which covers both permitted types) |
| `node` | the same node address/type (the default) |
| `cluster`, `site`, `public` | any valid bind for that type |

Examples:

- A dual-stack node target (IPv4 + IPv6, visibility `node`) requires both selected addresses in
  bind; binding only IPv4 errors for the IPv6 target.
- `bind = "loopback"` covers both permitted loopback families; an explicit single-family
  loopback address covers only that family.
- `bind = "any"` is invalid for a local `node` or `loopback` target.
- A selected group mixing local and non-local target visibility is rejected because one listener
  map cannot consistently satisfy both; select addresses with one visibility or declare separate
  endpoints.

The check is performed by the built-in `ip` resolver. Local visibility is explicit intent, not
reachability; see [D29](Decisions.md#d29-local-target-visibility-constrains-bind).

**Endpoint visibility may exceed target visibility.** A public endpoint backed by a
cluster-only address through a proxy, NAT, or load balancer is valid. The model does not error
and does not shrink endpoint visibility. Name providers use endpoint visibility; the user makes
the name resolve to a reachable target.

## Name types

Name types are extension points too. The built-in name type is `dns`:

```nix
config.extensions.nameTypes.dns = {
  description = "DNS names.";
  validateName = helpers.validateDnsName;

  entry.options = {
    canonical = mkOption { type = bool; };
    aliases = mkOption { type = listOf str; default = [ ]; };
    aliasOf = mkOption { type = nullOr str; default = null; };
  };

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

The name type’s `entry.options` define the required final flat schema. `endpoints.options` and
`node.options` are optional source declaration schemas. Resolved entries are **flat**: the
fields are inserted directly into `network.names.<nameType>.<fqdn>`, not nested under an
`options` attribute. `validateName` is optional and validates the FQDN key.

Every source entry is normalized against `entry.options`; a wrong shape fails during
evaluation. A `null` endpoint schema does not disable endpoint names. A `null` node schema
disables the node declaration path.

The full name schema has three layers:

| Field | Owner | Endpoint `names` result | `network.names` aggregate |
| --- | --- | --- | --- |
| `canonical`, `aliases`, `aliasOf` | name type | yes | yes |
| `cluster` | framework | no | yes |
| `managed` | framework | yes | yes |
| `visibility` | framework | yes | yes |
| `addresses` | framework | yes | yes |
| `endpoints` | framework aggregate | no | yes |
| `nodes` | framework aggregate | no | yes |

- `managed` is a common framework field, not a `dns`-specific option. Endpoint types declare
  `expose.names.managed`; the framework injects it. `ip` names are managed; `hostname` names
  are unmanaged.
- `visibility` is derived as the **effective** endpoint visibility. Users override it through
  the endpoint’s `intents.visibility`, not through a separate name option.
- `addresses` contains the endpoints’ **target addresses**, never their per-node bind values.
- `cluster` identifies the source cluster.
- `endpoints` contains full resolved endpoint objects and exists only in the aggregate.
- `nodes` contains node names for intrinsic node-name entries and is empty for endpoint names.
- Name providers receive the complete **managed** aggregate entry, including these framework
  fields.
- Unmanaged entries remain in `network.names` but are excluded before name-provider filtering.

`network.names.<nameType>` exists for every registered name type. `network.name.<nameType>`
exists only for node-name support.
`names.provide.<nameType>` is generated only for registered name types. Unknown name types
fail during evaluation.

## Exposed names

Every `ip` endpoint exposes `dns` names by default. Names are not tied to the `ip` type in the
aggregate: endpoint types return names keyed by a name type.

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
- Aliases are full DNS names.
- Aliases have no chains.
- Every canonical name and alias must be a valid DNS name.

The `ip` endpoint names, after framework metadata is added, look like this:

```nix
names = {
  dns = {
    "api.kubernetes.lab.example.com" = {
      canonical = true;
      aliases = [ "k8s-api.lab.example.com" ];
      aliasOf = null;
      managed = true;
      visibility = "cluster";
      addresses = [ <typed resolved target address> ];
    };

    "k8s-api.lab.example.com" = {
      canonical = false;
      aliases = [ ];
      aliasOf = "api.kubernetes.lab.example.com";
      managed = true;
      visibility = "cluster";
      addresses = [ <typed resolved target address> ];
    };
  };
};
```

`hostname` returns `dns` names with `managed = false`. Endpoint name entries never contain
`endpoints`; that field is aggregate-only.

Names are aggregated by name type:

```nix
network.names.dns."api.kubernetes.lab.example.com" = {
  canonical = true;
  managed = true;
  visibility = "cluster";
  endpoints = [ <full resolved endpoint object> ];
  addresses = [ <typed resolved target address> ];
  aliases = [ "k8s-api.lab.example.com" ];
  aliasOf = null;
};
```

The aggregate is a complete flat list: canonical names, aliases, and unmanaged names all have
entries.

- `canonical` is `true` for a canonical name and `false` for an alias or standalone alias.
- `aliasOf` points at the canonical FQDN for aliases.
- Canonical entries keep `aliases` as a navigation aid.
- Name providers process the managed flat list and ignore the `aliases` field, so an alias is
  realized once from its own entry.
- `visibility` is the **minimum** across contributing endpoints.
- `endpoints` contains full resolved endpoint objects.
- `addresses` contains the endpoints’ **target addresses**, flattened from each target's
  `addresses` map, never `servingNodes.<node>.bind` values. Entries are single-family typed
  resolved addresses. Unmanaged `hostname` names have `addresses = [ ]`.
- A managed and unmanaged endpoint claiming the same FQDN is a conflict.
- External dependency bindings are not aggregated.

A managed name with no name provider is inert and produces a warning. Unmanaged `hostname`
names do not produce that warning.


## Resolved targets

Targets are a **resolved-only** concept. They are derived by the endpoint type resolver from
the declaration, the serving nodes, and the resolved addresses, names, or type-specific data.

| Type | Target contents |
| --- | --- |
| `ip` | one target per node/cluster with `addresses = { ipv4 = <resolved address> | null; ipv6 = ... }`, optional name, port |
| `hostname` | literal hostname, port |
| `unix` | node name, path |
| extension type | type-defined |

- Member targets come from a node `address` selector, one per serving node, with all selected
  address types collected in its `addresses` map.
- Shared targets come from a cluster `address` selector and are not filtered by `servingRoles`.
- A target keeps one logical target per serving node/cluster even when it contains an IPv4 and
  an IPv6 address; families are not split into separate targets.
- `hostname` endpoints always have exactly one target; their serving nodes come from service
  selection and `servingRoles`.
- A node without a matching address type is an error naming the node, selector, and address type.
- **An endpoint without a resolvable target is an error.** A wildcard bind is not a target.
- `targets` is always a list. The number of targets follows the address selector and
  serving-node set. List order is not semantic.

The resolved endpoint also carries the per-node serving-node map:

```nix
servingNodes = {
  cp1 = { bind = <resolved cp1 bind>; };
  cp2 = { bind = <resolved cp2 bind>; };
};
```

The endpoint-level `bind` is the declaration; for built-in `ip` and `hostname`, the resolved
local value is `servingNodes.<node>.bind`. A service implementation on a node reads its own entry.

## Resolved view (for implementations)

This section is for service implementations and tooling. Cluster users configure endpoints;
they do not read this view.

### What, where, when

| Question | Answer |
| --- | --- |
| What | the resolved endpoint catalogue, exposed endpoints, requirements, and dependency bindings |
| Where | catalogue: `clusterConfig.clusters.<c>.network.endpoints.<service>.<type>.<name>`; own endpoints: `...services.<svc>.endpoints.exposes.<type>.<name>`; dependencies: `...services.<svc>.endpoints.requires` and `.wants` |
| When | service modules during final evaluation, after endpoint resolution and before final node evaluation; tooling and info output after resolution |

`network.endpoints` is the public catalogue of everything exposed in the cluster.
`services.<service>.endpoints.exposes` is the same value, not a copy.

A resolved `ip` endpoint:

```nix
clusterConfig.clusters.lab.network.endpoints.kubernetes.ip.api = {
  service = "kubernetes";
  type = "ip";
  name = "api";
  description = "Kubernetes API";
  required = true;
  servingRoles = [ "controlPlane" ];
  servingNodes = {
    cp1 = {
      bind = {
        mode = "any";
        ipv4 = { address = "0.0.0.0"; };
        ipv6 = { address = "::"; };
      };
    };
  };
  intents.visibility = "cluster";

  address = { node = "primary"; }; # declaration
  bind = "any"; # declaration; resolved per-node value is in servingNodes
  port = 6443;
  protocol = "tcp";

  ipFamily = "any";
  targets = [
    {
      node = "cp1";
      addresses = {
        ipv4 = {
          provider = "interface";
          input = "eth0";
          network = "lan4";
          address = "10.0.0.100";
          prefixLength = 24;
          intents.visibility = "cluster";
          tags = [ "api" ];
        };
        ipv6 = null;
      };
      name = "api.kubernetes.lab.example.com";
      port = 6443;
    }
  ];

  names = {
    dns = {
      "api.kubernetes.lab.example.com" = {
        canonical = true;
        aliases = [ "k8s-api.lab.example.com" ];
        aliasOf = null;
        managed = true;
        visibility = "cluster";
        addresses = [ <typed resolved target address> ];
      };
      "k8s-api.lab.example.com" = {
        canonical = false;
        aliases = [ ];
        aliasOf = "api.kubernetes.lab.example.com";
        managed = true;
        visibility = "cluster";
        addresses = [ <typed resolved target address> ];
      };
    };
  };
};
```

A resolved `hostname` endpoint has the same common fields, `hostname`/`aliases`/`bind`/`port`,
a target list, a serving-node map with one normalized `bind` map per serving node, and:

```nix
names = {
  dns = {
    "db.example.com" = {
      canonical = true;
      aliases = [ "db-read.example.com" ];
      aliasOf = null;
      managed = false;
      visibility = "cluster";
      addresses = [ ];
    };
    "db-read.example.com" = {
      canonical = false;
      aliases = [ ];
      aliasOf = "db.example.com";
      managed = false;
      visibility = "cluster";
      addresses = [ ];
    };
  };
};
```

A `unix` endpoint has `path`, `targets`, empty `servingNodes` entries, effective visibility
defaulting to `"node"`, and no names.
An extension type has its own fields, `targets`, optional `names`, and arbitrary type-defined
`servingNodes` entries.

## Targets

Endpoint targets are always a list. List order is not semantic; consumers must not use the
first target as a selection mechanism.

| Endpoint | Target count |
| --- | --- |
| `ip` with a cluster `address` selector | one |
| `ip` with a node `address` selector | one per serving node |
| `hostname` | one |
| `unix` | one per serving node |
| extension type | type-defined |

- A selector that could match multiple addresses where one is required is an error.
- No consumer or resolver picks a first or arbitrary target.
- A service that requires exactly one target asserts that in its implementation.
- A binding does not constrain producer target count; a service that needs a specific target
  shape validates the resolved target list.

See [D11](Decisions.md#d11-endpoint-targets-are-lists-and-selection-never-falls-back).

## Visibility

Endpoints carry the same `intents.visibility` vocabulary as
[addresses](NodeAddresses.md#intents-and-visibility): `loopback`, `node`, `cluster`, `site`,
`public`.

The ordering is:

```text
loopback < node < cluster < site < public
```

`cluster` is the default for every address. Endpoint effective visibility is owned by the
endpoint type: an explicit `intents.visibility` wins; otherwise the resolver's optional
`visibility` fallback applies; if the resolver omits it, the framework uses `"cluster"`.
Built-in fallbacks are `ip` = minimum target address visibility, `hostname` = `"cluster"`, and
`unix` = `"node"`. The endpoint declaration may override the registration value, and an
explicit endpoint visibility may exceed the target visibility.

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
transformations that inject `clusterConfig` into node modules. The address view consumed here
is the first view after initial evaluation; later stage views may include added configuration
but do not change resolved endpoints. Names are aggregated after endpoints; name providers
filter names after that.

- Endpoint resolvers may read declared service options, resolved roles and selectors,
  addresses, the initial node configuration, and the pre-resolution `clusterConfig`.
- The framework computes the serving-node set from service selection and `servingRoles` before
  calling the type resolver; resolvers receive the resolved node objects explicitly.
- The framework creates `servingNodes` entries for every serving node and copies resolver
  `nodeData.<node>` into them. Supplied keys must belong to the serving-node set; missing entries
  become `{ }`. The framework does not inspect node-data contents. Target and bind validation is
  owned by the endpoint type; the built-in resolvers perform their own checks.
- `hostname` endpoints resolve from the literal name and do not read addresses.
- `unix` endpoints resolve per serving node.
- An extension resolver receives `endpoint`, `servingNodes`, `service`, `cluster`, and
  `clusterConfig`.
- A disabled optional endpoint is skipped entirely: no role resolution, targets, binds, or names.
- Endpoints may not depend on the final node configuration, because the modules that produce
  it consume the endpoints. The endpoint is authoritative for its port.
- Every exposed endpoint is resolved before dependencies are bound, so `requires` and `wants`
  cannot create cycles.
- A service cannot use an endpoint it registers in the same evaluation. That is the same
  stage restriction [selectors](Concepts.md#filters) already have.

Limits:

- A built-in endpoint with a bind has one bind per serving node. Multiple listeners require
  multiple endpoints.
- No endpoint tags; `intents.visibility` is the only endpoint intent.
- No runtime discovery, health checking, load balancing, or failover.

Runtime caveats:

- An endpoint without a resolvable target is an evaluation error.
- A managed name without a [name provider](NameProviders.md) is inert and produces a warning.
- A `hostname` endpoint is aggregated as unmanaged names and does not produce that warning.
- `servingRoles` does not influence address providers. A cluster address such as a keepalived VIP
  is realized independently per [D18](Decisions.md#d18-keepalived-is-service-independent);
  roles constrain the service listener set, not VRRP membership.
- Reachability, health, and failover are runtime properties that configuration cannot assert.

## Worked example: a service and its dependency

```nix
# postgresql implementation
config.extensions.clusterServices.postgresql.endpoints = {
  exposes.ip.db = {
    required = true;
    protocol = "tcp";
    port = 5432;
  };
};

# vault implementation
config.extensions.clusterServices.vault.endpoints = {
  exposes.ip.api = { /* ... */ };
  requires.database = {
    types = [ "ip" "hostname" ];
  };
};

# cluster configuration
services.postgresql.endpoints.exposes.ip.db = {
  address = { node = "primary"; };
};

services.vault.endpoints.requires.database = {
  ip = {
    service = "postgresql";
    endpoint = "db";
  };
};

# vault NixOS module
let
  db = config.clusterConfig.clusters.this.services.vault.endpoints.requires.database;
  target =
    if builtins.length db.targets != 1 then
      throw "vault.database: expected exactly one target, got ${toString (builtins.length db.targets)}"
    else
      builtins.head db.targets;
  host =
    if target ? hostname then target.hostname
    else if target ? name && target.name != null then target.name
    else if target ? addresses && builtins.isAttrs target.addresses && (target.addresses.ipv4 or null) != null
      then target.addresses.ipv4.address
    else if target ? address && builtins.isAttrs target.address then target.address.address
    else target.address;
in
{
  services.vault.settings.storage.postgresql.connection_url =
    "postgresql://vault@${host}:${toString target.port}/vault";
}
```

The module reads a dependency instead of selecting an address itself. It prefers a hostname
or an exposed name when one exists and falls back to the address.

## See also

- [Node Addresses](NodeAddresses.md) — the addresses endpoints consume.
- [Address Providers](AddressProviders.md) — how those addresses are produced.
- [Name Providers](NameProviders.md) — how exposed names are realized.
- [Cluster Services](ClusterServices.md) — selectors, roles, and service modules.
- [Decisions](Decisions.md) — D5, D8, D9, D11, D19–D25, D27–D36.
