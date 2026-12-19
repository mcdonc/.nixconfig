{ pkgs, pkgs-unstable, ... }:

{
  services.ollama.enable = true;
  services.ollama.package = pkgs-unstable.ollama-cuda;
  systemd.services.ollama.serviceConfig.MemoryDenyWriteExecute = pkgs.lib.mkForce false;
  # services.ollama.acceleration = "cuda"; # removed in 26.05; use package instead
  services.ollama.loadModels = [
    "codellama:7b"
    "qwen2.5-coder:7b"
    "qwen3:8b"
  ];
  services.ollama.environmentVariables = {
    "OLLAMA_CONTEXT_LENGTH" = "64000";
    "OLLAMA_ORIGINS" = "*";
  };

  services.open-webui.enable = true;
  services.open-webui.package = pkgs-unstable.open-webui;

  # NB: cuda-maintainers cachix dropped 2026-12 — reads now require an
  # auth token (401 anonymously); see roles/llamacpp.nix.
}
