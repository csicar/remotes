# hs: docker compose stacks managed by NixOS

## Why

The compose stacks on `hs` live in `/opt/docker` and are edited by hand on the
server. They should instead be defined in this repo, so that `deploy .#hs`
starts and updates them and the server can't drift away from the repo.

## Goals

- The compose files for **traefik**, **immich**, **homeassistant** (Home
  Assistant + mosquitto) and **remarkable-fakecloud** live in this repo, along
  with their small config files (`traefik.toml`, `traefik_dynamic.toml`,
  `mosquitto.conf`).
- The stacks start on boot and are updated by `deploy .#hs`.
- Secrets are not stored in plain text in the repo. They go into `secrets/hs.yaml`
  (sops).

## Non-goals

- Moving data. Everything the services write stays where it is on the server:
  HA `config/`, rmfakecloud `data/`, traefik `acme.json`, `/mnt/tank/*`, the
  docker volumes `model-cache` and `mqtt-data`, and the immich SQL dumps.
- Converting the stacks to `virtualisation.oci-containers` or native NixOS
  services. The stacks stay plain compose files.
- Changing how images are updated. Tags like `release` and `stable` are pulled
  by hand, as they are today.

## Anti-goals

- Losing or re-initialising any service data, or changing compose project
  names or volume names. Changing either would make compose treat a stack as
  new.
- Committing any secret, including password hashes. The GitHub remote may be
  public.

## Changes to the stacks

- **Node-RED** is removed: the service, its `build:`, and the `nodered-data`
  volume declaration. The volume's data on the server is left alone.
- **mosquitto** stays, because Home Assistant uses it to get the Valetudo
  vacuum "nono".
- The obsolete `version:` keys are dropped.

## Approaches

- **A. One systemd service per stack running `docker compose` (chosen).**
  Compose files stay compose files, and deploy and boot handle them.
- B. Copy the files into `/opt/docker` on deploy and keep running
  `docker compose` by hand. Rejected: a deploy wouldn't apply the changes, so
  the server could still drift from the repo.
- C. Use compose2nix to convert to `oci-containers`. Rejected: the stacks
  should stay as compose files.

## Design

**Layout.** `hs/docker/<stack>/` holds `docker-compose.yml` and that stack's
config files. A new module `hs/docker-compose.nix` defines the stacks. The
existing `hs/docker.nix` keeps the Docker daemon setup.

**Files on the server.** Each stack's project directory stays
`/opt/docker/<stack>`. A tmpfiles `L+` rule symlinks each repo-managed file
(the compose file and its config files) into that directory, pointing at the
Nix store. This means:
- relative paths like `./config`, `./data` and `./acme.json` keep resolving to
  the existing data;
- `cd /opt/docker/<stack> && docker compose ps` and `logs` still work by hand.

**Units.** Each stack gets a `docker-compose-<stack>.service` with these settings:
- `Type=oneshot` and `RemainAfterExit=yes`;
- `requires`/`after` `docker.service`, and `wantedBy` `multi-user.target`;
- `ExecStart` is `docker compose -p <project> --project-directory /opt/docker/<stack> up -d --remove-orphans`;
- `ExecStop` is `... down`;
- `ExecReload` is the same `up -d --remove-orphans`, with `reloadTriggers` set
  to the stack's files. A deploy then only recreates the containers whose
  definition changed, not the whole stack.

The project names stay as they are today: `traefik`, `immich`, `homeassistant`
and `remarkable-fakecloud`. The first deploy therefore takes over the
containers that are already running and doesn't create duplicates. The immich
unit also has `RequiresMountsFor=/mnt/tank`.

**Secrets** (sops-nix, in `secrets/hs.yaml`):

| Secret | Used as |
|---|---|
| immich `DB_PASSWORD` | env file passed with `--env-file` (for `${DB_PASSWORD}` interpolation) and in `env_file:`; the non-secret `.env` values move into the repo |
| traefik `NETCUP_*` | `env_file:` of the traefik service |
| traefik basic-auth user line | file mounted into the container; `traefik_dynamic.toml` switches from `users` to `usersFile` |
| rmfakecloud `JWT_SECRET_KEY`, `RMAPI_HWR_*` | `env_file:` |
| mosquitto `passwd` | file mounted at `/mosquitto/config/passwd`, readable by the container's mosquitto user (uid 1883) |

Changing a secret triggers a reload of its stack through sops-nix
`reloadUnits`.

## Cutover

The first `deploy .#hs` replaces the hand-made files in `/opt/docker/<stack>`
with symlinks. The old `immich/.env` and the old compose files are not needed
afterwards. Back up `/opt/docker` before the first deploy, as a safety net.
After deploying, check that every container is running, that it is the same
container and not a fresh copy, and that its data is intact.

## Left to the builder

- Unit and option names, and the exact helper structure in Nix.
- Whether a stack's config files get their own symlinks or are referenced by
  absolute store paths in the compose file, as long as `/opt/docker/<stack>`
  stays the project directory.
- The copied `opt/` tree in the repo is untracked and contains secrets and
  2 GB of data. Delete it (after the user agrees) once the relevant files have
  been moved, and never commit it.
