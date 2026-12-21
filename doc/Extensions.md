# Extending ClusterConfig

ClusterConfig can be extended with modules using the NixOS module system. Cluster modules are **not** the same as machine-level NixOS modules, even though both use the same underlying mechanism (`lib.evalModules`). A cluster module operates at the cluster level and can influence the configuration of multiple machines, add deployment scripts, and define new cluster services.

## How to Use a Module

Add a module to the `modules` list when calling `buildCluster`:

```nix
clusterConfig = clusterConfigFlake.lib.buildCluster {
  modules = [
    clusterConfigFlake.clusterConfigModules.default
    ./my-custom-module.nix           # as a path
    { config = { ... }; }            # as an attribute set
    { pkgs, lib, ... }: { ... }      # as a module closure
  ];

  domain = { ... };
};
```

## Module Arguments

Cluster modules receive the following arguments:

| Argument | Description |
| --- | --- |
| `pkgs` | Nixpkgs package set |
| `lib` | Nixpkgs lib |
| `config` | The evaluated cluster config (not a machine config) |
| `clusterlib` | ClusterConfig helper functions (see below) |
| `filters` | Built-in filter functions |
| `flakeInputs` | All flake inputs passed to the ClusterConfig flake |

## Extension Points

All extensions are configured under `config.extensions`. The extension system provides several targets:

Option namespaces can be extended by multiple modules, but each individual
`lib.mkOption` declaration must have a single owner. Duplicate declarations,
including an option and a namespace at the same path, are rejected. Configure
the option's value separately in the cluster definition.

This restriction is a workaround. The extension trees are merged by a
permissive type so that several modules can contribute to the same namespace.
nixpkgs' `types.anything` would also descend into the `lib.mkOption`
declarations themselves, which forces their deprecated `functor.wrapped`
attribute and prints `evaluation warning: The deprecated functor.wrapped
attribute is accessed`. Instead, extension merging stops at the first
declaration. Declarations are opaque to the module system, so merging two of
them was never meaningful, and this keeps the warning out of evaluations.

### Typed Node Options vs Tags and Labels

Per-node data has two channels:

| | `extensions.nodes.options.<name>` | `tags` / `labels` |
| --- | --- | --- |
| Who defines the key | a module (`lib.mkOption` with type, default, description) | anyone, in the cluster definition |
| Validation | per-option type | one grammar for all values |
| Discoverability | `nix repl`, docs, option descriptions | the tag vocabulary itself |
| Purpose | configuration consumed by a specific option | classification consumed generically (filters, docs, tooling) |
| Merged | per option | tags as a set, labels per key |

A cluster definition cannot invent node attributes on its own: `machines.<name>`
and `vms.<name>` accept only declared options, so a custom per-node option
requires a module. Tags and labels close that gap for data that only needs to
be *classified*, not configured.

Use an extension option when another module needs to read the value with a
fixed name, and tags or labels when the value is a classification that
selectors, documentation or tooling should be able to search without knowing
which module introduced it. Do not mirror an existing option into a tag: query
it with `filters.nodeOption` instead (see [Concepts](Concepts.md#filters)).

### 1. Cluster-Level Extensions (`extensions.cluster`)

Add options, late-evaluated config, and packages at the cluster level.

```nix
{
  config.extensions.cluster = {

    # New options available under domain.clusters.<name>
    options.myOption = lib.mkOption {
      type = lib.types.str;
      default = "hello";
    };

    # Config values set after final machine evaluation
    # Closures receive { clusterConfig } with the evaluated representation
    late.config.myComputedValue = { clusterConfig }:
      builtins.length (lib.attrNames clusterConfig.clusters.this.machines);

    # Packages available as: nix run .#<clusterName>.<packageName>
    packages.myScript = {
      description = "Print the machines in this cluster";
      package = { clusterConfig }:
        pkgs.writeShellScriptBin "my-script" ''
          echo "Cluster has machines: ${toString (lib.attrNames clusterConfig.clusters.this.machines)}"
        '';
    };
  };
}
```

### 2. Node-Level Extensions (`extensions.nodes`)

Add options, NixOS modules, and packages at the per-node level (applies to **both machines and VMs**).

```nix
{
  config.extensions.nodes = {

    # New options available under domain.clusters.<name>.<nodes>.machines.<name> AND domain.clusters.<name>.<nodes>.vms.<name>
    options.myNodeOption = lib.mkOption {
      type = lib.types.str;
      default = "";
    };

    # NixOS modules added to EVERY node's configuration (machines + VMs)
    nixosModules = [
      { environment.systemPackages = [ pkgs.htop ]; }
    ];

    # Config values set after final node evaluation
    late.config.myValue = { clusterConfig }:
      clusterConfig.clusters.this.nodes.this.fqdn;

    # Packages available as: nix run .#<clusterName>.<nodeName>.<packageName>
    packages.myNodeScript = {
      description = "Print information about this node";
      package = { clusterConfig }:
        let
          nodeName = clusterConfig.clusters.this.nodes.this.name;
        in
        pkgs.writeShellScriptBin "info-${nodeName}" ''
          echo "Node: ${nodeName}"
        '';
    };
  };
}
```

For packages, use `extensions.nodes.packages` for both kinds of node, `extensions.machines.packages` for standalone machines, and `extensions.vms.packages` for VMs. Defining the same package in both an applicable specific scope and the node scope is an error. Options and NixOS modules remain under `extensions.nodes`.

#### Package metadata

Describe a package directly in its declaration:

```nix
packages.myNodeScript = {
  description = "Print information about this node";
  longDescription = "Optional longer text for tooling.";
  action = "run";          # run or build
  destructive = false;
  package = { clusterConfig }: pkgs.writeShellScriptBin "info" "...";
};
```

The framework applies this metadata to the derivation through
`lib.meta.addMetaAttrs`; metadata does not change the derivation hash. It is also
exposed in the `packageIndex` flake output, which `clusterConfig` reads without
forcing package closures. This is why packages whose evaluation recurses (for
example an ISO that evaluates the node configuration) still get descriptions in
the CLI.

Legacy closure-style packages remain supported:

```nix
packages.legacy = { clusterConfig }: pkgs.writeShellScriptBin "legacy" "...";
```

They receive generic index metadata until migrated. Nested package namespaces
such as `certificates.generate` are supported. See
[Package Tooling](Tooling.md) for the complete metadata and CLI contract.

### 3. Address Types (`extensions.addressTypes`)

Register an address type. Built-ins are `ipv4` and `ipv6`. The type name is the key under `extensions.addressTypes` and
the resolved path `network.addresses.<addressType>`.

An address type declares its placement rules, payload schema, validation, and optional
network-linked fields:

```nix
{
  config.extensions.addressTypes.ipv4 = {
    description = "IPv4 address.";
    placements = [ "network" "standalone" ];
    declarationOptions = {
      address = ...;
      prefixLength = ...; # used for standalone declarations
    };
    resolvedOptions = { address = ...; prefixLength = ...; };
    networkLinkedFields = [ "prefixLength" ];
    validate = { providerName, name, payload }: ...;
  };
}
```

`networkLinkedFields` names fields supplied by a network type instead of the address
declaration. In a network placement those fields are forbidden in configuration and derived by
the network type; in standalone placement they may be supplied manually where required.

`placements` is a list of allowed declaration locations:

- `"network"` — address declared inside a node/cluster network membership; network type supplies
  family/prefix validation;
- `"standalone"` — address declared outside memberships under `network.<addressType>...`
  (external or network-independent);
- both for IP types; `["standalone"]` for node-local types such as a Unix socket; `["network"]`
  for a future network-only type.

Built-in address types are normal cluster modules under `clusterConfigModules.addressTypes`.
`clusterConfigModules.addressTypes.default` contains `ipv4` and `ipv6`, and
`clusterConfigModules.addressProviders.default` imports that bundle.

### 4. Address Providers (`extensions.addressProviders`)

Register an address provider. Built-ins use the same mechanism; the provider name is the key
under `extensions.addressProviders` and the declaration name inside a membership or standalone
address-type root. Registering the same provider name twice is an error.

A provider declares supported concrete `addressTypes`, node/cluster scopes, input options,
address options, node modules, and resolvers. A network-bound provider declaration lives inside
`network.networks.<name>.<provider>...`; a standalone declaration lives under
`network.<addressType>.<provider>...`. Provider names inside blocks must not collide with the
block's options; framework namespaces at `network` root are reserved.

```nix
{
  config.extensions.addressProviders.myProvider = {
    addressTypes = [ "ipv4" "ipv6" ];
    node = { ... };
    cluster = { ... };

    packages.check = {
      description = "Check my provider";
      package = { clusterConfig }: pkgs.writeShellScriptBin "check" "...";
    };
  };
}
```

Provider declarations stay under `config.domain...network`; they are not copied into resolved
views. Provider modules are copied into a node only when that node declares an input for the
provider in a membership or standalone root. Declarations of the same provider/input across
memberships, networks, or standalone roots are merged by evaluating the provider's input option
tree with normal Nix module merge semantics: attrsets recurse, lists follow their option type
merge, and scalar conflicts error. A provider may supply an optional merge-validation or custom
merge hook for stricter/derived behavior (for example a unique-list merge for bridge members).

A provider may also declare a generic `validateDeclaration` hook called once per placement-enriched
address declaration before provider input merging, modules, or resolvers run:

```nix
validateDeclaration = {
  providerName, scope, placement, addressType, network, networkDefinition,
  input, declaration,
}: true; # or throw
```

This is where provider-specific placement rules live. For example, an IP provider that configures
an interface requires an explicit standalone `prefixLength` through this hook; the framework does
not hard-code IP-specific requirements in the generic provider schema.
Address leaves stay distinct with their network context and globally unique names. A provider
scope may set `includeAddressTypeOptions = false` when its leaves declare provider-specific
selection fields rather than the address type payload (`inference` does this so leaves expose
`cidr`/`index`, not IP `address`/`prefixLength`). Providers do not gain route fields; routes are a
network-type property.

### 5. Network Types (`extensions.networkTypes`)

Register a network type. Built-in `subnet` is a normal registration. A network type declares:

- `addressTypes` — a list of registered `extensions.addressTypes` names it can contain; every
  listed type must be loaded as a cluster-config module, and each network instance chooses
  exactly one of them;
- declaration/resolved payload options (for `subnet`: `addressType`, `cidr`, `gateways`, `routes`);
- `validate` for the network payload and `validateAddress` for member containment/type check;
- `deriveAddress = { network, address }: { ... };` for fields listed in the address type's
  `networkLinkedFields` (for `subnet`: `prefixLength` from the CIDR);
- optional network capabilities such as gateways/routes; other network types may omit routes.

The framework owns common network metadata: every network declaration has a framework `tags`
field (merged as a tag set), and every resolved network view has framework fields `type`, `tags`,
`members`, and `addresses`. Network types must not redeclare those fields; validation reports the
exact conflict.

```nix
{
  config.extensions.networkTypes.subnet = {
    description = "IPv4 or IPv6 subnet.";
    addressTypes = [ "ipv4" "ipv6" ]; # each network picks one
    declarationOptions = { ... };
    resolvedOptions = { ... };
    validate = { name, payload }: ...;
    validateAddress = { network, address }: ...;
    deriveAddress = { network, address }: { prefixLength = ...; };
  };
}
```

Network declarations are type-first under `network.networks.<type>.<name>`; node membership is
`network.networks.<name>` and includes provider declarations and membership route overrides.
Network names are unique within a cluster across types. Address types do not reference network
types directly; they declare only `placements`, keeping the dependency one-way.

### 6. Service Definitions (`extensions.clusterServices`)

Register new cluster services. See [Cluster Services](ClusterServices.md) for a detailed guide.
Service definitions may also register endpoint catalogues under
`extensions.clusterServices.<service>.endpoints`; see
[Service Endpoints](ServiceEndpoints.md#registering-endpoints-service-maintainers).
A service becomes a name provider by setting
`extensions.clusterServices.<service>.names.provide.<nameType>`.

```nix
{
  config.extensions.clusterServices.myService = {
    defaultModule = import ./myServiceModule.nix;
    roles = [ "primary" "secondary" ];
    options = { ... };
    packages = { ... };
    late.config = { ... };
  };
}
```

### 7. Endpoint Types (`extensions.endpointTypes`)

Register a new endpoint type. Built-in `ip`, `hostname`, and `unix` use the same mechanism.
An endpoint type defines an `expose` schema, a `dependency` schema, and a resolver. See
[Service Endpoints](ServiceEndpoints.md#endpoint-type-interface).

Built-in endpoint types are normal cluster-config modules under
`clusterConfigModules.endpointTypes`; `clusterConfigModules.endpointTypes.default`
contains `ip`, `hostname`, and `unix` and is included in
`clusterConfigModules.default`. An endpoint type that consumes typed addresses may declare
`addressTypes = [ ... ]` (registered `extensions.addressTypes` names); built-in `ip` supports
`[ "ipv4" "ipv6" ]` and exposes `ipFamily` to restrict both target and bind resolution.

```nix
{
  config.extensions.endpointTypes.metrics = {
    expose = {
      names.managed = true;
      options = {
        registration = { ... };
        declaration = { ... };
        shared = { ... };
      };
      resolve = { endpoint, servingNodes, service, cluster, clusterConfig }: {
        visibility = "..."; # optional effective-visibility fallback
        targets = [ ... ];
        names = { ... };
        nodeData = { ... };
      };
    };
    dependency = {
      options = { ... };
      external = { options = { ... }; };
    };
  };
}
```

Resolvers receive `servingNodes` as an attrset keyed by node name and must generate
node-scoped targets from it. `nodeData.<nodeName>` is arbitrary, type-defined per-node data;
the framework validates only its keys and creates empty entries for omitted nodes. A resolver
may return an optional `visibility` fallback; an explicit endpoint `intents.visibility` wins,
and the framework uses `"cluster"` when neither is set.

### 8. Name Types (`extensions.nameTypes`)

Register a name type. Built-in `dns` defines the final flat entry schema and optional endpoint
and node declaration schemas. A name type must define `entry.options`; endpoint and node
options are optional. Entries are flat in `network.names.<nameType>`. The framework adds
`cluster`, `managed`, `visibility`, `addresses`, `endpoints`, and `nodes`. See
[Name Providers](NameProviders.md#name-types).

```nix
{
  config.extensions.nameTypes.dns = {
    description = "DNS names.";
    validateName = helpers.validateDnsName;

    entry.options = {
      canonical = lib.mkOption { type = lib.types.bool; };
      aliases = lib.mkOption {
        type = lib.types.listOf lib.types.str;
        default = [ ];
      };
      aliasOf = lib.mkOption {
        type = lib.types.nullOr lib.types.str;
        default = null;
      };
    };

    endpoints.options = {
      canonical = lib.mkOption { type = lib.types.bool; };
      aliases = lib.mkOption {
        type = lib.types.listOf lib.types.str;
        default = [ ];
      };
      aliasOf = lib.mkOption {
        type = lib.types.nullOr lib.types.str;
        default = null;
      };
    };

    node.options = {
      canonical = lib.mkOption {
        type = lib.types.bool;
        default = true;
      };
      aliases = lib.mkOption {
        type = lib.types.listOf lib.types.str;
        default = [ ];
      };
    };
  };
}
```

`entry.options` is required. `endpoints.options` and `node.options` default to `null`; a
`null` endpoint schema does not disable endpoint names, while a `null` node schema disables
the node declaration path. All entries are normalized against `entry.options`.

### 9. Transformations (`extensions.transformations`)

Add custom transformation functions that run at specific stages of the evaluation pipeline. Each transformation is a function `clusterConfig -> clusterConfig` rewriting the cluster config. For scenarios where the previous extension points are insufficient.

```nix
{
  config.extensions.transformations = {

    # Runs before machines are evaluated
    clusterTransformations = [ myClusterTransform ];

    # Runs after initial machine evaluation, before final evaluation
    moduleTransformations = [ myModuleTransform ];

    # Runs after final machine evaluation, for adding deployment artifacts
    deploymentTransformations = [ myDeploymentTransform ];

    # Runs as the final step, for extracting information
    infoTransformations = [ myInfoTransform ];
  };
}
```

Service selection (copying services onto the nodes their selectors resolve to) runs as an internal step between the initial machine evaluation and `moduleTransformations`. It is intentionally not a transformation hook, because its position in the pipeline is what makes evaluated machine options available to selectors. Two consequences for modules:

- `clusterTransformations` run before any node is evaluated, so `node.services` is not populated there. Declare `selectors`/`roles` instead of computing service membership yourself.
- `moduleTransformations` run after services are selected, so `node.services` is available there.

## The `clusterConfig` Representation

Many extension closures (packages, late config) receive a `{ clusterConfig }` argument. This is **not** the raw cluster config but a processed representation that includes:

- `clusterConfig.suffix` — the domain suffix
- `clusterConfig.clusters.<name>.name` — cluster name
- `clusterConfig.clusters.<name>.fqdn` — cluster FQDN
- `clusterConfig.clusters.<name>.machines.<name>` — machine info (name, fqdn, ips, config, services, etc.)
- `clusterConfig.clusters.<name>.vms.<name>` — VM info (name, fqdn, ips, config, services, host, backend, etc.)
- `clusterConfig.clusters.<name>.nodes.<name>` — unified node info — contains **both** machines and VMs
- `clusterConfig.clusters.<name>.services.<name>` — service info with resolved selectors and roles
- `clusterConfig.clusters.<name>.network.networks.<name>` — resolved cluster networks (with `type`, `addressType`, payload)
- `clusterConfig.clusters.<name>.network.addresses.<addressType>.<name>` — resolved cluster-scope addresses (typed: `ipv4`/`ipv6` or extension type)
- `clusterConfig.clusters.<name>.machines.<name>.network.addresses.<addressType>.<name>` — resolved node-scope addresses for a machine
- `clusterConfig.clusters.<name>.vms.<name>.network.addresses.<addressType>.<name>` — resolved node-scope addresses for a VM
- `clusterConfig.clusters.<name>.nodes.<name>.network.addresses.<addressType>.<name>` — resolved node-scope addresses for either node kind
- `clusterConfig.clusters.<name>.network.endpoints.<service>.<type>.<name>` — resolved endpoint catalogue
- `clusterConfig.clusters.<name>.network.names.<nameType>.<fqdn>` — resolved name aggregate
- `clusterConfig.clusters.<name>.network.nameProviders.<service>` — read-only name-provider view with filtered managed names
- `clusterConfig.clusters.this` — points to the current cluster (in node/service contexts)
- `clusterConfig.clusters.this.machines.this` — points to the current machine (in machine contexts)
- `clusterConfig.clusters.this.vms.this` — points to the current VM (in VM contexts)
- `clusterConfig.clusters.this.nodes.this` — points to the current node — works in **both** machine and VM contexts

The `network` views are resolved-only. Provider declarations are not copied into
`clusterConfig`; they remain under `config.domain...network.<provider>`. The cluster-level
`network` view contains cluster-scope data only and never contains node configuration or
node-scope addresses.

The `this` pointers are automatically injected when the closure is evaluated for a specific node or cluster context.

## Helper Library (`clusterlib`)

ClusterConfig provides helper functions through `clusterlib`:

| Function | Description |
| --- | --- |
| `forEachAttrIn attrSet fn` | Maps a function over an attribute set. Like `mapAttrs` but with reversed attributes for better readability |
| `add.nixosModule config fn` | Adds NixOS modules to each node via a function `clusterName -> nodeName -> nodeConfig -> modules` |
| `add.nixosConfigurations config` | Evaluates `nixosModules` and adds `nixosConfiguration` to each node |
| `add.machinePackages config fn` | Adds flake packages to each machine |
| `add.vmPackages config fn` | Adds flake packages to each VM |
| `add.nodePackages config fn` | Adds flake packages to each node (machines + VMs) |
| `add.clusterPackage config fn` | Adds flake packages at the cluster level |
| `add.servicePackages config serviceName fn` | Adds flake packages for a service |
| `update.machines config fn` | Updates machine attributes via `clusterName -> machineName -> machineConfig -> attrs` |
| `update.vms config fn` | Updates VM attributes |
| `update.nodes config fn` | Updates both machine and VM attributes simultaneously |
| `update.clusters config fn` | Updates cluster attributes |
| `update.services config fn` | Updates service attributes |
| `get.machines config` | Returns all machines keyed by `<cluster>-<node>` |
| `get.vms config` | Returns all VMs keyed by `<cluster>-<node>` |
| `get.nodes config` | Returns all machines and VMs keyed by `<cluster>-<node>` |
| `get.ips nodeNixosConfig` | Extracts static IPs from a NixOS config |
<!-- | `ip.tag`, `ip.openTcp`, `ip.staticIpV4OpenTcp` | Helpers for defining service address entries | -->

## Important Limitations

- Extension options (in `extensions.cluster.options`, `extensions.nodes.options`, etc.) **must have default values**. Options without defaults will cause evaluation errors because the clusterConfig representation accesses all option values during construction. Use `lib.types.nullOr` with a default of `null` if a value is inherently optional.

- Cluster modules operate at the cluster level and are evaluated separately from machine NixOS modules. During cluster module evaluation, individual machine NixOS configurations are not yet available (unless you are in a `late.config` closure or a deployment transformation).

## Example: A Complete Module

Here is a module that adds a `monitoring.enable` option to each node (machine or VM) and generates a script to check the status of all nodes:

```nix
# monitoring-module.nix
{ pkgs, lib, ... }:
{
  config.extensions = {

    nodes.options.monitoring.enable = lib.mkOption {
      type = lib.types.bool;
      default = true;
      description = "Whether to enable monitoring on this node.";
    };

    cluster.packages.check-status = {
      description = "Check the status of every node";
      package = { clusterConfig }:
        let
          nodes = lib.attrValues clusterConfig.clusters.this.nodes;
          checks = map (n: ''
            echo "Checking ${n.name} (${n.fqdn})..."
            ssh root@${(builtins.head (builtins.attrValues n.ips))} "echo OK" 2>/dev/null || echo "  FAILED"
          '') nodes;
        in
        pkgs.writeShellScriptBin "check-status" (lib.concatStringsSep "\n" checks);
    };
  };
}
```