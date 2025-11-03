# Simplified backend configurations for terraform state management
{ pkgs }:

rec {
  # Local filesystem backend
  local =
    {
      serviceName,
      instanceName,
      stateDir ? "/var/lib/${serviceName}-${instanceName}-terraform",
    }:
    {
      backendConfig = ''
        terraform {
          backend "local" {
            path = "terraform.tfstate"
          }
        }
      '';

      setupScript = ''
        echo "Using local backend in ${stateDir}"
        mkdir -p ${stateDir}
      '';

      inherit stateDir;
      services = { }; # No additional services needed
    };

  # S3-compatible backend (Garage)
  s3 =
    {
      serviceName,
      instanceName,
      endpoint ? "http://127.0.0.1:3900",
      bucket ? "terraform-state",
      region ? "garage",
    }:
    {
      backendConfig = ''
        terraform {
          backend "s3" {
            endpoint = "${endpoint}"
            bucket = "${bucket}"
            key = "${serviceName}/${instanceName}/terraform.tfstate"
            region = "${region}"
            skip_credentials_validation = true
            skip_metadata_api_check = true
            skip_region_validation = true
            force_path_style = true
          }
        }
      '';

      setupScript = ''
        # Load S3 credentials from garage
        export AWS_ACCESS_KEY_ID=$(cat /var/lib/garage-terraform-${instanceName}/access_key_id)
        export AWS_SECRET_ACCESS_KEY=$(cat /var/lib/garage-terraform-${instanceName}/secret_access_key)
        echo "S3 backend configured with garage credentials"
      '';

      stateDir = "/var/lib/${serviceName}-${instanceName}-terraform";

      # Additional service needed for garage bucket initialization
      services = {
        "garage-terraform-init-${instanceName}" = {
          description = "Initialize Garage bucket for ${serviceName} Terraform";
          after = [ "garage.service" ];
          requires = [ "garage.service" ];
          before = [ "${serviceName}-terraform-deploy-${instanceName}.service" ];
          wantedBy = [ "multi-user.target" ];

          serviceConfig = {
            Type = "oneshot";
            RemainAfterExit = true;
            StateDirectory = "garage-terraform-${instanceName}";
            WorkingDirectory = "/var/lib/garage-terraform-${instanceName}";
            LoadCredential = [
              "admin_token:/run/secrets/vars/garage/admin_token"
              "rpc_secret:/run/secrets/vars/garage-shared/rpc_secret"
            ];
          };

          path = with pkgs; [
            garage
            curl
            jq
            gawk
            gnugrep
          ];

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

            # Create bucket if doesn't exist
            if ! "$GARAGE" bucket info "${bucket}" 2>/dev/null; then
              echo "Creating ${bucket} bucket..."
              "$GARAGE" bucket create "${bucket}"
            fi

            # Create access key for terraform
            KEY_NAME="${serviceName}-${instanceName}-tf"
            if ! "$GARAGE" key info "$KEY_NAME" 2>/dev/null; then
              echo "Creating access key..."
              "$GARAGE" key create "$KEY_NAME"
              "$GARAGE" bucket allow "${bucket}" --read --write --owner --key "$KEY_NAME"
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
    };

  # Backend factory function
  mkBackend =
    backendType: args:
    if backendType == "local" then
      local args
    else if backendType == "s3" then
      s3 args
    else
      throw "Unknown backend type: ${backendType}. Supported: local, s3";
}
