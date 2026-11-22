# WireGuard client connecting hs to the VPN on vps2.csicar.de.
# The private key lives encrypted in secrets/hs.yaml (sops-nix) and is
# decrypted on hs with its SSH host key; edit it with `sops secrets/hs.yaml`.
{ config, ... }:

{
  sops.defaultSopsFile = ../secrets/hs.yaml;
  # Decrypt using the host's SSH key directly (it's an age recipient in .sops.yaml).
  sops.age.sshKeyFile = "/etc/ssh/ssh_host_ed25519_key";

  sops.secrets.wireguard-private-key = { };

  networking.wireguard.interfaces.wg0 = {
    ips = [ "10.10.0.2/24" ];
    mtu = 1400;
    privateKeyFile = config.sops.secrets.wireguard-private-key.path;

    peers = [
      {
        publicKey = "jgjees1VFbTLcO8Y2ZGNvVI5Urc1rk+2/+k491t5pD8=";
        endpoint = "vps2.csicar.de:51820";
        allowedIPs = [ "10.10.0.0/24" ];
        persistentKeepalive = 25;
      }
    ];
  };
}
