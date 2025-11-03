{
  description = "Standalone OpenTofu-Terranix library for NixOS infrastructure";

  inputs = {
    nixpkgs.url = "github:NixOS/nixpkgs/nixos-unstable";
    flake-parts.url = "github:hercules-ci/flake-parts";
    flake-parts.inputs.nixpkgs-lib.follows = "nixpkgs";

    # System specification - NixOS only
    systems.url = "github:nix-systems/default-linux";
  };

  outputs = inputs@{ flake-parts, systems, ... }:
    flake-parts.lib.mkFlake { inherit inputs; } {
      systems = import systems;

      imports = [
        # Core library exports
        ./parts/lib.nix
        # Development tools and packages
        ./parts/packages.nix
        # Test suite
        ./parts/checks.nix
        # Development shells
        ./parts/devshells.nix
      ];
    };
}