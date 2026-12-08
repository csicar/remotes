# Eval-time assertions about the docker compose units of hs.
{ pkgs, config }:
let
  lib = pkgs.lib;
  svc = name: config.systemd.services."docker-compose-${name}";
  stacks = [ "traefik" "immich" "homeassistant" "remarkable-fakecloud" ];
  checks = {
    "all stack units exist with RemainAfterExit" =
      lib.all (s: (config.systemd.services ? "docker-compose-${s}")
        && (svc s).serviceConfig.RemainAfterExit == true) stacks;
    "immich waits for /mnt/tank" =
      lib.elem "/mnt/tank" ((svc "immich").unitConfig.RequiresMountsFor or [ ]);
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
