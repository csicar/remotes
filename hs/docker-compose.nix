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

  # For stacks with data on /mnt/tank. Never start on an unmounted /mnt/tank:
  # docker would create empty directories on the root disk and the service
  # would init a fresh database/config there. The pool is mounted by
  # zfs-mount.service (boot.zfs.extraPools), not by a mount unit, so
  # RequiresMountsFor alone wouldn't be enough.
  onTank = {
    requires = [ "zfs-mount.service" ];
    after = [ "zfs-mount.service" ];
    unitConfig = {
      RequiresMountsFor = [ "/mnt/tank" ];
      AssertPathIsMountPoint = "/mnt/tank";
    };
  };

  stacks = {
    traefik = {
      configFiles = [ "traefik.toml" "traefik_dynamic.toml" ];
      secrets = [ "traefik-env" "traefik-users" ];
    };
    immich = onTank // {
      secrets = [ "immich-env" ];
    };
    opencloud = onTank // {
      # IDM_ADMIN_PASSWORD, only read on the first start.
      secrets = [ "opencloud-env" ];
      # The containers run as 1000:1000 and must own their bind mounts.
      dirs = {
        "/mnt/tank/opencloud/config" = "1000:1000";
        "/mnt/tank/opencloud/data" = "1000:1000";
      };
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

  etcDir = name: "docker-compose/${name}";

  # { "<file name>" = <store path>; } for every file of a stack. Each file gets
  # its own content-addressed store path, so it (and the unit triggers built
  # from it) only changes when that file changes, not with every repo change.
  stackFiles = name:
    let dir = ./docker + "/${name}";
    in lib.mapAttrs (f: _: builtins.path { path = dir + "/${f}"; name = f; })
      (lib.filterAttrs (_: type: type == "regular") (builtins.readDir dir));

  mkUnit = name: stack:
    let
      projectDir = "/opt/docker/${name}";
      files = stackFiles name;
      configFiles = stack.configFiles or [ ];
      compose = "${docker} compose -p ${name} --project-directory ${projectDir} -f ${projectDir}/docker-compose.yml";
      # Links point at the stable /etc/docker-compose/<stack>/<file> paths, not
      # at store paths: the script must stay the same when a file changes, or
      # switch-to-configuration restarts the stack instead of reloading it.
      up = pkgs.writeShellScript "docker-compose-${name}-up" ''
        set -eu
        mkdir -p ${projectDir}
        ${lib.concatStrings (lib.mapAttrsToList (dir: owner: ''
          install -d -o ${lib.head (lib.splitString ":" owner)} -g ${lib.last (lib.splitString ":" owner)} ${dir}
        '') (stack.dirs or { }))}
        ${lib.concatStrings (map (f: ''
          ln -sfn /etc/${etcDir name}/${f} ${projectDir}/${f}
        '') (lib.attrNames files))}
        ${compose} up -d --remove-orphans
      '';
    in
    {
      description = "docker compose stack ${name}";
      wantedBy = [ "multi-user.target" ];
      requires = [ "docker.service" ] ++ stack.requires or [ ];
      # Secrets are installed during activation, before services start.
      after = [ "docker.service" "network-online.target" ] ++ stack.after or [ ];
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

  environment.etc = lib.mkMerge (map (name:
    lib.mapAttrs' (f: src: lib.nameValuePair "${etcDir name}/${f}" { source = src; })
      (stackFiles name)) (lib.attrNames stacks));

  sops.secrets = lib.mkMerge (lib.mapAttrsToList (name: stack:
    lib.genAttrs stack.secrets (secret: {
      restartUnits = [ "docker-compose-${name}.service" ];
    } // (secretOverrides.${secret} or { }))) stacks);
}
