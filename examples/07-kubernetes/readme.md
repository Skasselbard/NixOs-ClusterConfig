# Kubernetes Example

> **Deferred.** This example is not part of the current example curriculum. It
> uses an older configuration and has not been re-tested with the current
> version of ClusterConfig. It is kept in the tree because the Kubernetes
> migration is a later phase of the
> [network model migration plan](../../doc/NetworkModelMigrationPlan.md).

## Status

The Kubernetes cluster service is experimental. This example predates the
address, endpoint, and route model, so it still uses the legacy wiring that the
other examples have moved away from.

It is **not** re-tested as part of the example validation, and its
`nixosConfigurations` are not forced. Do not treat it as a working reference.

## What it will teach

Once the Kubernetes migration phase lands, this example will show:

- the Kubernetes control plane as cluster services
- how the control plane's endpoints are declared and named
- how the certificate gate applies before Kubernetes is enabled

## Prerequisites

The same as the other examples: three VMs on the libvirt default NAT network,
host NAT, and the test SSH key in your agent. See
[Example 01](../01-simpleCluster/readme.md).

## What's Next

- [Example 08](../08-vms/) — virtual machines
- [Example 06](../06-addressesAndRoutes/) — the previous active example

## Further Reading

- [Network model migration plan](../../doc/NetworkModelMigrationPlan.md)
- [Cluster services](../../doc/ClusterServices.md)
