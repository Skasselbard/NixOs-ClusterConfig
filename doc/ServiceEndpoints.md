# Service Endpoints

> **Status:** design draft. Endpoints are not implemented yet. They replace `serviceAddresses`
> and are written before the implementation so the contract can be reviewed on its own.

An **endpoint** is the addressable surface a service offers. It is primarily a
**service-to-service link**: another service implementation reads the endpoint to know where
to connect and how many targets to expect. An endpoint is address-backed (`ip`, `unix`),
name-backed (`hostname`), or service-defined (`custom`). It is not a load balancer, a DNS
record, a firewall rule, or a guarantee that traffic flows.

Two audiences write endpoints:

- a **service maintainer** registers the catalogue: what the service can expose and which
  endpoints it needs from others;
- a **cluster user** configures the catalogue for a cluster: enables optional endpoints and
  overrides addresses, ports, binds, and names.

The **consumer** is a service implementation; it reads the resolved endpoints;
those are described under [authoring](#resolved-view-for-implementations).

Endpoints are backed by [node and cluster addresses](NodeAddresses.md) and by
[names](NameProviders.md). The dependency is one-directional: endpoints consume addresses and
names; neither reads endpoints or services.

## Lifecycle

| Layer | Who | Location | Purpose |
| --- | --- | --- | --- |
| register the catalogue | service maintainer | `extensions.clusterServices.<svc>.endpoints` | declare what the service can expose and needs |
| configure a cluster | cluster user | `clusters.<c>.services.<svc>.endpoints` | enable optional endpoints and override values |
| resolve | framework | after service selection | derive targets from addresses, names, and paths |
| consume | service implementation | `clusterConfig.clusters.<c>.services.<svc>.endpoints` | configure listeners and dependencies |
| publish | other services and tooling | `clusterConfig.clusters.<c>.network.endpoints` | discover what the cluster exposes |
| realize | runtime and operator | listeners, firewall, DNS | the actual service |

## Endpoint kinds

`type` determines which fields apply and what a resolved target contains.

| Type | Backed by | Used for |
| --- | --- | --- |
| `ip` | addresses, plus an optional derived name | normal network services |
| `hostname` | a literal name managed elsewhere | services reachable only by name |
| `unix` | a filesystem path | local sockets |
| `custom` | service-defined data | escape hatch; the framework does not interpret it |

A derived `name` is **not** an endpoint type. Every `ip` endpoint has an optional derived name,
enabled by default; `hostname` endpoints carry a literal `hostname` instead. See
[Name-backed endpoints](#name-backed-endpoints) and [Exposed names](#exposed-names).

## Name-backed endpoints

`type = "hostname"` is for a service that consumers reach by name only. It has no address
selector and no address target; the name is literal and managed outside ClusterConfig (external
DNS, a DHCP/DDNS-fed DNS server, or another system).

```nix
exposes.db = {
  type = "hostname";
  hostname = "db.example.com";
  protocol = "tcp";
  defaultPort = 5432;            # required
  bind = "any";                  # "any" or "loopback"
  openFirewall = false;
  intents.visibility = "cluster";
};
```

- `hostname` is required and literal. It is not derived from the endpoint name.
- `defaultPort` is required; the port is the main payload.
- `address`, `name`, `path`, and `target` are forbidden.
- `bind` accepts only `"any"` or `"loopback"`; default `"any"`.
- There is no `cardinality` field. A hostname endpoint always has one target and resolves to
  `cardinality = "one"`.
- The serving nodes are the nodes selected for the service. `openFirewall = true` opens the
  port on those nodes and is an error with `bind = "loopback"`.
- The endpoint is **not** added to `network.names`; name providers do not realize it and do
  not warn. The literal name must resolve by other means.
- Resolved targets are `{ hostname; port; }`.

## Registering endpoints (service maintainers)

Endpoints are static metadata of a service, like
[roles](ClusterServices.md#service-configuration-attributes):

```nix
config.extensions.clusterServices.postgresql.endpoints = {
  exposes.db = { ... };
  requires = { ... };
  wants = { ... };
};
```

`exposes` is the catalogue of endpoints the service offers. `requires` and `wants` are the
endpoints it consumes. The framework generates per-cluster configuration options from
`exposes`, under `services.<service>.endpoints.exposes.<name>`.

An endpoint is **required** or **optional**:

- required endpoints are always resolved and cannot be disabled;
- optional endpoints are unset by default. Configuring one, even as `{}`, enables it; setting
  it to `null` disables it explicitly. There is no `null` default.

An unknown name under `exposes` is an error listing the endpoints the service declares. See
[D8](Decisions.md#d8-optional-endpoints-are-enabled-by-presence).

## Configuring endpoints (cluster users)

```nix
services.vault.endpoints.exposes.ui = {
  defaultPort = 8443;
};
```

Setting the endpoint enables it. Setting it to `null` disables it. Values a service does not
expose as configurable stay fixed in the catalogue.

## Exposed endpoint fields

```nix
config.extensions.clusterServices.vault.endpoints.exposes.api = {
  description = "Vault API and UI listener";
  required = true;
  type = "ip";

  address = { node = "primary"; };   # what consumers connect to
  bind = "any";                      # what this node serves on

  name = { enable = true; prefix = "vault"; };

  protocol = "tcp";
  scheme = "https";
  defaultPort = 8200;
  openFirewall = true;

  cardinality = "many";
  intents.visibility = "cluster";
};
```

| Field | Type | Meaning |
| --- | --- | --- |
| `type` | `"ip"`, `"hostname"`, `"unix"`, `"custom"` | determines the payload |
| `required` | bool | the service cannot run without this endpoint |
| `address` | selector | node or cluster addresses used for targets (ip only) |
| `bind` | selector or keyword | what the serving node configures |
| `name` | submodule | derived exposed name (ip only) |
| `hostname` | string | literal name (hostname only) |
| `protocol` | `"tcp"` or `"udp"` | transport, used for firewall handling |
| `scheme` | string | RFC 3986 scheme, used for URLs and documentation |
| `defaultPort` | port | required for hostname; default, overridable per cluster |
| `openFirewall` | bool | open the port on serving nodes; hostname uses service-selected nodes |
| `cardinality` | `"one"` or `"many"` | declared by ip/unix/custom; hostname is fixed one |
| `intents.visibility` | enum | intended audience |
| `path` | string | unix endpoints |
| `target` | attrset | custom endpoints, opaque to the framework |
| `description` | string | documentation |

## Address and bind selectors

Two selectors answer two different questions and are evaluated independently.

**`address` — what consumers connect to:**

```nix
address = { node = "primary"; };            # one target per selected node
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
address there is no safe default, because a VIP exists only on the master; the service must
state whether it binds a node address or a wildcard.

Bind never creates targets. It may point at a different address than `address` when a proxy,
NAT, or VIP sits between the client and the service.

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

## Exposed names

Every `ip` endpoint exposes a name by default. The name is what TLS certificates, clients, and
[name providers](NameProviders.md) use; the address remains available for direct connections.

```nix
name = {
  enable = true;     # false: no name, target carries only the address
  prefix = "api";    # default: the endpoint name
};
```

- Default: `<endpoint>.<service>.<cluster>.<suffix>`, for example
  `api.kubernetes.lab.example.com`.
- `prefix = null` gives the minimal name: `<service>.<cluster>.<suffix>`.
- `enable = false` removes the name from the resolved target; name providers realize nothing.
- The derived value must be a valid DNS name. Invalid labels or overlong names are evaluation
  errors that ask for an explicit prefix.

Names are aggregated cluster-wide in `clusterConfig.clusters.<c>.network.names`:

```nix
network.names."api.kubernetes.lab.example.com" = {
  addresses = [ … ];
  endpoints = [ "kubernetes.api" ];
};
```

Two endpoints of the same service may share a name, for example two ports under the service
FQDN. That aggregates their addresses. A warning is appropriate when endpoints sharing a name
resolve to disjoint address sets, because that is usually a prefix mistake.

Name providers decide which names they realize; an unrealized managed name is inert and
produces a warning. See [Name Providers](NameProviders.md).

A `hostname` endpoint is not a managed name. It carries a literal `hostname`, is not added to
`network.names`, and name providers do not realize it or warn about it. See
[Name-backed endpoints](#name-backed-endpoints).

## Resolved targets

Targets are a **resolved-only** concept. You never configure them; they are derived from the
endpoint declaration, the selected nodes, and the resolved addresses or names.

| Type | Target contents |
| --- | --- |
| `ip` | resolved address object, optional derived name, port |
| `hostname` | literal hostname, port |
| `unix` | node name, path |
| `custom` | the endpoint's free-form `target` attrset |

- Member targets come from the `address` node selector, one per selected node.
- Shared targets come from the `address` cluster selector.
- `hostname` endpoints always have exactly one target; their serving nodes come from the
  service selection.
- A node without the referenced address is an error naming the node and the address.
- **An endpoint without a resolvable target is an error.** A wildcard bind is not a target.
- `targets` is always a list; `cardinality` says whether consumers must handle one or many.

## Consuming endpoints (service-to-service)

A service implementation declares the endpoints it depends on next to the ones it exposes.
This is not a cluster-user feature: the consumer is code that needs to connect somewhere.

```nix
config.extensions.clusterServices.vault.endpoints = {
  requires.database = { service = "postgresql"; endpoint = "db"; };
  wants.cache = { service = "redis"; endpoint = "cache"; };

  # external services: no exposed endpoint exists
  wants.externalCache = { name = "cache.example.com"; port = 6379; };
  wants.legacy = { address = "10.0.0.9"; port = 5432; };
};
```

- A **service binding** resolves to an exposed endpoint and receives its targets.
- An **external binding** resolves directly to a name or address and a port. It has
  cardinality one, is never realized by a name provider, and never warns.
- A `hostname` service binding carries `hostname` and `port`; external bindings carry `name`
  or `address`.
- Bindings are defaults; a cluster can re-point them without touching the service module:

```nix
services.vault.endpoints.requires.database.service = "postgresql-ha";
services.vault.endpoints.wants.cache = null;   # explicitly not wanted
```

`requires` can be re-pointed but not disabled. `wants` is disabled by setting it to `null`.

| Situation | `requires` | `wants` |
| --- | --- | --- |
| endpoint absent, or optional and not configured | error naming the option | `null` |
| endpoint present but without a resolvable target | error | error |
| endpoint resolves | endpoint object | endpoint object |
| external binding | name/address target | name/address target |

A `wants` consumer degrades only when the producer endpoint does not exist. If it exists and
is broken, the producer is broken and the cluster reports it. See
[D24](Decisions.md#d24-dependencies-may-bind-external-names-or-addresses).

Dependencies are lookups into the exposed catalogue. They do not participate in endpoint
resolution, so two services may require each other without creating an evaluation cycle.

## Resolved view (for implementations)

This section is for service implementations. Cluster users configure endpoints; they do not
read this view.

```text
clusterConfig.clusters.<cluster>.network.endpoints.<service>.<name>
clusterConfig.clusters.<cluster>.services.<service>.endpoints.exposes
clusterConfig.clusters.<cluster>.services.<service>.endpoints.requires
clusterConfig.clusters.<cluster>.services.<service>.endpoints.wants
```

`network.endpoints` is the public catalogue of everything exposed in the cluster.
`services.<service>.endpoints.exposes` is the same value — not a copy — so a service reads its
own endpoints without a second lookup path.

A resolved endpoint:

```nix
# resolved value
clusterConfig.clusters.lab.network.endpoints.kubernetes.api = {
  endpoint = "api";
  service = "kubernetes";
  type = "ip";
  required = true;
  cardinality = "one";
  scheme = "https";
  protocol = "tcp";
  port = 6443;
  bind = { mode = "any"; };
  openFirewall = true;
  intents.visibility = "cluster";
  name = "api.kubernetes.lab.example.com";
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
      port = 6443;
    }
  ];
};
```

A `hostname` endpoint resolves without an address:

```nix
clusterConfig.clusters.lab.network.endpoints.postgresql.db = {
  endpoint = "db";
  service = "postgresql";
  type = "hostname";
  hostname = "db.example.com";
  cardinality = "one";
  protocol = "tcp";
  port = 5432;
  bind = { mode = "any"; };
  openFirewall = false;
  intents.visibility = "cluster";
  targets = [
    { hostname = "db.example.com"; port = 5432; }
  ];
};
```

It has no `name` or `address` field and is not present in `network.names`.

Member targets carry `node` instead of `providedBy`. `address` is the full resolved address
object, so consumers choose the family they can use. `name` is the derived name, or `null`
when names are disabled.

## Cardinality

Every endpoint has a cardinality, and it is the contract consumers rely on. `ip`, `unix`, and
`custom` declare it; `hostname` is fixed to `"one"` and has no declaration field.

| Value | Error when |
| --- | --- |
| `"one"` | zero targets or more than one |
| `"many"` | never; the consumer decides how to use the list |

A `hostname` endpoint always resolves to `"one"`.

It is validated once, after endpoint resolution and before names are aggregated. A violation
names the endpoint and the targets that caused it. Consumers use a shared helper for the same
check, so `nix repl` and evaluation agree. A `wants` binding fails on a cardinality violation
rather than degrading to `null`, because the endpoint exists and is broken. See
[D11](Decisions.md#d11-cardinality-is-required-and-selection-never-falls-back).

## Visibility

Endpoints carry the same `intents.visibility` vocabulary as
[addresses](NodeAddresses.md#intents-and-visibility): `loopback`, `node`, `cluster`, `site`,
`public`.

It is declared intent, not proof, and it never configures a firewall, a route, or a name. It
also controls which name providers consider the exposed name: a `cluster` name is not
published to a public DNS zone. Address visibility and endpoint visibility may differ; a
public endpoint can be backed by a cluster-only address through a proxy.

Local target visibility is the one place where bind is validated against visibility; see
[Address and bind selectors](#address-and-bind-selectors) and
[D29](Decisions.md#d29-local-target-visibility-constrains-bind).

## Evaluation order and limits

Endpoints resolve in **one** phase, after service selection and before the module
transformations that inject `clusterConfig` into node modules. Addresses are already resolved
at that point.

- Endpoints may read declared service options, resolved roles and selectors, addresses, and
  the initial node configuration.
- `hostname` endpoints resolve from the literal name and do not read addresses. Their serving
  nodes are the nodes selected for the service; `openFirewall` uses that association.
- Endpoints may not depend on the final node configuration, because the modules that produce
  it consume the endpoints. This is why the endpoint is authoritative for its port: the
  service configures its listener from the endpoint, not the other way around. See
  [D9](Decisions.md#d9-endpoints-are-authoritative-and-resolved-before-final-evaluation).
- Every exposed endpoint is resolved before dependencies are bound, so `requires` and `wants`
  cannot create cycles. Mutual dependencies between services are fine.
- A service cannot use an endpoint it registers in the same evaluation. That is the same
  stage restriction [selectors](Concepts.md#filters) already have.

Runtime caveats:

- An endpoint without a resolvable target is an evaluation error.
- A managed name without a [name provider](NameProviders.md) is inert and produces a warning.
- A `hostname` endpoint is not a managed name and does not produce that warning.
- Reachability, health, and failover are runtime properties that configuration cannot assert.

## Worked example: a service and its dependency

```nix
# postgresql implementation
config.extensions.clusterServices.postgresql.endpoints = {
  exposes.db = {
    required = true;
    type = "ip";
    address = { node = "primary"; };
    protocol = "tcp";
    defaultPort = 5432;
    cardinality = "one";
    intents.visibility = "cluster";
    # name defaults to db.postgresql.<cluster>.<suffix>
  };
};

# vault implementation
config.extensions.clusterServices.vault.endpoints = {
  exposes.api = { /* ... */ };
  requires.database = { service = "postgresql"; endpoint = "db"; };
};

# vault NixOS module
let
  db = config.clusterConfig.clusters.this.services.vault.endpoints.requires.database;
  target = builtins.head db.targets;
  host = if target.name != null then target.name else target.address.ipv4.address;
in
{
  services.vault.settings.storage.postgresql.connection_url =
    "postgresql://vault@${host}:${toString target.port}/vault";
}
```

The module reads a dependency instead of selecting an address itself. It prefers the exposed
name when one exists and falls back to the address. A `hostname` target uses
`target.hostname` instead. Swapping the backend is a cluster-level binding change, and the
service module does not change.

## See also

- [Node Addresses](NodeAddresses.md) — the addresses endpoints consume.
- [Address Providers](AddressProviders.md) — how those addresses are produced.
- [Name Providers](NameProviders.md) — how exposed names are realized.
- [Cluster Services](ClusterServices.md) — selectors, roles, and service modules.
- [Decisions](Decisions.md) — D5, D8, D9, D11, D19–D24, D27–D30.
