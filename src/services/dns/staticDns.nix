{
  config,
  lib,
  ...
}:
let
  cfg = config.clusterConfig.clusters.this.services.dns;

  # The DNS service is a name provider. It consumes the filtered provider view
  # rather than reading roles or raw node IPs directly.
  provider = config.clusterConfig.clusters.this.network.nameProviders.dns or { names = { }; };
  names = provider.names.dns or { };

  sortedNames = names: lib.sort builtins.lessThan names;

  addressStrings =
    address:
    if builtins.isString address then
      [ address ]
    else
      lib.optional ((address.ipv4 or null) != null) address.ipv4.address
      ++ lib.optional ((address.ipv6 or null) != null) address.ipv6.address;

  nameLines =
    name:
    entry:
    lib.concatMap (address: map (ip: "${ip} ${name}") (addressStrings address)) (entry.addresses or [ ]);

  namesLines = lib.concatMap (
    name: nameLines name names.${name}
  ) (sortedNames (builtins.attrNames names));

  recordsLines = lib.concatMap (
    name:
    let
      record = cfg.records.${name};
    in
    lib.concatMap (address: [ "${address} ${name}" ]) record.addresses
    ++ lib.concatMap (
      alias: lib.concatMap (address: [ "${address} ${alias}" ]) record.addresses
    ) record.aliases
  ) (sortedNames (builtins.attrNames cfg.records));

  entries = lib.unique (namesLines ++ recordsLines);

in
{
  config.networking.extraHosts = builtins.concatStringsSep "\n" entries;
}
