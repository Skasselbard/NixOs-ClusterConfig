# Routes

> **Status:** design draft. `network.routes` and `clusters.<c>.network.networks` are specified
> here and implemented in Phase 7 of the [migration plan](NetworkModelMigrationPlan.md). Until
> that phase lands, no route, gateway, or cluster-network option exists.

A **route** is an entry in a node's forwarding table: a destination prefix, a next hop, and
attributes that influence selection. A **gateway** is not a separate concept. It is the next
hop of a default route, `0.0.0.0/0` or `::/0`.

Routes exist because addresses answer "which IP does this node have?" and
[endpoints](ServiceEndpoints.md) answer "where is this service?", but neither answers "how does
this node reach a network it is not attached to?".

| Concept | Question | Document |
| --- | --- | --- |
| [address](NodeAddresses.md) | which IP exists on this node or cluster? | Node Addresses |
| [endpoint](ServiceEndpoints.md) | what does a service offer, and where? | Service Endpoints |
| [name](NameProviders.md) | what is this thing called, and who resolves it? | Name Providers |
| route | how does this node reach that prefix? | this document |

## Lifecycle

| Layer | Who | Location | Purpose |
| --- | --- | --- | --- |
| declare a node route | cluster user | `machines.<n>.network.routes.<name>` or `vms.<n>.network.routes.<name>` | add a route to one node |
| declare a cluster route | cluster user | `clusters.<c>.network.routes.<name>` | add a route to every node that can realize it |
| declare a cluster network | cluster user | `clusters.<c>.network.networks.<name>` | name a set of prefixes |
| resolve | framework | after address resolution | resolve `via`, expand `destination`, derive `onlink`, validate |
| realize | framework | one systemd oneshot | configure the forwarding table |

## Why routes are not an address provider

A route has no name in the address namespace, no address type, no visibility, and no
uniqueness rule. It is a property of the node's forwarding table, not of one address. Modeling
it as a provider would:

- duplicate the concept into every provider, because a route is not tied to how an address was
  produced;
- let `known` or `keepalived` imply forwarding, which they must not — `known` records an
  address and configures nothing, and a VIP does not create a route;
- give routes a `type` and a resolved payload they do not have.

[Address providers](AddressProviders.md) remain the only provider concept
([D15](Decisions.md#d15-address-providers-are-the-only-provider-concept)). Routes are not a
provider and add **no** fields to the provider contract; see
[D45](Decisions.md#d45-routes-add-no-field-to-the-address-provider-contract).

## Why not plain NixOS configuration

The obvious alternative is to let users write `networking.defaultGateway` or
`networking.interfaces.<dev>.ipv4.routes` directly. That works for a hand-written machine but
not for this model:

- `networking.defaultGateway` requires `.interface` on systemd-networkd and generates a separate
  `40-<iface>` unit matched by kernel name. The [`match`](AddressProviders.md#match) provider
  deliberately does not know the kernel name, so a matched device cannot be targeted.
- `networking.interfaces.<dev>.ipv{4,6}.routes` needs a kernel device name, so it cannot express
  a device-independent route. It also breaks `metric` on networkd in the current nixpkgs
  (`Metric = "100"` is emitted as a string and rejected by the option type).
- **A `40-<dev>` unit can silently disable a provider.** systemd-networkd applies the first
  matching `.network` file in alphanumeric order. A `match` provider writing `lan` and a route
  writing `40-eth0` for the same device produce two files, and `40-eth0` sorts first — so the
  provider's addresses are never applied. A route must never be able to disable addressing.
- A route whose next hop is a named address has to be re-derived whenever that address moves.

The framework therefore owns the declaration and realizes it in a **systemd oneshot**, which
touches neither `networking.interfaces` nor `systemd.network.networks`.

## On-link and off-link

A **link** is the segment a device is attached to. A node reaches a next hop in one of two ways:

- **on-link** — the next hop falls inside a prefix one of the node's own addresses is on. The
  node can address it directly on that segment.
- **off-link** — the next hop is in no prefix the node is attached to. The node cannot tell which
  segment to use.

The kernel decides this itself and is the only thing that needs to:

| Situation | `ip route` |
| --- | --- |
| on-link, device omitted | accepted; the kernel resolves and stores the device |
| off-link, device omitted | **rejected** — "Nexthop has invalid gateway" |
| off-link, device stated | **still rejected** |
| off-link, device stated plus `onlink` | accepted |

Off-link therefore needs both a device and `onlink`. The framework derives `onlink`; see
[the device form](#the-device-belongs-to-the-next-hop).

The kernel resolves the device **at insertion time**. It does not re-resolve later, so a route
disappears if the on-link address that justified it is removed. That is kernel behaviour the
framework does not paper over.

## Declaring routes

```nix
machines.node1.network.routes = {
  # default route to an external router; on-link, so no device is stated
  default = {
    destination = "0.0.0.0/0";
    via = "192.168.122.1";
  };

  # a second uplink as a backup, by preference
  default-backup = {
    destination = "0.0.0.0/0";
    via = "192.168.122.2";
    metric = 200;
  };

  # next hop is a named address; the kernel picks the device
  lab = {
    destination = "10.99.0.0/16";
    via = { address = "gateway"; };
  };

  # off-link next hop: the device must be stated, onlink follows
  vps-uplink = {
    destination = "0.0.0.0/0";
    via = { address = "203.0.113.9"; device = "eth1"; };
  };

  # a prefix that is directly on a wire, with no router involved
  local-bridge = {
    destination = "10.60.0.0/16";
    via = { device = "br0"; };
  };

  # load sharing across two next hops in one route
  storage = {
    destination = { network = "storage"; };
    nexthops = [
      "192.168.122.1"
      { address = "gw2"; }
    ];
  };
};
```

| Field | Required | Meaning |
| --- | --- | --- |
| `destination` | yes | a CIDR, or `{ network = <name>; }`. `0.0.0.0/0` and `::/0` are default routes |
| `via` | one of | one next hop, in any form below |
| `nexthops` | one of | several next hops realised as one multipath route |
| `metric` | no | route preference; several default routes differ by metric |
| `type` | no | `unicast` (default), `local`, `broadcast`, `multicast` |
| `options` | no | free-form `key value` route options, for example `scope`, `src`, `mtu` |

`via` and `nexthops` are mutually exclusive.

`metric` and the `options` keys are passed straight to `ip route`. The framework interprets only
`destination`, `via`/`nexthops`, and `onlink`.

Route names are unique within their scope. A node route and a cluster route may share a name;
they are independent, like address names.

## The device belongs to the next hop

The device is a property of the **next hop**, not a sibling of it, because it says how to reach
that hop. There is no top-level `dev` field.

| Form | Meaning |
| --- | --- |
| `via = "<literal ip>";` | literal next hop; the kernel resolves the device |
| `via = { address = <name>; };` | named next hop; the kernel resolves the device |
| `via = { tags = [ ... ]; };` | tag next hop; the kernel resolves the device |
| `via = <one of the above> // { device = <name>; };` | the link that must carry the next hop |
| `via = { device = <name>; };` | no next hop; a link-scope route |

`device` is a **plain device name only**. There is no device tag selector: the framework has no
device registry, and adding one to the address-provider contract would re-introduce the
address/device coupling this design removes. Address tags select *addresses*; a device is named.

Device names cannot be inferred, so the user must know them. The framework does **not** validate
the name against the declared providers — `match` has no kernel name, plain NixOS configuration
can own a device, and a route may legitimately target a device no provider declares. A wrong name
fails loudly at activation through the kernel, which is the right place to catch it.

Nesting the device under `via` means it can never contradict the next hop, and the off-link
pairing cannot be half-satisfied.

## onlink is derived, never declared

The kernel requires `onlink` exactly when a device is stated and the next hop is outside that
device's prefixes, and rejects `onlink` without a device. The framework therefore emits `onlink`
when, and only when, it states a device whose prefixes do not contain the next hop. There is no
`onlink` field.

Two reasons `onlink` must be derived rather than exposed:

- `onlink` is the only nexthop attribute that takes no value (`onlink 1` and `onlink true` are
  rejected by `ip route`), so it cannot travel through `options` the way `scope` or `src` can.
- requiring users to state device *and* `onlink` for every off-link gateway duplicates one fact
  in two fields that are only ever set together.

The prefixes come from the resolved address view, or from `config.networking.interfaces` when the
device is declared by plain NixOS configuration. Reading the latter is safe because the route
module writes a systemd unit rather than `networking.interfaces`; a module that both read and
wrote that option would recurse.

## Selector forms of via

`{ address }` and `{ tags }` follow the same rules as an endpoint
[`bind` selector](ServiceEndpoints.md#address-and-bind-selectors): they resolve against the
node's resolved `network.addresses.ip`, tags are a conjunction, and the selector must match
exactly one address. There is no fallback and no first-match.

The name in `{ address = "<name>"; }` is an **address entry name** under
`network.addresses.ip.<name>`, not a DNS name under `network.names`. The two namespaces are
separate.

A tag selector that matches several addresses is an **error** that lists the candidates. It is
not expanded into several routes: two routes for the same destination with the same metric are
refused by the kernel (`File exists`), and silently adding metrics instead would change
selection behaviour the user did not ask for. Disambiguate with `device`, or use `nexthops`.

## Load sharing and several uplinks

| Want | Express as |
| --- | --- |
| one gateway | `via` |
| primary plus backup | two routes, same `destination`, different `metric` |
| load sharing | one route with `nexthops` |

`nexthops` realizes a single multipath route. Its entries are **`via` forms directly**, not
wrapped in a `via` key:

```nix
storage = {
  destination = { network = "storage"; };
  nexthops = [
    "192.168.122.1"                               # literal
    { address = "gw2"; }                          # named
    { tags = [ "storage-gw" ]; device = "eth2"; } # tagged, with a device constraint
  ];
};
```

Each entry accepts exactly the forms `via` accepts, plus an optional `weight` and `metric`. A
multipath default route is valid. A multipath route is applied atomically: if one member cannot
be reached, none of that route's next hops is installed.

Reverse-path filtering (`networking.firewall.checkReversePath`) can drop replies that return over
a different uplink than they left by. Multipath routing therefore usually needs the firewall
setting adjusted as well; routes do not change firewall behaviour.

## Cluster routes

A cluster route is inherited by every node that can realize it. "Can realize" means the `via`
selector resolves on that node. A node without a matching address does not get the route and
does not fail; that is the intended loose coupling.

Three things are node-scope only, because they are node-local facts that cannot be guaranteed on
every node that would inherit the route:

| Node-scope only | Why |
| --- | --- |
| a literal `via` | it cannot filter nodes, so it would silently apply everywhere |
| a link-scope route (`via` with only a `device`) | it has no next hop to select nodes by |
| `via.device` | a kernel device name is node-local |

A cluster route must therefore have a **node-independent** next hop: a selector, without
`device`. A node that needs a device states the route at node scope instead. Applying a device
name cluster-wide would be a promise the model cannot keep, because the same address may live on
`eth0` on one node and `ens3` on another.

```nix
clusters.lab.network.routes.storage = {
  destination = { network = "storage"; };
  via = { tags = [ "storage-gw" ]; };
};
```

Only the nodes that declare an address tagged `storage-gw` receive this route.

## Destinations and cluster networks

`destination` is either a CIDR or a named cluster network:

```nix
destination = "10.50.0.0/16";
destination = { network = "storage"; };
destination = { network = { tags = [ "routed" ]; }; };
```

A cluster network is a named set of prefixes with tags, and nothing more:

```nix
clusters.lab.network.networks.storage = {
  cidrs = [ "10.50.0.0/16" "10.51.0.0/16" ];
  tags = [ "storage" "routed" ];
};
```

A network destination expands to one route per CIDR. `0.0.0.0/0` needs no declaration.

This is a deliberately minimal implementation. It names prefixes; it does not create a network,
generate addresses, promise DNS, or run a routing protocol. That keeps it compatible with
[Cluster Networks](ClusterNetworks.md), which remains deferred and keeps its open questions.

A bare **cluster name is not a destination**. A cluster name does not determine a prefix, one
cluster can be reachable over several prefixes, and the same cluster can be reached over
different prefixes from different nodes. A cluster name would therefore be ambiguous exactly
where the user needs precision.

## Cross-cluster next hops

`via` accepts an optional `cluster`:

```nix
via = { cluster = "other"; address = "gw"; };
via = { cluster = "other"; tags = [ "edge" ]; };
```

`cluster` defaults to the node's own cluster. Cross-cluster resolution works because a node can
read another cluster's resolved address view, and because two clusters reading each other does
not recurse.

## Realization

Routes are realized by one framework-owned systemd oneshot:

- `Type = oneshot`, `RemainAfterExit = true`, `path = [ iproute2 ]`;
- ordered before `network.target` and after `network-pre.target`, the same ordering
  `networking.localCommands` uses;
- the script runs `ip route replace …` for every realized route and the inverse on stop, so it is
  idempotent and re-runnable.

This is deliberately **not** `networking.interfaces` or `systemd.network.networks`: a route must
never be able to shadow a provider's `.network` unit, and it must not need a kernel device name
to be expressible.

### A faulty route must not take the default route with it

A single failing route must never cost a node its working connectivity. The unit is therefore
built in four steps.

1. **Wait for readiness.** All next hops must answer `ip route get` within a bounded window. This
   separates "the addresses are not up yet" from "the configuration is wrong", which are
   verifiable as distinct: before an on-link address exists, `ip route get <next-hop>` reports
   `Network is unreachable`; once it exists, it succeeds. A next hop that stays unreachable is
   reported as *unreachable*, not as a configuration error, so the message points at the right
   cause.
2. **Pre-flush, scoped.** Delete only framework-owned routes, scoped by `(proto, table)`.
3. **Apply each route independently.** Failures are collected; the script never exits early. A
   bad route cannot prevent a later good one, and in particular cannot prevent the default route.
4. **Report, then exit non-zero if anything failed.** Every healthy route is already installed and
   `systemctl --failed` reports the unit. The operator sees which routes failed and why.

Without step 3 a naive `set -e` script would abort at the first failure, and without step 2 first
the teardown could remove a working default route before the replacement was known to be valid.
Both were verified against `ip route` in an unprivileged network namespace.

A multipath route is atomic on its own: if one member of `nexthops` cannot be reached, none of
that route's next hops is installed, and the previously installed route for that destination is
left untouched.

### Ownership: the framework manages exactly its own routes

Framework routes carry a dedicated `proto` value as an ownership marker. It is an implementation
detail and is not user-configurable.

- The pre-flush deletes only routes with that `proto`, scoped to `(proto, table)`. A route added
  by an operator, by `keepalived`, by a routing daemon, or by another tool has a different `proto`
  and survives — verified.
- Every query and flush is scoped by `(proto, table)`. An unscoped `ip route show proto` filter is
  unreliable, so it is never used.
- A **renamed or removed declaration is cleaned up**. `ip route replace` alone does not do this:
  changing a declaration's name leaves the old destination in the table forever, because replace
  matches on destination and metric, not on the declaration name. The scoped pre-flush is what
  makes removal work.
- Teardown ignores the "route does not exist" exit code, so stopping the unit is idempotent.

The result is precise ownership: the framework can create, update, replace, and delete exactly the
routes it declared, and nothing else.

**On systemd-networkd** the framework sets
`systemd.network.config.networkConfig.ManageForeignRoutes = false`. networkd otherwise removes
routes it did not configure, which would flush these routes on the next reload or restart. This
is a global networkd setting and a side effect worth knowing about.

## Backends

| Realization | Scripted | systemd-networkd |
| --- | --- | --- |
| the `clusterconfig-routes` oneshot | yes | yes |
| `metric`, `options` | yes | yes |
| `onlink` | yes | yes |
| requires `ManageForeignRoutes = false` | no | yes |
| `table` / `ip rule` | out of scope | out of scope |

Because the realization is `ip route` rather than a nixpkgs option, `metric` works on networkd
here, unlike `networking.interfaces.<dev>.ipv4.routes`.

## Validation

- `destination` is a CIDR or `{ network = <name|{tags}>; }`; every expanded CIDR must parse.
- `via` is exactly one form; `via` and `nexthops` are mutually exclusive.
- A selector must match exactly one address on the node; several matches is an error listing the
  candidates.
- A cluster route must have a next hop and must not state `via.device`.
- A `device` is a plain name and is not validated against the declared providers.
- A problem that leaves a node unable to realize a cluster route is inert at cluster scope, not
  an error.
- Route names are unique per scope; node and cluster names are independent.
- A `{ network = ... }` destination must name an existing cluster network, and a network without
  `cidrs` is an error.
- `routes` and `networks` are framework-owned paths under `network` and are rejected as provider
  names.

## Installation ISO

Routes are realized by a unit, not by `networking.interfaces`, so they no longer reach the
installation ISO automatically. The route unit is added to the ISO explicitly in
`src/deployment.nix`.

The `# TODO: nameservers and gateway!` in that file becomes: nameservers are still missing; the
gateway is covered by routes. **NAT and DNS resolvers remain out of scope** for this phase, so a
default route alone does not make internet access work.

## What routes do not do

- A route does not create an address, a name, a cluster network, or an endpoint.
- A route does not open a firewall, and it does not translate addresses. **A default route alone
  does not provide internet access**; that also needs NAT and reachable resolvers.
- A route does not prove that the next hop exists or is reachable.
- A route does not re-resolve the device. The kernel fixes it when the route is inserted, so a
  route disappears if the on-link address that justified it is removed.
- A device-only route does not reach a router. It declares the prefix directly attached to that
  device (see [D50](Decisions.md#d50-a-link-scope-route-is-local-reachability-not-a-gateway)).
- An [intent](NodeAddresses.md) does not create a route.

## See also

- [Node Addresses](NodeAddresses.md) — the addresses a `via` selector resolves against.
- [Address Providers](AddressProviders.md) — the provider contract, which routes do not extend.
- [Service Endpoints](ServiceEndpoints.md) — the selector rules `via` follows.
- [Cluster Networks](ClusterNetworks.md) — deferred; the named-prefix destination.
- [Decisions](Decisions.md) — D15, D39–D55.
