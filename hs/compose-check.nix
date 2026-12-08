# Validates every compose file under ./docker with `docker compose config`.
# Env files and paths are not resolved, since secrets only exist on hs.
{ pkgs }:
let
  stacks = builtins.attrNames (pkgs.lib.filterAttrs (_: t: t == "directory") (builtins.readDir ./docker));
in
pkgs.runCommand "hs-compose-check" { nativeBuildInputs = [ pkgs.docker-compose ]; } ''
  export HOME=$TMPDIR
  ${pkgs.lib.concatMapStrings (stack: ''
    echo "checking ${stack}"
    docker-compose -p ${stack} --project-directory ${./docker}/${stack} \
      -f ${./docker}/${stack}/docker-compose.yml \
      config -q --no-env-resolution --no-path-resolution
  '') stacks}
  touch $out
''
