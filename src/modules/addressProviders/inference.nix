# Infers one existing address from the current node configuration.
{ lib, clusterlib, ... }:

let
  cidr = clusterlib.network.cidr;

  addressOptions = {
    cidr = lib.mkOption {
      description = ''
        Optional CIDR filter for candidate interface addresses. In a network
        membership the network CIDR is used and a leaf cidr is rejected;
        standalone declarations may set it to narrow candidates.
      '';
      type = lib.types.nullOr lib.types.str;
      default = null;
    };

    index = lib.mkOption {
      description = "Zero-based tiebreaker after address-type/CIDR filtering.";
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

    validateDeclaration =
      { placement, declaration, ... }:
      if placement == "network" && (declaration.cidr or null) != null then
        throw "clusterConfig: inference address declarations inside a network must not set cidr; the network supplies it"
      else
        true;

    node = {
      inputOptions = { };
      addressOptions = addressOptions;
      includeAddressTypeOptions = false;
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
              declaredCidr = address.cidr or null;
              cidrValue =
                if networkDefinition != null then networkDefinition.cidr else declaredCidr;
              parsedCidr = if cidrValue == null then null else cidr.parse cidrValue;
              cidrFamily =
                if parsedCidr == null then
                  null
                else if parsedCidr.family == "ipv6" then
                  "ipv6"
                else
                  "ipv4";
              familyMismatch = parsedCidr != null && cidrFamily != addressType;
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
                if network != null then
                  "${addressType} address within subnet '${network}' (${networkDefinition.cidr})"
                else if declaredCidr != null then
                  "${addressType} address within ${declaredCidr}"
                else
                  "${addressType} address on interface '${input}'";
              error = message: throw "inference.${input}.addresses.${name}: ${message}";
              resultFor =
                selected:
                {
                  inherit (selected) address;
                  prefixLength =
                    if network == null then selected.prefixLength else address.prefixLength;
                };
            in
            if familyMismatch then
              error (
                if network != null then
                  "network address type '${addressType}' does not match cidr '${networkDefinition.cidr}'"
                else
                  "address type '${addressType}' does not match cidr '${declaredCidr}' (${cidrFamily})"
              )
            else if candidates == [ ] then
              error (
                "expected exactly one ${scopeText}, found none"
                + lib.optionalString effectiveDhcp " (interface uses DHCP; use a name provider for dynamic addresses)"
              )
            else if address.index != null then
              if address.index < 0 || address.index >= builtins.length candidates then
                error "index ${toString address.index} is out of range; found ${formatCandidates candidates}"
              else
                resultFor (builtins.elemAt candidates address.index)
            else if builtins.length candidates != 1 then
              error "expected exactly one ${scopeText}, found ${toString (builtins.length candidates)}: ${formatCandidates candidates}"
            else
              resultFor (builtins.head candidates);
        in
        {
          addresses = lib.mapAttrs resolveOne providerConfig.${input}.addresses;
        };
    };
  };
}
