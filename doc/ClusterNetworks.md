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

## Open questions

1. How a cluster network is declared and scoped: per cluster, per domain, or shared between
   clusters.
2. Whether it contributes addresses, names, or both.
3. How it interacts with `nodeAddress` and `keepalived` when both provide cluster-level
   addresses.
4. Whether an address can belong to more than one cluster network.

## See also

- [Node Addresses](NodeAddresses.md)
- [Service Endpoints](ServiceEndpoints.md)
- [Name Providers](NameProviders.md)
- [Decisions](Decisions.md)
