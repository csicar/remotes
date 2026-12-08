{
  description = "NixOS deployments via deploy-rs";

  inputs = {
    nixpkgs.url = "github:NixOS/nixpkgs/nixos-26.05";
    # ender3 (Raspberry Pi 3) tracks unstable.
    nixpkgs-unstable.url = "https://channels.nixos.org/nixos-unstable/nixexprs.tar.zst";
    nixos-hardware = {
      url = "github:NixOS/nixos-hardware/master";
      inputs.nixpkgs.follows = "nixpkgs-unstable";
    };
    deploy-rs = {
      url = "github:serokell/deploy-rs";
      inputs.nixpkgs.follows = "nixpkgs";
    };
    sops-nix = {
      url = "github:Mic92/sops-nix";
      inputs.nixpkgs.follows = "nixpkgs";
    };
  };

  outputs = { self, nixpkgs, nixpkgs-unstable, nixos-hardware, deploy-rs, sops-nix }:
    let
      system = "x86_64-linux";
      pkgs = nixpkgs.legacyPackages.${system};

      # For ender3: use the deploy-rs binary from nixpkgs (in the binary cache)
      # instead of building deploy-rs's own pinned copy for aarch64.
      deployPkgsAarch64 = import nixpkgs-unstable {
        system = "aarch64-linux";
        overlays = [
          deploy-rs.overlays.default
          (final: prev: {
            deploy-rs = {
              inherit (nixpkgs-unstable.legacyPackages.aarch64-linux) deploy-rs;
              lib = prev.deploy-rs.lib;
            };
          })
        ];
      };
    in
    {
      nixosConfigurations.hs = nixpkgs.lib.nixosSystem {
        inherit system;
        modules = [
          sops-nix.nixosModules.sops
          ./hs/configuration.nix
        ];
      };

      # Raspberry Pi 3 running Klipper/Moonraker/Mainsail for the Ender 3 Pro.
      # Initial SD image: nix build .#nixosConfigurations.ender3.config.system.build.sdImage
      nixosConfigurations.ender3 = nixpkgs-unstable.lib.nixosSystem {
        system = "aarch64-linux";
        modules = [
          "${nixpkgs-unstable}/nixos/modules/installer/sd-card/sd-image-aarch64.nix"
          nixos-hardware.nixosModules.raspberry-pi-3
          ({ lib, ... }: {
            # The pinned Raspberry Pi kernel does not build the ZFS module.
            boot.supportedFilesystems.zfs = lib.mkForce false;
            hardware.raspberry-pi.firmware.uboot.enable = true;
          })
          ./ender3/configuration.nix
        ];
      };

      # Klipper MCU firmware for the Ender 3 Pro's 4.2.x board (STM32F103).
      # Built on the laptop: the .bin is architecture-independent.
      #   nix build .#klipper-firmware  ->  result/klipper.bin
      packages.${system}.klipper-firmware =
        nixpkgs-unstable.legacyPackages.${system}.klipper-firmware.override {
          mcu = "ender3";
          firmwareConfig = ./ender3/klipper-firmware.cfg;
        };

      deploy.nodes.hs = {
        hostname = "192.168.0.2";
        # Key-based root login, so no sudo (or sudo password) is involved.
        sshUser = "root";

        profiles.system = {
          user = "root";
          path = deploy-rs.lib.${system}.activate.nixos self.nixosConfigurations.hs;
        };
      };

      deploy.nodes.ender3 = {
        # The Pi's address; update it if its IP changes.
        hostname = "192.168.0.111";
        sshUser = "root";
        user = "root";
        profiles.system.path =
          deployPkgsAarch64.deploy-rs.lib.activate.nixos self.nixosConfigurations.ender3;
      };

      checks = nixpkgs.lib.recursiveUpdate
        (builtins.mapAttrs (_: deployLib: deployLib.deployChecks self.deploy) deploy-rs.lib)
        {
          ${system} = {
            hs-compose = import ./hs/compose-check.nix { inherit pkgs; };
            hs-units = import ./hs/docker-compose-test.nix {
              inherit pkgs;
              inherit (self.nixosConfigurations.hs) config;
            };
          };
        };

      devShells.${system}.default = pkgs.mkShell {
        packages = [
          deploy-rs.packages.${system}.default
          pkgs.sops
          pkgs.wireguard-tools
        ];
      };
    };
}
