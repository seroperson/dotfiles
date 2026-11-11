{ pkgs }:
let
  inherit (pkgs) lib;
  isLinux = pkgs.stdenv.hostPlatform.isLinux;
  mkBinary = { pname, version, repository, assets, archive ? true, libraries ? [ ] }:
    let
      asset = assets.${pkgs.stdenv.hostPlatform.system};
    in
    pkgs.stdenvNoCC.mkDerivation {
      inherit pname version;
      src = pkgs.fetchurl {
        url = "https://github.com/${repository}/releases/download/v${version}/${asset.name}";
        inherit (asset) hash;
      };
      sourceRoot = ".";
      dontUnpack = !archive;
      dontConfigure = true;
      dontBuild = true;
      dontStrip = true;
      nativeBuildInputs = lib.optionals isLinux [ pkgs.autoPatchelfHook ];
      buildInputs = lib.optionals isLinux libraries;
      dontAutoPatchelf = true;
      installPhase = ''
        runHook preInstall
        install -Dm755 "${if archive then pname else "$src"}" "$out/bin/${pname}"
        runHook postInstall
      '';
      postFixup = lib.optionalString isLinux ''
        autoPatchelf -- "$out"
      '';
      meta = {
        mainProgram = pname;
        platforms = [ "x86_64-linux" "aarch64-darwin" ];
        sourceProvenance = [ lib.sourceTypes.binaryNativeCode ];
      };
    };
in
{
  agf = mkBinary {
    pname = "agf";
    version = "0.15.1";
    repository = "subinium/agf";
    libraries = [ pkgs.stdenv.cc.cc.lib ];
    assets = {
      x86_64-linux = {
        name = "agf-x86_64-unknown-linux-gnu.tar.gz";
        hash = "sha256-2yHAbwooj4MoeYKCeDA8r6bY8elndR7n2plio8DArus=";
      };
      aarch64-darwin = {
        name = "agf-aarch64-apple-darwin.tar.gz";
        hash = "sha256-fBKMi+7LCIBrJCAi6MJZbFcjR54IktlLTmSipc4i6GE=";
      };
    };
  };

  dcg = mkBinary {
    pname = "dcg";
    version = "0.16.0";
    repository = "Dicklesworthstone/destructive_command_guard";
    assets = {
      x86_64-linux = {
        name = "dcg-x86_64-unknown-linux-musl.tar.xz";
        hash = "sha256-59hg66f5nLXVU1sAlCGWquPWyiLsBJSR10yXqrVWtkI=";
      };
      aarch64-darwin = {
        name = "dcg-aarch64-apple-darwin.tar.xz";
        hash = "sha256-Bs1gmxm5iNJn6/rD5nNuURukLHoXRvTsKvUpWoswD+A=";
      };
    };
  };

  omp = (mkBinary {
    pname = "omp";
    version = "18.18.3";
    repository = "can1357/oh-my-pi";
    archive = false;
    libraries = [ pkgs.stdenv.cc.cc.lib ];
    assets = {
      x86_64-linux = {
        name = "omp-linux-x64";
        hash = "sha256-jJoXj+107B2iGq+30ozZg5s7DJ59YHyGzDthdzVXKfQ=";
      };
      aarch64-darwin = {
        name = "omp-darwin-arm64";
        hash = "sha256-h+jlkwRt+xBH41mthFZI/8i9qRqlmpeFaQ1RB/Viwy0=";
      };
    };
  }).overrideAttrs (old: lib.optionalAttrs isLinux {
    nativeBuildInputs = old.nativeBuildInputs ++ [ pkgs.python3 ];
    # Optional native modules loaded in-process need libstdc++ available by soname
    preFixup = ''
      patchelf --add-needed libstdc++.so.6 "$out/bin/omp"
    '';
    postFixup = old.postFixup + ''
      # patchelf relocates .gnu.version_d without updating Bun's DT_VERDEF pointer
      python3 -I - "$out/bin/omp" <<'PY'
      import struct
      import sys

      with open(sys.argv[1], "r+b") as binary:
          binary.seek(40)
          section_offset = struct.unpack("<Q", binary.read(8))[0]
          binary.seek(58)
          section_size, section_count = struct.unpack("<HH", binary.read(4))
          for index in range(section_count):
              binary.seek(section_offset + index * section_size + 4)
              section_type = struct.unpack("<I", binary.read(4))[0]
              binary.seek(8, 1)
              address, offset, size = struct.unpack("<QQQ", binary.read(24))
              if section_type == 0x6ffffffd:
                  version_address = address
              elif section_type == 6:
                  dynamic_offset, dynamic_size = offset, size
          for offset in range(dynamic_offset, dynamic_offset + dynamic_size, 16):
              binary.seek(offset)
              if struct.unpack("<Q", binary.read(8))[0] == 0x6ffffffc:
                  binary.write(struct.pack("<Q", version_address))
                  break
      PY
    '';
  });
}
