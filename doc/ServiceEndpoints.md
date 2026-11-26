# Service Endpoints

> **Status:** design draft. Endpoints are not implemented yet. They replace `serviceAddresses`
> and are written before the implementation so the contract can be reviewed on its own.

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
| aggregate names | framework | after endpoint resolution | build `network.names` from endpoint names |
| consume | service implementation | `clusterConfig.clusters.<c>.services.<svc>.endpoints` | configure listeners and dependencies |
| realize | runtime and operator | listeners, firewall, DNS | the actual service |

## Endpoint types

Endpoints are **type-first**:

```nix
# Service-maintainer registration
exposes.ip.api = {
  required = true;
  cardinality = "one";
  servingRoles = [ "controlPlane" ];
  intents.visibility = "cluster";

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
  bind = { mode = "any"; };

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
      servingNodes,   # selected service nodes restricted by servingRoles
      service,        # service definition and resolved selectors/roles
      cluster,        # current cluster config
      clusterConfig,  # complete pre-resolution cluster config
    }: {
      targets = [ ... ];
      names = { ... };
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
        name = mkOption { type = nullOr str; default = null; };
        address = mkOption { type = nullOr str; default = null; };
        port = mkOption { type = port; };
      };
    };
  };

  # "declared" or "fixed-one"
  cardinality = "declared";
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
| `cardinality` | required when `cardinality = "declared"` | no | `"one"` or `"many"` |
| `description` | default `""` | no | documentation for users and tooling |
| `servingRoles` | default `[ ]` | no | service roles allowed to serve the endpoint; empty means all selected nodes |
| `intents.visibility` | default `"cluster"` | yes, override | intended audience |

`cardinality = "fixed-one"` is fixed by `hostname`; it adds no cardinality field and resolves
to one. A type with `cardinality = "declared"` requires the service maintainer to declare it.

## `ip` endpoints

`ip` is the normal network-service endpoint. Its `address` and `bind` are cluster declarations;
the service maintainer supplies the port, name, and protocol defaults.

### Registration

```nix
exposes.ip.api = {
  required = true;
  cardinality = "one";
  servingRoles = [ "controlPlane" ];
  intents.visibility = "cluster";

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
  bind = { mode = "any"; };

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
| `cardinality` | yes | no |
| `description` | yes | no |
| `intents.visibility` | default | override |

## `hostname` endpoints

`hostname` is for a service that consumers reach by name only. It has no address selector and
no address target. The name is literal and managed outside ClusterConfig (external DNS, a
DHCP/DDNS-fed DNS server, or another system).

```nix
exposes.hostname.db = {
  required = true;
  intents.visibility = "cluster";

  hostname = "db.example.com";
  aliases = [ "db-read.example.com" ];
  protocol = "tcp";
  port = 5432;
  bind = "any";
};
```

- `hostname` and `port` are required shared settings.
- `aliases` is optional and literal.
- `address`, `name`, and `path` are forbidden.
- `bind` accepts only `"any"` or `"loopback"`; the default is `"any"`.
- Cardinality is fixed to `"one"` and has no declaration field.
- The serving nodes are the service-selected nodes, optionally restricted by `servingRoles`.
- The name remains cluster-scoped even when only a subset of nodes serves the listener.
- The endpoint publishes unmanaged `dns` names. Name providers do not realize or warn about
  them.

## `unix` endpoints

`unix` is a local socket on each serving node.

```nix
exposes.unix.socket = {
  required = false;
  cardinality = "one";
  intents.visibility = "node";

  path = "/run/example/admin.sock";
};
```

The target is `{ node; path; }`. There is no separate address, name, port, protocol, or bind:
the path is the socket and the bind at the same time. `unix` produces no names. The socket is
created on each serving node; `servingRoles` may restrict that set.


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
      targets = [
        {
          path = endpoint.path;
          format = endpoint.format;
        }
      ];
    };
  };

  dependency = {
    options = { };
    external = { options = { }; };
  };

  cardinality = "declared";
};
```

Use it like a built-in type:

```nix
# service definition
exposes.metrics.prometheus = {
  required = false;
  cardinality = "one";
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
    cardinality = "one";
    intents.visibility = "cluster";
    protocol = "tcp";
    port = 8200;
  };

  requires.database = {
    types = [ "ip" "hostname" ];
    cardinality = "one";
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
- `cardinality`;
- `description`;
- `servingRoles`;
- the endpoint type.

Setting the endpoint to `null` disables an optional endpoint. Required endpoints cannot be
disabled.

## Serving nodes and role affinity

Nodes that receive a service are determined by the service `selectors`. Nodes that actually
serve an endpoint can be a subset of them, selected by role:

```nix
# service definition
exposes.ip.api = {
  required = true;
  cardinality = "one";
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

The framework computes:

```text
servingRoles == [ ]:
  servingNodes = service-selected nodes

otherwise:
  servingNodes =
    service-selected nodes
    ∩
    union(service.roles.<role> for role in servingRoles)
```

- `servingRoles` defaults to `[ ]`, which means every service-selected node serves the endpoint.
  A service with no roles therefore needs no extra configuration.
- `servingRoles` is a list of service-declared role names. The cluster user populates the roles
  with filters; the service maintainer decides which roles an endpoint uses.
- Multiple roles are combined as a **union**. `[ "controlPlane" "etcd" ]` means nodes in either
  role, not nodes in both. Define a narrower role when an intersection is required.
- A role name that the service does not declare is an error.
- A non-empty `servingRoles` that produces no serving nodes is an error.
- A serving role containing a node that the service selectors do not select is an error. A node
  cannot serve an endpoint if it does not receive the service module.
- Duplicate roles do not duplicate serving nodes.

A type resolver receives `servingNodes` as resolved node objects. The published resolved endpoint
lists the corresponding node names in `servingNodes`.

`servingNodes` is the common scope for endpoint resolution:

| Endpoint | Role restriction affects address targets | Role restriction affects bind |
| --- | --- | --- |
| `ip` with a node `address` selector | yes, one target per serving node | yes |
| `ip` with a cluster `address` selector | no, the cluster address remains the target | yes |
| `hostname` | no address target; the name remains cluster-scoped | yes |
| `unix` | yes, one target per serving node | yes |
| extension type | `servingNodes` is passed to the resolver | type-defined |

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
  cardinality = "one";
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
- `cardinality` is an optional constraint; without it the producer's cardinality is accepted.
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
- External bindings have cardinality one, are never published, and never warn.
- `wants` degrades to `null` only when it is unbound or the producer endpoint is absent; a
  bound but broken endpoint is an error.

For `ip`, an external target supplies either a literal `name` or a literal `address`, plus a
`port`. The exact shape belongs to the endpoint type, not to the framework binding wrapper.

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

After [serving nodes](#serving-nodes-and-role-affinity) are determined, two selectors answer two
different questions and are evaluated independently. Both live inside `ip` settings.

**`address` — what consumers connect to:**

```nix
address = { node = "primary"; };
address = { node = { tags = [ "svc" ]; }; };
address = { cluster = "vip"; };
address = { cluster = { tags = [ "api" ]; }; };
```

- Exactly one of `node` or `cluster` is set.
- A node selector resolves one address per serving node.
- A cluster selector resolves exactly one cluster address.
- Both support an explicit address name or a tag selector.
- Tag selectors require all listed tags to match.
- Zero or multiple matches are errors.

A node `address` selector is evaluated only on serving nodes. A cluster `address` selector
produces one cluster target regardless of `servingRoles`; roles still limit which serving nodes
bind the listener.

**`bind` — what the serving node configures:**

```nix
bind = "any";                    # wildcard
bind = "loopback";
bind = { address = "primary"; }; # node address by name
bind = { tags = [ "svc" ]; };    # exactly one matching node address
```

Bind is local to the serving node. It never selects a cluster address and never creates
targets.

| Endpoint | `bind` default |
| --- | --- |
| `ip` with a node `address` selector | the same node address |
| `ip` with a cluster `address` selector | **required** |
| `hostname` | `"any"`; only `"any"` or `"loopback"` |
| `unix` | the `path`; no separate bind |
| extension type | type-defined |

Defaulting to the endpoint's address is deliberately specific: a service listens on the
address it advertises, not on every interface, unless it asks for `"any"`. For a cluster
address there is no safe default, because a VIP exists only on one node; the service must
state whether it binds a node address or a wildcard.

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
cluster-only address through a proxy, NAT, or load balancer is valid. The model does not error
and does not shrink the endpoint visibility. Name providers use the endpoint visibility, and
the user is responsible for making the name resolve to a reachable target.

## Name types

Name types are extension points too. The built-in name type is `dns`:

```nix
config.extensions.nameTypes.dns = {
  options = {
    canonical = mkOption { type = bool; };
    aliases = mkOption { type = listOf str; default = [ ]; };
    aliasOf = mkOption { type = nullOr str; default = null; };
  };
};
```

The name type’s `options` define the shape of the resolved name entry. Resolved entries are
**flat**: the fields are inserted directly into `network.names.<nameType>.<fqdn>`, not nested
under an `options` attribute.

`network.names.<nameType>` and `names.provide.<nameType>` are generated only for registered
name types. Unknown name types fail during evaluation. Future name types can define different
fields; for example, a Unix socket name type need not have `aliases`.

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

The `ip` resolver returns names keyed by FQDN:

```nix
names = {
  dns = {
    "api.kubernetes.lab.example.com" = {
      canonical = true;
      aliases = [ "k8s-api.lab.example.com" ];
      aliasOf = null;
      managed = true;
    };

    "k8s-api.lab.example.com" = {
      canonical = false;
      aliases = [ ];
      aliasOf = "api.kubernetes.lab.example.com";
      managed = true;
    };
  };
};
```

`hostname` returns `dns` names with `managed = false`.

Names are aggregated by name type:

```nix
network.names.dns."api.kubernetes.lab.example.com" = {
  canonical = true;
  managed = true;
  visibility = "cluster";
  endpoints = [ <full resolved endpoint object> ];
  addresses = [ <full resolved address object> ];
  aliases = [ "k8s-api.lab.example.com" ];
  aliasOf = null;
};
```

The aggregate is a complete flat list: canonical names, aliases, and unmanaged names all have
entries.

- `canonical` is `true` for a canonical name and `false` for an alias or standalone alias.
- `aliasOf` points at the canonical FQDN for aliases.
- Canonical entries keep `aliases` as a navigation aid.
- Name providers process the flat list and ignore the `aliases` field, so an alias is realized
  once from its own entry.
- `visibility` is the **minimum** across contributing endpoints.
- `endpoints` and `addresses` are full resolved objects.
- A managed and unmanaged endpoint claiming the same FQDN is a conflict.
- External dependency bindings are not aggregated.

A managed name with no name provider is inert and produces a warning. Unmanaged `hostname`
names do not produce that warning.


## Resolved targets

Targets are a **resolved-only** concept. They are derived by the endpoint type resolver from
the declaration, the serving nodes, and the resolved addresses, names, or type-specific data.

| Type | Target contents |
| --- | --- |
| `ip` | full resolved address object, optional derived name, port |
| `hostname` | literal hostname, port |
| `unix` | node name, path |
| extension type | type-defined |

- Member targets come from a node `address` selector, one per serving node.
- Shared targets come from a cluster `address` selector and are not filtered by `servingRoles`.
- `hostname` endpoints always have exactly one target; their serving nodes come from service
  selection and `servingRoles`.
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
  cardinality = "one";
  servingRoles = [ "controlPlane" ];
  servingNodes = [ "cp1" ];
  intents.visibility = "cluster";

  address = { node = "primary"; };
  bind = { mode = "any"; };
  port = 6443;
  protocol = "tcp";

  targets = [
    {
      node = "cp1";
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

  names = {
    dns = {
      "api.kubernetes.lab.example.com" = {
        canonical = true;
        aliases = [ "k8s-api.lab.example.com" ];
        aliasOf = null;
        managed = true;
      };
      "k8s-api.lab.example.com" = {
        canonical = false;
        aliases = [ ];
        aliasOf = "api.kubernetes.lab.example.com";
        managed = true;
      };
    };
  };
};
```

A resolved `hostname` endpoint has the same common fields, `hostname`/`aliases`/`bind`/`port`,
a target list, and:

```nix
names = {
  dns = {
    "db.example.com" = {
      canonical = true;
      aliases = [ "db-read.example.com" ];
      aliasOf = null;
      managed = false;
    };
    "db-read.example.com" = {
      canonical = false;
      aliases = [ ];
      aliasOf = "db.example.com";
      managed = false;
    };
  };
};
```

A `unix` endpoint has `path`, `targets`, and no names. An extension type has its own fields,
`targets`, and optionally `names`.

## Cardinality

Every endpoint has a cardinality, and it is the contract consumers rely on. The type decides
whether it is declared by the service maintainer or fixed:

- `cardinality = "declared"`: `required`/`cardinality` are registration-only;
- `cardinality = "one"`: no cardinality field, resolved as `"one"`.

| Value | Error when |
| --- | --- |
| `"one"` | zero targets or more than one |
| `"many"` | never; the consumer decides how to use the list |

A requirement may optionally constrain the producer cardinality; without a constraint the
producer's value is accepted.

Validation runs once, after endpoint resolution and before names are aggregated. A violation
names the endpoint and the targets that caused it. A `wants` binding fails on a cardinality
violation rather than degrading to `null`, because the endpoint exists and is broken. See
[D11](Decisions.md#d11-cardinality-is-required-and-selection-never-falls-back).

## Visibility

Endpoints carry the same `intents.visibility` vocabulary as
[addresses](NodeAddresses.md#intents-and-visibility): `loopback`, `node`, `cluster`, `site`,
`public`.

The ordering is:

```text
loopback < node < cluster < site < public
```

`cluster` is the default for addresses and endpoints. The endpoint declaration may override
the registration value.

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
at that point. Names are aggregated after endpoints; name providers filter names after that.

- Endpoint resolvers may read declared service options, resolved roles and selectors,
  addresses, the initial node configuration, and the pre-resolution `clusterConfig`.
- The framework computes `servingNodes` from service selection and `servingRoles` before calling
  the type resolver; resolvers receive it explicitly.
- `hostname` endpoints resolve from the literal name and do not read addresses.
- `unix` endpoints resolve per serving node.
- An extension resolver receives `endpoint`, `servingNodes`, `service`, `cluster`, and
  `clusterConfig`.
- Endpoints may not depend on the final node configuration, because the modules that produce
  it consume the endpoints. The endpoint is authoritative for its port.
- Every exposed endpoint is resolved before dependencies are bound, so `requires` and `wants`
  cannot create cycles.
- A service cannot use an endpoint it registers in the same evaluation. That is the same
  stage restriction [selectors](Concepts.md#filters) already have.

Limits:

- One bind per serving node. Multiple listeners require multiple endpoints.
- No endpoint tags; `intents.visibility` is the only endpoint intent.
- No runtime discovery, health checking, load balancing, or failover.

Runtime caveats:

- An endpoint without a resolvable target is an evaluation error.
- A managed name without a [name provider](NameProviders.md) is inert and produces a warning.
- A `hostname` endpoint is aggregated as unmanaged names and does not produce that warning.
- Reachability, health, and failover are runtime properties that configuration cannot assert.

## Worked example: a service and its dependency

```nix
# postgresql implementation
config.extensions.clusterServices.postgresql.endpoints = {
  exposes.ip.db = {
    required = true;
    cardinality = "one";
    intents.visibility = "cluster";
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
or an exposed name when one exists and falls back to the address.

## See also

- [Node Addresses](NodeAddresses.md) — the addresses endpoints consume.
- [Address Providers](AddressProviders.md) — how those addresses are produced.
- [Name Providers](NameProviders.md) — how exposed names are realized.
- [Cluster Services](ClusterServices.md) — selectors, roles, and service modules.
- [Decisions](Decisions.md) — D5, D8, D9, D11, D19–D25, D27–D36.
