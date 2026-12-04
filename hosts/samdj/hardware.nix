{ ... }:

{
  boot.initrd.availableKernelModules = [
    "virtio_net"
    "virtio_pci"
    "virtio_scsi"
    "virtio_blk"
    "virtio_balloon"
    "ahci"
    "sd_mod"
    "sr_mod"
  ];
  boot.initrd.kernelModules = [ ];
  boot.kernelModules = [
    "kvm-intel"
    "tcp_bbr"
  ];
  boot.extraModulePackages = [ ];

  # Systemd-boot EFI bootloader (Proxmox OVMF UEFI VM)
  boot.loader.systemd-boot.enable = true;
  boot.loader.systemd-boot.configurationLimit = 10;
  boot.loader.efi.canTouchEfiVariables = true;

  # Proxmox QEMU guest agent integration
  services.qemuGuest.enable = true;

  # Compressed in-memory swap alongside disk swap
  zramSwap.enable = true;
}
