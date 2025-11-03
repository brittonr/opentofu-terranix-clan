# Minimal OpenTofu-Terranix library with only essential functions
{ lib, pkgs }:

let
  # Configuration defaults (can be overridden)
  defaultConfig = {
    varsPath = "/run/secrets/vars";
    stateBasePath = "/var/lib";
    garageEndpoint = "http://127.0.0.1:3900";
    garageBucketName = "terraform-state";
  };

  # Helper to generate state directory path
  mkStateDir =
    serviceName: instanceName: config:
    "${config.stateBasePath or defaultConfig.stateBasePath}/${serviceName}-${instanceName}-terraform";

  # Helper to generate clan vars path
  mkVarsPath =
    serviceName: instanceName: secretName: config:
    "${config.varsPath or defaultConfig.varsPath}/${serviceName}-${instanceName}/${secretName}";

in
rec {
  # Evaluate terranix module and return terraform JSON
  evalTerranixModule =
    {
      module,
      moduleArgs ? { },
    }:
    let
      evaluatedModule = import module ({ inherit lib; } // moduleArgs);
    in
    evaluatedModule;

  # Generate terranix JSON configuration file
  generateTerranixJson =
    {
      module,
      moduleArgs ? { },
      fileName ? "terraform.json",
      validate ? true,    # Compatibility parameter
      debug ? false,      # Compatibility parameter
    }:
    let
      config = evalTerranixModule { inherit module moduleArgs; };
      configJson = builtins.toJSON config;
    in
    pkgs.writeText fileName configJson;

  # Generate LoadCredential entries for systemd services
  generateLoadCredentials =
    serviceName: instanceName: credentialMapping:
    lib.mapAttrsToList (
      tfVar: secretName: "${tfVar}:${mkVarsPath serviceName instanceName secretName defaultConfig}"
    ) credentialMapping;

  # Generate activation script for config change detection
  mkActivationScript =
    {
      serviceName,
      instanceName,
      terraformConfigPath ? null,
      terranixModule ? null,
      terranixModuleArgs ? { },
      config ? defaultConfig,
    }:
    let
      configPath =
        if terranixModule != null then
          generateTerranixJson {
            module = terranixModule;
            moduleArgs = terranixModuleArgs;
            fileName = "${serviceName}-terranix-${instanceName}.json";
          }
        else if terraformConfigPath != null then
          terraformConfigPath
        else
          throw "mkActivationScript: Either terraformConfigPath or terranixModule must be provided";

      stateDir = mkStateDir serviceName instanceName config;
    in
    {
      text = ''
        echo "Checking for ${serviceName} terraform configuration changes..."
        mkdir -p ${stateDir}

        CURRENT_CONFIG_HASH=$(sha256sum ${configPath} | cut -d' ' -f1)
        LAST_DEPLOY_HASH=$(cat ${stateDir}/.last-deploy-hash 2>/dev/null || echo "")

        if [ "$CURRENT_CONFIG_HASH" != "$LAST_DEPLOY_HASH" ]; then
          echo "Terraform configuration changed - clearing deploy flag"
          rm -f ${stateDir}/.deploy-complete
        fi
      '';
      deps = [ "setupSecrets" ];
    };

  # Core deployment service
  mkDeploymentService =
    {
      serviceName,
      instanceName,
      terraformConfigPath ? null,
      terranixModule ? null,
      terranixModuleArgs ? { },
      credentialMapping,
      dependencies ? [ ],
      backendType ? "local",
      timeoutSec ? "10m",
      preTerraformScript ? "",
      postTerraformScript ? "",
      customHealthCheck ? null,
      config ? defaultConfig,
    }:
    let
      stateDir = mkStateDir serviceName instanceName config;
      configPath =
        if terranixModule != null then
          generateTerranixJson {
            module = terranixModule;
            moduleArgs = terranixModuleArgs;
            fileName = "${serviceName}-terranix-${instanceName}.json";
          }
        else if terraformConfigPath != null then
          terraformConfigPath
        else
          throw "mkDeploymentService: Either terraformConfigPath or terranixModule must be provided";

      backendScript =
        if backendType == "s3" then
          ''
            # S3 backend configuration
            export AWS_ACCESS_KEY_ID=$(cat /var/lib/garage-terraform-${instanceName}/access_key_id)
            export AWS_SECRET_ACCESS_KEY=$(cat /var/lib/garage-terraform-${instanceName}/secret_access_key)

            cat > backend.tf <<EOF
            terraform {
              backend "s3" {
                endpoint = "${config.garageEndpoint or defaultConfig.garageEndpoint}"
                bucket = "${config.garageBucketName or defaultConfig.garageBucketName}"
                key = "${serviceName}/${instanceName}/terraform.tfstate"
                region = "garage"
                skip_credentials_validation = true
                skip_metadata_api_check = true
                skip_region_validation = true
                force_path_style = true
              }
            }
            EOF
          ''
        else
          ''
            # Local backend
            cat > backend.tf <<EOF
            terraform {
              backend "local" {
                path = "terraform.tfstate"
              }
            }
            EOF
          '';

      healthCheckScript =
        if customHealthCheck != null then
          ''
            echo "Phase 2: Custom health checks..."
            ${customHealthCheck}
          ''
        else
          ''
            echo "Phase 2: Basic service readiness wait..."
            sleep 5
          '';

    in
    {
      "${serviceName}-terraform-deploy-${instanceName}" = {
        description = "Deploy ${serviceName} terraform configuration";
        after = dependencies;
        requires = dependencies;
        wantedBy = [ "multi-user.target" ];

        unitConfig = {
          ConditionPathExists = "!${stateDir}/.deploy-complete";
        };

        serviceConfig = {
          Type = "oneshot";
          RemainAfterExit = true;
          StateDirectory = baseNameOf stateDir;
          WorkingDirectory = stateDir;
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
          echo "=== ${serviceName} Readiness Verification ==="

          # Phase 1: Wait for systemd service to be active
          for i in {1..60}; do
            if systemctl is-active ${serviceName}.service >/dev/null 2>&1; then
              echo "${serviceName} systemd service is active"
              break
            fi
            [ "$i" -eq 60 ] && { echo "ERROR: ${serviceName} service failed to start"; exit 1; }
            echo "Waiting for ${serviceName} service... (attempt $i/60)"
            sleep 2
          done

          # Phase 2: Custom or basic health checks
          ${healthCheckScript}

          echo "=== ${serviceName} Ready for Terraform Operations ==="

          # Copy terraform configuration and setup backend
          cp ${configPath} ./main.tf.json
          ${backendScript}

          # Generate terraform.tfvars
          ${preTerraformScript}
          echo "Generating terraform.tfvars..."
          cat > terraform.tfvars <<EOF
          ${lib.concatStringsSep "\n" (
            lib.mapAttrsToList (
              tfVar: _secretName:
              "${tfVar} = \"$(cat \"$CREDENTIALS_DIRECTORY/${tfVar}\" | tr -d '\\n\\r' | sed 's/\"/\\\\\"/g')\""
            ) credentialMapping
          )}
          EOF

          # Execute terraform
          echo "Executing terraform..."
          ${pkgs.opentofu}/bin/tofu init -upgrade
          ${pkgs.opentofu}/bin/tofu plan -var-file=terraform.tfvars -out=tfplan
          ${pkgs.opentofu}/bin/tofu apply -auto-approve tfplan

          ${postTerraformScript}

          # Mark deployment complete
          echo "$(sha256sum ${configPath} | cut -d' ' -f1)" > .last-deploy-hash
          touch .deploy-complete
          echo "Terraform deployment completed"
        '';
      };
    };

  # Garage bucket initialization service for S3 backend
  mkGarageInitService =
    {
      serviceName,
      instanceName,
      config ? defaultConfig,
    }:
    {
      "garage-terraform-init-${instanceName}" = {
        description = "Initialize Garage bucket for ${serviceName} Terraform";
        after = [ "garage.service" ];
        requires = [ "garage.service" ];
        before = [ "${serviceName}-terraform-deploy-${instanceName}.service" ];
        wantedBy = [ "multi-user.target" ];

        path = with pkgs; [
          garage
          curl
          jq
          gawk
          gnugrep
        ];

        serviceConfig = {
          Type = "oneshot";
          RemainAfterExit = true;
          StateDirectory = "garage-terraform-${instanceName}";
          WorkingDirectory = "/var/lib/garage-terraform-${instanceName}";
          LoadCredential = [
            "admin_token:${config.varsPath or defaultConfig.varsPath}/garage/admin_token"
            "rpc_secret:${config.varsPath or defaultConfig.varsPath}/garage-shared/rpc_secret"
          ];
        };

        script = ''
          set -euo pipefail

          # Load garage credentials
          export GARAGE_ADMIN_TOKEN=$(cat "$CREDENTIALS_DIRECTORY/admin_token")
          export GARAGE_RPC_SECRET=$(cat "$CREDENTIALS_DIRECTORY/rpc_secret")

          # Wait for Garage to be ready
          echo "Waiting for Garage API..."
          for i in {1..30}; do
            if curl -sf http://127.0.0.1:3903/health 2>/dev/null; then
              break
            fi
            sleep 2
          done

          GARAGE="${pkgs.garage}/bin/garage"
          BUCKET_NAME="${config.garageBucketName or defaultConfig.garageBucketName}"

          # Create bucket if doesn't exist
          if ! "$GARAGE" bucket info "$BUCKET_NAME" 2>/dev/null; then
            echo "Creating $BUCKET_NAME bucket..."
            "$GARAGE" bucket create "$BUCKET_NAME"
          fi

          # Create access key for terraform
          KEY_NAME="${serviceName}-${instanceName}-tf"
          if ! "$GARAGE" key info "$KEY_NAME" 2>/dev/null; then
            echo "Creating access key..."
            "$GARAGE" key create "$KEY_NAME"
            "$GARAGE" bucket allow "$BUCKET_NAME" --read --write --owner --key "$KEY_NAME"
          fi

          # Get and save credentials
          KEY_ID=$("$GARAGE" key info "$KEY_NAME" | grep -E '^Key ID:' | awk '{print $3}')
          SECRET=$("$GARAGE" key info "$KEY_NAME" --show-secret | grep -E '^Secret key:' | awk '{print $3}')

          echo "$KEY_ID" > access_key_id
          echo "$SECRET" > secret_access_key
          echo "Garage bucket and credentials ready"
        '';
      };
    };

  # Generate helper scripts for terraform operations
  mkHelperScripts =
    {
      serviceName,
      instanceName,
      config ? defaultConfig,
    }:
    let
      stateDir = mkStateDir serviceName instanceName config;
      deploymentServiceName = "${serviceName}-terraform-deploy-${instanceName}";
    in
    [
      (pkgs.writeScriptBin "${serviceName}-tf-status-${instanceName}" ''
        #!${pkgs.bash}/bin/bash
        echo "=== Terraform Status for ${serviceName}-${instanceName} ==="

        if [ -f "${stateDir}/.deploy-complete" ]; then
          echo "Deploy status: COMPLETE"
        else
          echo "Deploy status: PENDING"
        fi

        echo ""
        echo "=== Deployment Service Status ==="
        systemctl status ${deploymentServiceName}.service --no-pager || true
      '')

      (pkgs.writeScriptBin "${serviceName}-tf-apply-${instanceName}" ''
        #!${pkgs.bash}/bin/bash
        echo "Triggering terraform apply for ${serviceName}-${instanceName}..."

        rm -f ${stateDir}/.deploy-complete
        systemctl start ${deploymentServiceName}.service
        journalctl -u ${deploymentServiceName}.service -f
      '')

      (pkgs.writeScriptBin "${serviceName}-tf-logs-${instanceName}" ''
        #!${pkgs.bash}/bin/bash
        echo "Following terraform logs for ${serviceName}-${instanceName}..."
        journalctl -u ${deploymentServiceName}.service -f
      '')

      (pkgs.writeScriptBin "${serviceName}-tf-unlock-${instanceName}" ''
        #!${pkgs.bash}/bin/bash
        echo "Unlocking terraform state for ${serviceName}-${instanceName}..."
        rm -f ${stateDir}/.terraform.lock*
        echo "State unlocked"
      '')
    ];

  # Enhanced deployment service with terranix support
  mkTerranixDeploymentService =
    {
      serviceName,
      instanceName,
      terranixModule,
      moduleArgs ? { },
      credentialMapping ? { },
      dependencies ? [ ],
      backendType ? "local",
      timeoutSec ? "10m",
      preTerraformScript ? "",
      postTerraformScript ? "",
      validateConfig ? true,  # Compatibility parameter
      debugMode ? false,      # Compatibility parameter
      prettyPrintJson ? false, # Compatibility parameter
      customHealthCheck ? null,
      config ? defaultConfig,
    }:
    mkDeploymentService {
      inherit
        serviceName
        instanceName
        credentialMapping
        dependencies
        backendType
        timeoutSec
        customHealthCheck
        config
        ;
      terranixModule = terranixModule;
      terranixModuleArgs = moduleArgs;
      preTerraformScript = preTerraformScript + ''
        echo "Using terranix-generated configuration"
        ${lib.optionalString debugMode ''
          echo "Terranix debug mode enabled"
          echo "Configuration preview:"
          head -20 main.tf.json || true
        ''}
      '';
      inherit postTerraformScript;
    };

  # Configuration helper
  withConfig =
    newConfig:
    let
      mergedConfig = defaultConfig // newConfig;
    in
    {
      inherit evalTerranixModule generateTerranixJson;
      mkActivationScript = args: mkActivationScript (args // { config = mergedConfig; });
      mkDeploymentService = args: mkDeploymentService (args // { config = mergedConfig; });
      mkGarageInitService = args: mkGarageInitService (args // { config = mergedConfig; });
      mkHelperScripts = args: mkHelperScripts (args // { config = mergedConfig; });
      mkTerranixDeploymentService =
        args: mkTerranixDeploymentService (args // { config = mergedConfig; });
    };
}
