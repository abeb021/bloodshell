{ lib, stdenv, fetchurl, git, cacert, autoPatchelfHook, pkg-config, proot, python3, clang, lld, wayland, libxkbcommon, freetype, harfbuzz
, fontconfig, pipewire, libglvnd, libgbm, linux-pam, vulkan-loader }:
let
  version = builtins.head (builtins.match ''.*[ ]version: "([0-9.]+)".*'' (builtins.readFile ../engine/package.blood));
  toolchain = builtins.head (builtins.match ''.*toolchain: "([0-9.]+)".*'' (builtins.readFile ../workspace.blood));
  host = {
    x86_64-linux = { name = "linux-x86_64"; loader = "/lib64"; hash = "sha256-DF6Qh37aKhdFANvgLzezWwxedxp+YJGbPrQstRf9foQ="; };
    aarch64-linux = { name = "linux-arm64"; loader = "/lib"; hash = "sha256-aKDdCfQ4buijnEEghX4BX8lK+hgwypg0G7eg+ylLIkk="; };
  }.${stdenv.hostPlatform.system};
  # The compiler is published as a binary, and its library only accepts that same one: it cannot be patched to look for the
  # loader where Nix has it. proot puts the loader where the compiler looks.
  blood = stdenv.mkDerivation {
    pname = "blood";
    version = toolchain;
    src = fetchurl {
      url = "https://github.com/anomalyco/blood/releases/download/v${toolchain}/blood-${toolchain}-${host.name}.tar.gz";
      inherit (host) hash;
    };
    sourceRoot = ".";
    dontFixup = true;
    installPhase = ''
      mkdir -p $out/toolchain $out/bin
      cp -a . $out/toolchain/
      cat > $out/bin/blood << END
      #!${stdenv.shell}
      exec ${proot}/bin/proot -b ${stdenv.cc.libc}/lib:${host.loader} $out/toolchain/blood "\$@"
      END
      chmod +x $out/bin/blood
    '';
  };
  # What package.lock names. Blood checks it again. After changing the lock, Nix says the new sum.
  libraries = stdenv.mkDerivation {
    name = "bloodshell-libraries";
    src = lib.fileset.toSource { root = ../.; fileset = lib.fileset.unions [ ../engine/package.blood ../vendor/lua/package.blood ../workspace.blood ../package.lock ]; };
    nativeBuildInputs = [ blood git cacert ];
    impureEnvVars = lib.fetchers.proxyImpureEnvVars;
    buildPhase = "HOME=$TMPDIR BLOOD_PKG_CACHE=$out blood pkg fetch && rm -rf $out/git";
    dontInstall = true;
    dontFixup = true;
    outputHashMode = "recursive";
    outputHash = "sha256-XILjMjXPkfSbZ8da6LN1Db0nw4E9JZDKQdYmb8UlIl4=";
  };
in stdenv.mkDerivation {
  pname = "bloodshell";
  inherit version;
  src = lib.fileset.toSource {
    root = ../.;
    fileset = lib.fileset.unions [ ../engine ../vendor ../docs ../examples ../tools ../packaging ../workspace.blood ../package.lock ../LICENSE ];
  };
  nativeBuildInputs = [ blood pkg-config python3 clang lld autoPatchelfHook ];
  buildInputs = [ wayland libxkbcommon freetype harfbuzz fontconfig pipewire libglvnd libgbm stdenv.cc.cc.lib ];
  # They are opened with dlopen, so nothing in the binary names them.
  runtimeDependencies = map lib.getLib [ freetype harfbuzz fontconfig pipewire libglvnd libgbm wayland linux-pam vulkan-loader ];
  buildPhase = ''
    runHook preBuild
    export HOME=$TMPDIR BLOOD_CPU=generic BLOOD_CC=${clang}/bin/clang BLOOD_PKG_CACHE=$TMPDIR/libraries
    # Blood only trusts a folder of whoever runs it.
    cp -r ${libraries} $BLOOD_PKG_CACHE && chmod -R u+w,go-w $BLOOD_PKG_CACHE
    patchShebangs tools
    tools/build.sh
    runHook postBuild
  '';
  installPhase = ''
    runHook preInstall
    install -Dm755 build/bloodshell $out/bin/bloodshell
    install -Dm644 packaging/bloodshell.service $out/lib/systemd/user/bloodshell.service
    substituteInPlace $out/lib/systemd/user/bloodshell.service --replace-fail /usr/bin $out/bin
    mkdir -p $out/share/doc/bloodshell
    cp -r examples $out/share/doc/bloodshell/
    runHook postInstall
  '';
  meta = {
    description = "Bars, menus, notifications and overlays for Wayland, written in Lua";
    homepage = "https://github.com/NachoOsella/bloodshell";
    license = lib.licenses.mit;
    mainProgram = "bloodshell";
    platforms = [ "x86_64-linux" "aarch64-linux" ];
  };
}
