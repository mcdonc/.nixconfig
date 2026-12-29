{
  pkgs,
  lib,
  config,
  ...
}:

let
  # keithmoon is the only host importing this role that runs amdgpu
  # (R9700/RDNA4, swapped in 2026-12-20); nixcentre/optinix/thinknix*
  # run NVIDIA and keep the CUDA + nvidia-offload path.
  amdgpuHost = builtins.elem "amdgpu" config.services.xserver.videoDrivers;
in
{
  imports = [
    ./alsa-pulse.nix
  ];

  # NixOS wiki / DaVinci Resolve — "confirmed minimal configuration for
  # amdgpu, radeonsi and OpenCL via Mesa (Rusticl)": mesa.opencl in
  # hardware.graphics.extraPackages registers Rusticl as the OpenCL ICD,
  # and RUSTICL_ENABLE=radeonsi points it at the radeonsi driver.
  # Resolve requires OpenCL 1.2 GPU compute; on the R9700 this replaces
  # the CUDA path the NVIDIA hosts get. Gated so NVIDIA hosts are
  # unaffected.
  hardware.graphics = {
    enable = true;
    extraPackages = lib.mkIf amdgpuHost [ pkgs.mesa.opencl ];
  };
  # NB sessionVariables, not plain environment.variables: session vars
  # are set by pam_env at login and so reach the SDDM/Plasma graphical
  # session; plain variables only reach login shells via
  # /etc/set-environment. With the plain form Resolve saw only the Intel
  # CPU OpenCL platform (rusticl loaded but RUSTICL_ENABLE unset -> no
  # devices) -> "Unsupported GPU Processing Mode". The exec below sets
  # it too, so Resolve works even before the next login.
  environment.sessionVariables.RUSTICL_ENABLE = lib.mkIf amdgpuHost "radeonsi";

  # 25.05 gjs 1.82.2 tests fail for i686
  # 24.11 uses gjs 1.82.1; these tests also fail on i686 when only overriding
  # source

  # nixpkgs.overlays = [
  #   (self: super: {
  #     gjs = super.gjs.overrideAttrs (oldAttrs: {
  #       doCheck = false;
  #     });
  #   })
  # ];

  environment.systemPackages = [
    pkgs.davinci-resolve-studio
  ];

  home-manager.users.chrism = {
    xdg.desktopEntries = {
      davinci-studio = {
        name = "DaVinci Resolve Studio";
        genericName = "DaVinci Resolve Video Editor";
        # Resolve cannot run on native Wayland (qtwayland version
        # mismatch, nixpkgs#341634): force the xcb platform so it runs
        # under XWayland in the Wayland-only Plasma session. RUSTICL_ENABLE
        # is duplicated here as a belt-and-braces measure (session vars
        # only apply after the next login). NVIDIA hosts keep the
        # nvidia-offload PRIME wrapper (dGPU rendering).
        exec =
          if amdgpuHost
          then "env PULSE_LATENCY_MSEC=60 RUSTICL_ENABLE=radeonsi QT_QPA_PLATFORM=xcb davinci-resolve-studio"
          else "env PULSE_LATENCY_MSEC=60 nvidia-offload davinci-resolve-studio";
        terminal = false;
        categories = [
          "AudioVideo"
          "Recorder"
        ];
        mimeType = [ "application/x-resolveproj" ];
        icon = ./DV_Resolve.png;
      };
    };
  };
}
