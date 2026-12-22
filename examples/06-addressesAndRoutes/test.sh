#!/usr/bin/env bash
set -euo pipefail

# Readable checks mirroring the manual test commands in readme.md.

vm0=192.168.122.200
vm1=192.168.122.201
vm2=192.168.122.202

ssh_vm() {
  local host=$1
  shift
  ssh \
    -o 'ConnectTimeout=10' \
    -o 'UserKnownHostsFile=/dev/null' \
    -o 'StrictHostKeyChecking=no' \
    -o 'LogLevel=ERROR' \
    "root@$host" \
    "$@"
}

fail() {
  printf 'test failed: %s\n' "$*" >&2
  exit 1
}

echo "Framework routes on vm0 (filtered by proto 240):"
echo "------------------------------------------------"
routes="$(ssh_vm "$vm0" "ip -4 route show proto 240" | sed 's/[[:space:]]*$//')"
printf '%s\n' "$routes"
echo
echo "Expected:"
echo "  default via 192.168.122.1 dev eth0"
echo "  default via 192.168.122.2 dev eth0 metric 200"
echo "  10.9.0.0/16 via 203.0.113.9 dev eth0 onlink"
echo "  10.50.0.0/16 via 192.168.122.1 dev eth0"
echo "  10.60.0.0/16 dev eth0 scope link"
echo "  10.99.0.0/16 via 192.168.122.1 dev eth0"
echo "All lines are filtered to proto 240; iproute2 omits the matching proto field."
echo

echo "Framework default routes on vm0 (filtered by proto 240):"
echo "---------------------------------------------------------"
defaults="$(ssh_vm "$vm0" "ip -4 route show default proto 240" | sed 's/[[:space:]]*$//')"
printf '%s\n' "$defaults"
echo
echo "Expected:"
echo "  default via 192.168.122.1 dev eth0"
echo "  default via 192.168.122.2 dev eth0 metric 200"
echo "All shown lines are proto 240. A proto dhcp default on another NIC is"
echo "foreign state and is not shown by the proto 240 filter."
echo

echo "VIP ownership (192.168.122.100 on eth0):"
echo "----------------------------------------"
owners=0
for vm in vm0 vm1 vm2; do
  case "$vm" in
    vm0) host="$vm0" ;;
    vm1) host="$vm1" ;;
    vm2) host="$vm2" ;;
  esac
  if ssh_vm "$host" "ip -4 addr show eth0 | grep -q '192.168.122.100/'"; then
    echo "$vm: owns 192.168.122.100"
    owners=$((owners + 1))
  else
    echo "$vm: does not own 192.168.122.100"
  fi
done
echo
echo "Expected: exactly one node owns the VIP; keepalived moves it on failover."
echo

echo "Short node name resolution (getent hosts vm2 on vm0):"
echo "-----------------------------------------------------"
vm2_host="$(ssh_vm "$vm0" "getent hosts vm2")"
printf '%s\n' "$vm2_host"
echo
echo "Expected: 192.168.122.202 vm2"
echo

echo "API answers on the VIP endpoint name (from vm2):"
echo "------------------------------------------------"
api_code="$(ssh_vm "$vm2" "curl -sS -o /dev/null -w '%{http_code}' http://api.example.com:8443/")"
printf '%s\n' "$api_code"
echo
echo "Expected: 200"
echo

echo "====================== automated assertions ======================"
echo

for expected in \
  '^default via 192\.168\.122\.1 dev eth0$' \
  '^default via 192\.168\.122\.2 dev eth0 metric 200$' \
  '^10\.99\.0\.0/16 via 192\.168\.122\.1 dev eth0$' \
  '^10\.60\.0\.0/16 dev eth0 scope link$' \
  '^10\.9\.0\.0/16 via 203\.0\.113\.9 dev eth0 onlink$' \
  '^10\.50\.0\.0/16 via 192\.168\.122\.1 dev eth0$'
do
  grep -Eq "$expected" <<<"$routes" || fail "missing framework route matching: $expected"
done

grep -Eq '^default via 192\.168\.122\.1 dev eth0$' <<<"$defaults" \
  || fail "missing primary framework default route"
grep -Eq '^default via 192\.168\.122\.2 dev eth0 metric 200$' <<<"$defaults" \
  || fail "missing backup framework default route"

[[ "$owners" -eq 1 ]] || fail "expected exactly one VIP owner, found $owners"

grep -Eq '^192\.168\.122\.202[[:space:]]+vm2$' <<<"$vm2_host" \
  || fail "vm2 did not resolve through /etc/hosts to 192.168.122.202"

[[ "$api_code" == "200" ]] || fail "API returned HTTP $api_code instead of 200"

echo "all assertions passed"
