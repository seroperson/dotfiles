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
    version = "0.17.2";
    repository = "Dicklesworthstone/destructive_command_guard";
    assets = {
      x86_64-linux = {
        name = "dcg-x86_64-unknown-linux-musl.tar.xz";
        hash = "sha256-w5PU1WuMSB3qOEVuT4gptLtWPG9vtUFFc3SsS+mSjbQ=";
      };
      aarch64-darwin = {
        name = "dcg-aarch64-apple-darwin.tar.xz";
        hash = "sha256-TDNUYAvuqZCWInsP91rdc6OjOn/Ao95KoEhTUC4+kJM=";
      };
    };
  };

  omp = (mkBinary {
    pname = "omp";
    version = "18.22.2";
    repository = "can1357/oh-my-pi";
    archive = false;
    libraries = [ pkgs.stdenv.cc.cc.lib ];
    assets = {
      x86_64-linux = {
        name = "omp-linux-x64";
        hash = "sha256-gKaSxa25xxEkuxHne9fts8+Pu6tpgNsyBty2pMspBbU=";
      };
      aarch64-darwin = {
        name = "omp-darwin-arm64";
        hash = "sha256-0CJT+fXhO6+ir2pqdzz3UxAZ03N5sHOiBLG+EouWFFg=";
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

  bladebro = mkBinary {
    pname = "bladebro";
    version = "4.8.4";
    repository = "dondai44423/bladebro";
    archive = false;
    libraries = [ pkgs.stdenv.cc.cc.lib ];
    assets = {
      x86_64-linux = {
        name = "bladebro-linux-x86_64";
        hash = "sha256-h0OdRjLxjSGvj+Ah0twGlXLhaIzvTah0oe6O+X9sQ2I=";
      };
      aarch64-darwin = {
        name = "bladebro-darwin-arm64";
        hash = "sha256-2yX978I3FmDpGsolsbIa7hKKtIcidAcVsZW+zMoZ/Qg=";
      };
    };
  };

  # the real-browser lane needs bladebro beside the real Chrome, which lives on the Windows host
  bladebro-windows = (mkBinary {
    pname = "bladebro.exe";
    version = "4.8.4";
    repository = "dondai44423/bladebro";
    archive = false;
    assets.x86_64-linux = {
      name = "bladebro-windows-x64.exe";
      hash = "sha256-gv+c6QCoeijggT2igv733V2T8XySJ51CYq252OzA614=";
    };
  }).overrideAttrs (_: {
    meta.platforms = [ "x86_64-linux" ];
  });
}
