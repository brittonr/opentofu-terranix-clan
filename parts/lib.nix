# Core library exports for opentofu-terranix
{
  perSystem = { pkgs, lib, ... }: {
    # Main library function - takes configuration parameters
    legacyPackages.opentofu-terranix = config: import ../lib {
      inherit lib pkgs;
      # Pass configuration for clan abstractions
      inherit config;
    };
  };

  flake = {
    # Flake-level library export for easier consumption
    lib = {
      opentofu-terranix = pkgs: config: import ./lib {
        inherit lib pkgs config;
      };
    };
  };
}