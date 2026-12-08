# hs Docker Compose via NixOS Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Move the `hs` docker compose stacks into this repo and have NixOS start and update them, with secrets in sops.

**Architecture:** Compose files and config files live in `hs/docker/<stack>/`. `hs/docker-compose.nix` creates one systemd service per stack. On start and on reload, the service symlinks the repo files from the Nix store into `/opt/docker/<stack>` and runs `docker compose up -d --remove-orphans` with that directory as the project directory. Data stays where it is. Secrets are sops-nix files under `/run/secrets/`. Compose files reference them by absolute path, so no variable interpolation is needed.

**Tech Stack:** NixOS 26.05 modules, sops-nix, docker 29 + compose plugin, deploy-rs.

**Spec:** `docs/superpowers/specs/2026-12-08-hs-docker-compose-design.md`

## Global Constraints

- Project names must stay as they are: `traefik`, `immich`, `homeassistant` and `remarkable-fakecloud`. Each project directory stays `/opt/docker/<stack>`.
- Volume names must not change: `model-cache` (immich) and `mqtt-data` (homeassistant).
- Never commit a secret value or hash. Never `git add` the `opt/` tree.
- Secret values must never be printed to the terminal. Move them from `opt/` into sops by piping, not by echoing.
- Node-RED is removed. Mosquitto stays.
- Images are not pulled automatically. Keep the tags as they are.

## Review Focus

- **Config file changes must take effect.** Changing `traefik.toml`, `traefik_dynamic.toml` or `mosquitto.conf` must recreate the container. Compose's own change detection ignores the contents of bind-mounted files, so these files go in `restartTriggers` (Task 3 checks this).
- **First deploy takes over the running containers.** The project name and service names must match, or compose creates duplicates that fight over ports 80/443/1883 (Task 5 checks container IDs).
- **The secrets must be readable by the containers.** Mosquitto drops privileges to uid 1883, so the `passwd` file needs owner 1883 (Task 3 checks this).
- **immich only starts once `/mnt/tank` is mounted.** If it starts before the ZFS pool is imported, it creates empty directories under `/mnt/tank` (Task 3 checks this).
- **The old `immich/.env` keeps the DB password in plain text.** Compose still reads `.env` automatically. Delete it during cutover (Task 5).

---

### Task 1: Secrets into sops

**Files:**
- Modify: `secrets/hs.yaml` (via `sops`)

**Interfaces:**
- Produces sops keys (all strings) in `secrets/hs.yaml`:
  - `immich-env`: env file with the lines `DB_PASSWORD=<pw>` and `POSTGRES_PASSWORD=<same pw>`
  - `traefik-env`: env file with the lines `NETCUP_CUSTOMER_NUMBER=…`, `NETCUP_API_KEY=…` and `NETCUP_API_PASSWORD=…`
  - `traefik-users`: the htpasswd line `admin:$2y$05$…`, taken from `traefik_dynamic.toml`
  - `rmfakecloud-env`: env file with the lines `RMAPI_HWR_APPLICATIONKEY=…`, `RMAPI_HWR_HMAC=…` and `JWT_SECRET_KEY=…`
  - `mosquitto-passwd`: the contents of `opt/docker/docker/homeassistant/mosquitto/passwd`

- [ ] **Step 1: Check that sops can decrypt with the local key.** Run `sops -d --extract '["wireguard-private-key"]' secrets/hs.yaml >/dev/null && echo ok`. Expected: `ok`. If it fails, set `SOPS_AGE_SSH_PRIVATE_KEY_FILE=~/.ssh/id_ed25519`.
- [ ] **Step 2: Add each key.** Build each value from the files in `opt/` with grep/sed, without printing it, and set it with `sops set secrets/hs.yaml '["<key>"]' "$(… | jq -Rs .)"`.
- [ ] **Step 3: Verify.** Run `sops -d secrets/hs.yaml | yq 'keys'`. Expected: the 5 new keys plus `wireguard-private-key`. Then run `sops -d --extract '["immich-env"]' secrets/hs.yaml | cut -d= -f1`. Expected: `DB_PASSWORD` and `POSTGRES_PASSWORD`.
- [ ] **Step 4: Commit.** Run `git add secrets/hs.yaml && git commit -m "hs: add docker stack secrets"`.

### Task 2: Compose and config files in the repo

**Files:**
- Create: `hs/docker/traefik/{docker-compose.yml,traefik.toml,traefik_dynamic.toml}`
- Create: `hs/docker/immich/{docker-compose.yml,immich.env}`
- Create: `hs/docker/homeassistant/{docker-compose.yml,mosquitto.conf}`
- Create: `hs/docker/remarkable-fakecloud/docker-compose.yml`
- Create: `hs/compose-check.nix` (the flake check)
- Modify: `flake.nix` (add the check to `checks.x86_64-linux`)

**Interfaces:**
- Produces the stack directory layout used by Task 3. Each compose file refers to secrets only by these absolute paths: `/run/secrets/immich-env`, `/run/secrets/traefik-env`, `/run/secrets/traefik-users`, `/run/secrets/rmfakecloud-env` and `/run/secrets/mosquitto-passwd`.
- Produces `checks.x86_64-linux.hs-compose`.

Start each file as a copy of the one in `opt/docker/docker/<stack>/`, then make these changes:

- **All stacks:** drop `version:`.
- **traefik:**
  - Replace the three `NETCUP_*` entries under `environment:` with `env_file: /run/secrets/traefik-env`.
  - Add the volume `/run/secrets/traefik-users:/traefik-users:ro`.
  - In `traefik_dynamic.toml`, replace `users = [...]` with `usersFile = "/traefik-users"`.
- **immich:**
  - Copy `immich.env` from `.env`, keeping only the non-secret lines: `UPLOAD_LOCATION`, `DB_DATA_LOCATION`, `IMMICH_VERSION`, `DB_USERNAME` and `DB_DATABASE_NAME`. Add `POSTGRES_USER=postgres` and `POSTGRES_DB=immich`.
  - Every `env_file: .env` becomes `env_file: [immich.env, /run/secrets/immich-env]`. The `database` service also gets this `env_file`.
  - Remove all `${…}` interpolation by writing the literal values: `release`, `/mnt/tank/immich-upload` and `/mnt/tank/immich-db`. Drop the `POSTGRES_PASSWORD`/`POSTGRES_USER`/`POSTGRES_DB` lines from the `environment:` blocks. Keep `POSTGRES_INITDB_ARGS` and the backup container's other settings.
- **homeassistant:**
  - Delete the `node-red` service and the `nodered-data` volume.
  - The mosquitto volume `./mosquitto:/mosquitto/config` becomes two mounts: `./mosquitto.conf:/mosquitto/config/mosquitto.conf:ro` and `/run/secrets/mosquitto-passwd:/mosquitto/config/passwd:ro`.
- **remarkable-fakecloud:** move `RMAPI_HWR_*` and `JWT_SECRET_KEY` to `env_file: /run/secrets/rmfakecloud-env`, and keep `STORAGE_URL` and `LOGLEVEL`.

- [ ] **Step 1: Write the check.** In `hs/compose-check.nix`, write a `runCommand` that runs `docker-compose -f <file> config -q --no-env-resolution --no-path-resolution` in each stack directory, using `pkgs.docker-compose`. Wire it up as `checks.x86_64-linux.hs-compose` in `flake.nix`. Set `checks` with `lib.recursiveUpdate` on top of the deploy-rs checks.
- [ ] **Step 2: Run it and check that it fails.** Run `nix build .#checks.x86_64-linux.hs-compose`. Expected: FAIL, because the stack files don't exist yet. `git add -N hs/docker` first so the flake can see them.
- [ ] **Step 3: Create the files** as described above.
- [ ] **Step 4: Run it and check that it passes.** Run `nix build .#checks.x86_64-linux.hs-compose`. Expected: success. Also run `grep -rnE 'PASSWORD=|API_KEY=|JWT_SECRET_KEY=|\$2y\$|\$\{' hs/docker`. Expected: no output.
- [ ] **Step 5: Commit.** Run `git add hs/docker hs/compose-check.nix flake.nix && git commit -m "hs: add docker compose stacks"`.

### Task 3: NixOS module that runs the stacks

**Files:**
- Create: `hs/docker-compose.nix`
- Modify: `hs/configuration.nix` (add it to the imports)

**Interfaces:**
- Consumes: the Task 1 sops keys and the Task 2 directory layout.
- Produces: units `docker-compose-traefik`, `docker-compose-immich`, `docker-compose-homeassistant` and `docker-compose-remarkable-fakecloud`.

Module design: a local `stacks` attrset maps a stack name to `{ dir = ./docker/<stack>; configFiles = [ … ]; secrets = [ … ]; extraUnit = { … }; }`. `configFiles` lists the files that are bind-mounted.

For each stack, the unit looks like this:
- `wantedBy = [ "multi-user.target" ]`, `requires`/`after = [ "docker.service" ]`, and `after` also includes `sops-install-secrets.service`.
- The service runs `Type=oneshot` with `RemainAfterExit=true`.
- A script `up` does three things:
  - `mkdir -p /opt/docker/<stack>`;
  - for every file in `dir`, runs `ln -sfn <store path> /opt/docker/<stack>/<name>`;
  - runs `docker compose -p <stack> --project-directory /opt/docker/<stack> -f /opt/docker/<stack>/docker-compose.yml up -d --remove-orphans`.
- `ExecStart` and `ExecReload` both run `up`. `ExecStop` runs `docker compose -p <stack> … down`. Use `${config.virtualisation.docker.package}/bin/docker`.
- `reloadTriggers` covers the compose file and the non-mounted env files. `restartTriggers` covers `configFiles`.
- immich also gets `unitConfig.RequiresMountsFor = [ "/mnt/tank" ]`.

sops: set `sops.secrets.<key> = { restartUnits = [ "docker-compose-<stack>.service" ]; }` for each key. `mosquitto-passwd` also gets `owner`/`uid` 1883 and `mode = "0400"`.

- [ ] **Step 1: Write the eval assertions.** Add `hs/docker-compose-test.nix`, a `checks.x86_64-linux.hs-units` derivation. Using `self.nixosConfigurations.hs.config`, it asserts that:
  - `systemd.services."docker-compose-immich".unitConfig.RequiresMountsFor` contains `/mnt/tank`;
  - `systemd.services."docker-compose-traefik".restartTriggers` contains the store path of `traefik.toml`;
  - `sops.secrets.mosquitto-passwd.uid == 1883`;
  - all four units exist and have `serviceConfig.RemainAfterExit == true`.

  If any assertion fails, the check fails with `throw`.
- [ ] **Step 2: Run it and check that it fails.** Run `nix build .#checks.x86_64-linux.hs-units`. Expected: FAIL (the attribute is missing).
- [ ] **Step 3: Implement `hs/docker-compose.nix`** and import it from `hs/configuration.nix`.
- [ ] **Step 4: Run it and check that it passes.** Run `nix build .#checks.x86_64-linux.hs-units .#nixosConfigurations.hs.config.system.build.toplevel`. Expected: success.
- [ ] **Step 5: Commit.** Run `git add hs/docker-compose.nix hs/docker-compose-test.nix hs/configuration.nix flake.nix && git commit -m "hs: run docker compose stacks via systemd"`.

### Task 4: README

**Files:**
- Modify: `README.md` (the `hs` row, the layout, and a new "hs docker stacks" section)

- [ ] **Step 1: Write the section.** Cover:
  - which stacks exist;
  - that the files are in `hs/docker/<stack>` and data stays in `/opt/docker/<stack>` and `/mnt/tank`;
  - `systemctl status docker-compose-<stack>`;
  - updating images by hand with `cd /opt/docker/<stack> && docker compose pull && systemctl reload docker-compose-<stack>`;
  - secrets via `sops secrets/hs.yaml`.
- [ ] **Step 2: Commit.** Run `git add README.md && git commit -m "README: document hs docker stacks"`.

### Task 5: Cutover on hs (together with the user. Each step that touches the server needs the user's OK first)

- [ ] **Step 1: Record the current state.** Run `ssh root@192.168.0.2 'docker ps --format "{{.ID}} {{.Names}} {{.Label \"com.docker.compose.project\"}}"'` and save the output.
- [ ] **Step 2: Back up.** Run `ssh root@192.168.0.2 'tar czf /root/opt-docker-backup-$(date +%F).tgz /opt/docker'`. Expected: the archive exists and is non-empty.
- [ ] **Step 3: Deploy.** Run `deploy .#hs`. Expected: all four `docker-compose-*` units are `active (exited)`.
- [ ] **Step 4: Verify.**
  - `docker ps` should show traefik, immich, home-assistant, mqtt and rmfakecloud running. Containers whose definition didn't change keep their IDs. Changed ones get recreated in the same project.
  - `node-red` should be gone.
  - `curl -skI https://photos.hs.csicar.de` and the Home Assistant UI should respond.
  - The nono vacuum entities in Home Assistant should be available.
- [ ] **Step 5: Clean up.** Delete `/opt/docker/immich/.env`, the old `mosquitto/` dir (once mosquitto works), `homeassistant/nodered/` and the `*.swp` files. Delete the local `opt/` tree in the repo once the user confirms.
