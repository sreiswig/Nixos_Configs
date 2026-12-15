# fugu-bot: hardened, opt-in systemd units (DRAFT, not imported by any host).
#
# Grounded in fugu-bot Phase 1 (cursor/phase-1-local-gateway-3718 @ 295c886f,
# cross-checked against 76d84fa6, r2 review):
#   - There is no daemon and no listener. fugu-bot is a CLI (chat, approve, deny,
#     verify, rebuild, events, search, telegram, dispatch) plus a Telegram
#     adapter whose "telegram" command performs ONE getUpdates call and exits.
#   - Configuration is environment variables only (see config.py). Secrets
#     (SAKANA_API_KEY, TELEGRAM_BOT_TOKEN, SPARK_API_KEY) are read from the
#     environment, not from files, so EnvironmentFile (root-owned, 0600) is the
#     only option; LoadCredential would need an app change.
#   - State is one directory (0700) holding fugu.db (0600, SQLite WAL) and a
#     sandbox/ work directory for the optional run_shell tool.
#   - run_shell wraps commands in bubblewrap only when FUGU_SHELL_ALLOWLIST is
#     non-empty. That is the only reason this module has two hardening profiles.
#
# Secure by default: enable = false, no port, no firewall change, no vhost,
# no shell tool, no hosted tier, Telegram off and in dry-run.
{
  config,
  lib,
  pkgs,
  ...
}:

let
  inherit (lib)
    mkEnableOption
    mkIf
    mkOption
    types
    ;

  cfg = config.services.fugu-bot;

  stateDir = "/var/lib/fugu-bot";
  shellEnabled = cfg.shellAllowlist != [ ];

  flag = b: if b then "1" else "0";
  csv = lib.concatStringsSep ",";

  # Only variables that fugu-bot's config.py reads. Secrets are NOT here.
  environment = {
    FUGU_BOT_STATE_DIR = stateDir;
    FUGU_BOT_DB = "${stateDir}/fugu.db";
    SPARK_BASE_URL = cfg.sparkBaseUrl;
    SPARK_MODEL = cfg.sparkModel;
    FUGU_HOSTED_OPT_IN = flag cfg.hostedOptIn;
    FUGU_DEEP_OPT_IN = flag cfg.deepOptIn;
    FUGU_ROUTINE_TIER = cfg.routineTier;
    FUGU_MAX_COST_USD = cfg.maxCostUsd;
    FUGU_MAX_STEPS = toString cfg.maxSteps;
    FUGU_MAX_WALL_SECONDS = toString cfg.maxWallSeconds;
    FUGU_APPROVAL_TTL_SECONDS = toString cfg.approvalTtlSeconds;
    FUGU_READ_ROOTS = csv cfg.readRoots;
    FUGU_SHELL_ALLOWLIST = csv cfg.shellAllowlist;
    # Never opt into the unsandboxed shell fallback added in 295c886f.
    FUGU_SHELL_ALLOW_UNSANDBOXED = "0";
    FUGU_EGRESS_PERMIT_TAGS = csv cfg.egressPermitTags;
    FUGU_EGRESS_PERMIT_SENSITIVITIES = csv cfg.egressPermitSensitivities;
    TELEGRAM_ALLOWED_USER_IDS = csv (map toString cfg.telegram.allowedUserIds);
    TELEGRAM_DRY_RUN = flag cfg.telegram.dryRun;
  }
  // lib.optionalAttrs (cfg.aiDispatchBaseUrl != null) {
    AI_DISPATCH_BASE_URL = cfg.aiDispatchBaseUrl;
  };

  # Empty when package is null, so the "package must be set" assertion is the
  # error instead of a null-to-string coercion failure while building units.
  exe = lib.optionalString (cfg.package != null) "${cfg.package}/bin/fugu-bot";

  # Runs after EnvironmentFile= has been applied, so it always wins.
  pinEnv = "${pkgs.coreutils}/bin/env FUGU_SHELL_ALLOW_UNSANDBOXED=0";

  # bubblewrap command line used by tools.py _shell_command(), minus the target.
  # The ExecStartPre probe uses the same flags (including --proc, which the
  # app's own probe omits) so a sandbox that breaks bwrap fails the unit.
  # Since 295c886f the app refuses to run shell commands without bwrap unless
  # FUGU_SHELL_ALLOW_UNSANDBOXED=1 (default 0), so the probe is defense in
  # depth plus an early, visible failure instead of a per-command error.
  bwrapProbe = "${pkgs.bubblewrap}/bin/bwrap --unshare-net --unshare-pid --die-with-parent --proc /proc --dev /dev --ro-bind / / -- ${pkgs.coreutils}/bin/true";

  # Directives that hold for both profiles. Verified compatible with bwrap
  # by emulation: NoNewPrivileges, empty CapabilityBoundingSet,
  # ProtectProc=invisible.
  common = {
    User = "fugu-bot";
    Group = "fugu-bot";
    StateDirectory = "fugu-bot";
    StateDirectoryMode = "0700";
    UMask = "0077";
    EnvironmentFile = lib.optional (cfg.environmentFile != null) cfg.environmentFile;
    # EnvironmentFile= overrides Environment=, so drop any value it sets.
    # The env pin in ExecStart (pinEnv) is the hard guarantee.
    UnsetEnvironment = [ "FUGU_SHELL_ALLOW_UNSANDBOXED" ];

    # fugu-bot refuses a state dir equal to $HOME, so the user's home stays
    # /var/empty and does not collide with StateDirectory.
    ProtectSystem = "strict";
    ProtectHome = true;
    PrivateTmp = true;
    PrivateDevices = true;
    NoNewPrivileges = true;
    CapabilityBoundingSet = "";
    AmbientCapabilities = "";
    ProtectKernelModules = true;
    ProtectKernelLogs = true;
    ProtectControlGroups = true;
    ProtectClock = true;
    ProtectHostname = true;
    RestrictSUIDSGID = true;
    RestrictRealtime = true;
    LockPersonality = true;
    SystemCallArchitectures = "native";
    SystemCallErrorNumber = "EPERM";
    # CPython 3.12 + httpx + pydantic-core (Rust) + sqlite3 need no W+X pages
    # (checked with PR_SET_MDWE on the box). Set false only if a
    # future dependency JITs.
    MemoryDenyWriteExecute = cfg.memoryDenyWriteExecute;
    RemoveIPC = true;
    # No listener exists. Outbound only. bwrap --unshare-net sets up loopback
    # over rtnetlink, so AF_NETLINK is added on bwrapProfile, not here.
    # verifySandbox is common // strictProfile and never runs bwrap, so verify
    # keeps this base set even when the shell profile is enabled.
    RestrictAddressFamilies = [
      "AF_UNIX"
      "AF_INET"
      "AF_INET6"
    ];
  };

  # No run_shell: nothing in the process creates namespaces or mounts procfs,
  # so every namespace and /proc restriction can be on.
  strictProfile = {
    ProtectKernelTunables = true;
    ProtectProc = "invisible";
    ProcSubset = "pid";
    PrivateUsers = true;
    RestrictNamespaces = true;
    SystemCallFilter = [
      "@system-service"
      "~@privileged"
      "~@resources"
    ];
  };

  # run_shell enabled: bubblewrap creates user, mount, pid and net namespaces
  # and mounts a fresh procfs, which conflicts with the directives that are
  # relaxed here:
  #   ProtectKernelTunables=false: read-only /proc/sys overmounts are locked
  #     mounts, and the kernel then refuses the fresh procfs mount (EPERM).
  #   ProcSubset=all: subset=pid hides /proc/sys, and bwrap reads
  #     /proc/sys/kernel/overflowuid.
  #   PrivateUsers=false, RestrictNamespaces="user mnt pid net": bwrap needs
  #     to create those namespaces.
  #   SystemCallFilter adds @mount: for the bind mounts and procfs mount.
  #   ProtectKernelLogs=false: systemd bind-mounts /dev/null over /proc/kmsg
  #     as a locked mount, which breaks bwrap --proc /proc (EPERM).
  #   ProtectHostname=false: systemd bind-mounts /proc/sys/kernel/hostname and
  #     /proc/sys/kernel/domainname read-only as locked mounts, same failure.
  # The first two failures were reproduced by emulation on the draft box; the
  # last two were found by the PR #61 verification review.
  bwrapProfile = {
    ProtectKernelTunables = false;
    ProtectProc = "invisible";
    ProcSubset = "all";
    PrivateUsers = false;
    RestrictNamespaces = "user mnt pid net";
    SystemCallFilter = [
      "@system-service"
      "@mount"
    ];
    # systemd mounts /dev/null over /proc/kmsg and read-only overmounts on
    # /proc/sys/kernel/{hostname,domainname}; these become locked mounts, so
    # bwrap --proc /proc fails with EPERM while they are in place.
    ProtectKernelLogs = false;
    ProtectHostname = false;
    # bwrap --unshare-net configures loopback through rtnetlink. Only this
    # profile gets AF_NETLINK; the strict profile and verify do not.
    RestrictAddressFamilies = [
      "AF_UNIX"
      "AF_INET"
      "AF_INET6"
      "AF_NETLINK"
    ];
    ExecStartPre = [ bwrapProbe ];
  };

  sandbox = common // (if shellEnabled then bwrapProfile else strictProfile);
  verifySandbox = common // strictProfile;

  # systemd-run -p arguments mirroring a unit's serviceConfig.
  # SystemCallFilter is emitted once per element: systemd only treats a "~"
  # at the start of each assignment as "deny", so a space-joined
  # "@system-service ~@privileged ~@resources" would silently ignore the
  # two deny entries. RestrictAddressFamilies and UnsetEnvironment take
  # space-separated lists where "~" applies to the whole value or has no
  # meaning, so joining them is correct. An empty list renders as "Key=".
  renderProp =
    k: v:
    let
      one = x: "-p ${lib.escapeShellArg "${k}=${x}"}";
    in
    if builtins.isList v then
      if k == "SystemCallFilter" && v != [ ] then
        lib.concatMapStringsSep " " (x: one (toString x)) v
      else
        one (lib.concatStringsSep " " (map toString v))
    else if builtins.isBool v then
      one (if v then "true" else "false")
    else
      one (toString v);

  # Same hardening as the active service profile. ExecStartPre has no
  # transient-unit equivalent here; the app itself refuses to run shell
  # commands without a working bwrap unless FUGU_SHELL_ALLOW_UNSANDBOXED=1.
  ctlProps = lib.concatStringsSep " " (
    lib.mapAttrsToList renderProp (
      lib.filterAttrs (
        k: _:
        !(builtins.elem k [
          "User"
          "Group"
          "EnvironmentFile"
          "ExecStartPre"
        ])
      ) sandbox
    )
    ++ lib.optional (cfg.environmentFile != null) (renderProp "EnvironmentFile" cfg.environmentFile)
  );

  ctlPath = lib.concatStringsSep ":" (
    [ "/run/current-system/sw/bin" ]
    ++ lib.optionals shellEnabled (
      map (p: "${lib.getBin p}/bin") ([ pkgs.bubblewrap ] ++ cfg.shellPackages)
    )
  );

  # Wrapper for operator commands (approve, deny, verify, rebuild, events).
  # They must run as the service user because state is 0700/0600.
  ctl = pkgs.writeShellScriptBin "fugu-bot-ctl" ''
    exec sudo ${config.systemd.package}/bin/systemd-run --pipe --wait --collect --quiet --expand-environment=no \
      --uid=fugu-bot --gid=fugu-bot \
      ${ctlProps} \
      ${
        lib.concatStringsSep " " (
          lib.mapAttrsToList (k: v: "-E ${lib.escapeShellArg "${k}=${v}"}") environment
        )
      } \
      -E PATH=${lib.escapeShellArg ctlPath} \
      ${pinEnv} ${exe} "$@"
  '';
in
{
  options.services.fugu-bot = {
    enable = mkEnableOption "fugu-bot (local-first personal agent, Phase 1: CLI, Telegram poller, event-log verify)";

    package = mkOption {
      type = types.nullOr types.package;
      default = null;
      description = ''
        The fugu-bot package providing bin/fugu-bot. fugu-bot has no Nix
        packaging yet (Python 3.12, hatchling, deps httpx and pydantic). This
        stays null until a package exists; enabling the service without one
        fails evaluation.
      '';
    };

    environmentFile = mkOption {
      type = types.nullOr types.str;
      default = null;
      example = "/var/lib/fugu-bot-secrets/fugu-bot.env";
      description = ''
        Host path (outside the Nix store) of a root-owned, mode 0600 file with
        lines such as SAKANA_API_KEY=..., TELEGRAM_BOT_TOKEN=..., SPARK_API_KEY=....
        systemd reads it as root before dropping privileges, so the service
        user cannot read it. Never use a Nix path or "''${./file}".
      '';
    };

    sparkBaseUrl = mkOption {
      type = types.str;
      default = "http://localhost:8001/v1";
      description = ''
        OpenAI-compatible local endpoint (Spark vLLM). fugu-bot itself only
        accepts loopback, private LAN, or Tailscale CGNAT (100.64.0.0/10) here.
      '';
    };

    sparkModel = mkOption {
      type = types.str;
      default = "spark-local";
      description = "Model name served by the local endpoint (SPARK_MODEL).";
    };

    hostedOptIn = mkOption {
      type = types.bool;
      default = false;
      description = ''
        FUGU_HOSTED_OPT_IN. Required before any call to Sakana. Data leaves
        the LAN when this is true; the egress filter is still the app's job.
      '';
    };

    deepOptIn = mkOption {
      type = types.bool;
      default = false;
      description = "FUGU_DEEP_OPT_IN. Second flag required for the fugu-ultra tier.";
    };

    routineTier = mkOption {
      type = types.enum [
        "local"
        "bulk"
        "default"
        "deep"
      ];
      default = "local";
      description = "FUGU_ROUTINE_TIER.";
    };

    maxCostUsd = mkOption {
      type = types.strMatching "[0-9]+(\\.[0-9]+)?";
      default = "1";
      description = "FUGU_MAX_COST_USD, hard stop per run for estimated hosted spend.";
    };

    maxSteps = mkOption {
      type = types.ints.positive;
      default = 8;
      description = "FUGU_MAX_STEPS.";
    };

    maxWallSeconds = mkOption {
      type = types.ints.positive;
      default = 120;
      description = "FUGU_MAX_WALL_SECONDS, active time per run.";
    };

    approvalTtlSeconds = mkOption {
      type = types.ints.positive;
      default = 900;
      description = "FUGU_APPROVAL_TTL_SECONDS.";
    };

    readRoots = mkOption {
      type = types.listOf types.str;
      default = [ ];
      description = ''
        FUGU_READ_ROOTS, absolute directories the read_file tool may read.
        Empty means read_file reads nothing. They are only readable if the
        sandbox lets the service user see them (ProtectHome hides /home).
      '';
    };

    shellAllowlist = mkOption {
      type = types.listOf types.str;
      default = [ ];
      example = [ "ls" ];
      description = ''
        FUGU_SHELL_ALLOWLIST, bare command names for the run_shell tool.
        Empty (default) means run_shell can run nothing and bubblewrap is
        never invoked, so the strict systemd profile is used. Non-empty
        switches to the bubblewrap-compatible profile, which is weaker.
        Caution before setting this: at 295c886f, bwrap still mounts / read-only,
        so an approved command can read fugu.db (same uid). Upstream denies
        shells, interpreters, git, make, nix, sudo and docker in run_shell.
      '';
    };

    shellPackages = mkOption {
      type = types.listOf types.package;
      default = [ ];
      description = "Packages put on the unit PATH so allowlisted commands resolve (bare names).";
    };

    egressPermitTags = mkOption {
      type = types.listOf types.str;
      default = [ ];
      description = "FUGU_EGRESS_PERMIT_TAGS. Each entry is an explicit exception to default-deny egress.";
    };

    egressPermitSensitivities = mkOption {
      type = types.listOf types.str;
      default = [ ];
      description = "FUGU_EGRESS_PERMIT_SENSITIVITIES. Each entry is an explicit exception.";
    };

    aiDispatchBaseUrl = mkOption {
      type = types.nullOr types.str;
      default = null;
      example = "http://127.0.0.1:8000";
      description = "AI_DISPATCH_BASE_URL for the read-only (GET only) client. Prefer loopback.";
    };

    memoryDenyWriteExecute = mkOption {
      type = types.bool;
      default = true;
      description = "systemd MemoryDenyWriteExecute for the units. Disable only if a dependency needs W+X pages.";
    };

    telegram = {
      enable = mkEnableOption "the Telegram poll timer (one getUpdates call per run)";

      dryRun = mkOption {
        type = types.bool;
        default = true;
        description = ''
          TELEGRAM_DRY_RUN. While true the poller never calls Telegram. Going
          live also needs environmentFile (TELEGRAM_BOT_TOKEN) and allowedUserIds.
        '';
      };

      allowedUserIds = mkOption {
        type = types.listOf types.int;
        default = [ ];
        description = "TELEGRAM_ALLOWED_USER_IDS. Empty means nobody is allowed.";
      };

      pollInterval = mkOption {
        type = types.str;
        default = "30s";
        description = ''
          Delay between the end of one poll and the start of the next
          (OnUnitInactiveSec), so runs never overlap. WARNING: Phase 1 keeps
          the Telegram update offset only in memory, so each one-shot run
          starts at offset 0. Do not go live until upstream persists it.
        '';
      };
    };

    verify.onCalendar = mkOption {
      type = types.nullOr types.str;
      default = "daily";
      description = "When to run fugu-bot verify (hash-chain check, read-only). null disables the timer.";
    };

    installControlWrapper = mkOption {
      type = types.bool;
      default = true;
      description = "Install fugu-bot-ctl, a sudo wrapper that runs the CLI as the service user.";
    };
  };

  config = mkIf cfg.enable {
    assertions = [
      {
        assertion = cfg.package != null;
        message = "services.fugu-bot.package must be set (fugu-bot has no Nix package yet).";
      }
      {
        assertion =
          cfg.environmentFile == null
          || (
            lib.hasPrefix "/" cfg.environmentFile && !(lib.hasPrefix builtins.storeDir cfg.environmentFile)
          );
        message = "services.fugu-bot.environmentFile must be an absolute host path outside the Nix store.";
      }
      {
        assertion = !cfg.hostedOptIn || cfg.environmentFile != null;
        message = "services.fugu-bot.hostedOptIn needs environmentFile (SAKANA_API_KEY).";
      }
      {
        assertion = !cfg.deepOptIn || cfg.hostedOptIn;
        message = "services.fugu-bot.deepOptIn requires hostedOptIn.";
      }
      {
        assertion =
          !cfg.telegram.enable
          || cfg.telegram.dryRun
          || (cfg.environmentFile != null && cfg.telegram.allowedUserIds != [ ]);
        message = "services.fugu-bot.telegram live polling needs environmentFile and a non-empty allowedUserIds.";
      }
      {
        assertion = lib.all (
          n: n != "" && !(lib.hasInfix "/" n) && !(lib.hasPrefix "." n)
        ) cfg.shellAllowlist;
        message = "services.fugu-bot.shellAllowlist entries must be bare command names (fugu-bot rejects paths).";
      }
      {
        assertion = lib.all (p: lib.hasPrefix "/" p) cfg.readRoots;
        message = "services.fugu-bot.readRoots must be absolute paths.";
      }
    ];

    users.users.fugu-bot = {
      isSystemUser = true;
      group = "fugu-bot";
      description = "fugu-bot service user";
      home = "/var/empty";
      createHome = false;
    };
    users.groups.fugu-bot = { };

    environment.systemPackages = mkIf cfg.installControlWrapper [ ctl ];

    systemd.services.fugu-bot = mkIf cfg.telegram.enable {
      description = "fugu-bot Telegram poll (one getUpdates call)";
      after = [ "network-online.target" ];
      wants = [ "network-online.target" ];
      inherit environment;
      path = lib.optional shellEnabled pkgs.bubblewrap ++ cfg.shellPackages;
      serviceConfig = sandbox // {
        Type = "oneshot";
        ExecStart = "${pinEnv} ${exe} telegram";
        TimeoutStartSec = cfg.maxWallSeconds + 60;
      };
    };

    systemd.timers.fugu-bot = mkIf cfg.telegram.enable {
      wantedBy = [ "timers.target" ];
      timerConfig = {
        OnBootSec = "2min";
        OnUnitInactiveSec = cfg.telegram.pollInterval;
      };
    };

    systemd.services.fugu-bot-verify = mkIf (cfg.verify.onCalendar != null) {
      description = "fugu-bot event-log hash chain verify (read-only)";
      inherit environment;
      # Always strict: fugu-bot verify only checks the event-log hash chain
      # and never invokes bwrap or run_shell, so it gets no bwrap relaxation,
      # no AF_NETLINK, and no bubblewrap on PATH, even when shellAllowlist
      # is non-empty.
      serviceConfig = verifySandbox // {
        Type = "oneshot";
        ExecStart = "${pinEnv} ${exe} verify";
        TimeoutStartSec = "10min";
      };
    };

    systemd.timers.fugu-bot-verify = mkIf (cfg.verify.onCalendar != null) {
      wantedBy = [ "timers.target" ];
      timerConfig = {
        OnCalendar = cfg.verify.onCalendar;
        Persistent = true;
        RandomizedDelaySec = "30min";
      };
    };
  };
}
