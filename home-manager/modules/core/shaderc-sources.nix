# Workaround: Stage Shaderc for Ollama's Vulkan build without network access.
# The pinned archives provide the Shaderc root and third_party/{glslang,spirv-tools,spirv-headers}
# expected by llama.cpp's Shaderc subproject.
# Remove with llama-cpp-shaderc-sources.json when the pinned Ollama recipe
# configures Shaderc offline.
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
