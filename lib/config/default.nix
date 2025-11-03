# Configuration system for opentofu-terranix
{ lib }:

{
  # Default configuration with clan-compatible defaults
  defaultConfig = {
    # Secret management configuration
    secretBasePath = "/run/secrets/vars";
    secretPathTemplate = "\${secretBasePath}/\${serviceName}-\${instanceName}/\${secretName}";

    # State management
    stateBasePath = "/var/lib";
    statePathTemplate = "\${stateBasePath}/\${serviceName}-\${instanceName}-terraform";

    # SystemD integration
    systemdIntegration = true;

    # Backend defaults
    defaultBackend = "local";

    # Clan vars integration (optional)
    clanVarsIntegration = true;
  };

  # Generate secret paths from template
  generateSecretPath = config: serviceName: instanceName: secretName:
    lib.replaceStrings
      ["\${secretBasePath}" "\${serviceName}" "\${instanceName}" "\${secretName}"]
      [config.secretBasePath serviceName instanceName secretName]
      config.secretPathTemplate;

  # Generate state directory from template
  generateStatePath = config: serviceName: instanceName:
    lib.replaceStrings
      ["\${stateBasePath}" "\${serviceName}" "\${instanceName}"]
      [config.stateBasePath serviceName instanceName]
      config.statePathTemplate;

  # Merge user config with defaults
  mkConfig = userConfig: lib.recursiveUpdate defaultConfig userConfig;
}