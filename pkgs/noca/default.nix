{
  lib,
  buildGoModule,
  fetchFromGitHub,
  makeWrapper,
  cosign,
}:

buildGoModule rec {
  pname = "noca";
  version = "0.0.2";

  src = fetchFromGitHub {
    owner = "NVIDIA";
    repo = "NOCA";
    rev = "0807956d52a0da2664259973ceb5d1e9122dd00f";
    hash = "sha256-sljOQJglH+/R7Hx31aPel0XJRQwNTROaGrhWss/P/ho=";
  };

  vendorHash = "sha256-uYNBeAXXHFVmtfTRE6u4sMQlhN1cL+ampnFXmoyN9n0=";

  subPackages = [ "." ];

  ldflags = [
    "-s"
    "-w"
    "-X github.com/NVIDIA/NOCA/internal/buildinfo.Version=${version}"
    "-X github.com/NVIDIA/NOCA/internal/buildinfo.Commit=0807956d52a0da2664259973ceb5d1e9122dd00f"
    "-X github.com/NVIDIA/NOCA/internal/buildinfo.Date=2026-12-23T04:22:46Z"
  ];

  nativeBuildInputs = [ makeWrapper ];

  # Cosign is not on NOCA's trusted-path list when installed from Nix.
  # Session variables also set this; the wrapper covers a bare `noca`.
  postInstall = ''
    # The module path is github.com/NVIDIA/NOCA, so the installed binary
    # is named NOCA. The CLI users run is noca.
    mv "$out/bin/NOCA" "$out/bin/noca"
    wrapProgram "$out/bin/noca" \
      --set-default NOCA_COSIGN_BIN "${cosign}/bin/cosign"
  '';

  meta = {
    description = "NVIDIA-Labs Open Computer Agent CLI";
    homepage = "https://github.com/NVIDIA/NOCA";
    license = lib.licenses.asl20;
    platforms = lib.platforms.linux;
    mainProgram = "noca";
    sourceProvenance = [ lib.sourceTypes.fromSource ];
  };
}
