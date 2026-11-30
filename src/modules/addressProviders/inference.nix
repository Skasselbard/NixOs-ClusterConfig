# Infers one existing address from the current node configuration.
{ lib, clusterlib, ... }:

let
  cidr = clusterlib.network.cidr;

  addressOptions = {
    family = lib.mkOption {
      description = "The address family to infer. Inferred from cidr when omitted.";
      type = lib.types.nullOr (lib.types.enum [ "ipv4" "ipv6" ]);
      default = null;
    };

    cidr = lib.mkOption {
      description = "Restrict candidates to addresses inside this CIDR.";
      type = lib.types.nullOr lib.types.str;
      default = null;
    };

    index = lib.mkOption {
      description = "Zero-based tiebreaker after family and CIDR filtering.";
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
    type = "ip";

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
              parsedCidr = if address.cidr == null then null else cidr.parse address.cidr;
              family =
                if address.family != null then
                  address.family
                else if parsedCidr != null then
                  parsedCidr.family
                else
                  throw "inference.${input}.addresses.${name}: family is required when cidr is omitted";
              familyMismatch =
                parsedCidr != null && address.family != null && address.family != parsedCidr.family;
              interfaceAddresses =
                if family == "ipv4" then
                  interface.ipv4.addresses or [ ]
                else
                  interface.ipv6.addresses or [ ];
              candidates =
                if parsedCidr == null then
                  interfaceAddresses
                else
                  builtins.filter (candidate: cidr.contains parsedCidr family candidate.address) interfaceAddresses;
              dhcp = interface.useDHCP or null;
              effectiveDhcp = if dhcp == null then nodeConfig.networking.useDHCP or false else dhcp;
              scopeText =
                if address.cidr == null then
                  "${family}"
                else
                  "${family} address within ${address.cidr}";
              error = message: throw "inference.${input}.addresses.${name}: ${message}";
            in
            if familyMismatch then
              error "cidr '${address.cidr}' is ${parsedCidr.family}, but family is ${address.family}"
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
                if family == "ipv4" then
                  {
                    ipv4 = {
                      inherit (selected) address prefixLength;
                    };
                    ipv6 = null;
                  }
                else
                  {
                    ipv4 = null;
                    ipv6 = {
                      inherit (selected) address prefixLength;
                    };
                  }
            else if builtins.length candidates != 1 then
              error "expected exactly one ${scopeText}, found ${toString (builtins.length candidates)}: ${formatCandidates candidates}"
            else
              let
                selected = builtins.head candidates;
              in
              if family == "ipv4" then
                {
                  ipv4 = {
                    inherit (selected) address prefixLength;
                  };
                  ipv6 = null;
                }
              else
                {
                  ipv4 = null;
                  ipv6 = {
                    inherit (selected) address prefixLength;
                  };
                };
        in
        {
          addresses = lib.mapAttrs resolveOne providerConfig.${input}.addresses;
        };
    };
  };
}
