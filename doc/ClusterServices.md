# Cluster Services

Cluster services are the core mechanism for distributing NixOS configuration across machines. A service is defined once at the cluster level and automatically applied to every machine that matches its selectors.

## Overview

A cluster service consists of:

- **Selectors** — filters that determine which machines receive the service
- **Roles** — named groups of machines that the service can reference
- **ExtraConfig** — an additional NixOS module merged into the selected machines (no closure, no access to resolved roles/selectors)

## Using a Built-In Service

Built-in services are loaded through cluster config modules. For example, the DNS service:

```nix
clusterConfig = clusterConfigFlake.lib.buildCluster {
  modules = [
    clusterConfigFlake.clusterConfigModules.default
    clusterConfigFlake.clusterConfigModules.simple-dns
  ];

  domain = {
    suffix = "home.lan";
    clusters.lab = {
      services.dns = {
        # Apply the service to all machines in the cluster
        selectors = [ filters.clusterMachines ];
        # The "hosts" role determines which machines are added to /etc/hosts
        roles.hosts = [ filters.clusterMachines ];
      };

      machines = { ... };
    };
  };
};
```

The `simple-dns` module registers a service type called `dns` with a `hosts` role. It is a
name provider: it consumes `network.nameProviders.dns.names.dns` and writes managed endpoint
names, managed node names, and optional `services.dns.records` entries to `/etc/hosts`.
When you configure it in your cluster, you only need to set the `selectors` and `roles` — the
service implementation handles the rest.

## Service Configuration Attributes

### Selectors

A list of [filters](Concepts.md#filters) that resolve to nodes (machines and/or VMs). Every node that matches at least one selector filter will receive the service's NixOS modules (`definition` + `extraConfig`).

```nix
services.myService = {
  selectors = [ filters.clusterMachines ];  # all machines
  # or
  selectors = [ filters.clusterVms ];       # all VMs
  # or
  selectors = [ filters.clusterNodes ];     # all machines AND VMs
  # or
  selectors = [ (filters.machineName "node1") (filters.vmName "guest1") ];  # specific nodes
  # or
  selectors = [ (filters.tagsAny "prod") ];                     # at least one of the tags
  selectors = [ (filters.tagsAny [ "prod" "gpu" ]) ];
  selectors = [ (filters.tagsAll [ "prod" "gpu" ]) ];           # every tag
  selectors = [ (filters.labelsAll { tier = "edge"; }) ];        # every label pair
  selectors = [ (filters.labelsAny { tier = "edge"; zone = "eu-west-1a"; }) ];  # at least one pair
  selectors = [ (filters.hasLabel "tier") ];                     # label key exists, any value
  # or select by a node option that the cluster definition declares
  selectors = [ (filters.nodeOption [ "system" ] "aarch64-linux") ];
  # or select by an option of the node's evaluated NixOS configuration
  selectors = [ (filters.machineOption [ "networking" "hostName" ] "node1") ];
};
```

A list of filters is a union: a node is selected when at least one filter matches, and nodes matched by several filters are only selected once. Use `tagsAll` or `labelsAll` for a conjunction. Tag and label based selection is described in [Node Tags and Labels](Concepts.md#node-tags-and-labels), the difference between `nodeOption` and `machineOption` under [Declared and Evaluated Values](Concepts.md#declared-and-evaluated-values).

`nodeOption` reads what the cluster definition declares, so it is available in every stage. `machineOption` reads the node's evaluated NixOS configuration; it only sees the configuration of the first evaluation — options that service modules add are not part of it — and it forces the scaffolding of every node's evaluation, so prefer `nodeOption` when the value is declared in the cluster config.

### Roles

A set of named filter lists. Roles let the service differentiate between groups of nodes — for example, a primary node vs. replicas.

```nix
services.myService = {
  selectors = [ filters.clusterNodes ];
  roles = {
    primary = [ (filters.machineName "node1") ];
    replicas = [ filters.clusterVms ];     # VMs as replicas
  };
};
```

A service definition can alter the generated config for each machine based on its role, e.g. the configuration for the `primary` machine can be different from the `replicas` machines.

Service endpoints can also use roles to restrict which selected nodes serve the endpoint:

```nix
# service definition
exposes.ip.api = {
  required = true;
  servingRoles = [ "primary" ];
};
```

The service maintainer chooses `servingRoles`; cluster users populate the role filters above.
Every node in a serving role must be selected by the service's `selectors`; otherwise endpoint
resolution is an error. Nodes outside the service selectors cannot serve an endpoint. Endpoints
without `servingRoles` serve every selected node. See
[Service Endpoints](ServiceEndpoints.md#serving-nodes-and-role-affinity).

### ExtraConfig

An additional NixOS module that is merged into every selected machine. Useful for simple configuration and customization:

```nix
services.myService = {
  selectors = [ filters.clusterMachines ];
  extraConfig = {
    environment.systemPackages = [ pkgs.htop ];
  };
};
```

## How Services Are Evaluated

During the ClusterConfig evaluation pipeline, services go through these steps:

1. **Filter resolution** — The selector filters are evaluated to determine which nodes are targeted. Nodes (machines and/or VMs) matching any selector receive the service.
   Nodes that are not selected are not altered by this service.

2. **Role resolution** — Each role's filters are resolved to node names. The resolved nodes (with their names, IPs, FQDNs, etc.) become available to the node configuration.

3. **Module injection** — For each selected node, the service's `definition` and `extraConfig` are added to the node's NixOS modules. When the node's NixOS configuration is rebuilt, these modules are included.

4. **clusterConfig access** — Inside the service's NixOS module, the node can access `config.clusterConfig` to read resolved service information, including which nodes have which roles.

Steps 1 and 2 run after the nodes were evaluated for the first time, so selectors may match on evaluated machine options (`filters.machineOption`). They see the *initial* configuration, which does not include what service modules add, so a service can never select nodes based on its own effects. See the [evaluation pipeline](Concepts.md#step-4-selector-validation-and-service-selection).

## Writing a Custom Service Module

A custom cluster service is defined as a cluster config module. It registers a new service type under `config.extensions.clusterServices`.

### Example: A Simple Monitoring Service

```nix
# myMonitoringService.nix
{ lib, ... }:
let
  mkOption = lib.mkOption;
  str = lib.types.str;
  port = lib.types.port;
in
{
  config.extensions.clusterServices.monitoring = {

    # The NixOS module applied to selected machines
    defaultModule = { config, ... }:
      let
        cfg = config.clusterConfig.clusters.this.services.monitoring;
        servers = cfg.roles.server;
      in {
        services.prometheus.exporters.node = {
          enable = true;
          listenAddress = "0.0.0.0";
          bind.port = cfg.metricsPort;
        };
        # Point to the first monitoring server
        services.myAgent.serverAddress =
          (builtins.head servers).fqdn;
      };

    # Declare the roles this service supports
    roles = [ "server" ];

    # Custom options for the service (available at the cluster config level)
    options.metricsPort = mkOption {
      type = port;
      default = 9090;
    };
  };
}
```

Use it in your cluster:

```nix
modules = [ ./myMonitoringService.nix ];

domain.clusters.lab.services.monitoring = {
  selectors = [ filters.clusterMachines ];
  roles.server = [ (filters.hostname "monitor") ];
  metricsPort = 9100;
};
```

### Service Module Structure

A cluster service module sets these attributes under `config.extensions.clusterServices.<serviceName>`:

| Attribute | Type | Description |
| --- | --- | --- |
| `defaultModule` | NixOS module | The NixOS module applied to selected machines |
| `roles` | `listOf str` | List of role names the service supports |
| `options` | `attrsOf anything` | Additional options available in the cluster config |
| `packages` | `attrsOf packageType` | Package declarations (`description`, `action`, `destructive`, `package` closure) added to flake packages |
| `late.config` | `attrsOf scriptType` | Config values set after final machine evaluation |

### Accessing Cluster Info in Service Modules

Inside a service's NixOS module (the `defaultModule`), you have access to `config.clusterConfig`:

```nix
{ config, ... }:
let
  # The current cluster
  cluster = config.clusterConfig.clusters.this;

  # The current node (works for machines AND VMs)
  thisNode = cluster.nodes.this;

  # Machine-specific (only in machine context)
  # thisMachine = cluster.machines.this;

  # VM-specific (only in VM context)
  # thisVm = cluster.vms.this;

  # The current service's config
  serviceConfig = cluster.services.myService;

  # Nodes in the "primary" role — could be machines, VMs, or both
  primaries = serviceConfig.roles.primary;

  # Each node in a role has: .name, .fqdn, .ips, .config, ...
  primaryIp = (builtins.head primaries).ips;
in
{
  # ... NixOS configuration using cluster information
}
```

Note the use of `cluster.nodes.this` instead of `cluster.machines.this` when you want your service to work for both machines and VMs. If your service only applies to machines, use `machines.this` instead.

## Patterns for Writing Services

### Determine Roles

Think about the distinct groups of machines your service needs:
- Does one machine act as a server and others as clients? → `server` and `client` roles
- Is there a leader and followers? → `leader` and `follower` roles
- Does every machine have the same role? → A single role or just use selectors

### Validate Roles

If a role is required (e.g., there must be exactly one primary), add assertions:

```nix
defaultModule = { config, lib, ... }:
  let
    cfg = config.clusterConfig.clusters.this.services.myService;
  in {
    assertions = [{
      assertion = builtins.length cfg.roles.primary == 1;
      message = "myService requires exactly one machine in the 'primary' role";
    }];
    # ...
  };
```

### Generate Host-Dependent Config

When the service needs information that varies per machine (like network interface names), use the `config.clusterConfig.clusters.this.machines.this` attribute to access the current machine's configuration.

## Built-In Services

| Service | Module | Roles | Description |
| --- | --- | --- | --- |
| `dns` | `simple-dns` | `hosts` | Publishes managed endpoint and node names through `/etc/hosts`; optional static records |
| `secrets` | `secret-service` | — | Deploys encrypted secrets to machines, decrypted at runtime by a systemd service |
| `kubernetes` | `kubernetes` | (various) | Kubernetes control plane as systemd units (experimental) |
| `vault` | `vault` | (various) | HashiCorp Vault cluster setup and initialization (experimental) |