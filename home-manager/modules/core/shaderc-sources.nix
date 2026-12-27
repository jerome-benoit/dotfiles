# Shaderc source tree for offline Vulkan builds. llama.cpp >= 1.2.0 compiles
# Shaderc from pinned archives fetched inside the sandbox, which has no
# network. This lays the four pinned releases out the way
# ggml/src/ggml-vulkan/cmake/shaderc/CMakeLists.txt expects: the Shaderc root
# plus third_party/{glslang,spirv-tools,spirv-headers}.
# Workaround: consumed by the llama-cpp and ollama-vulkan packages.
# Remove together with llama-cpp-shaderc-sources.json when the pinned Nixpkgs
# recipes configure the Shaderc subproject offline.
{ lib, pkgs }:
let
  shadercArchives = lib.mapAttrs (_: pkgs.fetchurl) (lib.importJSON ./llama-cpp-shaderc-sources.json);
in
pkgs.runCommand "llama-cpp-shaderc-sources" { } ''
  unpack() {
    mkdir -p "$2"
    tar -xzf "$1" --strip-components=1 -C "$2"
  }
  unpack ${shadercArchives.shaderc} "$out"
  unpack ${shadercArchives.glslang} "$out/third_party/glslang"
  unpack ${shadercArchives.spirv-tools} "$out/third_party/spirv-tools"
  unpack ${shadercArchives.spirv-headers} "$out/third_party/spirv-headers"
''
