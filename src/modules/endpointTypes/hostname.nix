{ config, lib, ... }:

let

  mkOption = lib.mkOption;

  enum = lib.types.enum;
  listOf = lib.types.listOf;
  nullOr = lib.types.nullOr;
  port = lib.types.port;
  str = lib.types.str;

  helpers = import ../../network/endpointHelpers.nix { inherit lib; };

  literalDnsNames =
    endpoint:
    let
      canonical = helpers.validateDnsName endpoint.hostname;
      aliasEntries = builtins.listToAttrs (
        map (alias: {
          name = helpers.validateDnsName alias;
          value = {
            canonical = false;
            aliases = [ ];
            aliasOf = canonical;
            managed = false;
          };
        }) endpoint.aliases
      );
    in
    {
      ${canonical} = {
        canonical = true;
        aliases = endpoint.aliases;
        aliasOf = null;
        managed = false;
      };
    }
    // aliasEntries;

in
{
  config.extensions.endpointTypes.hostname = {
    expose = {
      options = {
        registration = {
          hostname = mkOption {
            description = "Literal hostname managed outside ClusterConfig.";
            type = str;
          };
        };
        declaration = {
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
            dns = literalDnsNames endpoint;
          };
          nodeData = builtins.listToAttrs (
            map (nodeName: {
              name = nodeName;
              value = { inherit (endpoint) bind; };
            }) (lib.sort builtins.lessThan (builtins.attrNames servingNodes))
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
