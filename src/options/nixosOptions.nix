{
  config, # unevaluated Cluster Config (its the user defined one, not the one added to config.clusterConfig during evaluation)
  clusterlib,
}:

{ lib, ... }:

let

  mkOption = lib.mkOption;

  attrsOf = lib.types.attrsOf;
  listOf = lib.types.listOf;
  nullOr = lib.types.nullOr;
  port = lib.types.port;
  raw = lib.types.raw;
  str = lib.types.str;
  submodule = lib.types.submodule;

  forEach = lib.lists.forEach;
  forEachAttrIn = clusterlib.forEachAttrIn;
  listToAttrs = builtins.listToAttrs;

  addressMeta = import ./addressTypes.nix { inherit lib; };

  nameTypeNames = builtins.filter (
    typeName:
    let
      typeDefinition = config.extensions.nameTypes.${typeName};
    in
    typeDefinition.endpoints.options != null || typeDefinition.node.options != null
  ) (builtins.attrNames config.extensions.nameTypes);

  # Endpoint entries and node-only name types need one flat resolved schema.
  # Endpoint options win when both sources are supported; node-only types fall
  # back to their node options.
  resolvedNameOptions =
    typeDefinition:
    if typeDefinition.endpoints.options != null then
      typeDefinition.endpoints.options
    else
      typeDefinition.node.options;

  nameEntryOptions =
    typeName:
    let
      typeDefinition = config.extensions.nameTypes.${typeName};
    in
    resolvedNameOptions typeDefinition
    // {
      cluster = mkOption {
        description = "Cluster that contributed this name.";
        type = str;
      };

      managed = mkOption {
        description = "Whether ClusterConfig expects a provider to realize this name.";
        type = lib.types.bool;
      };

      visibility = mkOption {
        description = "Minimum effective endpoint visibility for this name.";
        type = lib.types.enum addressMeta.visibilityValues;
      };

      endpoints = mkOption {
        description = "Full resolved endpoints contributing this name.";
        type = listOf raw;
        default = [ ];
      };

      nodes = mkOption {
        description = "Nodes contributing an intrinsic node name.";
        type = listOf str;
        default = [ ];
      };

      addresses = mkOption {
        description = "Target addresses behind this name.";
        type = listOf raw;
        default = [ ];
      };
    };

  nameTypeOption =
    typeName:
    mkOption {
      description = "Resolved '${typeName}' names.";
      type = attrsOf (
        submodule {
          options = nameEntryOptions typeName;
        }
      );
      default = { };
    };

  nameTypeOptions = listToAttrs (
    forEach nameTypeNames (
      typeName: {
        name = typeName;
        value = nameTypeOption typeName;
      }
    )
  );

  # The resolved view is generated from the registered address types. This is
  # why an unknown type cannot appear under network.addresses: its option path
  # does not exist.
  addressTypeNames = builtins.attrNames config.extensions.addressTypes;

  addressTypeOption =
    typeName:
    let
      typeDefinition = config.extensions.addressTypes.${typeName};
    in
    mkOption {
      description = "Addresses of type '${typeName}'.";
      type = attrsOf (
        submodule {
          options = typeDefinition.resolvedOptions // addressMeta.resolvedMetadataOptions;
        }
      );
      default = { };
    };

  addressTypeOptions = listToAttrs (
    forEach addressTypeNames (
      typeName: {
        name = typeName;
        value = addressTypeOption typeName;
      }
    )
  );

  networkType = submodule {
    options = {
      addresses = mkOption {
        description = "Addresses grouped by registered address type.";
        type = submodule { options = addressTypeOptions; };
        default = { };
      };

      endpoints = mkOption {
        description = "Resolved service endpoint catalogue.";
        type = attrsOf raw;
        default = { };
      };

      names = mkOption {
        description = "Resolved names grouped by registered name type.";
        type = submodule { options = nameTypeOptions; };
        default = { };
      };

      nameProviders = mkOption {
        description = "Resolved name-provider views.";
        type = attrsOf raw;
        default = { };
      };
    };
  };

  clusterType.options = config.extensions.cluster.options // {
    fqdn = mkOption {
      description = "The fully qualified domain name of the cluster.";
      type = str;
      example = "example.com";
      default = "";
    };

    name = mkOption {
      description = "The name of the cluster as listed under clusterConfig.domain.clusters.";
      type = str;
      example = "example";
      default = "";
    };

    network = mkOption {
      description = "The resolved cluster-scope network view.";
      type = networkType;
      default = { };
    };

    machines = mkOption {
      description = ''
        A list of machines that are part of the cluster with their cluster config level configuration.
        A machine called "this" will be included to the list of the "this" cluster if the current node is a machine.
        This will point to the current machine that is evaluated by Cluster Config.
      '';
      type = attrsOf (submodule machineType);
      default = { };
    };

    vms = mkOption {
      description = ''
        A list of vms that are part of the cluster with their cluster config level configuration.
        A vm called "this" will be included to the list of the "this" cluster if the current node is a vm.
        This will point to the current vm that is evaluated by Cluster Config.
      '';
      type = attrsOf (submodule machineType);
      default = { };
    };

    nodes = mkOption {
      description = ''
        A list of nodes (machine or vm) that are part of the cluster with their cluster config level configuration.
        A node called "this" will be included to the list of the "this" cluster.
        This will point to the current node that is evaluated by Cluster Config.
      '';
      type = attrsOf (submodule machineType);
      default = { };
    };

    services = forEachAttrIn config.extensions.clusterServices (
      serviceName: serviceDefinition:

      serviceDefinition.options
      // {

        name = mkOption {
          description = "The name of the service as listed under clusterConfig.domain.clusters.<clusterName>.services";
          type = str;
          example = "example";
          default = "";
        };

        selectors = mkOption {
          description = "A list of resolved nixos machines"; # TODO: more details
          type = listOf (submodule machineType);
        };

        roles = listToAttrs (
          forEach serviceDefinition.roles (roleName: {
            name = roleName;
            value = mkOption {
              description = "TODO:";
              type = listOf (submodule machineType);
              default = [ ];
            };
          })
        );

        endpoints = mkOption {
          description = "Resolved endpoint catalogue, bindings, and dependencies for this service.";
          type = raw;
          default = { };
        };

      }
    );
  };

  machineType.options = config.extensions.nodes.options // {

    host = mkOption {
      type = nullOr str;
      default = null;
      description = "Host reference for a VM, or null for a machine.";
    };
    autostart = mkOption {
      type = nullOr lib.types.bool;
      default = null;
      description = "Whether a VM starts automatically.";
    };
    restartIfChanged = mkOption {
      type = nullOr lib.types.bool;
      default = null;
      description = "Whether a VM restarts when its configuration changes.";
    };

    config = mkOption {
      description = ''
        The evaluated nixos configuration for this machine.
      '';
      type = raw;
    };

    fqdn = mkOption {
      description = "The fully qualified domain name of the machine. Automatically populated from the cluster configuration.";
      type = str;
      example = "node1.example.com";
    };

    ips = mkOption {
      description = "A list of ip addresses assigned to the machine. Automatically populated with static ip addresses from the networking configuration.";
      type = attrsOf raw;
      default = { };
    };

    name = mkOption {
      description = "The name of the machine within the cluster. Automatically populated from the attribute name in the machines definition.";
      type = str;
      example = "node1";
    };

    services = mkOption {
      description = "A list of service names this machine was selected for.";
      type = listOf str;
      example = [
        "kubernetes"
        "vault"
      ];
      default = [ ];
    };

    serviceAddresses = mkOption {
      description = "A list of attributes with service addresses (ip + port) for a service role and an additional config that is added to the nixosModules of the machine";
      type = listOf (submodule {
        options = {

          role = mkOption {
            description = ''
              The role as known by the service. Only service known roles can be processed.
            '';
            type = str;
          };

          address = mkOption {
            description = ''
              An ip address used to expose the service.
            '';
            type = str; # TODO: use ip regex
          };

          port = mkOption {
            description = ''
              The port on witch to listen by the service.
            '';
            type = nullOr port;
            default = null;
          };

        };
      });
      default = [ ];
      example = ''
        [
          clusterlib.ip.staticIpV4OpenUdp
          {
            ip = "192.168.1.10";
            role = "vault-api";
            interface = "eth0";
          }
        ]'';

    };

    system = mkOption {
      description = lib."The type of system for this machine";
      example = "x86_64-linux";
      type = str;
    };

    tags = mkOption {
      description = ''
        The tags declared for this node in the cluster definition.

        See the `tags` option of the cluster node definition for details.
      '';
      type = listOf str;
      default = [ ];
      example = [
        "prod"
        "gpu"
      ];
    };

    labels = mkOption {
      description = ''
        The labels declared for this node in the cluster definition.

        See the `labels` option of the cluster node definition for details.
      '';
      type = attrsOf str;
      default = { };
      example = {
        tier = "edge";
      };
    };

    network = mkOption {
      description = "The resolved node-scope network view.";
      type = networkType;
      default = { };
    };

  };
in
{
  options.clusterConfig = {
    suffix = mkOption {
      type = str;
      default = "";
    };
    clusters = mkOption {
      description = ''
        A list of clusters declared in the Cluster Config.
        A cluster called "this" will be included to the list.
        This will point to the cluster the current machine is associated with.
      '';
      type = attrsOf (submodule clusterType);
      default = { };
    };
  };
}
