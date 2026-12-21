# Infers one existing address from the current node configuration.
{ lib, clusterlib, ... }:

let
  cidr = clusterlib.network.cidr;

  addressOptions = {
    index = lib.mkOption {
      description = "Zero-based tiebreaker after network address-type/CIDR filtering.";
      type = lib.types.nullOr lib.types.int;
      default = null;
    };
  };

  formatCandidates =
    candidates:
    lib.concatStringsSep ", " (
      lib.imap0 (
        index: candidate:
        "[${toString index}] ${candidate.address}/${toString candidate.prefixLength}"
      ) candidates
    );

in
{
  config.extensions.addressProviders.inference = {
    addressTypes = [ "ipv4" "ipv6" ];

    node = {
      inputOptions = { };
      addressOptions = addressOptions;
      modules = [ ];

      resolve =
        {
          nodeName,
          nodeConfig,
          providerConfig,
          input,
          addressContexts,
          ...
        }:
        let
          interfaces = nodeConfig.networking.interfaces or { };
          interface =
            interfaces.${input} or (throw ''
              inference.${input}: interface '${input}' does not exist on node '${nodeName}'.
              Available interfaces: ${lib.concatStringsSep ", " (builtins.attrNames interfaces)}
            '');

          resolveOne =
            name: address:
            let
              context = addressContexts.${name};
              network = context.network or null;
              addressType = context.addressType;
              networkDefinition = context.networkDefinition or null;
              parsedCidr =
                if networkDefinition == null then null
                else cidr.parse networkDefinition.cidr;
              familyMismatch =
                parsedCidr != null
                && ((if parsedCidr.family == "ipv6" then "ipv6" else "ipv4") != addressType);
              interfaceAddresses =
                if addressType == "ipv4" then
                  interface.ipv4.addresses or [ ]
                else
                  interface.ipv6.addresses or [ ];
              candidates =
                if parsedCidr == null then
                  interfaceAddresses
                else
                  builtins.filter (
                    candidate: cidr.contains parsedCidr parsedCidr.family candidate.address
                  ) interfaceAddresses;
              dhcp = interface.useDHCP or null;
              effectiveDhcp = if dhcp == null then nodeConfig.networking.useDHCP or false else dhcp;
              scopeText =
                if network == null then
                  addressType
                else
                  "${addressType} address within subnet '${network}' (${networkDefinition.cidr})";
              error = message: throw "inference.${input}.addresses.${name}: ${message}";
            in
            if network == null then
              error "standalone inference is not supported; declare inference inside a network membership"
            else if familyMismatch then
              error "network address type '${addressType}' does not match cidr '${networkDefinition.cidr}'"
            else if candidates == [ ] then
              error (
                "expected exactly one ${scopeText}, found none"
                + lib.optionalString effectiveDhcp " (interface uses DHCP; use a name provider for dynamic addresses)"
              )
            else if address.index != null then
              if address.index < 0 || address.index >= builtins.length candidates then
                error "index ${toString address.index} is out of range; found ${formatCandidates candidates}"
              else
                let
                  selected = builtins.elemAt candidates address.index;
                in
                {
                  inherit (selected) address;
                  inherit (address) prefixLength;
                }
            else if builtins.length candidates != 1 then
              error "expected exactly one ${scopeText}, found ${toString (builtins.length candidates)}: ${formatCandidates candidates}"
            else
              let
                selected = builtins.head candidates;
              in
              {
                inherit (selected) address;
                inherit (address) prefixLength;
              };
        in
        {
          addresses = lib.mapAttrs resolveOne providerConfig.${input}.addresses;
        };
    };
  };
}
