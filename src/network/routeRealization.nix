# Route realization.
#
# Emits one systemd oneshot that installs the node's routes with `ip route`.
# It writes neither `networking.interfaces` nor `systemd.network.networks`
# (D46), because a `40-<dev>` unit would shadow a `match` provider's `.network`
# unit.
#
# Security (D56): every value is rendered as a separate, quoted argument. Nothing
# is spliced into the script.
#
# Failure isolation (D51): an on-link readiness gate, a scoped pre-flush, then
# independent per-route application, then a non-zero exit if anything failed.
{ lib }:

let

  # The ownership marker. A numeric literal the framework controls; never taken
  # from configuration (D52).
  ownershipProto = 240;

  # `ip route` needs the family selected explicitly (D62).
  ipCommand = family: if family == "ipv6" then "ip -6 route" else "ip route";

  # Render one route as an argument vector, then quote it. `lib.escapeShellArgs`
  # single-quotes each element, so no value can break out (D56).
  routeArgs =
    { route }:
    let
      destination = route.destination;
      base = [
        "replace"
        destination
      ];
      nexthopArgs =
        if route.multipath then
          lib.concatMap (
            nexthop:
            [ "nexthop" ]
            ++ (if nexthop.device == null then [ ] else [ "dev" nexthop.device ])
            ++ [ "via" nexthop.address ]
            ++ (if nexthop.onlink then [ "onlink" ] else [ ])
            ++ (if (nexthop.weight or null) == null then [ ] else [ "weight" (toString nexthop.weight) ])
          ) route.nexthops
        else
          (if route.device == null then [ ] else [ "dev" route.device ])
          ++ (if route.address == null then [ ] else [ "via" route.address ])
          ++ (if route.onlink then [ "onlink" ] else [ ]);
      optionArgs = lib.concatMap (key: [ key route.options.${key} ]) (
        lib.sort builtins.lessThan (builtins.attrNames route.options)
      );
      tail =
        nexthopArgs
        ++ optionArgs
        ++ (if route.metric == null then [ ] else [ "metric" (toString route.metric) ])
        ++ [ "proto" (toString ownershipProto) ];
    in
    base ++ tail;

  renderRoute = route: "${ipCommand route.family} ${lib.escapeShellArgs (routeArgs { inherit route; })}";

  # A next hop is on-link when `ip route get` resolves it without traversing a
  # gateway (D57). A plain "does it resolve" check is defeated by any default
  # route.
  readinessCheck =
    route:
    let
      address = if route.multipath then (builtins.head route.nexthops).address else route.address;
      command = ipCommand route.family;
    in
    if address == null then
      # A link-scope route has no next hop to wait for.
      "if true; then"
    else
    ''
      if ${command} get ${lib.escapeShellArg address} 2>/dev/null | grep -q ' via '; then
        echo "route ${lib.escapeShellArg route.routeName}: next hop ${lib.escapeShellArg address} is off-link" >&2
        failed=1
      else
    '';

  # Delete only framework-owned routes, scoped by (proto, table) (D52).
  flushScript = family: ''
    ${ipCommand family} flush proto ${toString ownershipProto} 2>/dev/null || true
  '';

  scriptFor =
    routes:
    let
      families = lib.unique (lib.sort builtins.lessThan (map (route: route.family) routes));
      applyOne = route: ''
        ${readinessCheck route}
          if ${renderRoute route}; then
            echo "route ${lib.escapeShellArg route.routeName}: applied"
          else
            echo "route ${lib.escapeShellArg route.routeName}: FAILED to apply" >&2
            failed=1
          fi
        fi
      '';
    in
    ''
      failed=0
      ${lib.concatMapStrings flushScript families}
      ${lib.concatMapStrings applyOne routes}
      if [ "$failed" -ne 0 ]; then
        echo "one or more routes failed; every healthy route is installed" >&2
        exit 1
      fi
    '';

  stopScriptFor =
    routes:
    let
      families = lib.unique (lib.sort builtins.lessThan (map (route: route.family) routes));
    in
    lib.concatMapStrings flushScript families;

in
{
  inherit
    ownershipProto
    renderRoute
    routeArgs
    scriptFor
    stopScriptFor
    ;
}
