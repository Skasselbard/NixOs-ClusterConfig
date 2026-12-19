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

  # Bounded readiness wait (D57). The unit is ordered before network.target and
  # does not order against the per-interface address units, so the address may
  # not exist yet when the unit runs. Retry a bounded number of times.
  readinessAttempts = 50;
  readinessInterval = "0.2";

  # Shell helpers emitted once per script. `wait_for_onlink` returns 0 when the
  # next hop is on-link, 2 when it is off-link (a configuration error, not a
  # race), and 1 when it never became reachable.
  readinessHelpers = ''
    wait_for_device() {
      dev=$1
      tries=$2
      i=0
      while [ "$i" -lt "$tries" ]; do
        if ip link show dev "$dev" >/dev/null 2>&1; then
          return 0
        fi
        i=$((i+1))
        sleep ${readinessInterval}
      done
      return 1
    }

    wait_for_onlink() {
      family=$1
      addr=$2
      tries=$3
      i=0
      while [ "$i" -lt "$tries" ]; do
        if [ "$family" = "ipv6" ]; then
          out=$(ip -6 route get "$addr" 2>/dev/null)
        else
          out=$(ip route get "$addr" 2>/dev/null)
        fi
        if [ $? -eq 0 ]; then
          case "$out" in
            *" via "*) return 2 ;;
            *) return 0 ;;
          esac
        fi
        i=$((i+1))
        sleep ${readinessInterval}
      done
      return 1
    }
  '';

  # A next hop is on-link when `ip route get` resolves it without traversing a
  # gateway (D57). A plain "does it resolve" check is defeated by any default
  # route.
  #
  # A route that states a device is *meant* to be off-link (D42), so the gate
  # for it is the device existing, not on-link resolvability (F6).
  gateScript =
    route:
    let
      routeLabel = lib.escapeShellArg route.routeName;
      nextHops =
        if route.multipath then
          route.nexthops
        else
          [ { inherit (route) address device; } ];
      checkOne =
        nexthop:
        if nexthop.device != null then
          ''
            if ! wait_for_device ${lib.escapeShellArg nexthop.device} ${toString readinessAttempts}; then
              echo "route ${routeLabel}: device ${lib.escapeShellArg nexthop.device} did not appear" >&2
              gate_ok=0
            fi
          ''
        else if nexthop.address == null then
          # A link-scope route has no next hop to wait for.
          ""
        else
          ''
            wait_for_onlink ${route.family} ${lib.escapeShellArg nexthop.address} ${toString readinessAttempts}
            gate_rc=$?
            if [ "$gate_rc" -eq 2 ]; then
              echo "route ${routeLabel}: next hop ${lib.escapeShellArg nexthop.address} is off-link" >&2
              gate_ok=0
            elif [ "$gate_rc" -ne 0 ]; then
              echo "route ${routeLabel}: next hop ${lib.escapeShellArg nexthop.address} did not become reachable" >&2
              gate_ok=0
            fi
          '';
    in
    ''
      gate_ok=1
      ${lib.concatMapStrings checkOne nextHops}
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
        ${gateScript route}
        if [ "$gate_ok" -eq 1 ]; then
          if ${renderRoute route}; then
            echo "route ${lib.escapeShellArg route.routeName}: applied"
          else
            echo "route ${lib.escapeShellArg route.routeName}: FAILED to apply" >&2
            failed=1
          fi
        else
          failed=1
        fi
      '';
    in
    ''
      failed=0
      ${readinessHelpers}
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
