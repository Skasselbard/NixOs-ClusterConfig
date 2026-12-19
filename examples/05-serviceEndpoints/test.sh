set -e # fail immediately

# Test that the service endpoint is reachable by its managed name.

echo "Fetch web.example.com from vm0:"
echo "--------------------------------"
ssh -o 'ConnectTimeout=10' -o 'UserKnownHostsFile=/dev/null' -o 'StrictHostKeyChecking=no' root@192.168.122.200 \
"curl -sS -o /dev/null -w '%{http_code}\n' http://web.example.com:8080/"
echo

echo "Fetch the alias web.internal from vm1:"
echo "--------------------------------------"
ssh -o 'ConnectTimeout=10' -o 'UserKnownHostsFile=/dev/null' -o 'StrictHostKeyChecking=no' root@192.168.122.201 \
"curl -sS -o /dev/null -w '%{http_code}\n' http://web.internal:8080/"
echo

echo "Resolve the name from vm2:"
echo "--------------------------"
ssh -o 'ConnectTimeout=10' -o 'UserKnownHostsFile=/dev/null' -o 'StrictHostKeyChecking=no' root@192.168.122.202 \
"getent hosts web.example.com"
echo
