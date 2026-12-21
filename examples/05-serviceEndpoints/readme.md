# Service Endpoints and Names Example

This example declares a cluster service with an endpoint, and lets the cluster
publish the endpoint's name. It is the first example where a service's address
is not written down by hand.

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

- How a cluster service declares an **endpoint** it offers
- How an endpoint is bound to an address
- How the cluster derives a **canonical name** and **aliases** for an endpoint
- How the DNS service publishes those names to `/etc/hosts`
- Why the service module never writes its own address down

## Result

After deployment:

- Every VM resolves `web.example.com` and `web.internal` to the three VM
  addresses.
- Every VM runs a small HTTP server on port `8080`, bound to its own resolved
  endpoint address (`192.168.122.200` on vm0, `192.168.122.201` on vm1,
  `192.168.122.202` on vm2).
- `curl http://web.example.com:8080/` works from any VM.
- `curl http://127.0.0.1:8080/` from a VM is expected to fail: the service is
  bound to its endpoint address, not to loopback. This is intentional; see
  [Why `localhost` does not work](#why-localhost-does-not-work).

## What changed from the previous example

Example 04 taught secrets. This example teaches how a service says *what it offers* and *under which name*, without
anyone writing an IP address into the service.

The address itself is still plain NixOS configuration, in
[`00-exampleConfigs/machines/staticInterface.nix`](../00-exampleConfigs/machines/staticInterface.nix).
`inference` reads it so the cluster knows about it. The entry is deliberately
named `primary`; the endpoint binding below uses `{ node = "primary"; }`, so
the names must match.

## The service module

`webModule` below is ordinary NixOS module code. It is not itself the cluster
service: a cluster service is registered as a ClusterConfig module under
`extensions.clusterServices` (next section).

`config.clusterConfig` is available to the per-node NixOS module because it was already resolved by NixOs ClusterConfig.

```nix
webModule =
  { config, pkgs, ... }:
  let
    endpoint = config.clusterConfig.clusters.this.services.web.endpoints.exposes.ip.http;
    bind = endpoint.servingNodes.${config.networking.hostName}.bind;
    address = bind.ipv4.address;
    port = endpoint.port;
  in
  {
    systemd.services.web = {
      wantedBy = [ "multi-user.target" ];
      after = [ "network.target" ];
      serviceConfig = {
        ExecStart = "${pkgs.python3}/bin/python3 -m http.server ${toString port} --bind ${address}";
        DynamicUser = true;
      };
    };

    networking.firewall.allowedTCPPorts = [ port ];
  };
```

The module reads `address` and `port` from the endpoint. It never writes them
down, so the address can move without editing the service. The endpoint
resolver turns each bind declaration into a normalized listener binding,
`{ mode; ipv4 = { address; }; ipv6 = { address; }; }`. The module uses
`bind.ipv4.address` because this HTTP service is IPv4-only; an IPv6 service
would use `bind.ipv6.address`. `mode` keeps the semantic distinction between
`"any"`, `"loopback"`, and an explicit address for services that need it.

### Why `localhost` does not work

The endpoint defaults `bind` to the same node address it advertises. On vm0,
the service therefore listens on `192.168.122.200:8080`, not on
`127.0.0.1:8080`:

```text
LISTEN 0 5 192.168.122.200:8080 0.0.0.0:*
```

`127.0.0.1` is the loopback interface; it is a different local address from
`192.168.122.200`. A socket bound to one address does not accept connections
sent to the other, so `curl http://127.0.0.1:8080/` fails on the VM. The
firewall setting only permits the port; it does not make the service listen on
more addresses.

This is intentional. Binding to the advertised endpoint address means the
listener matches what the cluster publishes, the same service module works on
every node without hard-coded addresses, and the service is not exposed on
unintended interfaces. Use the endpoint name or address instead:

```bash
curl http://web.example.com:8080/
curl http://192.168.122.200:8080/
```

The default is deliberately specific. `bind = "any"` would also make
`localhost` work, but it listens on every local interface. The
[extra exercise](#extra-exercise-bind-modes) compares the available bind modes.

## The endpoint catalogue

This is the service maintainer's side. The snippet registers the `web` service
type and belongs in a module in NixOs ClusterConfig's `modules` list, next to the
framework modules:

```nix
clusterConfigFlake.lib.buildCluster {
  modules = [
    # ...
    ({ ... }: {
      extensions.clusterServices.web = {
        defaultModule = webModule; # from above
        roles = [ "server" ];

        endpoints.exposes.ip.http = {
          required = true;
          servingRoles = [ "server" ];
          name = {
            canonical = true;
            prefix = null;
            aliases = [ "web.internal" ];
          };
          protocol = "tcp";
          port = 8080;
        };
      };
    })
  ];
}
```

The complete registration path is `extensions.clusterServices.web` on a module
passed to `buildCluster { modules = [ ... ]; }`. It defines what the service
offers. The cluster user's side — selecting nodes and binding the endpoint — is
under `domain.clusters.example.services.web` in the next section.

- `defaultModule` is the NixOS module every selected node receives.
- `roles` are the roles a node can be assigned to.
- `endpoints.exposes.ip.http` is the endpoint catalogue entry: an `ip` endpoint
  named `http`, on port `8080`.
- `name.canonical = true` derives the canonical name from the service name and
  the cluster FQDN: `web.example.com`.
- `name.aliases` adds literal names, here `web.internal`.

## Binding the endpoint

This is the cluster user's side. If you don't maintain a service, this part is the only one you will be exposed to. ClusterService config lives under
`domain.clusters.example.services` and decides
which nodes serve the endpoint and which address it binds:

```nix
domain = {
  suffix = "com";
  clusters.example = {
    services.web = {
      selectors = [ filters.clusterMachines ];
      roles.server = [ filters.clusterMachines ];

      endpoints.exposes.ip.http = {
        address = { node = "primary"; };
      };
    };
    #...
  };
};
```

`address = { node = "primary"; }` selects the address named `primary`. That
name is not arbitrary: each machine in this example declares it as
`network.ipv4.inference.eth0.addresses.primary` in its `network` block. The endpoint
binding and the inference declaration must use the same name.
Other binding methods (namely tags) are available as well; the
[extra exercise](#extra-exercise-bind-modes) below compares the bind modes.

The endpoint resolves one target per serving node, and the DNS service publishes
the name for all of them.

## Deployment

Deploy the new configuration to the three example VM's:

```bash
nix run .#example.vm0.deploy
nix run .#example.vm1.deploy
nix run .#example.vm2.deploy
```

Or use the helper script: `bash deploy.sh`

`deploy` runs `nixos-rebuild switch` on each existing target. No ISO build, boot,
or reinstall is needed.

## Test

Verify that the endpoint name resolves and the service answers:

```bash
# From vm0, fetch the canonical name
ssh root@192.168.122.200 "curl -sS -o /dev/null -w '%{http_code}\n' http://web.example.com:8080/"

# From vm1, fetch the alias
ssh root@192.168.122.201 "curl -sS -o /dev/null -w '%{http_code}\n' http://web.internal:8080/"

# From vm2, resolve the name
ssh root@192.168.122.202 "getent hosts web.example.com"
```

Or run all tests: `bash test.sh`

## Extra Exercise: Bind Modes

The example leaves `bind` unset, so each node listens on its selected endpoint
address. This is the intended default. To try a different bind mode, edit the
commented `bind` lines in `flake.nix` under
`domain.clusters.example.services.web.endpoints.exposes.ip.http`, uncomment
exactly one, and redeploy all three VMs:

```bash
bash deploy.sh
```

The framework resolves each bind mode into `bind.ipv4.address`, which the
service module passes to Python's `--bind` argument:

| `bind` mode | Value in `flake.nix` | Listener on vm0 | From vm0: `curl 127.0.0.1:8080` | From vm0: `curl 192.168.122.200:8080` | From vm1: `curl web.example.com:8080` |
| --- | --- | --- | --- | --- | --- |
| Default endpoint address | omit `bind` | `192.168.122.200:8080` | fails (`000`) | `200` | `200` |
| Named local address | `{ address = "primary"; }` | `192.168.122.200:8080` | fails (`000`) | `200` | `200` |
| Wildcard | `"any"` | `0.0.0.0:8080` | `200` | `200` | `200` |
| Tag selector | `{ tags = [ "web" ]; }` | `192.168.122.200:8080` | fails (`000`) | `200` | `200` |
| Loopback only | `"loopback"` | `127.0.0.1:8080` | `200` | fails (`000`) | fails (`000`) |

A failed connection writes `000` from `curl ... -w '%{http_code}\n'` and exits
with code 7. `web.example.com` still resolves to the three node endpoint
addresses in every mode; only the local listener changes.

Use these commands to observe the result. `ss` shows what the kernel actually
bound:

```bash
# Listener address on every VM
for ip in 192.168.122.200 192.168.122.201 192.168.122.202; do
  echo "== $ip =="
  ssh root@"$ip" "ss -ltn | grep ':8080'"
done

# Loopback probe on vm0
ssh root@192.168.122.200 \
  "curl -sS --max-time 2 -o /dev/null -w '%{http_code}\n' http://127.0.0.1:8080/"

# Endpoint address probe on vm0
ssh root@192.168.122.200 \
  "curl -sS --max-time 2 -o /dev/null -w '%{http_code}\n' http://192.168.122.200:8080/"

# Managed name probe from vm1
ssh root@192.168.122.201 \
  "curl -sS --max-time 2 -o /dev/null -w '%{http_code}\n' http://web.example.com:8080/"
```

Notes:

- The named and tag modes target the same address here because each node's
  `primary` inference address carries the `web` tag. They are separate
  selectors, not separate addresses.
- `"any"` uses `0.0.0.0`, so it listens on every IPv4 interface including
  loopback. This is convenient for local probes but broader than the endpoint
  address.
- `"loopback"` makes the service unreachable through its endpoint name and
  node address. It illustrates that `bind` controls the listener while
  `address` and names still describe the endpoint consumers should use.

## What's Next

- [Example 06](../06-addressesAndRoutes/) — address providers, HA, and routes
- [Example 04](../04-secretDeployment/) — the previous example

## Further Reading

- [Cluster services](../../doc/ClusterServices.md)
- [Service endpoints](../../doc/ServiceEndpoints.md)
- [Node addresses](../../doc/NodeAddresses.md)
- [Address providers](../../doc/AddressProviders.md)
