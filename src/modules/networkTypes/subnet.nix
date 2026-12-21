# Built-in `subnet` network type: one CIDR, one address family, gateways and
# routes owned by the network.
{ config, lib, ... }:

let

  mkOption = lib.mkOption;

  attrsOf = lib.types.attrsOf;
  enum = lib.types.enum;
  listOf = lib.types.listOf;
  str = lib.types.str;

  routeOptions = import ../../options/routeOptions.nix { inherit lib; };
  cidr = import ../../network/cidr.nix { inherit lib; };
  routeLib = import ../../network/routes.nix { inherit lib; };

  familyOf = cidr.familyOfAddressType;

  parseCidr =
    { name, value }:
    let
      parsed = cidr.tryParse value;
    in
    if !parsed.success then
      throw "clusterConfig: subnet network '${name}' has invalid cidr '${value}'"
    else
      parsed.value;

  gatewayName = gateway: if builtins.isString gateway then gateway else gateway.gateway;

  validate =
    { name, payload }:
    let
      parsed = parseCidr { inherit name; value = payload.cidr; };
      expectedFamily = familyOf payload.addressType;
      gateways = payload.gateways or { };
      routes = payload.routes or { };
      gatewayViolations = lib.concatMap (
        gatewayName: let
          gateway = gateways.${gatewayName};
          hasIp = (gateway.ip or null) != null;
          hasAddress = (gateway.address or null) != null;
          hasTags = (gateway.tags or [ ]) != [ ];
          count = (if hasIp then 1 else 0) + (if hasAddress then 1 else 0) + (if hasTags then 1 else 0);
          parsedIp = cidr.tryParseAddress {
            family = expectedFamily;
            value = gateway.ip;
          };
        in
        if count != 1 then
          [ "gateway '${gatewayName}' must set exactly one of ip, address, or tags" ]
        else if hasIp && (!parsedIp.success || parsedIp.value.family != expectedFamily) then
          [ "gateway '${gatewayName}' ip '${gateway.ip}' does not match subnet addressType '${payload.addressType}'" ]
        else if hasIp && !(cidr.contains parsed expectedFamily gateway.ip) then
          [ "gateway '${gatewayName}' ip '${gateway.ip}' is outside subnet '${name}' cidr '${payload.cidr}'" ]
        else
          [ ]
      ) (builtins.attrNames gateways);
      routeViolations = lib.concatMap (
        routeName:
        let
          route = routes.${routeName};
          declaredNexthops = route.nexthops or null;
          gatewayRefs =
            [ (route.gateway or null) ]
            ++ (map gatewayName (if declaredNexthops == null then [ ] else declaredNexthops));
          namedRefs = builtins.filter (x: x != null) gatewayRefs;
          dangling = lib.concatMap (
            ref: if gateways ? ${ref} then [ ] else [ "route '${routeName}' references unknown gateway '${ref}'" ]
          ) namedRefs;
          hasGateway = (route.gateway or null) != null;
          hasNexthops = (route.nexthops or null) != null;
          inherit (routeLib.routeOptionViolations { options = route.options or { }; })
            reservedKeys
            unknownKeys
            ;
          destination = route.destination;
          destinationCheck =
            if builtins.isString destination then
              let
                d = cidr.tryParse destination;
              in
              if !d.success then
                [ "route '${routeName}' has invalid destination '${destination}'" ]
              else if d.value.family != expectedFamily then
                [ "route '${routeName}' destination '${destination}' does not match subnet addressType '${payload.addressType}'" ]
              else
                [ ]
            else
              [ ];
        in
        (if hasGateway && hasNexthops then
          [ "route '${routeName}' declares both gateway and nexthops" ]
        else if !hasGateway && !hasNexthops then
          [ "route '${routeName}' declares neither gateway nor nexthops" ]
        else
          [ ])
        ++ (if reservedKeys != [ ] then
          [ "route '${routeName}' sets reserved option(s): ${lib.concatStringsSep ", " reservedKeys}" ]
        else
          [ ])
        ++ (if unknownKeys != [ ] then
          [ "route '${routeName}' sets unknown option(s): ${lib.concatStringsSep ", " unknownKeys}" ]
        else
          [ ])
        ++ dangling ++ destinationCheck
      ) (builtins.attrNames routes);
    in
    if parsed.family != expectedFamily then
      throw "clusterConfig: subnet network '${name}' cidr '${payload.cidr}' is ${parsed.family}, but addressType is '${payload.addressType}'"
    else if gatewayViolations != [ ] then
      throw "clusterConfig: subnet network '${name}': ${lib.concatStringsSep "; " gatewayViolations}"
    else if routeViolations != [ ] then
      throw "clusterConfig: subnet network '${name}': ${lib.concatStringsSep "; " routeViolations}"
    else
      payload;

  validateAddress =
    { network, address }:
    let
      parsed = parseCidr { name = network.name or "<network>"; value = network.cidr; };
      expectedFamily = familyOf network.addressType;
      addressValue = address.address or null;
      parsedAddress = cidr.tryParseAddress {
        family = expectedFamily;
        value = addressValue;
      };
    in
    if !parsedAddress.success || parsedAddress.value.family != expectedFamily then
      throw "clusterConfig: address '${toString addressValue}' in subnet network '${network.name or "<network>"}' is not a valid ${expectedFamily} address"
    else if !(cidr.contains parsed expectedFamily addressValue) then
      throw "clusterConfig: address '${addressValue}' is outside subnet network '${network.name or "<network>"}' cidr '${network.cidr}'"
    else if (address.prefixLength or null) != null && address.prefixLength != parsed.prefixLength then
      throw "clusterConfig: address '${addressValue}' prefix length does not match subnet network '${network.name or "<network>"}' cidr '${network.cidr}'"
    else
      address;

in
{
  config.extensions.networkTypes.subnet = {
    description = "An L3 IPv4 or IPv6 subnet with one CIDR.";
    addressTypes = [ "ipv4" "ipv6" ];

    declarationOptions = {
      addressType = mkOption {
        description = "The concrete address type of this subnet (one family).";
        type = enum [ "ipv4" "ipv6" ];
      };
      cidr = mkOption {
        description = "The subnet CIDR prefix.";
        type = str;
      };
      gateways = mkOption {
        description = "Named gateways on this subnet.";
        type = attrsOf routeOptions.gatewayType;
        default = { };
      };
      routes = mkOption {
        description = "Routes owned by this subnet and inherited by members.";
        type = attrsOf routeOptions.subnetRouteType;
        default = { };
      };
    };

    resolvedOptions = {
      addressType = mkOption { type = enum [ "ipv4" "ipv6" ]; };
      cidr = mkOption { type = str; };
      gateways = mkOption { type = attrsOf routeOptions.gatewayType; default = { }; };
      routes = mkOption { type = attrsOf routeOptions.subnetRouteType; default = { }; };
    };

    membershipOptions = {
      routes = mkOption {
        description = "Per-node overrides for routes inherited from this subnet.";
        type = attrsOf (lib.types.nullOr routeOptions.routePatchType);
        default = { };
      };
    };

    inherit validate validateAddress;

    deriveAddress = { network, address }: {
      prefixLength = (parseCidr { name = network.name or "<network>"; value = network.cidr; }).prefixLength;
    };
  };
}
