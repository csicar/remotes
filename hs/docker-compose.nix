# Docker compose stacks, defined in ./docker/<stack>/ and run by systemd.
#
# Each stack runs as docker-compose-<stack>.service with /opt/docker/<stack>
# as its project directory, so relative data paths (./config, ./data,
# ./acme.json) keep pointing at the data on the server. On start and reload
# the repo files are symlinked into that directory from the Nix store, so
# `cd /opt/docker/<stack> && docker compose ps` still works by hand.
#
# A deploy reloads a stack when its compose/env files change (compose only
# recreates containers whose definition changed) and restarts it when a
# bind-mounted config file changes (compose doesn't notice those).
{ config, lib, pkgs, ... }:

let
  docker = "${config.virtualisation.docker.package}/bin/docker";

  stacks = {
    traefik = {
      configFiles = [ "traefik.toml" "traefik_dynamic.toml" ];
      secrets = [ "traefik-env" "traefik-users" ];
    };
    immich = {
      secrets = [ "immich-env" ];
      # Don't create empty directories under /mnt/tank before the pool is imported.
      unitConfig.RequiresMountsFor = [ "/mnt/tank" ];
    };
    homeassistant = {
      configFiles = [ "mosquitto.conf" ];
      secrets = [ "mosquitto-passwd" ];
    };
    remarkable-fakecloud = {
      secrets = [ "rmfakecloud-env" ];
    };
  };

  # Secret options that differ from sops-nix's defaults (root-owned, 0400).
  secretOverrides = {
    # The mosquitto container reads its password file as uid 1883.
    mosquitto-passwd.uid = 1883;
  };

  mkUnit = name: stack:
    let
      dir = ./docker + "/${name}";
      projectDir = "/opt/docker/${name}";
      files = lib.mapAttrs (f: _: dir + "/${f}")
        (lib.filterAttrs (_: type: type == "regular") (builtins.readDir dir));
      configFiles = stack.configFiles or [ ];
      compose = "${docker} compose -p ${name} --project-directory ${projectDir} -f ${projectDir}/docker-compose.yml";
      up = pkgs.writeShellScript "docker-compose-${name}-up" ''
        set -eu
        mkdir -p ${projectDir}
        ${lib.concatStrings (lib.mapAttrsToList (f: src: ''
          ln -sfn ${src} ${projectDir}/${f}
        '') files)}
        ${compose} up -d --remove-orphans
      '';
    in
    {
      description = "docker compose stack ${name}";
      wantedBy = [ "multi-user.target" ];
      requires = [ "docker.service" ];
      after = [ "docker.service" "network-online.target" "sops-install-secrets.service" ];
      wants = [ "network-online.target" ];
      unitConfig = stack.unitConfig or { };
      reloadTriggers = lib.attrValues (lib.filterAttrs (f: _: !(lib.elem f configFiles)) files);
      restartTriggers = map (f: files.${f}) configFiles;
      serviceConfig = {
        Type = "oneshot";
        RemainAfterExit = true;
        ExecStart = up;
        ExecReload = up;
        ExecStop = "${compose} down";
        # Pulling images on a fresh start can take a while.
        TimeoutStartSec = "15min";
      };
    };
in
{
  systemd.services = lib.mapAttrs' (name: stack:
    lib.nameValuePair "docker-compose-${name}" (mkUnit name stack)) stacks;

  sops.secrets = lib.mkMerge (lib.mapAttrsToList (name: stack:
    lib.genAttrs stack.secrets (secret: {
      restartUnits = [ "docker-compose-${name}.service" ];
    } // (secretOverrides.${secret} or { }))) stacks);
}
