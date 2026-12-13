{
  pkgs,
  home-manager,
  inputs,
}:
let
  inherit (pkgs) lib;
  configure =
    settings:
    (home-manager.lib.homeManagerConfiguration {
      inherit pkgs;
      extraSpecialArgs = { inherit inputs; };
      modules = [
        ../home-manager/modules/core/lib.nix
        ../home-manager/modules/development/aoe.nix
        {
          home = {
            username = "aoe-check";
            homeDirectory = "/home/aoe-check";
            stateVersion = "26.05";
          };
          modules.development.aoe = {
            enable = true;
          }
          // settings;
        }
      ];
    }).config.modules.development.aoe.package;
  package = configure { enableWeb = true; };
  github = "agent-of-empires.github";
  darwin = if pkgs.stdenv.hostPlatform.isDarwin then "darwin" else "other";
  expected = pkgs.writeText "aoe-expected-plugins.json" (
    builtins.toJSON (
      lib.mapAttrs (_: plugin: { inherit (plugin) version treeHash; }) package.aoePlugins
    )
  );
  empty = configure { plugins = [ ]; };
  subset = configure { plugins = [ github ]; };
  unknown = configure { plugins = [ "does.not.exist" ]; };
in
assert empty.aoePluginCatalog == null && empty.aoePlugins == { };
assert builtins.attrNames subset.aoePlugins == [ github ];
assert !(builtins.tryEval (toString unknown.aoePluginCatalog)).success;
pkgs.runCommand "check-aoe-plugins" { nativeBuildInputs = [ pkgs.python3 ]; } ''
  export HOME="$TMPDIR/home"
  export XDG_CONFIG_HOME="$HOME/.config"
  export XDG_DATA_HOME="$HOME/.local/share"
  export XDG_CACHE_HOME="$HOME/.cache"
  mkdir -p "$XDG_CONFIG_HOME" "$XDG_DATA_HOME" "$XDG_CACHE_HOME"
  python3 - ${lib.getExe package} ${package.aoePluginCatalog} ${expected} \
    ${inputs.agent-of-empires}/plugins/featured.toml ${darwin} <<'PY'
  import json
  import subprocess
  import sys
  import tomllib
  from pathlib import Path

  binary, catalog, expected_file, featured_file, platform = sys.argv[1:]
  catalog = Path(catalog)
  expected = json.loads(Path(expected_file).read_text())
  featured = tomllib.loads(Path(featured_file).read_text())["plugins"]
  if platform != "darwin":
      featured.pop("agent-of-empires.reminders")
  assert expected.keys() == featured.keys(), (expected.keys(), featured.keys())

  def aoe(*args):
      return subprocess.run([binary, "plugin", *args], check=True, capture_output=True, text=True)

  result = aoe("list")
  assert not any(line.startswith("warning:") for line in result.stderr.splitlines()), result.stderr
  managed = {line.split()[0]: line for line in result.stdout.splitlines()
             if line.startswith("agent-of-empires.")}
  assert set(managed) == set(expected), result.stdout
  for plugin, metadata in expected.items():
      versions = featured[plugin]["versions"]
      latest = max(versions, key=lambda version: tuple(map(int, version.split("."))))
      assert metadata == {"version": latest, "treeHash": versions[latest]}, (plugin, metadata)
      assert managed[plugin].split()[:3] == [plugin, latest, "featured"], managed[plugin]
      assert managed[plugin].endswith("needs approval"), managed[plugin]
      root = catalog / "plugins" / plugin
      assert aoe("hash", str(root)).stdout.strip() == metadata["treeHash"], plugin
  PY
  touch "$out"
''
