# Addresses, Providers, HA, and Routes Example

This example replaces hand-written NixOS networking from the earlier examples
with the ClusterConfig network model: a declared subnet, interface addresses,
a keepalived VIP, and subnet-owned routes plus node-local `hostRoutes`.

The earlier examples kept `networking.defaultGateway` from plain NixOS modules;
here the default route is a subnet route owned by the `lan` network.

## Prerequisites

- A Linux host with Nix and flakes enabled.
- Three VMs that you can deploy to:
  - vm0: `192.168.122.200`
  - vm1: `192.168.122.201`
  - vm2: `192.168.122.202`
- One network interface per VM on the libvirt default NAT network (`virbr0`).
- Host NAT, so the VMs can download packages during deployment. See the
  [Simple Cluster example](../01-simpleCluster/readme.md#host-nat).
- The test SSH private key added to your SSH agent:

  ```bash
  ssh-add ../00-exampleConfigs/secrets/sshKey
  ```

## What You Will Learn

- How to declare a subnet network and attach nodes to it
- How to declare addresses with the `interface` provider instead of writing
  `networking.interfaces` by hand
- How to declare cluster-scope addresses (`known`) and a keepalived VIP
- How subnet gateways and routes are declared once and inherited by members
- How node-local `hostRoutes` cover off-link and link-scope escape cases

## The network model

Declare the subnet once at cluster scope. Providers at cluster scope live inside
the network declaration, so the VIP and gateway bookkeeping addresses belong to
the same network as the routes that use them:

```nix
network.networks.subnet.lan = {
  addressType = "ipv4";
  cidr = "192.168.122.0/24";

  gateways = {
    default = { address = "gateway"; };
    backup = { tags = [ "uplink-backup" ]; };
  };

  routes = {
    default = {
      destination = "0.0.0.0/0";
      gateway = "default";
    };
    default-backup = {
      destination = "0.0.0.0/0";
      gateway = "backup";
      metric = 200;
    };
    storage = {
      destination = { network = "storage"; };
      gateway = "default";
    };
  };

  known.addresses.gateway = {
    address = "192.168.122.1";
    tags = [ "uplink" ];
    intents.visibility = "node";
  };
  known.addresses.gateway-backup = {
    address = "192.168.122.2";
    tags = [ "uplink-backup" ];
    intents.visibility = "node";
  };

  keepalived.api = {
    authPass = "example";
    addresses.vip = {
      address = "192.168.122.100";
      tags = [ "api" ];
    };
  };
};

# Destination-only subnet used by the storage route above.
network.networks.subnet.storage = {
  addressType = "ipv4";
  cidr = "10.50.0.0/16";
  tags = [ "storage" ];
};
```

Each node joins `lan` and declares its interface address and VRRP
participation inside that membership:

```nix
machines.vm0.network.networks.lan = {
  interface.eth0.addresses.primary = {
    address = "192.168.122.200";
  };

  keepalived.api = {
    interface = "eth0";
  };
};
```

The `interface` provider writes `networking.interfaces.eth0` for you. The
network supplies the address type and `prefixLength = 24`; the declaration must
not repeat them.

## The VIP and endpoint

The keepalived VIP becomes a cluster address in the `lan` network. The API
endpoint selects it and binds a wildcard listener because the VIP can move:

```nix
endpoints.exposes.ip.http = {
  address = { cluster = "vip"; };
  bind = "any";
};
```

`bind = "any"` normalizes to a family map with `ipv4.address = "0.0.0.0"`,
which the API service module uses as its listener address.

## Routes

Routes are owned by the subnet network type, not a framework-global
`network.routes` option:

- `gateway = "default"` names an entry in the subnet's `gateways` map.
- Gateways may be a literal `{ ip = "..."; }`, a same-network address name
  (`{ address = "gateway"; }`), or a same-network tag selector
  (`{ tags = [ "uplink-backup" ]; }`).
- Every node that declares membership in `lan` inherits the subnet's routes.
- A membership may disable or patch an inherited route:

  ```nix
  routes.default = null;             # do not inherit this route
  routes.storage = { metric = 300; }; # patch it for this node
  ```

- The default route remains framework-owned (`proto 240`); no NixOS
  `networking.defaultGateway` is set.

### Node-local routes with `hostRoutes`

Routes that need a literal off-link next hop, a specific device, or a
link-scope device-only form are intentionally outside the cluster-network
model. Declare them under `hostRoutes`:

```nix
machines.vm0.network.hostRoutes = {
  lab = {
    destination = "10.99.0.0/16";
    via = { ip = "192.168.122.1"; };
  };
  offlink = {
    destination = "10.9.0.0/16";
    via = { ip = "203.0.113.9"; device = "eth0"; };
  };
  local = {
    destination = "10.60.0.0/16";
    via = { device = "eth0"; }; # link-scope, not a gateway
  };
};
```

`onlink` is derived for an off-link literal next hop with a device. Link-scope
routes need no next hop. The framework realizes subnet routes and host routes in
one systemd oneshot, with scoped cleanup, readiness checks, per-route failure
isolation, and the existing duplicate/own-subnet/default-gateway guards.

## Deployment

The three VMs from the previous example are already installed. Deploy the new
configuration to them:

```bash
nix run .#example.vm0.deploy
nix run .#example.vm1.deploy
nix run .#example.vm2.deploy
```

Or use the helper script: `bash deploy.sh`

`deploy` runs `nixos-rebuild switch` on each existing target. No ISO build, boot,
or reinstall is needed.

## Test

Verify the routes, the VIP, and the API:

```bash
# The framework-owned routes on vm0
ssh root@192.168.122.200 "ip route show proto 240"

# The default route is framework-owned, not a NixOS gateway
ssh root@192.168.122.200 "ip route show default"

# The VIP is owned by exactly one node
ssh root@192.168.122.200 "ip -4 addr show eth0 | grep 192.168.122.100"
ssh root@192.168.122.201 "ip -4 addr show eth0 | grep 192.168.122.100"

# The API answers on the VIP name
ssh root@192.168.122.202 "curl -sS -o /dev/null -w '%{http_code}\\n' http://api.example.com:8443/"
```

Or run all tests: `bash test.sh`

## What's Next

- [Example 07](../07-kubernetes/) — Kubernetes (deferred to a later phase)
- [Example 05](../05-serviceEndpoints/) — the previous example

## Further Reading

- [Routes](../../doc/Routes.md)
- [Node addresses](../../doc/NodeAddresses.md)
- [Address providers](../../doc/AddressProviders.md)
- [Cluster networks](../../doc/ClusterNetworks.md)
- [Service endpoints](../../doc/ServiceEndpoints.md)
