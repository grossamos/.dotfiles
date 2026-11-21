# Host-specific config for "mini" (nvidia, different hardware).
{...}: {
  imports = [./hardware-configuration.nix];

  # TODO: nvidia drivers, bootloader, etc.
}
