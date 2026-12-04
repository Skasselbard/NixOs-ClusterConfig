{ lib, ... }:
let

  str = lib.types.str;
  attrsOf = lib.types.attrsOf;
  bool = lib.types.bool;
  listOf = lib.types.listOf;
  submodule = lib.types.submodule;

  mkOption = lib.mkOption;

in
{
  config.extensions.clusterServices.dns = {
    defaultModule = import ./staticDns.nix;
    roles = [ "hosts" ];

    options.includeNodeNames = mkOption {
      description = "Whether managed node names are added to /etc/hosts.";
      type = bool;
      default = true;
    };

    options.records = mkOption {
      description = "Additional static DNS records written to /etc/hosts.";
      type = attrsOf (
        submodule {
          options = {
            addresses = mkOption {
              description = "Addresses for this record.";
              type = listOf str;
            };
            aliases = mkOption {
              description = "Additional literal names for this record.";
              type = listOf str;
              default = [ ];
            };
          };
        }
      );
      default = { };
      example = {
        "example.com" = {
          addresses = [ "127.0.0.1" ];
        };
      };
    };

    names.provide.dns =
      { entry, settings, ... }:
      let
        roleNodeNames = map (node: node.name) settings.roles.hosts;
        nodeAllowed =
          roleNodeNames == [ ]
          || lib.all (nodeName: builtins.elem nodeName roleNodeNames) entry.nodes;
      in
      entry.addresses != [ ]
      && (entry.nodes == [ ] || settings.includeNodeNames && nodeAllowed);

    options.customEntries = mkOption {
      description = "A list of additional entries that should be added to the ``/etc/hosts`` file.";
      type = attrsOf str;
      default = { };
      example = {
        "example.com" = "127.0.0.1";
      };
    };
  };
}
