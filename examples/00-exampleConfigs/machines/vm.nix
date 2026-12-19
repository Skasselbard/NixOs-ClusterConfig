# VM machine configuration template.
#
# This is a standard NixOS configuration — no ClusterConfig features here.
# It is parameterized so each VM can have a different disk device.
#
# Networking is deliberately NOT here: it lives in ./staticInterface.nix so that
# early examples can add it and later examples can drop it once they declare
# their addresses with the ClusterConfig network model instead.
#
# This file is called from ../default.nix like:
#   (import ./machines/vm.nix) { osDevicePath = "/dev/disk/by-id/virtio-OS"; }

{
  # Function parameters — these differ per VM instance
  osDevicePath,
  # The disk device path for the OS installation
  # In libvirt: configure a VirtIO disk with Serial "OS",
  # then it appears as /dev/disk/by-id/virtio-OS.
}:

# Standard NixOS module function
{ config, lib, ... }:
{

  imports = [ ./vm-hardware-configuration.nix ];

  system.stateVersion = "26.05";

  # --- Boot configuration ---
  boot.loader.efi.canTouchEfiVariables = true;
  boot.loader.systemd-boot.enable = true;

  # Enable flakes (required for ClusterConfig to work)
  nix.extraOptions = "experimental-features = nix-command flakes";

  # --- SSH ---
  # Enable SSH so we can deploy to this machine remotely.
  services.openssh.enable = true;
  networking.firewall.allowedTCPPorts = config.services.openssh.ports;

  # --- Disk partitioning (disko) ---
  # Disko is used for declarative partitioning.
  # This config defines a simple GPT layout with an EFI system partition and a root partition.
  # See: https://github.com/nix-community/disko/blob/master/example/simple-efi.nix
  disko = {
    devices = {
      disk = {
        main = {
          device = osDevicePath;
          type = "disk";
          content = {
            type = "gpt";
            partitions = {
              ESP = {
                type = "EF00";
                size = "500M";
                content = {
                  type = "filesystem";
                  format = "vfat";
                  mountpoint = "/boot";
                };
              };
              root = {
                size = "100%";
                content = {
                  type = "filesystem";
                  format = "ext4";
                  mountpoint = "/";
                };
              };
            };
          };
        };
      };
    };
  };

}
