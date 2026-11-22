{ pkgs, ... }:

{
  virtualisation.docker = {
    enable = true;
    autoPrune.enable = true;
  };

  # Lets csicar talk to the daemon without sudo (effectively root access).
  users.users.csicar.extraGroups = [ "docker" ];

  # `docker compose` (plugin) ships with the docker package; this adds the
  # standalone `docker-compose` command as well.
  environment.systemPackages = [ pkgs.docker-compose ];
}
