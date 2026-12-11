# Cluster Networks (deferred)

> **Status:** deferred appendix. Nothing in this document is implemented or scheduled. It
> records a direction so the address, endpoint, and name models do not have to be reworked
> when cluster networks land.

A **cluster network** describes a network shared by several nodes: an overlay, a VLAN, a VPN,
or a routed segment.

It is deliberately distinct from [node addresses](NodeAddresses.md):

- Node addresses describe what a node has, regardless of which network it belongs to.
- Cluster networks describe an environment that may later generate node address entries or
  constrain which addresses are valid.
- A cluster network must not implicitly promise a load balancer, a virtual network, DNS, or
  routing. Those remain explicit mechanisms.

The intended direction is additive. A cluster network may contribute node address
declarations, and an address may reference a cluster network the same way `primary` is a
convention. Nothing in `machines.<n>.network`, `clusters.<c>.network.addresses`, endpoints, or
names depends on this landing.

The term “cluster network” must not be confused with the `network` attribute sets described
in [Node Addresses](NodeAddresses.md), which are the declaration and resolved views of
addresses, endpoints, and names.

## The minimal implementation used by routes

[Routes](Routes.md) need to name a set of prefixes without repeating CIDRs in every route, so a
deliberately minimal form of this concept is implemented with them
([D47](Decisions.md#d47-a-cluster-name-is-not-a-route-destination-a-cluster-network-is)):

```nix
clusters.lab.network.networks.storage = {
  cidrs = [ "10.50.0.0/16" "10.51.0.0/16" ];
  tags = [ "storage" "routed" ];
};
```

A route then references it as `destination = { network = "storage"; };` or
`destination = { network = { tags = [ "routed" ]; }; };`.

That minimal form is a **name, a list of prefixes, and tags**. It is not the concept described
above:

- it does not create a network, an overlay, a VLAN, or a VPN;
- it does not generate or validate node addresses;
- it does not imply DNS, a load balancer, or a routing protocol;
- it does not constrain which addresses are valid.

It therefore does not pre-empt any of the open questions below, and it is not a reason to
implement the rest of this document. The CIDR destination form stays valid, so a cluster network
is never required.

A bare cluster name is still not a route destination: a cluster name does not determine a prefix,
one cluster can be reachable over several prefixes, and the same cluster can be reached over
different prefixes from different nodes.

## Open questions

The minimal implementation above answers none of these on purpose.

1. How a full cluster network is declared and scoped: per cluster, per domain, or shared between
   clusters. The minimal form is per cluster, which is a starting point, not an answer.
2. Whether it contributes addresses, names, or both.
3. How it interacts with `nodeAddress` and `keepalived` when both provide cluster-level
   addresses.
4. Whether an address can belong to more than one cluster network.

## See also

- [Node Addresses](NodeAddresses.md)
- [Service Endpoints](ServiceEndpoints.md)
- [Name Providers](NameProviders.md)
- [Routes](Routes.md) — the named-prefix destination.
- [Decisions](Decisions.md) — D47.
