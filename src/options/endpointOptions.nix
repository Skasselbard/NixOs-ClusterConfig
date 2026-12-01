{ lib }:

let

  mkOption = lib.mkOption;

  attrsOf = lib.types.attrsOf;
  bool = lib.types.bool;
  enum = lib.types.enum;
  listOf = lib.types.listOf;
  nullOr = lib.types.nullOr;
  str = lib.types.str;
  submodule = lib.types.submodule;

  addressTypes = import ./addressTypes.nix { inherit lib; };

  visibilityType = enum addressTypes.visibilityValues;

  isOption = value: builtins.isAttrs value && (value._type or null) == "option";

  # Combine two option trees. Endpoint types should not contribute the same
  # option path from two namespaces; treating that as a conflict catches schema
  # mistakes instead of letting one silently win.
  mergeOptionTrees =
    left: right:
    let
      conflicts = builtins.filter (name: builtins.hasAttr name left && builtins.hasAttr name right) (
        builtins.attrNames left
      );
    in
    if conflicts != [ ] then
      throw "clusterConfig: endpoint type option path is declared more than once: ${
        lib.concatStringsSep ", " conflicts
      }"
    else
      left // right;

  # Turn a registered option tree into submodule options. Plain attrset nodes
  # are namespaces; option declarations are leaves. Registration values become
  # defaults, which lets the cluster user override one field without losing the
  # other registration defaults.
  optionsWithDefaults =
    { tree, defaults }:
    builtins.mapAttrs (
      name: node:
      if isOption node then
        if builtins.hasAttr name defaults then node // { default = defaults.${name}; } else node
      else if builtins.isAttrs node then
        mkOption {
          description = "Endpoint option namespace '${name}'.";
          type = submodule {
            options = optionsWithDefaults {
              tree = node;
              defaults = defaults.${name} or { };
            };
          };
          default = defaults.${name} or { };
        }
      else
        throw "clusterConfig: invalid endpoint option tree node '${name}'"
    ) tree;

  commonRegistrationOptions = {
    required = mkOption {
      description = "Whether the service can run without this endpoint.";
      type = bool;
    };

    description = mkOption {
      description = "Documentation for users and tooling.";
      type = str;
      default = "";
    };

    servingRoles = mkOption {
      description = "Service roles allowed to serve this endpoint; empty means all selected nodes.";
      type = listOf str;
      default = [ ];
    };

    intents = mkOption {
      description = "Shared endpoint intents.";
      type = submodule {
        options = {
          visibility = mkOption {
            description = "Explicit endpoint visibility; null uses the endpoint type fallback.";
            type = nullOr visibilityType;
            default = null;
          };
        };
      };
      default = { };
    };
  };

  registrationEndpointOptions =
    endpointTypes: typeName:
    let
      typeDefinition = endpointTypes.${typeName};
    in
    lib.foldl' mergeOptionTrees { } [
      commonRegistrationOptions
      (typeDefinition.expose.options.registration or { })
      (typeDefinition.expose.options.shared or { })
    ];

  requirementRegistrationOptions = submodule {
    options = {
      types = mkOption {
        description = "Endpoint types this requirement accepts.";
        type = listOf str;
      };

      external = mkOption {
        description = "Whether an external binding is allowed.";
        type = bool;
        default = false;
      };
    };
  };

  registrationType =
    endpointTypes:
    submodule {
      options = {
        exposes = mkOption {
          description = "Endpoints this service offers, grouped by endpoint type.";
          type = submodule {
            options = builtins.listToAttrs (
              map (typeName: {
                name = typeName;
                value = mkOption {
                  description = "Registered '${typeName}' endpoints.";
                  type = attrsOf (
                    submodule {
                      options = registrationEndpointOptions endpointTypes typeName;
                    }
                  );
                  default = { };
                };
              }) (builtins.attrNames endpointTypes)
            );
          };
          default = { };
        };

        requires = mkOption {
          description = "Dependencies this service requires.";
          type = attrsOf requirementRegistrationOptions;
          default = { };
        };

        wants = mkOption {
          description = "Optional dependencies this service can use.";
          type = attrsOf requirementRegistrationOptions;
          default = { };
        };
      };
    };

  dependencyBranchOptions =
    endpointTypes: typeName:
    let
      typeDefinition = endpointTypes.${typeName};
    in
    lib.foldl' mergeOptionTrees { } [
      (typeDefinition.dependency.options or { })
      {
        service = mkOption {
          description = "Producer service name.";
          type = nullOr str;
          default = null;
        };

        endpoint = mkOption {
          description = "Producer endpoint name.";
          type = nullOr str;
          default = null;
        };

        external = mkOption {
          description = "External target settings for this dependency.";
          type = nullOr (
            submodule {
              options = typeDefinition.dependency.external.options or { };
            }
          );
          default = null;
        };
      }
    ];

  requirementType =
    endpointTypes: requirement:
    submodule {
      options = builtins.listToAttrs (
        map (typeName: {
          name = typeName;
          value = mkOption {
            description = "Bind this requirement to a '${typeName}' endpoint.";
            type = nullOr (
              submodule {
                options = dependencyBranchOptions endpointTypes typeName;
              }
            );
            default = null;
          };
        }) (lib.unique requirement.types)
      );
    };

  requirementBindings =
    endpointTypes: requirements:
    submodule {
      options = builtins.listToAttrs (
        map (name: {
          inherit name;
          value = mkOption {
            description = "Cluster binding for dependency '${name}'.";
            type = nullOr (requirementType endpointTypes requirements.${name});
            default = null;
          };
        }) (builtins.attrNames requirements)
      );
    };


  userEndpointOptions =
    endpointTypes: typeName: registration:
    let
      typeDefinition = endpointTypes.${typeName};
      userTree = mergeOptionTrees (typeDefinition.expose.options.declaration or { }) (
        mergeOptionTrees (typeDefinition.expose.options.shared or { }) {
          intents = {
            visibility = mkOption {
              description = "Explicit endpoint visibility; null uses the endpoint type fallback.";
              type = nullOr visibilityType;
              default = null;
            };
          };
        }
      );
    in
    optionsWithDefaults {
      tree = userTree;
      defaults = registration;
    };

  userEndpointType =
    endpointTypes: serviceDefinition:
    submodule {
      options = {
        exposes = mkOption {
          description = "Cluster-specific endpoint declarations.";
          type = submodule {
            options = builtins.listToAttrs (
              map (
                typeName:
                let
                  registrations = serviceDefinition.endpoints.exposes.${typeName} or { };
                in
                {
                  name = typeName;
                  value = mkOption {
                    description = "Cluster declarations for '${typeName}' endpoints.";
                    type = submodule {
                      options = builtins.listToAttrs (
                        map (endpointName: {
                          name = endpointName;
                          value = mkOption {
                            description = "Declare or disable the '${typeName}' endpoint '${endpointName}'.";
                            type = nullOr (
                              submodule {
                                options = userEndpointOptions endpointTypes typeName registrations.${endpointName};
                              }
                            );
                            default = null;
                          };
                        }) (builtins.attrNames registrations)
                      );
                    };
                    default = { };
                  };
                }
              ) (builtins.attrNames endpointTypes)
            );
          };
          default = { };
        };

        requires = mkOption {
          description = "Cluster bindings for required dependencies.";
          type = requirementBindings endpointTypes serviceDefinition.endpoints.requires;
          default = { };
        };

        wants = mkOption {
          description = "Cluster bindings for optional dependencies.";
          type = requirementBindings endpointTypes serviceDefinition.endpoints.wants;
          default = { };
        };
      };
    };

in
{
  inherit
    registrationType
    requirementRegistrationOptions
    userEndpointType
    visibilityType
    ;
}

