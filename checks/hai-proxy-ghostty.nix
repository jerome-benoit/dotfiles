{ pkgs }:
pkgs.runCommand "hai-proxy-ghostty-check" { nativeBuildInputs = [ pkgs.python3 ]; } ''
  python3 ${./hai-proxy-ghostty-test.py} \
    ${../home-manager/modules/development/hai-proxy-ghostty.py} \
    ${../home-manager/modules/development/hai-proxy-ghostty.applescript}
  touch "$out"
''
