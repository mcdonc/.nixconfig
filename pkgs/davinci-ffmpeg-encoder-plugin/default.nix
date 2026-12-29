{
  lib,
  stdenv,
  cmake,
  fetchFromGitHub,
  ffmpeg,
  libva,
}:

# FFmpeg encoder plugin for DaVinci Resolve Studio (upstream:
# https://github.com/EdvinNilsson/ffmpeg_encoder_plugin). Adds
# ffmpeg-backed encoders to Resolve's Deliver tab: x264/x265/SVT-AV1
# (CPU) and VAAPI/Vulkan/NVENC (GPU) where available. On keithmoon's
# R9700 the VAAPI encoders ride the card's VCN block via Mesa
# (h264_vaapi / hevc_vaapi / av1_vaapi, verified against
# /dev/dri/renderD128). Encoder plugins are Studio-only and are loaded
# from <resolve-root>/IOPlugins/, so the consuming override in
# flake.nix installs this into the patched inner resolve derivation.
#
# The plugin links against shared ffmpeg (libavcodec/libavutil) and
# libva; at runtime its RUNPATH resolves those from the store, and
# libva finds radeonsi_drv_video.so through /run/opengl-driver (both
# /nix and /run are bind-mounted into Resolve's FHS sandbox).
stdenv.mkDerivation (finalAttrs: {
  pname = "davinci-ffmpeg-encoder-plugin";
  version = "1.5.2";

  src = fetchFromGitHub {
    owner = "EdvinNilsson";
    repo = "ffmpeg_encoder_plugin";
    tag = "v${finalAttrs.version}";
    hash = "sha256-FukqbhYpYmADMZL3ss1uUMUjNxarrTfZwahIimqe3gg=";
  };

  nativeBuildInputs = [ cmake ];

  buildInputs = [
    ffmpeg
    libva
  ];

  # Vulkan video headers are deliberately not provided: the Vulkan
  # encode path stays compiled out and VAAPI is the AMD route. (The
  # CMakeLists warns; that is expected.)

  installPhase = ''
    runHook preInstall

    # Resolve's IOPlugins bundle layout (the .dvcp is the loadable
    # plugin; upstream installs exactly this tree under
    # /opt/resolve/IOPlugins on standard installs).
    mkdir -p $out/IOPlugins/ffmpeg_encoder_plugin.dvcp.bundle/Contents/Linux-x86-64
    cp ffmpeg_encoder_plugin.dvcp $out/IOPlugins/ffmpeg_encoder_plugin.dvcp.bundle/Contents/Linux-x86-64/

    runHook postInstall
  '';

  meta = {
    description = "FFmpeg encoders (x264/x265/SVT-AV1 + VAAPI/NVENC GPU) as DaVinci Resolve Studio IO plugin";
    homepage = "https://github.com/EdvinNilsson/ffmpeg_encoder_plugin";
    license = lib.licenses.gpl3Plus;
    platforms = lib.platforms.linux;
  };
})
