# Plain NixOS network configuration for the example VMs.
#
# This is a standard NixOS configuration — no ClusterConfig features here.
# It is deliberately a separate module so that early examples can add it and
# later examples can drop it once they declare their addresses with the
# ClusterConfig network model instead.
#
# This file is called from ../default.nix like:
#   (import ./machines/staticInterface.nix) { ip = "192.168.122.200"; }

{
  ip, # The static IP address for eth0
}:

# Standard NixOS module function
{ ... }:
{

  # --- Networking ---
  # The VM uses a single interface (eth0) with a static IP for cluster communication.
  # This same interface also reaches the internet via NAT on the host.
  # Using predictable interface names can be unpredictable in VMs (PCI location varies),
  # so we disable them. The interface will be named eth0.
  networking.usePredictableInterfaceNames = true;

  # Single interface with a static IP.
  # This address is used in deployment.targetHost and in the DNS service.
  # Internet access for package downloads goes through the same interface
  # via NAT configured on the host machine (see NAT hint below).
  networking.interfaces."eth0" = {
    ipv4.addresses = [
      {
        address = ip;
        prefixLength = 24;
      }
    ];
  };
  networking.defaultGateway = "192.168.122.1";

  # --- Host NAT Hint ---
  # The VM needs internet access (e.g. to download packages during deployment).
  # Since there is only one interface with a static IP, NAT must be set up on
  # the host machine to forward traffic from the VM's network.
  #
  # On a NixOS host with libvirt, add something like this to your host config:
  #
  #   networking.nat = {
  #     enable = true;
  #     externalInterface = "enp0s3";    # your host's internet-facing interface
  #     internalInterfaces = [ "virbr0" ]; # the libvirt default NAT network
  #   };
  #
  # The exact interface names depend on your host setup. The key point is that
  # traffic from VMs on the virtual network (192.168.122.0/24) is masqueraded
  # through the host's external interface. If your host is not NixOS, configure
  # iptables/nftables masquerading accordingly.

}
