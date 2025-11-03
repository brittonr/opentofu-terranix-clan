# Test suite and validation checks
{
  perSystem = { pkgs, lib, config, ... }: {
    checks = {
      # Basic library loading test
      lib-loads = pkgs.runCommand "test-lib-loads" {} ''
        echo "Testing library loads correctly..."
        ${pkgs.nix}/bin/nix eval --file ${../lib} --json >/dev/null
        echo "✓ Library loads successfully"
        touch $out
      '';

      # Flake evaluation test
      flake-check = pkgs.runCommand "test-flake-eval" {} ''
        echo "Testing flake evaluation..."
        cd ${../.}
        ${pkgs.nix}/bin/nix flake check --no-build
        echo "✓ Flake evaluates successfully"
        touch $out
      '';
    };
  };
}