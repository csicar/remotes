# remotes

NixOS configurations for my home machines, deployed from this flake with
[deploy-rs](https://github.com/serokell/deploy-rs).

| Host     | Hardware          | Address         | nixpkgs        | What it does                                  |
|----------|-------------------|-----------------|----------------|-----------------------------------------------|
| `hs`     | x86_64 home server| `192.168.0.2`   | `nixos-26.05`  | GNOME desktop, ZFS pool `tank`, WireGuard to `vps2.csicar.de`, docker stacks (traefik, immich, Home Assistant, rmfakecloud, OpenCloud) |
| `ender3` | Raspberry Pi 3    | `192.168.0.111` | `nixos-unstable` | Klipper + Moonraker + Mainsail for the Ender 3 Pro, two webcams |

## Layout

```
flake.nix        hosts, deploy nodes, klipper firmware package, dev shell
hs/              hs configuration (configuration.nix + docker/zfs/wireguard modules)
hs/docker/       compose files and config for the hs docker stacks, one dir per stack
ender3/          ender3 configuration, Klipper printer.cfg, firmware Kconfig, webcams
secrets/hs.yaml  sops-encrypted secrets for hs
.sops.yaml       sops recipients (SSH ed25519 keys used as age keys)
```

## Getting started

`direnv allow` (or `nix develop`) gives a shell with `deploy`, `sops` and
`wireguard-tools`.

## Deploying

```sh
deploy .#hs
deploy .#ender3
```

Both nodes log in as `root` with an SSH key, so no sudo password is needed.
If a host's IP changes, update `hostname` in its `deploy.nodes` entry in
`flake.nix`. `ender3` is aarch64: building it on an x86_64 machine needs
binfmt emulation (`boot.binfmt.emulatedSystems = [ "aarch64-linux" ];`) or a
remote aarch64 builder.

`nix flake check` runs deploy-rs's checks against both nodes, validates the
hs compose files and checks the hs docker units.

## Secrets

Secrets for `hs` are stored in `secrets/hs.yaml` and decrypted on the host by
[sops-nix](https://github.com/Mic92/sops-nix) using its SSH host key.

```sh
sops secrets/hs.yaml
```

To add a host or admin, add its SSH ed25519 public key to `.sops.yaml` and run
`sops updatekeys secrets/hs.yaml`.

## hs docker stacks

The docker compose stacks on `hs` are defined in `hs/docker/<stack>/` and run
by NixOS (`hs/docker-compose.nix`):

| Stack                  | Services                              |
|------------------------|---------------------------------------|
| `traefik`              | reverse proxy, Let's Encrypt via Netcup DNS |
| `immich`               | photos (`photos.hs.csicar.de`)        |
| `homeassistant`        | Home Assistant, mosquitto (for the Valetudo vacuum) |
| `remarkable-fakecloud` | rmfakecloud (`remarkable.csicar.de`)  |
| `opencloud`            | OpenCloud file sync (`files.hs.csicar.de`), data on `/mnt/tank/opencloud` |

Each stack is a `docker-compose-<stack>` systemd service that runs
`docker compose up -d` with `/opt/docker/<stack>` as its project directory.
The repo files are symlinked into that directory on every start, and the data
stays there (`config/`, `data/`, `acme.json`) or on `/mnt/tank`. Don't edit
the symlinked files on the server: change them here and deploy.

`deploy .#hs` reloads a stack when its compose file changes, so only the
changed containers are recreated. It restarts a stack when a mounted config
file (`traefik.toml`, `mosquitto.conf`, ...) or one of its secrets changes.

```sh
systemctl status docker-compose-immich
cd /opt/docker/immich && docker compose ps     # or logs -f
```

Images are not pulled automatically. To update a stack:

```sh
cd /opt/docker/<stack> && docker compose pull && systemctl reload docker-compose-<stack>
```

Secrets (env files and password files) live in `secrets/hs.yaml` and are
mounted from `/run/secrets/`: `immich-env`, `traefik-env`, `traefik-users`,
`rmfakecloud-env`, `mosquitto-passwd` and `opencloud-env`.

The OpenCloud admin user is `admin`. Its initial password is `IDM_ADMIN_PASSWORD`
in `opencloud-env` (`sops -d --extract '["opencloud-env"]' secrets/hs.yaml`).
OpenCloud only reads it on the very first start; change it in the UI afterwards.

WebDAV (`https://files.hs.csicar.de/remote.php/webdav/`) doesn't accept account
passwords, only app tokens. Create one per device; the token is shown once:

```sh
ssh root@192.168.0.2 docker exec opencloud-opencloud-1 \
  opencloud auth-app create --user-name=<user> --expiration=8760h
```

Then log in with the username and the token as password. The OpenCloud
desktop and mobile apps log in through the browser and don't need a token.

## ender3 (3D printer)

- **Web UI:** Mainsail at `http://192.168.0.111/`. Moonraker also exposes an
  OctoPrint-compatible API, so Orca Slicer can use the "Octo/Klipper" host type.
- **Printer config:** `ender3/printer.cfg` is deployed to
  `/srv/printer_data/config/printer.cfg`. `ender3/printer-creality-ender3pro-2020.cfg`
  is Klipper's upstream example, kept for reference.
- **Webcams:** cameras are defined in `ender3/webcams.nix`. Each one gets its
  own µStreamer (`http://<pi>:8080/`, `:8081/`, also proxied at `/webcam/`
  and `/webcam2/`) and is registered with Moonraker.
- **MCU firmware** (Creality 4.2.x board, STM32F103):

  ```sh
  nix build .#klipper-firmware   # -> result/klipper.bin
  ```

  Copy `klipper.bin` to an SD card under a new file name and power on the
  printer with the card inserted.

### Building and flashing the SD card image

Use this for the first install, or to recover the Pi. After that, update it
with `deploy .#ender3`; you don't need to re-flash.

The image is the full `ender3` system (Klipper, Mainsail, webcams, SSH keys),
so the Pi is fully set up as soon as it boots.

1. **Build** (aarch64, so the build machine needs binfmt emulation or an
   aarch64 builder, see [Deploying](#deploying)):

   ```sh
   nix build .#nixosConfigurations.ender3.config.system.build.sdImage
   ls result/sd-image/   # nixos-image-sd-card-<version>-aarch64-linux.img.zst
   ```

2. **Flash.** Find the card's device with `lsblk`. Double-check it: `dd`
   overwrites the whole device.

   ```sh
   zstdcat result/sd-image/*.img.zst | sudo dd of=/dev/sdX bs=4M status=progress conv=fsync
   ```

3. **Boot.** Insert the card into the Pi and connect it to the network and
   the printer (USB). On first boot the root partition grows to fill the card.
   The Pi gets its address via DHCP. Give it a DHCP reservation for
   `192.168.0.111`, or update `deploy.nodes.ender3.hostname` in `flake.nix`.

4. **Log in.** SSH as `root` or `pi` with the key listed in
   `ender3/configuration.nix`. There is no password login.

   ```sh
   ssh root@192.168.0.111
   ```

Each new image creates new SSH host keys, so remove the old entry first with
`ssh-keygen -R 192.168.0.111`. Any printer state on the old card, like
`SAVE_CONFIG` results and uploaded G-code under `/srv/printer_data`, is lost
unless you copy it over first.
