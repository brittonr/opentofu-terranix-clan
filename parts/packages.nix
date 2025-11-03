# Development packages and tools
{
  perSystem = { pkgs, ... }: {
    packages = {
      # OpenTofu package (re-export for convenience)
      default = pkgs.opentofu;
      opentofu = pkgs.opentofu;

      # Validation tools
      validate = pkgs.writeScriptBin "validate-config" ''
        #!${pkgs.bash}/bin/bash
        echo "Validating opentofu-terranix configurations..."
        # Add validation logic here
      '';
    };
  };
}