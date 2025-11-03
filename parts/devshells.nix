# Development shells
{
  perSystem = { pkgs, ... }: {
    devShells.default = pkgs.mkShell {
      name = "opentofu-terranix-dev";

      packages = with pkgs; [
        # Core tools
        opentofu
        jq
        curl

        # Nix development tools
        nix
        nixfmt-rfc-style

        # Development utilities
        tree
        git
      ];

      shellHook = ''
        echo "OpenTofu-Terranix development environment"
        echo "Available commands:"
        echo "  nix build .#packages.validate     # Validation tools"
        echo "  nix develop                      # This shell"
      '';
    };
  };
}