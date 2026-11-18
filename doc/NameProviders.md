# Name Providers

> **Status:** design draft. Names and name providers are part of the target model, but not
> implemented yet. Broader cluster networks are deferred; see
> [Cluster Networks](ClusterNetworks.md).

Addresses answer “which IP does this node have”. Names answer “what is this thing called, and
who makes that name resolvable”. They are separate concerns: a name may exist for a node whose
address is only known at runtime, and a name may be published by a system NixOs ClusterConfig does not
manage.

Names matter for three reasons:

- clients and TLS certificates prefer stable hostnames over IPs;
- DHCP and SLAAC nodes have no evaluable address, so a name is the only usable handle;
- a cluster may publish names through hosts files, an internal DNS zone, or a DNS server fed by
  DHCP/DDNS.

This document is for cluster users who customize or disable exposed names, and for authors of
name providers. Service implementers only need to know that a resolved `ip` target carries an
optional `name`, while a `hostname` target carries only `hostname`; see
[Service Endpoints](ServiceEndpoints.md#resolved-targets).

## Lifecycle

| Layer | Who | Location | Purpose |
| --- | --- | --- | --- |
| derive a name | service maintainer | endpoint `name` option | give an endpoint a stable default hostname |
| customize or disable | cluster user | `clusters.<c>.services.<svc>.endpoints.exposes.<name>.name` | change the prefix or opt out |
| aggregate | framework | `clusterConfig.clusters.<c>.network.names` | one cluster-wide name → address view |
| realize | name provider | hosts, DNS modules | make the name resolvable |
| resolve | runtime | clients, resolvers | the actual lookup |

`hostname` endpoints are outside this lifecycle; see
[Name-backed endpoints](#name-backed-endpoints).

## Exposed names

Names are derived from `ip` endpoints, not declared separately. The default is:

```text
<prefix>.<service>.<cluster>.<suffix>
```

`prefix` defaults to the endpoint name, so `kubernetes` with endpoint `api` in cluster `lab`
and suffix `example.com` produces `api.kubernetes.lab.example.com`.

The service maintainer sets the default; the cluster user can override it:

```nix
name = {
  enable = true;     # false: no name at all
  prefix = "api";    # null: minimal name, the service FQDN
};
```

- `prefix = null` gives `<service>.<cluster>.<suffix>`.
- `enable = false` removes the name from the resolved target; nothing is realized.
- The derived value must be a valid DNS name. Invalid labels or overlong names are evaluation
  errors that ask for an explicit prefix.

The framework aggregates names cluster-wide:

```nix
network.names."api.kubernetes.lab.example.com" = {
  addresses = [ … ];
  endpoints = [ "kubernetes.api" ];
  visibility = "cluster";
};
```

Two endpoints of one service may share a name, for example two ports under the service FQDN.
Their addresses are aggregated. A warning is appropriate when endpoints sharing a name
resolve to disjoint address sets, because that is usually a prefix mistake.

## Name providers

A name provider consumes `network.names` and makes names resolvable. It may contribute node
configuration (hosts), deployment artifacts (zone files), or both.

| Provider | What it does | Typical contribution |
| --- | --- | --- |
| hosts | writes `/etc/hosts` entries on selected nodes | node modules |
| DNS | publishes records in a zone | package or deployment script |

**Which provider realizes a name.** Each provider declares what it can handle, for example by
visibility, tags, or domain suffix. A name is realized by every provider whose filter matches.
A per-name `providers = [ … ]` override is available when a name must go to a specific system,
such as split-horizon DNS.

- Multiple providers may realize the same name; hosts and DNS together are normal.
- A managed name that no provider matches is **inert**: it is reported with a warning once per
  cluster and resolves nowhere.
- The endpoint's `intents.visibility` filters providers; a `cluster` name is not published to
  a public zone.

**Timing.** Names are aggregated after endpoints resolve. A hosts provider contributes node
modules before the final node evaluation, so the entries are part of the system configuration.

## Name-backed endpoints

A `hostname` endpoint is not a managed name. Its `hostname` is literal, it is not added to
`network.names`, and name providers do not realize it or warn about it. The name must resolve
through external DNS, a DHCP/DDNS-fed DNS server, or another system.

The endpoint's serving nodes are the nodes selected for the service. That is the association a
future dynamic name provider would use, but it does not create an address and does not make
the name managed. See [D27](Decisions.md#d27-hostname-endpoints-are-name-backed) and
[D28](Decisions.md#d28-dynamic-name-backed-endpoints-are-deferred).

## External names

An external dependency binding is not a name to realize:

```nix
wants.cache = { name = "cache.example.com"; port = 6379; };
```

It resolves directly for the consumer, is never published, and never warns. The difference is
intentional: a managed name without a provider is a configuration gap; an external name is an
explicit choice. See
[D24](Decisions.md#d24-dependencies-may-bind-external-names-or-addresses).

## Node-level names

A node may eventually need more than its cluster FQDN. That would be a separate node-local
block, not a leaf in the address or endpoint tree, so address, endpoint, and name providers
keep independent shapes.

Until then, node names are exactly `<node>.<cluster>.<suffix>`.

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

## See also

- [Service Endpoints](ServiceEndpoints.md#exposed-names) — where names come from.
- [Service Endpoints](ServiceEndpoints.md#name-backed-endpoints) — literal hostname endpoints.
- [Node Addresses](NodeAddresses.md) — evaluable addresses behind names.
- [Address Providers](AddressProviders.md) — why DHCP is neither an address nor a name provider.
- [Cluster Networks](ClusterNetworks.md) — deferred network concept.
- [Decisions](Decisions.md) — D7, D23, D24, D25, D27, D28, D30.
