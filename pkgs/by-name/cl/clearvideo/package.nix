{
  lib,
  stdenv,
  rustPlatform,
  fetchFromGitHub,
  fetchurl,
  autoPatchelfHook,
  patchelf,
  makeWrapper,
  wrapGAppsHook3,
  python3,
  gobject-introspection,
  gtk3,
  libayatana-appindicator,
  libva,
  libdrm,
  vulkan-loader,
  util-linux,
  zstd,
  noto-fonts-color-emoji,
  shaderc,
  libheif,
  libjxl,
  librsvg,
  coreutils,
  systemd,
}:

let
  version = "1.1.0";

  # The NPU bundle's content id, as named in the release asset.
  npuId = "87bd4f96d5d7c7fc";

  # The tray is a Python program; point its shebang and the `sys.executable`
  # used for cvbg.py at an interpreter that has PyGObject and Pillow.
  trayPython = python3.withPackages (
    ps: with ps; [
      pygobject3
      pillow
    ]
  );

  # Build-time Python environment for reactions.atlas: Pillow renders the
  # four Noto Color Emoji glyphs.
  atlasPython = python3.withPackages (ps: [ ps.pillow ]);

  # The release's prebuilt NPU designs and weights.  The engine is built from
  # source, but the IRON toolchain needed to compile the NPU programs is not
  # packaged; upstream ships this bundle for exactly that reason.
  npu = fetchurl {
    url = "https://github.com/LLJY/clearvideo/releases/download/v${version}/clearvideo-npu-${npuId}.tar.zst";
    hash = "sha256-SyyQUqDMHOmZXbdGeBNsGSHpMt72WPZl/0LYktcyPUc=";
  };

  # Programs from the tray's optional external picture decoders.  Pillow
  # handles JPEG, PNG, WebP, AVIF, GIF, BMP and TIFF by itself.
  decoderPath = lib.makeBinPath [
    libheif.bin
    libjxl.bin
    librsvg
  ];
in
rustPlatform.buildRustPackage (finalAttrs: {
  pname = "clearvideo";
  inherit version;

  src = fetchFromGitHub {
    owner = "LLJY";
    repo = "clearvideo";
    tag = "v${version}";
    hash = "sha256-LKbKjVS9sTwe78cwO7l+WIOWmoEz15wWOhPJIx3Gymc=";
  };

  cargoRoot = "engine";
  buildAndTestSubdir = finalAttrs.cargoRoot;
  cargoHash = "sha256-vQ5lEyCZUkxmRxOIf3GKVIehgHMTaMU9Rv3Hgp8nDaM=";
  cargoBuildFlags = [
    "-p"
    "clearvideo"
  ];

  # The engine's tests need the GPU, the NPU and the (unpublished) golden
  # fixtures, so they cannot run in the sandbox.
  doCheck = false;

  nativeBuildInputs = [
    autoPatchelfHook
    patchelf
    makeWrapper
    wrapGAppsHook3
    gobject-introspection
    zstd
    atlasPython
    shaderc
    noto-fonts-color-emoji
  ];

  buildInputs = [
    libva
    libdrm
    vulkan-loader
    stdenv.cc.cc.lib
    util-linux.lib
    gtk3
    libayatana-appindicator
  ];

  # Keep the NPU shim's own `$ORIGIN/lib` RUNPATH and resolve the XRT libraries
  # it ships against the copies inside the bundle, not against a system XRT.
  autoPatchelfFlags = [ "--preserve-origin" ];

  # ash loads the Vulkan loader with dlopen at runtime, so it never appears as
  # a DT_NEEDED entry.  Add it to every RPATH that autoPatchelf writes.
  appendRunpaths = [ "${lib.getLib vulkan-loader}/lib" ];

  postPatch = ''
    # The engine opens the package's NPU bundle unless the user has built their
    # own (~/.local/lib/clearvideo/npu).
    substituteInPlace engine/crates/cv-npu/src/npu.rs \
      --replace-fail 'const PACKAGED: &str = "/usr/lib/clearvideo/npu";' \
        'const PACKAGED: &str = "${placeholder "out"}/lib/clearvideo/npu";'

    # The reaction atlas is generated below and installed into the package.
    substituteInPlace engine/crates/cv-post/src/reactions.rs \
      --replace-fail 'Some(PathBuf::from("/usr/share/clearvideo/reactions.atlas"))' \
        'Some(PathBuf::from("${placeholder "out"}/share/clearvideo/reactions.atlas"))'

    # The tray lives in $out/bin; its fallback for cvbg.py and its shebang must
    # point into the store as well.
    substituteInPlace tray/clearvideo-tray.py \
      --replace-fail 'Path("/usr/lib/clearvideo")' 'Path("${placeholder "out"}/lib/clearvideo")' \
      --replace-fail '#!/usr/bin/python3' '#!${trayPython}/bin/python3'
    substituteInPlace tray/cvbg.py \
      --replace-fail '#!/usr/bin/python3' '#!${trayPython}/bin/python3'

    # Use the packaged Noto Color Emoji font instead of asking fontconfig for it.
    # The original statement spans two lines; replace the call with the literal
    # path, then drop the argument line.
    substituteInPlace engine/setup/emoji_atlas.py \
      --replace-fail '    font_path = subprocess.check_output(' \
        '    font_path = "${noto-fonts-color-emoji}/share/fonts/noto/NotoColorEmoji.ttf"'
    substituteInPlace engine/setup/emoji_atlas.py \
      --replace-fail '        ["fc-match", "-f", "%{file}", "Noto Color Emoji"], text=True).strip()' \
        '        # fc-match argument removed: the packaged font path above is used'

    # The unit is installed for users of the package outside NixOS; the NixOS
    # module defines its own service with the package and wrapper paths.
    substituteInPlace engine/setup/clearvideo.service \
      --replace-fail 'ExecStart=/usr/bin/clearvideo run' \
        'ExecStart=${placeholder "out"}/bin/clearvideo run' \
      --replace-fail 'ExecReload=/bin/kill -HUP $MAINPID' \
        'ExecReload=${coreutils}/bin/kill -HUP $MAINPID'
  '';

  preBuild = ''
    ${atlasPython}/bin/python3 engine/setup/emoji_atlas.py "$TMPDIR/reactions.atlas"
  '';

  postInstall = ''
    install -Dm644 "$TMPDIR/reactions.atlas" "$out/share/clearvideo/reactions.atlas"

    install -Dm644 engine/setup/clearvideo.service "$out/lib/systemd/user/clearvideo.service"

    install -Dm755 tray/clearvideo-tray.py "$out/bin/clearvideo-tray"
    install -Dm644 tray/cvbg.py "$out/lib/clearvideo/cvbg.py"
    install -Dm644 tray/clearvideo-tray.desktop "$out/share/applications/clearvideo-tray.desktop"
    install -Dm644 tray/clearvideo-tray.desktop "$out/etc/xdg/autostart/clearvideo-tray.desktop"

    mkdir -p "$out/lib/clearvideo"
    zstd -dc ${npu} | tar -xf - -C "$TMPDIR"
    cp -a "$TMPDIR/clearvideo-npu-${npuId}/npu" "$out/lib/clearvideo/npu"
    chmod -R u+w "$out/lib/clearvideo/npu"

    install -Dm644 -t "$out/share/licenses/clearvideo" \
      LICENSE NOTICE \
      "$TMPDIR/clearvideo-npu-${npuId}/licenses/"*
    install -Dm644 README.md "$out/share/doc/clearvideo/README.md"
  '';

  # Do not wrap the engine: NixOS uses it as the source of a
  # security.wrappers entry to give it cap_sys_nice, which requires an ELF
  # binary.  Give it an explicit RUNPATH for the Vulkan loader, which the
  # engine dlopens at runtime, and wrap only the tray.
  dontWrapGApps = true;

  postFixup = ''
    wrapGApp "$out/bin/clearvideo-tray" \
      --prefix PATH : ${decoderPath}:${lib.makeBinPath [ systemd ]}
  '';

  meta = {
    description = "Webcam enhancer for AMD Ryzen AI laptops";
    longDescription = ''
      ClearVideo improves a webcam picture with face lighting, denoising,
      colour correction and background blur or replacement.  The neural
      networks run on the Ryzen AI NPU and the image processing on the Radeon
      iGPU; the result is published as a virtual camera named "ClearVideo".

      This package builds the Rust engine and the GTK tray from source and
      installs the prebuilt NPU designs and weights published with the release.

      On NixOS, enable `services.clearvideo` to set up the virtual camera, the
      kernel module and the user service declaratively, instead of running
      upstream's imperative `clearvideo-setup-camera` script.
    '';
    homepage = "https://github.com/LLJY/clearvideo";
    changelog = "https://github.com/LLJY/clearvideo/releases/tag/v${version}";
    license = with lib.licenses; [
      gpl3Plus
      asl20
      mit
      ofl
    ];
    sourceProvenance = with lib.sourceTypes; [
      fromSource
      binaryNativeCode
    ];
    mainProgram = "clearvideo";
    platforms = [ "x86_64-linux" ];
  };
})
