# Endpoint-type registry. An endpoint type owns the option trees for service
# registration and cluster declaration, its resolver, and the dependency
# schemas. The framework owns the common endpoint fields and the resolved view.
{ lib, optionTreeValueWorkaround }:

let

  mkOption = lib.mkOption;

  attrsOf = lib.types.attrsOf;
  raw = lib.types.raw;
  submodule = lib.types.submodule;

  optionTree = mkOption {
    description = "An option tree for endpoint registration, declaration, or dependencies.";
    type = attrsOf optionTreeValueWorkaround;
    default = { };
  };

  endpointTypeSubmodule = submodule {
    options = {
      addressTypes = mkOption {
        description = "Registered address types consumed by this endpoint type.";
        type = lib.types.listOf lib.types.str;
        default = [ ];
      };

      expose = mkOption {
        description = "How this endpoint type is registered and resolved.";
        type = submodule {
          options = {
            names = mkOption {
              description = "Name-management behavior for names returned by this endpoint type.";
              type = submodule {
                options = {
                  managed = mkOption {
                    description = "Whether names returned by this endpoint type are managed by ClusterConfig.";
                    type = lib.types.bool;
                    default = true;
                  };
                };
              };
              default = { };
            };

            options = mkOption {
              description = "Option namespaces split by who may set them.";
              type = submodule {
                options = {
                  registration = optionTree;
                  declaration = optionTree;
                  shared = optionTree;
                };
              };
              default = { };
            };

            resolve = mkOption {
              description = ''
                Resolver called with
                { endpoint, servingNodes, service, cluster, clusterConfig }.
                It returns { targets, names?, nodeData?, visibility? }.
              '';
              type = raw;
              default = null;
            };
          };
        };
      };

      dependency = mkOption {
        description = "Schema for dependencies on this endpoint type.";
        type = submodule {
          options = {
            options = optionTree;
            external = mkOption {
              description = "Schema for an external dependency binding.";
              type = submodule {
                options = {
                  options = optionTree;
                };
              };
              default = { };
            };
          };
        };
        default = { };
      };
    };
  };

  # An endpoint type is registered exactly once. Unlike ordinary option
  # namespaces, two definitions of the same type are ambiguous because they can
  # contribute incompatible option trees and resolvers.
  endpointType = lib.types.mkOptionType {
    name = "endpointType";
    description = "endpoint type definition";
    check = _: true;
    merge =
      loc: defs:
      if builtins.length defs != 1 then
        throw "clusterConfig: endpoint type '${lib.last loc}' is registered more than once"
      else
        endpointTypeSubmodule.merge loc defs;
  };

in
{
  endpointTypes = mkOption {
    description = ''
      Endpoint types registered by the framework or by extension modules. The
      type name is the key under services.<service>.endpoints.exposes and
      network.endpoints.
    '';
    type = attrsOf endpointType;
    default = { };
  };
}
