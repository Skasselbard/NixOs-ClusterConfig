#!/usr/bin/env bash
# Validates the active examples: each evaluates, and the route example realizes
# the routes it declares without a NixOS default gateway.
set -euo pipefail

root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"

fail() {
  printf 'example test failed: %s\n' "$*" >&2
  exit 1
}

active=(
  01-simpleCluster
  02-formatScripts
  03-homeManager
  04-secretDeployment
  05-serviceEndpoints
  06-addressesAndRoutes
  08-vms
)

for example in "${active[@]}"; do
  dir="$root/examples/$example"
  [[ -f "$dir/flake.nix" ]] || fail "$example has no flake.nix"
  drv="$(cd "$dir" && nix eval --raw ".#nixosConfigurations.example-vm0.config.system.build.toplevel.drvPath" 2>/dev/null)" \
    || fail "$example does not evaluate"
  [[ "$drv" == *.drv ]] || fail "$example did not produce a drvPath"
  printf 'ok %s\n' "$example"
done

# Example 02 vm0 uses formatScript = null. Its create command must mount the
# existing disko layout instead of skipping the disk phase entirely.
create02="$(cd "$root/examples/02-formatScripts" && nix eval --raw   ".#packages.x86_64-linux.example.vm0.create.text" 2>/dev/null)"   || fail "example 02 vm0 create did not evaluate"
grep -Eq -- '-s /nix/store/[^ ]*-disko-mount' <<<"$create02"   || fail "example 02 vm0 create does not use the disko mount script"
if grep -qF 'skip formatting' <<<"$create02"; then
  fail "example 02 vm0 create still skips mounting"
fi

# Example 06 is the route example. It must realize the routes it declares and
# must not also set a NixOS default gateway (D7, D66).
routes06="$(cd "$root/examples/06-addressesAndRoutes" && nix eval --raw \
  ".#nixosConfigurations.example-vm0.config.systemd.services.clusterconfig-routes.script" 2>/dev/null)" \
  || fail "example 06 has no route unit"

for expected in \
  'ip route replace 0.0.0.0/0 via 192.168.122.1 proto 240' \
  'ip route replace 0.0.0.0/0 via 192.168.122.2 metric 200 proto 240' \
  'ip route replace 10.99.0.0/16 via 192.168.122.1 proto 240' \
  'ip route replace 10.60.0.0/16 dev eth0 proto 240' \
  'ip route replace 10.9.0.0/16 dev eth0 via 203.0.113.9 onlink proto 240' \
  'ip route replace 10.50.0.0/16 via 192.168.122.1 proto 240'
do
  grep -qF "$expected" <<<"$routes06" || fail "example 06 is missing route: $expected"
done

gateway06="$(cd "$root/examples/06-addressesAndRoutes" && nix eval \
  ".#nixosConfigurations.example-vm0.config.networking.defaultGateway" 2>/dev/null)" \
  || fail "example 06 defaultGateway did not evaluate"
[[ "$gateway06" == "null" ]] || fail "example 06 still sets networking.defaultGateway: $gateway06"

# No active example may declare both a framework default route and a NixOS
# default gateway; the framework refuses that combination.
for example in "${active[@]}"; do
  dir="$root/examples/$example"
  gateway="$(cd "$dir" && nix eval ".#nixosConfigurations.example-vm0.config.networking.defaultGateway" 2>/dev/null)" \
    || fail "$example defaultGateway did not evaluate"
  if [[ "$gateway" != "null" ]]; then
    routes="$(cd "$dir" && nix eval --raw \
      ".#nixosConfigurations.example-vm0.config.systemd.services.clusterconfig-routes.script" 2>/dev/null || true)"
    if grep -qF 'ip route replace 0.0.0.0/0' <<<"$routes"; then
      fail "$example declares both a framework default route and networking.defaultGateway"
    fi
  fi
done

printf 'example tests passed\n'
