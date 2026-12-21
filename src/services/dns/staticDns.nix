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
    else if
      (address.addressType or null) == "ipv4"
      || (address.addressType or null) == "ipv6"
    then
      lib.optional (builtins.isString (address.address or null)) address.address
    else
      [ ];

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
