# Optional proprietary firmware tree. Not distributed with this repository.
{ lib, ... }:
{
  options.snapdragon.firmware.path = lib.mkOption {
    type = lib.types.nullOr lib.types.path;
    default = null;
    description = "Directory with the vendor firmware (lib/firmware, drivers/...).";
  };
}
