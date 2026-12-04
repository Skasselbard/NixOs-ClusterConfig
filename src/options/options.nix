{
  config,
  lib,
  clusterlib,
  flakeInputs,
  ...
}:

let

  mkOption = lib.mkOption;

  attrsOf = lib.types.attrsOf;
  listOf = lib.types.listOf;
  nullOr = lib.types.nullOr;
  port = lib.types.port;
  raw = lib.types.raw;
  str = lib.types.str;
  strMatching = lib.types.strMatching;
  submodule = lib.types.submodule;

  forEach = lib.lists.forEach;
  forEachAttrIn = clusterlib.forEachAttrIn;
  listToAttrs = builtins.listToAttrs;

  # Tags behave like a set: several modules may contribute tags for the same
  # node and duplicates collapse instead of repeating or failing.
  tagSetType = (listOf str) // {
    merge = loc: defs: lib.unique ((listOf str).merge loc defs);
  };

  vmType = import ../modules/vms/options.nix { inherit lib clusterlib config flakeInputs; };

  networkOptions = import ./networkOptions.nix { inherit lib config; };

  nodeNameTypeNames = builtins.filter (
    typeName: config.extensions.nameTypes.${typeName}.node.options != null
  ) (builtins.attrNames config.extensions.nameTypes);

  # Node names are opt-in per name type. The name type owns the type-specific
  # declaration fields; the framework owns realization and address selection.
  nodeNameOptions = listToAttrs (
    forEach nodeNameTypeNames (
      typeName:
      let
        typeDefinition = config.extensions.nameTypes.${typeName};
      in
      {
        name = typeName;
        value = mkOption {
          description = "Node-name declaration for the '${typeName}' name type.";
          type = submodule {
            options = typeDefinition.node.options // {
              managed = mkOption {
                description = "Whether ClusterConfig expects a provider to realize this node name.";
                type = lib.types.bool;
                default = true;
              };

              addresses = mkOption {
                description = "Address names contributing to this node name; null means every eligible IP address.";
                type = nullOr (listOf str);
                default = null;
              };
            };
          };
          default = { };
        };
      }
    )
  );

  nodeNetworkOptions =
    networkOptions.networkOptionsForScope "node"
    // lib.optionalAttrs (nodeNameTypeNames != [ ]) {
      name = mkOption {
        description = ''
          Node-name declarations, indexed by registered name type. A node name
          contributes a framework-generated FQDN and optional aliases to
          `network.names`.
        '';
        type = submodule {
          options = nodeNameOptions;
        };
        default = { };
      };
    };

  endpointOptions = import ./endpointOptions.nix {
    inherit lib;
  };

  domainType = {
    suffix = domainDefinitionType;
    clusters = mkOption {
      description = "A list of clusters";
      type = attrsOf (submodule clusterType);
      default = { };
    };
  };

  clusterType = {
    options = config.extensions.cluster.options // {
      network = mkOption {
        description = ''
          Cluster-scope network declarations. Each address provider contributes
          its own option tree under network.<provider>.
        '';
        type = submodule {
          options = networkOptions.networkOptionsForScope "cluster";
        };
        default = { };
      };

      users = mkOption {
        description = "A list of users deployed on the cluster nodes.";
        type = attrsOf (submodule userType);
        default = { };
      };
      services = forEachAttrIn config.extensions.clusterServices (
        serviceName: serviceDefinition:

        serviceDefinition.options
        // {
          selectors = mkOption {
            description = "A list of filters that resolve nixos machines"; # TODO: more details
            type = listOf filterType;
          };

          roles = listToAttrs (
            forEach serviceDefinition.roles (roleName: {
              name = roleName;
              value = mkOption {
                description = "TODO:";
                type = listOf filterType;
                default = [ ];
              };
            })
          );

          definition = mkOption {
            description = ''
              Service definition

              Has to be closure in the form
              { selectors, roles, this }:{
                # configuration
              }

              TODO:
            '';
            type = raw;
            default = serviceDefinition.defaultModule;
          };

          extraConfig = mkOption {
            description = ''
              Service extra configuration

              Additional Configuration in the form of a NixOs module.
            '';
            type = raw;
            default = { };
          };

          endpoints = mkOption {
            description = "Cluster-specific endpoint declarations and dependency bindings.";
            type = endpointOptions.userEndpointType config.extensions.endpointTypes serviceDefinition;
            default = { };
          };
        }
      );

      machines = mkOption {
        description = "A list of NixOS machines that will generate a NixOs system config.";
        type = attrsOf (submodule machineType);
        default = { };
      };

      vms = mkOption {
        description = ''
          Virtual machines that run on cluster hosts.

          VMs are managed by their host machine and deployed as part
          of the host's NixOS configuration. Unlike machines, VMs do
          not get individual deployment scripts or colmena entries.

          This option is provided by the microvm-vms cluster module.
          Without that module loaded, VMs are not supported.
        '';
        type = attrsOf (submodule {
          options = machineType.options // vmType.options;
        });
        default = { };
      };

    };
  };

  machineType.options = config.extensions.nodes.options // {

    network = mkOption {
      description = ''
        Node-scope network declarations. Each address provider contributes its
        own option tree under network.<provider>.
      '';
      type = submodule {
        options = nodeNetworkOptions;
      };
      default = { };
    };

    system = mkOption {
      description = "System architecture for this VM (e.g. x86_64-linux).";
      example = "x86_64-linux";
      type = str;
    };

    tags = mkOption {
      description = ''
        A set of tags that classify this node.

        Tags are free-form data that no module has to declare first. They are
        meant for consumers that do not care which option encodes a property:
        selectors (`filters.tagsAny` / `filters.tagsAll`), documentation and
        other tooling. The
        vocabulary belongs to the cluster definition, not to ClusterConfig.

        Use an extension node option (`extensions.nodes.options`) instead when
        the data configures a specific option and needs a type, a default and
        a description.

        Tags are merged as a set, so several modules can add tags to a node.
      '';
      type = tagSetType;
      default = [ ];
      example = [
        "prod"
        "gpu"
      ];
    };

    labels = mkOption {
      description = ''
        Key/value annotations for this node.

        Labels complement `tags`: use a label when a consumer looks for a
        specific key (for example `labels.tier`), and a tag when the node is
        part of a group. Keys and values must match
        `[A-Za-z0-9]([A-Za-z0-9._-]{0,61}[A-Za-z0-9])?`, so they stay usable
        as YAML scalars and as Kubernetes label keys and values.
      '';
      type = attrsOf str;
      default = { };
      example = {
        tier = "edge";
        zone = "eu-west-1a";
      };
    };

    users = mkOption {
      description = "A list of users deployed on the machine node. These are merged with cluster-level users during evaluation.";
      type = attrsOf (submodule userType);
      default = { };
      example = ''
        {
          bob = systemConfig {
            isNormalUser = true;
            extraGroups = [ "wheel" ];
          };
        }'';
    };

    serviceAddresses = mkOption {
      description = "A list of attributes with service addresses (ip + port) for a service role and an additional config that is added to the nixosModules of the machine";
      type = listOf (submodule serviceAddressType);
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

    nixosModules = mkOption {
      description = lib."machine specific config";
      type = listOf raw;
      default = [ ];
      example = [
        {
          boot.loader.systemd-boot.enable = true;
        }
      ];
    };

  };

  serviceAddressType.options = {

    tag = {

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

    config = mkOption {
      description = ''
        A config attribute that is added to the nixosModules of the machine.
      '';
      type = raw;
    };

  };

  userType.options = {

    systemConfig = mkOption {
      description = ''
        An attribute containing NixOs options defined for 'config.users.users.''${name}.

        This configuration is copied to the corresponding user for each machine in the cluster.
      '';
      type = attrsOf raw;
      default = { };
      example = {
        isNormalUser = true;
        extraGroups = [ "wheel" ];
      };
    };

  };

  filterType = raw; # TODO:custom function type? https://nixos.org/manual/nixos/stable/#sec-option-types-custom

  domainDefinitionType = mkOption { type = fqdnString; };

  fqdnString = strMatching "[^.]+(\\.[^./\\r\\n ]+)*"; # TODO: Better domain regex?

in
{
  options = {
    domain = domainType;
  };
}
