set -e # fail immediately

# Test the address model, the VIP, and the declared routes.

echo "Routes on vm0:"
echo "--------------"
ssh -o 'ConnectTimeout=10' -o 'UserKnownHostsFile=/dev/null' -o 'StrictHostKeyChecking=no' root@192.168.122.200 \
"ip route show proto 240"
echo

echo "Default route is framework-owned (proto 240), not a NixOS gateway:"
echo "------------------------------------------------------------------"
ssh -o 'ConnectTimeout=10' -o 'UserKnownHostsFile=/dev/null' -o 'StrictHostKeyChecking=no' root@192.168.122.200 \
"ip route show default"
echo

echo "The VIP is owned by exactly one node:"
echo "-------------------------------------"
ssh -o 'ConnectTimeout=10' -o 'UserKnownHostsFile=/dev/null' -o 'StrictHostKeyChecking=no' root@192.168.122.200 \
"ip -4 addr show eth0 | grep 192.168.122.100 || echo 'not on vm0'"
ssh -o 'ConnectTimeout=10' -o 'UserKnownHostsFile=/dev/null' -o 'StrictHostKeyChecking=no' root@192.168.122.201 \
"ip -4 addr show eth0 | grep 192.168.122.100 || echo 'not on vm1'"
echo

echo "The API answers on the VIP name:"
echo "--------------------------------"
ssh -o 'ConnectTimeout=10' -o 'UserKnownHostsFile=/dev/null' -o 'StrictHostKeyChecking=no' root@192.168.122.202 \
"curl -sS -o /dev/null -w '%{http_code}\n' http://api.example.com:8443/"
echo
