{ config, lib, ... }:

let

  mkOption = lib.mkOption;

  enum = lib.types.enum;
  listOf = lib.types.listOf;
  nullOr = lib.types.nullOr;
  port = lib.types.port;
  str = lib.types.str;

  helpers = import ../../network/endpointHelpers.nix { inherit lib; };

in
{
  config.extensions.endpointTypes.hostname = {
    expose = {
      names.managed = false;

      options = {
        registration = { };
        declaration = {
          hostname = mkOption {
            description = "Literal hostname managed outside ClusterConfig.";
            type = str;
          };
          bind = mkOption {
            description = "Local listener bind; only any or loopback is allowed.";
            type = enum [ "any" "loopback" ];
            default = "any";
          };
        };
        shared = {
          aliases = mkOption {
            description = "Additional literal hostnames.";
            type = listOf str;
            default = [ ];
          };
          protocol = mkOption {
            description = "Transport protocol.";
            type = enum [ "tcp" "udp" ];
            default = "tcp";
          };
          port = mkOption {
            description = "Required service port.";
            type = port;
          };
        };
      };

      resolve =
        { endpoint, servingNodes, ... }:
        {
          targets = [
            {
              hostname = endpoint.hostname;
              port = endpoint.port;
            }
          ];
          names = {
            dns = helpers.dnsNameEntries {
              canonical = endpoint.hostname;
              aliases = endpoint.aliases;
            };
          };
          nodeData = builtins.listToAttrs (
            map (nodeName: {
              name = nodeName;
              value = {
                bind = helpers.normalizeBind {
                  bind = endpoint.bind;
                  acceptedTypes = helpers.ipFamilies;
                };
              };
            }) (helpers.sortedNames (builtins.attrNames servingNodes))
          );
          visibility = "cluster";
        };
    };

    dependency = {
      options = { };
      external.options = { };
    };
  };
}
