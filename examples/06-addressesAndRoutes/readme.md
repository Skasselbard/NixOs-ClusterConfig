# Addresses, Providers, HA, and Routes Example

This example replaces the hand-written NixOS networking from the earlier
examples with the ClusterConfig network model: declared addresses, address
providers, a keepalived VIP, and declared routes.

It is the first example that uses `network.routes`. The earlier examples kept
`networking.defaultGateway` from vanilla NixOs modules; here the default route is a declared ClusterConfig route.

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

- How to declare an address with the `interface` provider instead of writing
  `networking.interfaces` by hand
- How to declare an address the framework must not configure (`known`)
- How a keepalived VIP becomes a cluster address
- How to declare routes, and why a route is not an address provider
- How a route names its next hop: literal, named address, or tag
- How a cluster route is declared once and inherited
- How a named cluster network replaces a repeated CIDR

## What changed from the previous example

Example 05 taught service endpoints and names. This example teaches the address
model underneath them, and adds routes.

The most visible change: **`staticInterfaces` is no longer imported.** Examples
01–05 added
[`00-exampleConfigs/machines/staticInterface.nix`](../00-exampleConfigs/machines/staticInterface.nix)
next to `machines.vmN`, so the reader saw plain NixOS networking. Here the
addresses are declared with the ClusterConfig network model, and the `interface`
provider writes `networking.interfaces.eth0` for us.

The second visible change: **`networking.defaultGateway` is gone.** The default
route is now a declared route.

## Start from what you already know

Without ClusterConfig, this is what you would write:

```nix
networking.interfaces."eth0".ipv4.addresses = [
  { address = "192.168.122.200"; prefixLength = 24; }
];
networking.defaultGateway = "192.168.122.1";
```

That still works, and it is what examples 01–05 do. It has two limits:

- The route names a **literal** next hop. If the gateway address moves, the
  route does not follow.
- The route is written **per machine**. There is no way to declare it once for
  the cluster.

## The address model

The address is declared instead of written:

```nix
network.interface.eth0.addresses.primary = {
  ipv4 = {
    address = "192.168.122.200";
    prefixLength = 24;
  };
};
```

The `interface` provider writes `networking.interfaces.eth0` for you. The
address is now a named entry the rest of the cluster can refer to.

The gateway is a `known` address: the framework does not configure it, it only
knows about it so a route can name it.

```nix
network.known.addresses.gateway = {
  ipv4 = {
    address = "192.168.122.1";
    prefixLength = 24;
  };
  tags = [ "uplink" ];
  intents.visibility = "node";
};
```

`intents.visibility = "node"` keeps the gateway out of DNS. It is a next hop,
not a service.

## The VIP

A keepalived virtual router is declared at cluster scope, and each participating
node joins it:

```nix
# cluster scope
network.keepalived.api = {
  authPass = "example";
  addresses.vip = {
    ipv4 = { address = "192.168.122.100"; prefixLength = 24; };
    tags = [ "api" ];
  };
};

# node scope
network.keepalived.api = {
  interface = "eth0";
};
```

The VIP becomes a cluster address. The API endpoint binds to it:

```nix
endpoints.exposes.ip.http = {
  address = { cluster = "vip"; };
  bind = "any";
};
```

`bind = "any"` because the VIP moves between nodes. The endpoint resolver
normalizes it to `bind.ipv4.address = "0.0.0.0"`, which the API service module
uses as its listener address.

## Routes

A route is declared at `network.routes.<name>`. It is not an address provider:
it does not create an address, and an address provider does not own routes.

```nix
network.routes = {

  # The default route, via the named gateway address.
  default = {
    destination = "0.0.0.0/0";
    via = { address = "gateway"; };
  };

  # A backup default route, by preference.
  default-backup = {
    destination = "0.0.0.0/0";
    via = { tags = [ "uplink-backup" ]; };
    metric = 200;
  };

  # The smallest possible step: a literal next hop.
  lab = {
    destination = "10.99.0.0/16";
    via = "192.168.122.1";
  };

  # An off-link next hop. The device must be stated.
  offlink = {
    destination = "10.9.0.0/16";
    via = { ip = "203.0.113.9"; device = "eth0"; };
  };

  # A link-scope route: no next hop, just a device.
  local = {
    destination = "10.60.0.0/16";
    via = { device = "eth0"; };
  };

};
```

### The `via` forms

| Form | Meaning |
| --- | --- |
| `via = "192.168.122.1";` | shorthand for `{ ip = "192.168.122.1"; }` |
| `via = { ip = "203.0.113.9"; };` | literal next hop; the kernel resolves the device |
| `via = { address = "gateway"; };` | named next hop; the kernel resolves the device |
| `via = { tags = [ "uplink-backup" ]; };` | tag next hop; the kernel resolves the device |
| `via = <one of the above> // { device = "eth0"; };` | the link that must carry the next hop |
| `via = { device = "eth0"; };` | no next hop; a link-scope route |

`ip` and `address` are different things:

- **`ip`** is a literal next-hop address — a value you write down. It is the only
  form that can carry a `device`, which an off-link next hop requires.
- **`address`** is an address entry name under `network.addresses.ip` — a
  reference the framework resolves.

### `onlink` is derived

The kernel requires `onlink` exactly when a device is stated and the next hop is
outside that device's prefixes. The framework emits it for you:

```nix
via = { ip = "203.0.113.9"; device = "eth0"; };
# becomes: ip route replace 10.9.0.0/16 dev eth0 via 203.0.113.9 onlink proto 240
```

### A cluster route

A route declared at cluster scope is realized by every node whose `via` selector
resolves:

```nix
# cluster scope
network = {
  networks.storage = {
    cidrs = [ "10.50.0.0/16" ];
    tags = [ "storage" ];
  };

  routes.storage = {
    destination = { network = "storage"; };
    via = { address = "gateway"; };
  };
};
```

`destination = { network = "storage"; }` names a cluster network instead of
repeating the CIDR. The route is declared once and inherited.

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
ssh root@192.168.122.202 "curl -sS -o /dev/null -w '%{http_code}\n' http://api.example.com:8443/"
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
