# systemd-networkd match provider. Selects a device by stable hardware
# criteria instead of a kernel interface name.
{ config, lib, clusterlib, ... }:

let
  ip = clusterlib.network.ip;

  criterion = description: lib.mkOption {
    inherit description;
    type = lib.types.nullOr lib.types.str;
    default = null;
  };

in
{
  config.extensions.addressProviders.match = {
    addressTypes = [ "ipv4" "ipv6" ];
    validateDeclaration = ip.requireStandalonePrefix "match";

    node = {
      inputOptions = {
        match = lib.mkOption {
          description = ''
            Stable systemd-networkd match criteria. At least one criterion is
            required.
          '';
          type = lib.types.submodule {
            options = {
              mac = criterion "Match the interface MAC address.";
              permanentMac = criterion "Match the permanent MAC address.";
              path = criterion "Match the device path.";
              driver = criterion "Match the driver name.";
              type = criterion "Match the device type.";
              kind = criterion "Match the device kind.";
            };
          };
          default = { };
        };
      };

      addressOptions = { };

      modules =
        { providerConfig, input, ... }:
        [
          (
            { config, ... }:
            let
              matchConfig = lib.filterAttrs (
                _: value: value != null
              ) {
                MACAddress = providerConfig.${input}.match.mac;
                PermanentMACAddress = providerConfig.${input}.match.permanentMac;
                Path = providerConfig.${input}.match.path;
                Driver = providerConfig.${input}.match.driver;
                Type = providerConfig.${input}.match.type;
                Kind = providerConfig.${input}.match.kind;
              };
            in
            {
              assertions = [
                {
                  assertion = config.systemd.network.enable || config.networking.useNetworkd;
                  message = "address provider 'match.${input}' requires systemd-networkd";
                }
                {
                  assertion = matchConfig != { };
                  message = "address provider 'match.${input}' requires at least one match criterion";
                }
              ];

              systemd.network.networks.${input} = {
                inherit matchConfig;
                addresses = ip.networkdAddresses providerConfig.${input}.addresses;
              };
            }
          )
        ];

      resolve =
        { providerConfig, input, ... }:
        {
          addresses = lib.mapAttrs (_: address: ip.payload address) providerConfig.${input}.addresses;
        };
    };
  };
}
