# NixOs-ClusterConfig

A flake-based framework for declaratively configuring and deploying clusters of NixOS machines.

NixOs-ClusterConfig lets you define the configuration for **multiple NixOS machines** in a single place — a cluster configuration — instead of managing each machine individually.
It extends the familiar NixOS module system to the cluster level: options declared at the cluster scope can influence all machines in the cluster, and services can be defined once and distributed to the machines that need them.

The cluster configuration is evaluated through a multi-stage pipeline and produces:
- A **NixOS system configuration** for each machine
- **Flake packages** with scripts for building, deploying, connecting, and managing the machines

Every generated flake exposes the `clusterConfig` browser/runner as its default
app. Run `nix run .# -- list` (or `nix run .#clcli -- list`) to explore packages
with Tab completion and descriptions. See [Package Tooling](doc/Tooling.md).

## Key Features

- **Cluster-wide machine configuration** — define services, and users once and have them applied to all (or selected) machines
- **Cluster services** — NixOS modules that are distributed to machines based on filter expressions, with role-based configuration
- **Virtual Machines** — define VMs alongside machines at the cluster level; VMs are injected into host configurations and participate in all cluster features (services, users, scripts)
- **Automated deployment scripts** — generated `nix build` and `nix run` commands for ISO creation, initial setup with [nixos-anywhere](https://github.com/nix-community/nixos-anywhere), and updates with [colmena](https://github.com/zhaofengli/colmena) or `nixos-rebuild`
- **Extensible with modules** — add new cluster-level services, and deployment scripts using the NixOS module system

## Other Modules and Features
- **Kubernetes Integration** — Spin up a highly available Kubernetes cluster based on the ClusterConfig NixOs configurations
- **Home Manager integration** — per-user Home Manager modules can be attached at the cluster level
- **Secret deployment** — encrypted-at-rest secrets that avoid the world-readable Nix store
- **Disk formatting** — [disko](https://github.com/nix-community/disko) integration for declarative partitioning during initial setup

## Scope

NixOs-ClusterConfig is targeted at **home cloud** and small-to-medium infrastructure setups where you manage a handful of physical or virtual NixOS machines.
Larger deployments are still possible but massive scaling is not considered in the design.

## Documentation

| Document | Description |
| --- | --- |
| [Getting Started](doc/GettingStarted.md) | Prerequisites, first cluster setup, and deployment workflow |
| [Concepts](doc/Concepts.md) | Core concepts: domain hierarchy, filters, services, and the evaluation pipeline |
| [Contexts](doc/Contexts.md) | Build, Machine, and Scripting contexts explained |
| [Cluster Services](doc/ClusterServices.md) | How to use and write cluster services |
| [Service Endpoints](doc/ServiceEndpoints.md) | Type-first endpoints, endpoint type extensions, requirements and bindings, names, serving roles, and visibility |
| [Node Addresses](doc/NodeAddresses.md) | Node and cluster addresses: declaration, stage-based resolution, families, and local names |
| [Address Providers](doc/AddressProviders.md) | Built-in address providers and how to write one |
| [Routes](doc/Routes.md) | Route and default-gateway declarations, next-hop selectors, cluster networks, and realization |
| [Name Providers](doc/NameProviders.md) | Typed names, aliases, and services that provide names |
| [Cluster Networks](doc/ClusterNetworks.md) | Deferred: overlays, VLANs, and generated addresses; routes use only the minimal named-prefix form |
| [Virtual Machines](doc/VirtualMachines.md) | Defining and managing VMs with the microvm.nix backend |
| [Extending ClusterConfig](doc/Extensions.md) | How to write cluster modules and extend the configuration |
| [Command Reference](doc/CommandReference.md) | All generated `nix build` and `nix run` commands |
| [Tests](tests/README.md) | Evaluation tests, integration tests, and performance benchmark |
| [Package Tooling](doc/Tooling.md) | The `clusterConfig` browser/runner, completion, and package descriptions |
| [Decisions](doc/Decisions.md) | Design decisions, including features that were deliberately not added |
| [Open Issues](doc/OpenIssues.md) | Deferred features and known limitations |
| [Examples](examples/readme.md) | Walkthrough examples from a minimal cluster to the different built in cluster services |

## Quick Start

### 1. Create a flake

```nix
{
  inputs = {
    nixpkgs.url = "github:NixOS/nixpkgs/nixos-25.05";
    clusterConfigFlake = {
      url = "github:Skasselbard/NixOs-ClusterConfig";
      inputs.nixpkgs.follows = "nixpkgs";
    };
    disko = {
      url = "github:nix-community/disko/v1.12.0";
      inputs.nixpkgs.follows = "nixpkgs";
    };
  };

  outputs = inputs@{ self, nixpkgs, clusterConfigFlake, ... }:
    let
      system = "x86_64-linux";
      filters = clusterConfigFlake.lib.filters;

      clusterConfig = clusterConfigFlake.lib.buildCluster {
        modules = [
          clusterConfigFlake.clusterConfigModules.default
        ];

        domain = {
          suffix = "example.com";
          clusters.mycluster = {

            users.root.systemConfig = {
              extraGroups = [ "wheel" ];
              hashedPassword = "$6$...";  # your hashed password
              openssh.authorizedKeys.keys = [ "ssh-ed25519 AAAA..." ];
            };

            machines.node1 = {
              inherit system;
              nixosModules = [ ./machines/node1.nix ];
              deployment.targetHost = "192.168.1.10";
            };
          };
        };
      };
    in
    clusterConfig;  # The evaluated cluster config IS the flake output
}
```

### 2. Build and deploy

```bash
# Build an ISO for initial boot
nix build .#mycluster.node1.iso

# Boot the machine from the ISO, then deploy the full system
nix run .#mycluster.node1.create

# For subsequent updates
nix run .#mycluster.node1.deploy

# Or deploy all machines with colmena
nix run .#colmena apply
```

See the [Getting Started guide](doc/GettingStarted.md) and [Examples](examples/readme.md) for detailed walkthroughs.

NixOS configurations and Colmena nodes use `<cluster>-<node>` names, e.g. `nixos-rebuild --flake .#mycluster-node1 build`. Unqualified NixOS configuration names are no longer exported. Cluster and node names cannot contain dots. Names must be unique within a cluster across machines and VMs, and qualified names must not collide.

Set `packageSystem = "aarch64-linux";` in the `buildCluster` arguments when deployment tools run on an ARM host. The default is `x86_64-linux`. Each machine's `system` still controls its NixOS and ISO target; building for a different architecture requires a suitable builder or emulation.

## Available Modules

The flake provides these cluster config modules under `clusterConfigFlake.clusterConfigModules`:

| Module | Description |
| --- | --- |
| `default` | Bundle of `home-manager`, `nixos-anywhere`, `colmena`, `vms`, the built-in endpoint types, name types, and address types and providers |
| `addressTypes` | Built-in address types: `ip`; included through the default address-provider bundle |
| `addressProviders` | Built-in address providers: `interface`, `match`, `bridge`, `inference`, `known`, `reference`, `nodeAddress`, `keepalived`; included in `default` |
| `endpointTypes` | Built-in endpoint types: `ip`, `hostname`, `unix`; included in `default` |
| `nameTypes` | Built-in name types: `dns`; included in `default` |
| `home-manager` | Adds `homeManagerModules` option to user definitions |
| `nixos-anywhere` | Adds `create` and `format` deployment scripts per machine |
| `colmena` | Generates a colmena hive definition and adds the `colmena` app to the flake |
| `simple-dns` | Populates `/etc/hosts` with managed endpoint and node names |
| `vms` | First-class virtual machine definitions; VMs are injected into their host's NixOS configuration using [microvm.nix](https://github.com/microvm-nix/microvm.nix) |
| `secret-service` | Encrypted secret deployment with per-user, per-machine secret definitions |
| `certificates` | TLS certificate generation scripts |
| `kubernetes` | Kubernetes control plane as systemd units (experimental) |

## Assumptions

- You are running a **Linux system with Nix installed** (with flakes enabled) for building and deploying
- Machines are reachable via **SSH**
- The flake is the central source of configuration
- The data on installation media is disposable and can be overwritten

## License

See [LICENSE](./LICENSE).
