# Simplified OpenTofu-Terranix library with configurable clan abstractions
{ lib, pkgs, config ? {} }:

let
  # Import configuration system
  configLib = import ./config { inherit lib; };
  cfg = configLib.mkConfig config;

  # Import terranix utilities
  terranixLib = import ./terranix/terranix.nix { inherit lib pkgs; };

  # Import pure functions
  pureLib = import ./lib-pure.nix { inherit lib; };
in
{
  # Configuration access
  inherit cfg;

  # Re-export terranix utilities
  inherit (terranixLib)
    evalTerranixModule
    generateTerranixJson
    validateTerranixConfig
    mkTerranixModule
    ;

  # Generate LoadCredential entries for systemd services
  generateLoadCredentials = serviceName: instanceName: credentialMapping:
    lib.mapAttrsToList (
      tfVar: secretName:
      "${tfVar}:${configLib.generateSecretPath cfg serviceName instanceName secretName}"
    ) credentialMapping;

  # Generate terraform.tfvars script content
  generateTfvarsScript = credentialMapping: extraContent: ''
    echo "Generating terraform.tfvars with credentials from $CREDENTIALS_DIRECTORY"
    cat > terraform.tfvars <<EOF
    ${lib.concatStringsSep "\n" (
      lib.mapAttrsToList (
        tfVar: _secretName:
        "${tfVar} = \"$(cat \"$CREDENTIALS_DIRECTORY/${tfVar}\" | tr -d '\\n\\r' | sed 's/\"/\\\\\"/g')\""
      ) credentialMapping
    )}
    ${extraContent}
    EOF
    echo "Generated terraform.tfvars"
  '';

  # Core deployment service function
  mkDeploymentService = {
    serviceName,
    instanceName,
    terranixModule,
    terranixModuleArgs ? {},
    credentialMapping,
    backendType ? cfg.defaultBackend,
    timeoutSec ? "10m",
    dependencies ? [],
  }:
  let
    statePath = configLib.generateStatePath cfg serviceName instanceName;
    configPath = terranixLib.generateTerranixJson {
      module = terranixModule;
      moduleArgs = terranixModuleArgs;
      fileName = "${serviceName}-terranix-${instanceName}.json";
    };
  in
  {
    "${serviceName}-terraform-deploy-${instanceName}" = {
      description = "Deploy ${serviceName} terraform configuration";

      after = dependencies;
      requires = dependencies;
      wantedBy = [ "multi-user.target" ];

      # Only run on configuration changes
      unitConfig = {
        ConditionPathExists = "!${statePath}/.deploy-complete";
      };

      serviceConfig = {
        Type = "oneshot";
        RemainAfterExit = true;
        StateDirectory = baseNameOf statePath;
        WorkingDirectory = statePath;
        TimeoutStartSec = timeoutSec;
        LoadCredential = generateLoadCredentials serviceName instanceName credentialMapping;
      };

      path = with pkgs; [
        opentofu
        curl
        jq
        coreutils
        util-linux
      ];

      script = ''
        # Copy terraform configuration
        cp ${configPath} ./main.tf.json

        # Generate tfvars
        ${generateTfvarsScript credentialMapping ""}

        # Simple local backend
        cat > backend.tf <<EOF
        terraform {
          backend "local" {
            path = "terraform.tfstate"
          }
        }
        EOF

        # Execute terraform
        ${pkgs.opentofu}/bin/tofu init -upgrade
        ${pkgs.opentofu}/bin/tofu plan -var-file=terraform.tfvars -out=tfplan
        ${pkgs.opentofu}/bin/tofu apply -auto-approve tfplan

        # Mark deployment complete
        touch .deploy-complete
      '';
    };
  };

  # Helper scripts for terraform operations
  mkHelperScripts = { serviceName, instanceName }:
    let
      statePath = configLib.generateStatePath cfg serviceName instanceName;
      deploymentServiceName = "${serviceName}-terraform-deploy-${instanceName}";
    in
    [
      (pkgs.writeScriptBin "${serviceName}-tf-status-${instanceName}" ''
        #!${pkgs.bash}/bin/bash
        echo "=== Terraform Status for ${serviceName}-${instanceName} ==="

        if [ -f "${statePath}/.deploy-complete" ]; then
          echo "Deploy status: COMPLETE"
        else
          echo "Deploy status: PENDING"
        fi

        echo ""
        echo "=== Deployment Service Status ==="
        systemctl status ${deploymentServiceName}.service --no-pager || true
      '')
    ];
}