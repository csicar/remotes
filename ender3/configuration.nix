{ config, lib, pkgs, ... }:
{
  imports = [ ./webcams.nix ];

  networking.hostName = "ender3";

  # Allow logging in over the network after first boot.
  services.openssh.enable = true;

  nix.settings.experimental-features = [ "nix-command" "flakes" ];

  # Add your own user / SSH keys here, e.g.:
  users.users.pi = {
    isNormalUser = true;
    extraGroups = [ "wheel" ];
    openssh.authorizedKeys.keys = [ "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIMGVWDGgwA/FHlGbhG+4u4mvgxwS8ZOEkzSzd+QwxajR mail@carstencsiky.de" ];
  };

  # Root SSH access for deploy-rs. Declared here so it does not depend on a
  # hand-placed /root/.ssh/authorized_keys.
  users.users.root.openssh.authorizedKeys.keys = [ "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIMGVWDGgwA/FHlGbhG+4u4mvgxwS8ZOEkzSzd+QwxajR mail@carstencsiky.de" ];

  environment.systemPackages = with pkgs; [ vim helix git gping busybox ];

  # --- 3D printing: Klipper + Moonraker + Mainsail ---
  # Based on https://wiki.nixos.org/wiki/3D_Printing
  # ./printer.cfg (Ender 3 Pro, 4.2.x board) is deployed to
  # /srv/printer_data/config/printer.cfg; see mutableConfig below.

  users.users.klipper = {
    group = "klipper";
    extraGroups = [ "dialout" ];
    isSystemUser = true;
  };
  users.groups.klipper = { };

  # 80: Mainsail/Moonraker, 8080/8081: µStreamer webcams
  networking.firewall.allowedTCPPorts = [ 80 8080 8081 ];

  systemd.tmpfiles.settings."klipper" = {
    "/srv/printer_data".d = {
      user = "klipper";
      group = "klipper";
      mode = "0755";
    };
  };

  services.klipper = {
    enable = true;
    user = "klipper";
    group = "klipper";
    configDir = "/srv/printer_data/config";
    configFile = ./printer.cfg;
    mutableConfig = true;
  };

  systemd.services.klipper.serviceConfig.ReadWritePaths = [ "/srv/printer_data" ];

  services.moonraker = {
    enable = true;
    user = "klipper";
    stateDir = "/srv/printer_data";
    # OctoPrint-compatible API for Orca Slicer ("Octo/Klipper" host type).
    settings.octoprint_compat = { };
    settings.authorization = {
      trusted_clients = [
        "127.0.0.1"
        "::1"
        "10.0.0.0/8"
        "192.168.0.0/16"
        "172.16.0.0/12"
        "fe80::/10"
      ];
      cors_domains = [
        "http://*.lan"
        "http://*.local"
        "https://*.local"
        "https://*.lan"
        "https://my.mainsail.xyz"
        "http://my.mainsail.xyz"
      ];
    };
  };

  services.mainsail = {
    enable = true;
    # Allow uploading G-code files larger than nginx's default limit.
    nginx.extraConfig = "client_max_body_size 1024M;";
  };

  system.stateVersion = "26.11";
}
