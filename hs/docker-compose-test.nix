# Eval-time assertions about the docker compose units of hs.
{ pkgs, config }:
let
  lib = pkgs.lib;
  svc = name: config.systemd.services."docker-compose-${name}";
  stacks = [ "traefik" "immich" "homeassistant" "remarkable-fakecloud" "opencloud" ];
  checks = {
    "all stack units exist with RemainAfterExit" =
      lib.all (s: (config.systemd.services ? "docker-compose-${s}")
        && (svc s).serviceConfig.RemainAfterExit == true) stacks;
    # /mnt/tank is mounted by zfs-mount.service (boot.zfs.extraPools), so there
    # is no mnt-tank.mount unit and RequiresMountsFor alone does nothing.
    "immich waits for zfs-mount.service" =
      lib.elem "zfs-mount.service" (svc "immich").requires
      && lib.elem "zfs-mount.service" (svc "immich").after;
    "immich refuses to start unless /mnt/tank is mounted" =
      ((svc "immich").unitConfig.AssertPathIsMountPoint or null) == "/mnt/tank";
    "opencloud waits for and requires /mnt/tank" =
      lib.elem "zfs-mount.service" (svc "opencloud").requires
      && ((svc "opencloud").unitConfig.AssertPathIsMountPoint or null) == "/mnt/tank";
    # Docker would create missing bind-mount dirs as root; opencloud runs as 1000.
    "opencloud data dirs are created owned by 1000" =
      lib.hasInfix "install -d -o 1000 -g 1000 /mnt/tank/opencloud/data"
        (builtins.readFile (svc "opencloud").serviceConfig.ExecStart);
    # Triggers must change only when the stack's own files change. A path
    # inside the flake's source tree changes whenever any repo file changes,
    # which would restart traefik/homeassistant on every unrelated deploy.
    "triggers depend only on the stack's own files" =
      lib.all (s:
        lib.all (t: !(lib.hasInfix "-source/" (toString t)))
          ((svc s).reloadTriggers ++ (svc s).restartTriggers))
        stacks;
    # A changed store path in ExecStart makes switch-to-configuration restart
    # (down + up) instead of reload, so the start script must not reference
    # the repo files' store paths.
    "start script does not depend on repo file contents" =
      lib.all (s:
        let script = builtins.readFile (svc s).serviceConfig.ExecStart;
        in builtins.match ".*/nix/store/[a-z0-9]{32}-(docker-compose\\.yml|[a-z_]+\\.(toml|conf|env)).*" script == null)
        stacks;
    "traefik restarts when traefik.toml changes" =
      lib.any (t: lib.hasSuffix "traefik.toml" (toString t)) (svc "traefik").restartTriggers;
    "mosquitto passwd is owned by the container's mosquitto user" =
      config.sops.secrets.mosquitto-passwd.uid == 1883;
    "compose file change reloads instead of restarting" =
      lib.any (t: lib.hasSuffix "docker-compose.yml" (toString t)) (svc "immich").reloadTriggers;
  };
  failed = lib.attrNames (lib.filterAttrs (_: ok: !ok) checks);
in
if failed == [ ] then pkgs.runCommand "hs-units-check" { } "touch $out"
else throw "hs unit checks failed: ${lib.concatStringsSep "; " failed}"
