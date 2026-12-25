{
  description = "NixOS Configuration Flake";

  inputs = {
    nixpkgs.url = "github:nixos/nixpkgs/nixos-unstable";
    home-manager.url = "github:nix-community/home-manager";
    home-manager.inputs.nixpkgs.follows = "nixpkgs";
    plasma-manager = {
      url = "github:pjones/plasma-manager";
      inputs.nixpkgs.follows = "nixpkgs";
      inputs.home-manager.follows = "home-manager";
    };
    # Follow nixpkgs so this input does not pull a second nixpkgs.
    nixos-hardware = {
      url = "github:NixOS/nixos-hardware/master";
      inputs.nixpkgs.follows = "nixpkgs";
    };
  };

  outputs = { self, nixpkgs, home-manager, plasma-manager, ... }@inputs:
    let
      system = "x86_64-linux";
      
      # Helper to create hosts with standard inputs and modules
      mkHost = { hostname, modules ? [], ... }:
        nixpkgs.lib.nixosSystem {
          inherit system;
          specialArgs = { inherit inputs; };
          modules = [
            ./hosts/${hostname} # Automatically imports default.nix in this dir

            # Local packages (available as pkgs.<name>; only installed where referenced)
            {
              nixpkgs.overlays = [ (import ./overlays/default.nix) ];
            }
            
            # Home Manager Integration
            home-manager.nixosModules.home-manager
            {
              home-manager.useGlobalPkgs = true;
              home-manager.useUserPackages = true;
              home-manager.backupFileExtension = "backup";
              home-manager.users.sam = {
                imports = [ 
                  ./modules/home-manager 
                  plasma-manager.homeModules.plasma-manager
                ] ++ (if builtins.pathExists (./hosts + "/${hostname}/home.nix") then [ (./hosts + "/${hostname}/home.nix") ] else []);
              };
              home-manager.extraSpecialArgs = { inherit inputs; };
            }
          ] ++ modules;
        };

      # Instantiate each host without building the system closure.
      # #34 adds warehouse and warehouse-secret-paths in the `//` set
      # below so checks.${system} stays one definition.
      evalChecks = nixpkgs.lib.mapAttrs' (
        name: cfg:
        nixpkgs.lib.nameValuePair "eval-nixos-${name}" (
          nixpkgs.legacyPackages.${system}.runCommand "eval-nixos-${name}"
            {
              toplevel = builtins.unsafeDiscardStringContext cfg.config.system.build.toplevel.drvPath;
            }
            ''
              test -n "$toplevel"
              printf '%s\n' "$toplevel" > "$out"
            ''
        )
      ) self.nixosConfigurations;
    in
    {
      # nix fmt
      formatter.x86_64-linux = nixpkgs.legacyPackages.x86_64-linux.nixfmt;

      nixosConfigurations = {
        sam-main = mkHost {
          hostname = "sam_main";
        };

        # 7040 AMD: hardware-configuration.nix has kvm-amd, and
        # system.stateVersion 23.11 is the original install (not the
        # 2025 AI 300 board). Plasma 6 + SDDM stay the desktop.
        # Apply with `nixos-rebuild test` before `switch` (kernel params).
        framework13 = mkHost {
          hostname = "framework13";
          modules = [
            inputs.nixos-hardware.nixosModules.framework-13-7040-amd
          ];
        };

        AIServer = mkHost {
          hostname = "AIServer";
        };

        asus_rog_1070 = mkHost {
          hostname = "asus_rog_1070";
        };

        # Dedicated Incus personal-cloud plane (Slice A). Stub hardware until Sam assigns a box.
        # CI evaluates this attr. Replace hardware-configuration.nix before the first switch.
        incus_cloud = mkHost {
          hostname = "incus_cloud";
        };

        dad_nas = mkHost {
          hostname = "dad_nas";
        };
      };

      checks.${system} = evalChecks // {
        # Build pkgs.noca so CI compiles the source pin, vendorHash, binary
        # rename, and Cosign wrapper. Host eval checks only instantiate it.
        noca-package =
          let
            pkgs = import nixpkgs {
              inherit system;
              overlays = [ (import ./overlays/default.nix) ];
              config.allowUnfree = true;
            };
          in
          pkgs.runCommand "noca-package" { inherit (pkgs) noca; } ''
            version="$("$noca/bin/noca" version)"
            printf '%s\n' "$version" | grep -F 'noca 0.0.2 (commit: 0807956d52a0da2664259973ceb5d1e9122dd00f'
            grep -F 'NOCA_COSIGN_BIN' "$noca/bin/noca"
            echo ok > "$out"
          '';

        # Pin framework13 NOCA enablement, groups, /usr/bin links, firewall
        # ports, and the absence of noca systemd units. Other hosts must
        # leave the module off and must not gain the /usr/bin/docker link.
        noca-eval =
          let
            inherit (nixpkgs) lib;
            pkgs = import nixpkgs {
              inherit system;
              overlays = [ (import ./overlays/default.nix) ];
              config.allowUnfree = true;
            };
            fw = self.nixosConfigurations.framework13;
            others = lib.removeAttrs self.nixosConfigurations [ "framework13" ];
            expectedLinks = [
              "L+ /usr/bin/docker - - - - ${fw.config.virtualisation.docker.package}/bin/docker"
              "L+ /usr/bin/cosign - - - - ${pkgs.cosign}/bin/cosign"
              "L+ /usr/bin/lsof - - - - ${pkgs.lsof}/bin/lsof"
            ];
            usrBinLinks = lib.filter (rule: lib.hasInfix "/usr/bin/" rule) fw.config.systemd.tmpfiles.rules;
            nocaUnits = lib.filter (name: lib.hasInfix "noca" name) (
              lib.attrNames fw.config.systemd.services ++ lib.attrNames fw.config.systemd.user.services
            );
            otherFailures = lib.concatMap (
              name:
              let
                cfg = others.${name};
                enabled = cfg.config.services ? noca && cfg.config.services.noca.enable;
                dockerLink = lib.any (rule: lib.hasInfix "/usr/bin/docker" rule) cfg.config.systemd.tmpfiles.rules;
              in
              lib.optional enabled "${name} has services.noca.enable"
              ++ lib.optional dockerLink "${name} has a /usr/bin/docker tmpfiles link"
            ) (lib.attrNames others);
            failures =
              lib.optional (!fw.config.services.noca.enable) "framework13 services.noca.enable is false"
              ++ lib.optional (
                !(lib.elem "docker" fw.config.users.users.sam.extraGroups)
              ) "framework13 sam is missing docker"
              ++ lib.optional (
                !(lib.elem "kvm" fw.config.users.users.sam.extraGroups)
              ) "framework13 sam is missing kvm"
              ++ lib.optional (
                lib.sort lib.lessThan usrBinLinks != lib.sort lib.lessThan expectedLinks
              ) "framework13 /usr/bin tmpfiles links differ"
              ++ lib.optional (!fw.config.networking.firewall.enable) "framework13 firewall is disabled"
              ++ lib.optional (
                fw.config.networking.firewall.allowedTCPPorts != [ 22 ]
              ) "framework13 allowedTCPPorts changed"
              ++ lib.optional (
                fw.config.networking.firewall.allowedUDPPorts != [ ]
              ) "framework13 allowedUDPPorts changed"
              ++ lib.optional (nocaUnits != [ ]) "framework13 has noca systemd units"
              ++ otherFailures;
          in
          pkgs.runCommand "noca-eval"
            {
              failures = lib.concatStringsSep "\n" failures;
              expectedLinks = lib.concatStringsSep "\n" expectedLinks;
              usrBinLinks = lib.concatStringsSep "\n" usrBinLinks;
            }
            ''
              if [ -n "$failures" ]; then
                printf '%s\n' "$failures" >&2
                printf 'expected /usr/bin links:\n%s\n' "$expectedLinks" >&2
                printf 'got /usr/bin links:\n%s\n' "$usrBinLinks" >&2
                exit 1
              fi
              echo ok > "$out"
            '';

        # Import the module on a minimal host without enabling it.
        noca-module-disabled =
          let
            inherit (nixpkgs) lib;
            pkgs = import nixpkgs {
              inherit system;
              overlays = [ (import ./overlays/default.nix) ];
              config.allowUnfree = true;
            };
            sys = lib.nixosSystem {
              inherit system;
              modules = [
                ./modules/services/noca.nix
                (
                  _:
                  {
                    boot.loader.grub.enable = false;
                    fileSystems."/" = {
                      device = "none";
                      fsType = "tmpfs";
                    };
                    system.stateVersion = "24.11";
                    users.users.sam.isNormalUser = true;
                    nixpkgs.overlays = [ (import ./overlays/default.nix) ];
                  }
                )
              ];
            };
            packageNames = map (pkg: pkg.pname or pkg.name or "") sys.config.environment.systemPackages;
            moduleLinks = lib.filter (
              rule:
              lib.hasInfix "/usr/bin/docker" rule
              || lib.hasInfix "/usr/bin/cosign" rule
              || lib.hasInfix "/usr/bin/lsof" rule
            ) sys.config.systemd.tmpfiles.rules;
            failures =
              lib.optional sys.config.services.noca.enable "disabled module evaluated enable = true"
              ++ lib.optional (lib.any (
                name: lib.hasPrefix "noca" name
              ) packageNames) "disabled module installed noca"
              ++ lib.optional (moduleLinks != [ ]) "disabled module added /usr/bin tmpfiles links"
              ++ lib.optional sys.config.services.gnome.gnome-keyring.enable "disabled module enabled GNOME Keyring";
          in
          pkgs.runCommand "noca-module-disabled" { failures = lib.concatStringsSep "\n" failures; } ''
            if [ -n "$failures" ]; then
              printf '%s\n' "$failures" >&2
              exit 1
            fi
            echo ok > "$out"
          '';

        warehouse =
        let
          pkgs = import nixpkgs {
            inherit system;
            overlays = [ (import ./overlays/default.nix) ];
            config.allowUnfree = true;
          };
        in
        pkgs.testers.nixosTest {
          name = "warehouse";
          nodes.machine = { lib, ... }: {
            imports = [ ./modules/services/data-warehouse.nix ];
            nixpkgs.pkgs = lib.mkForce pkgs;
            services.dataWarehouse = {
              enable = true;
              backup.enable = true;
              loaders.health = {
                script = lib.getExe pkgs.warehouse-load-health;
                onCalendar = "daily";
              };
            };
            users.users.sam = {
              isNormalUser = true;
              uid = 1000;
            };
            environment.systemPackages = [ pkgs.sqlite pkgs.python3 ];
            virtualisation.memorySize = 2048;
            system.stateVersion = "24.11";
          };
          testScript = ''
            machine.wait_for_unit("multi-user.target")

            # Empty raw tree: ExecCondition exit 1 skips, unit is not failed.
            machine.succeed("systemctl start warehouse-dbt.service")
            machine.fail("systemctl is-failed warehouse-dbt.service")
            machine.succeed("test \"$(systemctl show -p Result --value warehouse-dbt.service)\" = exec-condition")

            # Placeholder repo and missing password: backup and check skip.
            machine.succeed("test -s /etc/restic/warehouse-repo")
            machine.succeed("grep -qx PLACEHOLDER /etc/restic/warehouse-repo")
            machine.succeed("systemctl start restic-backups-warehouse.service")
            machine.succeed("systemctl start warehouse-restic-check.service")
            machine.fail("systemctl is-failed restic-backups-warehouse.service")
            machine.fail("systemctl is-failed warehouse-restic-check.service")
            machine.succeed("test \"$(systemctl show -p Result --value restic-backups-warehouse.service)\" = exec-condition")
            machine.succeed("test \"$(systemctl show -p Result --value warehouse-restic-check.service)\" = exec-condition")

            # StateDirectory stays warehouse-owned. The inbox is outside it.
            # tmpfiles exits 0. warehouse cannot rename or plant under it.
            machine.succeed("stat -c '%a %U %G' /var/lib/warehouse | grep -qx '750 warehouse warehouse'")
            machine.succeed("stat -c '%a %U %G' /var/lib/warehouse-inbox | grep -qx '750 root warehouse'")
            machine.succeed("stat -c '%a %U %G' /var/lib/warehouse-inbox/health | grep -qx '3750 sam warehouse'")
            machine.succeed(
                r"""
                set -eu
                conf=$(grep -l inbox/health /etc/tmpfiles.d/* | head -1)
                systemd-tmpfiles --create "$conf"
                if runuser -u warehouse -- ln -sfn /tmp /var/lib/warehouse-inbox; then
                  echo "warehouse replaced inbox with a symlink"
                  exit 1
                fi
                if runuser -u warehouse -- mv /var/lib/warehouse-inbox /var/lib/warehouse-inbox.moved; then
                  echo "warehouse renamed inbox"
                  exit 1
                fi
                if runuser -u warehouse -- mkdir /var/lib/warehouse-inbox/health.evil; then
                  echo "warehouse created a directory in inbox"
                  exit 1
                fi
                if runuser -u warehouse -- mv /var/lib/warehouse-inbox/health /var/lib/warehouse-inbox/health.orig; then
                  echo "warehouse renamed inbox/health"
                  exit 1
                fi
                """
            )
            machine.succeed("install -d -o sam -g warehouse -m 3750 /var/lib/warehouse-inbox/health")
            machine.succeed(
                "sqlite3 /var/lib/warehouse-inbox/health/data.db "
                + "\"CREATE TABLE metrics (id TEXT PRIMARY KEY, kind TEXT NOT NULL, category TEXT NOT NULL, recorded_at TEXT NOT NULL, day TEXT NOT NULL, value REAL NOT NULL, unit TEXT NOT NULL, source TEXT NOT NULL, raw_name TEXT, notes TEXT);\""
            )
            machine.succeed(
                "sqlite3 /var/lib/warehouse-inbox/health/data.db "
                + "\"INSERT INTO metrics VALUES ('11111111-1111-4111-8111-111111111111', 'resting_heart_rate_bpm', 'heart', '2026-07-21T15:00:00+00:00', '2026-07-21', 58, 'beats per minute', 'Apple Watch', 'Apple Watch', 'route a/b');\""
            )
            machine.succeed(
                "sqlite3 /var/lib/warehouse-inbox/health/data.db "
                + "\"INSERT INTO metrics VALUES ('22222222-2222-4222-8222-222222222222', 'body_fat_pct', 'body', '2026-07-21T15:00:00+00:00', '2026-07-21', 0, '%', 'scale', 'scale', NULL);\""
            )
            machine.succeed(
                "sqlite3 /var/lib/warehouse-inbox/health/data.db "
                + "\"INSERT INTO metrics VALUES ('33333333-3333-4333-8333-333333333333', 'sleep_efficiency_pct', 'sleep', '2026-07-21T15:00:00+00:00', '2026-07-21', 1, '%', 'band', 'band', NULL);\""
            )
            machine.succeed(
                "sqlite3 /var/lib/warehouse-inbox/health/data.db "
                + "\"INSERT INTO metrics VALUES ('44444444-4444-4444-8444-444444444444', 'spo2_pct', 'body', '2026-07-21T15:00:00+00:00', '2026-07-21', 98, '%', 'band', 'band', NULL);\""
            )
            machine.succeed("chown sam:warehouse /var/lib/warehouse-inbox/health/data.db")
            machine.succeed("chmod 0640 /var/lib/warehouse-inbox/health/data.db")
            machine.succeed("cp -a /var/lib/warehouse-inbox/health/data.db /tmp/good-snapshot.db")
            machine.succeed("systemctl start warehouse-load-health.service")
            machine.succeed("test \"$(systemctl show -p Result --value warehouse-load-health.service)\" = success")
            machine.succeed("test \"$(ls -A /var/lib/warehouse-inbox/health | sort | paste -sd' ' -)\" = data.db")
            machine.succeed("systemctl start warehouse-load-health.service")
            machine.succeed("test \"$(systemctl show -p Result --value warehouse-load-health.service)\" = success")
            machine.succeed("test \"$(ls -A /var/lib/warehouse-inbox/health | sort | paste -sd' ' -)\" = data.db")
            machine.succeed("install -o sam -g warehouse -m 0640 /dev/null /var/lib/warehouse-inbox/health/.data.db.abcd.tmp")
            machine.succeed("systemctl start warehouse-load-health.service")
            machine.succeed("test \"$(systemctl show -p Result --value warehouse-load-health.service)\" = success")
            machine.succeed("test -f /var/lib/warehouse-inbox/health/.data.db.abcd.tmp")
            machine.succeed("test ! -s /var/lib/warehouse-inbox/health/.data.db.abcd.tmp")
            machine.succeed("rm -f /var/lib/warehouse-inbox/health/.data.db.abcd.tmp")
            machine.succeed("systemctl start warehouse-dbt.service")
            machine.succeed("systemctl start warehouse-dbt.service")
            machine.fail("systemctl is-failed warehouse-dbt.service")
            machine.succeed("test \"$(systemctl show -p Result --value warehouse-dbt.service)\" = success")

            # Placeholder variants skip (exit 1, Result=exec-condition).
            # A real repo plus a bad password mode fails the unit.
            # Root and mode 0400 or 0600 pass the guard scripts.
            machine.succeed(
                r"""
                set -eu
                repo=/etc/restic/warehouse-repo
                pass=/etc/restic/warehouse-password
                install -d -m 0700 /etc/restic
                install -m 0600 /dev/null "$pass"
                printf '%s\n' secret > "$pass"
                chmod 0400 "$pass"
                chown root:root "$pass"
                skip_case() {
                  systemctl reset-failed restic-backups-warehouse.service warehouse-restic-check.service || true
                  systemctl start restic-backups-warehouse.service
                  systemctl start warehouse-restic-check.service
                  test "$(systemctl show -p Result --value restic-backups-warehouse.service)" = exec-condition
                  test "$(systemctl show -p Result --value warehouse-restic-check.service)" = exec-condition
                  if systemctl is-failed restic-backups-warehouse.service; then
                    echo "backup unit failed on a placeholder"
                    exit 1
                  fi
                  if systemctl is-failed warehouse-restic-check.service; then
                    echo "check unit failed on a placeholder"
                    exit 1
                  fi
                }
                : > "$repo"
                skip_case
                printf ' \t \n' > "$repo"
                skip_case
                printf '""\n' > "$repo"
                skip_case
                printf "'PLACEHOLDER'\n" > "$repo"
                skip_case
                printf '"placeholder"\n' > "$repo"
                skip_case
                printf 'todo\n' > "$repo"
                skip_case
                printf 'TODO\n' > "$repo"
                skip_case
                printf '  ToDo  \n' > "$repo"
                skip_case
                printf 'placeholder\n' > "$repo"
                skip_case
                printf '%s\n' 'sftp:backup@host.example:/warehouse' > "$repo"
                chmod 0644 "$pass"
                chown root:root "$pass"
                systemctl reset-failed restic-backups-warehouse.service || true
                if systemctl start restic-backups-warehouse.service; then
                  echo "mode 0644 was accepted"
                  exit 1
                fi
                systemctl is-failed restic-backups-warehouse.service
                journalctl -u restic-backups-warehouse.service --no-pager | grep -F '0400 or 0600'
                chmod 0600 "$pass"
                chown 1000:0 "$pass"
                systemctl reset-failed restic-backups-warehouse.service || true
                if systemctl start restic-backups-warehouse.service; then
                  echo "non-root password file was accepted"
                  exit 1
                fi
                systemctl is-failed restic-backups-warehouse.service
                journalctl -u restic-backups-warehouse.service --no-pager | grep -F 'must be root-owned'
                chown root:root "$pass"
                chmod 0400 "$pass"
                cond=$(systemctl cat restic-backups-warehouse.service | awk -F= '/^ExecCondition=/ { print $2; exit }')
                pre=$(systemctl cat restic-backups-warehouse.service | awk -F= '/^ExecStartPre=.*password-mode/ { print $2; exit }')
                echo "cond=$cond"
                echo "pre=$pre"
                test -x "$cond"
                test -x "$pre"
                "$cond"
                "$pre"
                chmod 0600 "$pass"
                "$cond"
                "$pre"
                """
            )

            # WAL header, each sidecar, and a corrupt page all fail the unit.
            # The good rollback snapshot is restored afterward.
            machine.succeed(
                r"""
                set -eu
                inbox=/var/lib/warehouse-inbox/health
                rm -f /tmp/wal-snapshot.db /tmp/wal-snapshot.db-wal /tmp/wal-snapshot.db-shm
                sqlite3 /tmp/wal-snapshot.db 'PRAGMA journal_mode=WAL; CREATE TABLE t(x); INSERT INTO t VALUES (1);'
                sqlite3 /tmp/wal-snapshot.db 'PRAGMA wal_checkpoint(TRUNCATE);'
                rm -f /tmp/wal-snapshot.db-wal /tmp/wal-snapshot.db-shm
                cp -a /tmp/wal-snapshot.db "$inbox/data.db"
                chown sam:warehouse "$inbox/data.db"
                chmod 0640 "$inbox/data.db"
                systemctl reset-failed warehouse-load-health.service || true
                if systemctl start warehouse-load-health.service; then
                  echo "WAL snapshot was accepted"
                  exit 1
                fi
                journalctl -u warehouse-load-health.service --no-pager | grep -F 'rollback-journal'
                for suffix in wal shm journal; do
                  cp -a /tmp/good-snapshot.db "$inbox/data.db"
                  chown sam:warehouse "$inbox/data.db"
                  chmod 0640 "$inbox/data.db"
                  rm -f "$inbox/data.db-wal" "$inbox/data.db-shm" "$inbox/data.db-journal"
                  install -o sam -g warehouse -m 0640 /dev/null "$inbox/data.db-$suffix"
                  systemctl reset-failed warehouse-load-health.service || true
                  if systemctl start warehouse-load-health.service; then
                    echo "sidecar $suffix was accepted"
                    exit 1
                  fi
                  journalctl -u warehouse-load-health.service --no-pager | grep -F "data.db-$suffix"
                  rm -f "$inbox/data.db-$suffix"
                done
                cp -a /tmp/good-snapshot.db "$inbox/data.db"
                dd if=/dev/zero of="$inbox/data.db" bs=1 count=80 seek=100 conv=notrunc status=none
                chown sam:warehouse "$inbox/data.db"
                chmod 0640 "$inbox/data.db"
                systemctl reset-failed warehouse-load-health.service || true
                if systemctl start warehouse-load-health.service; then
                  echo "corrupt snapshot was accepted"
                  exit 1
                fi
                journalctl -u warehouse-load-health.service --no-pager | grep -E 'integrity_check|malformed'
                cp -a /tmp/good-snapshot.db "$inbox/data.db"
                chown sam:warehouse "$inbox/data.db"
                chmod 0640 "$inbox/data.db"
                rm -f "$inbox/data.db-wal" "$inbox/data.db-shm" "$inbox/data.db-journal"
                systemctl reset-failed warehouse-load-health.service || true
                """
            )

            # A symlinked inbox database is refused and does not publish Parquet.
            machine.succeed(
                "sqlite3 /tmp/secret.db "
                + "\"CREATE TABLE metrics (id TEXT PRIMARY KEY, kind TEXT NOT NULL, category TEXT NOT NULL, recorded_at TEXT NOT NULL, day TEXT NOT NULL, value REAL NOT NULL, unit TEXT NOT NULL, source TEXT NOT NULL, raw_name TEXT, notes TEXT);\""
            )
            machine.succeed(
                "sqlite3 /tmp/secret.db "
                + "\"INSERT INTO metrics VALUES ('secret-0', 'steps', 'activity', '2026-07-21T15:00:00+00:00', '2026-07-21', 1, 'count', 'secret', NULL, NULL);\""
            )
            machine.succeed("ln -sfn /tmp/secret.db /var/lib/warehouse-inbox/health/secret-link.db")
            machine.succeed(
                r"""
                set -eu
                set +e
                out=$(WAREHOUSE_WRITER_USER=sam warehouse-load-health --sqlite /var/lib/warehouse-inbox/health/secret-link.db --raw-root /tmp/wh-sym-raw --source health 2>&1)
                rc=$?
                set -e
                test "$rc" -ne 0
                printf '%s\n' "$out" | grep -F symlink
                test ! -e /tmp/wh-sym-raw/health
                """
            )

            # A groktor-style export runs as sam. Setgid makes the new
            # data.db group warehouse at mode 0640, and a second rename
            # replaces the existing file. The loader reads both.
            machine.succeed(
                r"""
                set -eu
                inbox=/var/lib/warehouse-inbox/health
                rm -f "$inbox/secret-link.db"
                stat -c '%a %U %G' "$inbox" | grep -qx '3750 sam warehouse'
                export_snapshot() {
                  runuser -u sam -- python3 -c 'import os,sqlite3,sys; inbox,sql=sys.argv[1:]; os.umask(0o027); tmp=os.path.join(inbox,".data.db."+os.urandom(4).hex()+".tmp"); conn=sqlite3.connect(tmp); conn.execute("PRAGMA synchronous=FULL"); conn.executescript(sql); conn.commit(); conn.close(); fd=os.open(tmp,os.O_RDONLY); os.fsync(fd); os.close(fd); dfd=os.open(inbox,os.O_RDONLY); os.fsync(dfd); os.close(dfd); os.replace(tmp, os.path.join(inbox,"data.db"))' "$inbox" "$1"
                }
                schema='CREATE TABLE metrics (id TEXT PRIMARY KEY, kind TEXT NOT NULL, category TEXT NOT NULL, recorded_at TEXT NOT NULL, day TEXT NOT NULL, value REAL NOT NULL, unit TEXT NOT NULL, source TEXT NOT NULL, raw_name TEXT, notes TEXT);'
                export_snapshot "$schema INSERT INTO metrics VALUES ('aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa', 'steps', 'activity', '2026-07-22T15:00:00+00:00', '2026-07-22', 11, 'count', 'export', NULL, NULL);"
                stat -c '%U %G %a' "$inbox/data.db" | grep -qx 'sam warehouse 640'
                systemctl reset-failed warehouse-load-health.service || true
                systemctl start warehouse-load-health.service
                test "$(systemctl show -p Result --value warehouse-load-health.service)" = success
                journalctl -u warehouse-load-health.service --no-pager | grep -F 'rows=1 files=1'
                export_snapshot "$schema INSERT INTO metrics VALUES ('aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa', 'steps', 'activity', '2026-07-22T15:00:00+00:00', '2026-07-22', 11, 'count', 'export', NULL, NULL); INSERT INTO metrics VALUES ('bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb', 'steps', 'activity', '2026-07-22T16:00:00+00:00', '2026-07-22', 22, 'count', 'export', NULL, NULL);"
                stat -c '%U %G %a' "$inbox/data.db" | grep -qx 'sam warehouse 640'
                systemctl reset-failed warehouse-load-health.service || true
                systemctl start warehouse-load-health.service
                test "$(systemctl show -p Result --value warehouse-load-health.service)" = success
                journalctl -u warehouse-load-health.service --no-pager | grep -F 'rows=2 files=1'
                test "$(ls -A "$inbox" | sort | paste -sd' ' -)" = data.db
                test ! -e "$inbox/data.db-wal"
                test ! -e "$inbox/data.db-shm"
                test ! -e "$inbox/data.db-journal"
                ids=$(duckdb -csv -c "select distinct id from read_parquet('/var/lib/warehouse/raw/health/**/*.parquet')")
                printf '%s\n' "$ids" | grep -qx 'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa'
                printf '%s\n' "$ids" | grep -qx 'bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb'
                chmod 0644 "$inbox/data.db"
                systemctl reset-failed warehouse-load-health.service || true
                if systemctl start warehouse-load-health.service; then
                  echo "mode 0644 snapshot was accepted"
                  exit 1
                fi
                journalctl -u warehouse-load-health.service --no-pager | grep -F '0640'
                chmod 0640 "$inbox/data.db"
                set +e
                out=$(runuser -u warehouse -- env -u WAREHOUSE_WRITER_USER -u WAREHOUSE_WRITER_UID \
                  warehouse-load-health --sqlite "$inbox/data.db" --raw-root /tmp/wh-nouid --source health 2>&1)
                rc=$?
                set -e
                test "$rc" -ne 0
                printf '%s\n' "$out" | grep -F 'not configured'
                test ! -e /tmp/wh-nouid/health
                ln "$inbox/data.db" "$inbox/data.db.hard"
                systemctl reset-failed warehouse-load-health.service || true
                if systemctl start warehouse-load-health.service; then
                  echo "hardlinked snapshot was accepted"
                  exit 1
                fi
                journalctl -u warehouse-load-health.service --no-pager | grep -F 'hard link'
                rm -f "$inbox/data.db.hard"
                test "$(ls -A "$inbox" | sort | paste -sd' ' -)" = data.db
                # A symlink planted in place of inbox/ must not be followed
                # by tmpfiles, and the foreign directory must keep its owner.
                conf=$(grep -l inbox/health /etc/tmpfiles.d/* | head -1)
                install -d -o root -g root -m 0755 /tmp/wh-foreign
                echo keep > /tmp/wh-foreign/marker
                mv /var/lib/warehouse-inbox /var/lib/warehouse-inbox.real
                ln -s /tmp/wh-foreign /var/lib/warehouse-inbox
                set +e
                systemd-tmpfiles --create "$conf"
                planted_rc=$?
                set -e
                stat -c '%a %U %G' /tmp/wh-foreign | grep -qx '755 root root'
                test -f /tmp/wh-foreign/marker
                rm -f /var/lib/warehouse-inbox
                mv /var/lib/warehouse-inbox.real /var/lib/warehouse-inbox
                test "$planted_rc" -eq 0 -o "$planted_rc" -eq 73
                systemd-tmpfiles --create "$conf"
                """
            )

            # Sweep removes only an owned real snapshot dir. A root-owned
            # directory with the same prefix, a symlink, and the inbox stay.
            machine.succeed(
                r"""
                set -eu
                rt=/tmp/wh-sweep
                rm -rf "$rt" /tmp/wh-sweep-victim /tmp/wh-sweep-raw
                install -d -o warehouse -g warehouse -m 0700 "$rt"
                install -d -o warehouse -g warehouse -m 0700 "$rt/warehouse-sqlite-mine"
                echo mine > "$rt/warehouse-sqlite-mine/x"
                install -d -o root -g root -m 0700 /tmp/wh-sweep-victim
                echo keep > /tmp/wh-sweep-victim/secret
                ln -s /tmp/wh-sweep-victim "$rt/warehouse-sqlite-link"
                install -d -o root -g root -m 0777 "$rt/warehouse-sqlite-foreign"
                echo keep > "$rt/warehouse-sqlite-foreign/x"
                install -d -o warehouse -g warehouse -m 0700 "$rt/keep-me"
                install -d -o warehouse -g warehouse -m 0700 /tmp/wh-sweep-raw
                before=$(ls -A /var/lib/warehouse-inbox/health | sort)
                runuser -u warehouse -- env RUNTIME_DIRECTORY="$rt" WAREHOUSE_WRITER_USER=sam \
                  warehouse-load-health --sqlite /var/lib/warehouse-inbox/health/data.db \
                  --raw-root /tmp/wh-sweep-raw --source health
                echo sweep-ran
                test ! -e "$rt/warehouse-sqlite-mine"
                echo mine-gone
                test -L "$rt/warehouse-sqlite-link"
                test -f /tmp/wh-sweep-victim/secret
                test -d "$rt/warehouse-sqlite-foreign"
                test -f "$rt/warehouse-sqlite-foreign/x"
                test -d "$rt/keep-me"
                after=$(ls -A /var/lib/warehouse-inbox/health | sort)
                test "$before" = "$after"
                test ! -e /var/lib/warehouse-inbox/health/data.db-shm
                """
            )
          '';
        };

      # Eval-time check: a store path in a secret option must fail an assertion.
      # The happy path is the warehouse VM test above (host paths under /etc).
        warehouse-secret-paths =
        let
          pkgs = import nixpkgs {
            inherit system;
            config.allowUnfree = true;
          };
          evalBad = nixpkgs.lib.nixosSystem {
            inherit system;
            modules = [
              ./modules/services/data-warehouse.nix
              (_: {
                boot.isContainer = true;
                system.stateVersion = "24.11";
                users.users.sam.isNormalUser = true;
                nixpkgs.overlays = [ (import ./overlays/default.nix) ];
                services.dataWarehouse = {
                  enable = true;
                  backup.passwordFile = builtins.storeDir + "/eeeeeeeeeeeeeeeeeeeeeeeeeeeeeeee-secret";
                  backup.repositoryFile = builtins.storeDir + "/ffffffffffffffffffffffffffffffff-repo";
                  loaders.health = {
                    script = "/bin/true";
                    environmentFile = builtins.storeDir + "/aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa-env";
                  };
                };
              })
            ];
          };
          failed = builtins.filter (a: !a.assertion) evalBad.config.assertions;
          msgs = nixpkgs.lib.concatMapStringsSep "\n" (a: a.message) failed;
        in
        pkgs.runCommand "warehouse-secret-paths" { inherit msgs; } ''
          printf '%s\n' "$msgs" | grep -F 'Nix store' >/dev/null
          printf '%s\n' "$msgs" | grep -F 'passwordFile' >/dev/null
          printf '%s\n' "$msgs" | grep -F 'environmentFile' >/dev/null
          echo ok > "$out"
        '';
      # Eval-only check, no VM and no systemd: no host imports
      # modules/services/fugu-bot.nix, so the host eval checks never evaluate it
      # with enable = true. This evaluates a minimal system with the module
      # enabled in the strict profile (shellAllowlist = [ ]) and the shell
      # profile (shellAllowlist = [ "ls" ]), with a stub package, and the same
      # two profiles with environmentFile set. It pins:
      #   - the full rendered text of fugu-bot.service, fugu-bot.timer,
      #     fugu-bot-verify.service, and fugu-bot-verify.timer (strict, shell,
      #     and both environmentFile variants). Every section is compared
      #     ([Unit], [Service], [Timer], [Install]). Lines inside a section
      #     are a multiset, except SystemCallFilter, whose order is pinned
      #     (the first entry selects allow or deny mode);
      #   - a plain Key=value line at column 0. Indented keys and "Key = value"
      #     fail. Comments and blank lines are ignored;
      #   - the exact set of fugu-* unit names, the exact set of socket unit
      #     names on this minimal system, overrideStrategy left at its default
      #     (asDropinIfExists), no aliases, and no fugu drop-in in
      #     environment.etc or in the generated systemd/system tree;
      #   - the fugu-bot-ctl systemd-run argv. Only a separate "-p" or "-E"
      #     token before the command is accepted. Attached forms (-pX, -EX),
      #     long forms (--property, --setenv), and any of those flags after
      #     the command or a "--" boundary are rejected. -p and -E payloads
      #     are multisets. SystemCallFilter -p order is pinned;
      #   - EnvironmentFile=/etc/fugu-bot/fugu-bot.env on the environmentFile
      #     variant, on all four service units and as the matching ctl -p flag;
      #   - the module assertions (negative cases, including the conjuncts
      #     that a single combined negative does not cover) and the
      #     null-package case.
      # Expected lines are written here on purpose. Reading them back out of
      # the module would let the check agree with a weakened module.
      # It does not run systemd or bwrap, so it does not prove the sandbox
      # works at runtime. Host-level overrides are out of scope: the module
      # is evaluated alone. Instantiating toplevel.drvPath proves the system
      # evaluates. That path is not a builder input (its string context would
      # build the NixOS closure, and test -n on the path only checked that
      # the string was non-empty), so this check does not build the closure.
      # The pins live in the builder, so nix flake check --no-build skips
      # them; CI runs a plain nix flake check, which builds this.
      fugu-bot-eval =
        let
          pkgs = nixpkgs.legacyPackages.${system};
          inherit (nixpkgs) lib;
          mkFugu =
            extra:
            nixpkgs.lib.nixosSystem {
              inherit system;
              modules = [
                ./modules/services/fugu-bot.nix
                (
                  { pkgs, ... }:
                  {
                    boot.loader.grub.enable = false;
                    fileSystems."/" = {
                      device = "none";
                      fsType = "tmpfs";
                    };
                    system.stateVersion = "24.11";
                    services.fugu-bot = {
                      enable = true;
                      package = pkgs.writeShellScriptBin "fugu-bot" "exit 0";
                      telegram.enable = true;
                    }
                    // extra;
                  }
                )
              ];
            };
          strict = mkFugu { };
          shell = mkFugu {
            shellAllowlist = [ "ls" ];
            shellPackages = [ pkgs.coreutils ];
          };
          # Host path, outside the store, so the environmentFile assertion passes.
          envFilePath = "/etc/fugu-bot/fugu-bot.env";
          strictEnv = mkFugu { environmentFile = envFilePath; };
          shellEnv = mkFugu {
            shellAllowlist = [ "ls" ];
            shellPackages = [ pkgs.coreutils ];
            environmentFile = envFilePath;
          };
          unit = sys: name: sys.config.systemd.units.${name}.unit;
          # Force toplevel evaluation without putting drvPath in the builder.
          toplevelOk =
            sys: lib.boolToString (builtins.stringLength sys.config.system.build.toplevel.drvPath > 0);
          ctlOf =
            sys:
            builtins.head (
              builtins.filter (p: (p.name or "") == "fugu-bot-ctl") sys.config.environment.systemPackages
            );
          lines = name: l: pkgs.writeText name (lib.concatStringsSep "\n" l + "\n");

          pkg = strict.config.services.fugu-bot.package;
          pin = "${pkgs.coreutils}/bin/env FUGU_SHELL_ALLOW_UNSANDBOXED=0";
          probe = "${pkgs.bubblewrap}/bin/bwrap --unshare-net --unshare-pid --die-with-parent --proc /proc --dev /dev --ro-bind / / -- ${pkgs.coreutils}/bin/true";
          # Same locale set and PATH shape NixOS renders into every service:
          # globalEnvironment plus systemd.defaultPath (bin paths, then sbin).
          localeArchive =
            "${
              pkgs.glibcLocales.override {
                allLocales = false;
                locales = [
                  "C.UTF-8/UTF-8"
                  "en_US.UTF-8/UTF-8"
                ];
              }
            }/lib/locale/locale-archive";
          tzdir = "${pkgs.tzdata}/share/zoneinfo";
          defaultPath = [
            pkgs.coreutils
            pkgs.findutils
            pkgs.gnugrep
            pkgs.gnused
            pkgs.systemd
          ];
          renderPath = ps: lib.makeBinPath ps + ":" + lib.makeSearchPathOutput "bin" "sbin" ps;
          baseUnitPath = renderPath defaultPath;
          # shell fugu-bot.service prepends bubblewrap and shellPackages.
          # verify does not set path, so it keeps defaultPath in both profiles.
          shellUnitPath = renderPath ([ pkgs.bubblewrap pkgs.coreutils ] ++ defaultPath);
          envLines =
            allow: unitPath:
            map (kv: ''Environment="${builtins.elemAt kv 0}=${builtins.elemAt kv 1}"'') [
              [ "FUGU_APPROVAL_TTL_SECONDS" "900" ]
              [ "FUGU_BOT_DB" "/var/lib/fugu-bot/fugu.db" ]
              [ "FUGU_BOT_STATE_DIR" "/var/lib/fugu-bot" ]
              [ "FUGU_DEEP_OPT_IN" "0" ]
              [ "FUGU_EGRESS_PERMIT_SENSITIVITIES" "" ]
              [ "FUGU_EGRESS_PERMIT_TAGS" "" ]
              [ "FUGU_HOSTED_OPT_IN" "0" ]
              [ "FUGU_MAX_COST_USD" "1" ]
              [ "FUGU_MAX_STEPS" "8" ]
              [ "FUGU_MAX_WALL_SECONDS" "120" ]
              [ "FUGU_READ_ROOTS" "" ]
              [ "FUGU_ROUTINE_TIER" "local" ]
              [ "FUGU_SHELL_ALLOWLIST" allow ]
              [ "FUGU_SHELL_ALLOW_UNSANDBOXED" "0" ]
              [ "LOCALE_ARCHIVE" localeArchive ]
              [ "PATH" unitPath ]
              [ "SPARK_BASE_URL" "http://localhost:8001/v1" ]
              [ "SPARK_MODEL" "spark-local" ]
              [ "TELEGRAM_ALLOWED_USER_IDS" "" ]
              [ "TELEGRAM_DRY_RUN" "1" ]
              [ "TZDIR" tzdir ]
            ];
          hardening = [
            "AmbientCapabilities="
            "CapabilityBoundingSet="
            "LockPersonality=true"
            "MemoryDenyWriteExecute=true"
            "NoNewPrivileges=true"
            "PrivateDevices=true"
            "PrivateTmp=true"
            "ProtectClock=true"
            "ProtectControlGroups=true"
            "ProtectHome=true"
            "ProtectKernelModules=true"
            "ProtectSystem=strict"
            "RemoveIPC=true"
            "RestrictRealtime=true"
            "RestrictSUIDSGID=true"
            "StateDirectory=fugu-bot"
            "StateDirectoryMode=0700"
            "SystemCallArchitectures=native"
            "SystemCallErrorNumber=EPERM"
            "UMask=0077"
            "UnsetEnvironment=FUGU_SHELL_ALLOW_UNSANDBOXED"
          ];
          strictProfile = [
            "PrivateUsers=true"
            "ProcSubset=pid"
            "ProtectHostname=true"
            "ProtectKernelLogs=true"
            "ProtectKernelTunables=true"
            "ProtectProc=invisible"
            "RestrictNamespaces=true"
            "SystemCallFilter=@system-service"
            "SystemCallFilter=~@privileged"
            "SystemCallFilter=~@resources"
          ];
          shellProfile = [
            "PrivateUsers=false"
            "ProcSubset=all"
            "ProtectHostname=false"
            "ProtectKernelLogs=false"
            "ProtectKernelTunables=false"
            "ProtectProc=invisible"
            "RestrictNamespaces=user mnt pid net"
            "SystemCallFilter=@system-service"
            "SystemCallFilter=@mount"
          ];
          afBase = [
            "RestrictAddressFamilies=AF_UNIX"
            "RestrictAddressFamilies=AF_INET"
            "RestrictAddressFamilies=AF_INET6"
          ];
          afNetlink = afBase ++ [ "RestrictAddressFamilies=AF_NETLINK" ];
          identity = [
            "User=fugu-bot"
            "Group=fugu-bot"
            "Type=oneshot"
          ];
          # Full unit text. Section order does not matter to the checker.
          # SystemCallFilter stays in list order so the order pin can see it.
          serviceUnit =
            command: storeName: body:
            pkgs.writeText "fugu-unit-${storeName}" (
              "[Unit]\n"
              + lib.concatStringsSep "\n" (
                if command == "verify" then
                  [ "Description=fugu-bot event-log hash chain verify (read-only)" ]
                else
                  [
                    "After=network-online.target"
                    "Description=fugu-bot Telegram poll (one getUpdates call)"
                    "Wants=network-online.target"
                  ]
              )
              + "\n\n[Service]\n"
              + lib.concatStringsSep "\n" body
              + "\n"
            );
          mkExpected =
            {
              name,
              allow,
              profile,
              af,
              command,
              timeout,
              unitPath,
              bwrap ? false,
              environmentFile ? null,
            }:
            serviceUnit command name (
              envLines allow unitPath
              ++ hardening
              ++ profile
              ++ af
              ++ identity
              ++ lib.optional (environmentFile != null) "EnvironmentFile=${environmentFile}"
              ++ [
                "TimeoutStartSec=${timeout}"
                "ExecStart=${pin} ${pkg}/bin/fugu-bot ${command}"
              ]
              ++ lib.optional bwrap "ExecStartPre=${probe}"
            );
          expected = {
            strictService = mkExpected {
              name = "strict-service";
              allow = "";
              profile = strictProfile;
              af = afBase;
              command = "telegram";
              timeout = "180";
              unitPath = baseUnitPath;
            };
            shellService = mkExpected {
              name = "shell-service";
              allow = "ls";
              profile = shellProfile;
              af = afNetlink;
              command = "telegram";
              timeout = "180";
              unitPath = shellUnitPath;
              bwrap = true;
            };
            strictVerify = mkExpected {
              name = "strict-verify";
              allow = "";
              profile = strictProfile;
              af = afBase;
              command = "verify";
              timeout = "10min";
              unitPath = baseUnitPath;
            };
            # verify stays on the strict profile and the base address families
            # in both variants. AF_NETLINK is only on the bwrap service.
            shellVerify = mkExpected {
              name = "shell-verify";
              allow = "ls";
              profile = strictProfile;
              af = afBase;
              command = "verify";
              timeout = "10min";
              unitPath = baseUnitPath;
            };
            strictEnvService = mkExpected {
              name = "strict-env-service";
              allow = "";
              profile = strictProfile;
              af = afBase;
              command = "telegram";
              timeout = "180";
              unitPath = baseUnitPath;
              environmentFile = envFilePath;
            };
            shellEnvService = mkExpected {
              name = "shell-env-service";
              allow = "ls";
              profile = shellProfile;
              af = afNetlink;
              command = "telegram";
              timeout = "180";
              unitPath = shellUnitPath;
              bwrap = true;
              environmentFile = envFilePath;
            };
            strictEnvVerify = mkExpected {
              name = "strict-env-verify";
              allow = "";
              profile = strictProfile;
              af = afBase;
              command = "verify";
              timeout = "10min";
              unitPath = baseUnitPath;
              environmentFile = envFilePath;
            };
            shellEnvVerify = mkExpected {
              name = "shell-env-verify";
              allow = "ls";
              profile = strictProfile;
              af = afBase;
              command = "verify";
              timeout = "10min";
              unitPath = baseUnitPath;
              environmentFile = envFilePath;
            };
          };

          # Timers do not vary with the shell profile or environmentFile.
          # [Unit] is empty. [Install] is the wantedBy symlink source.
          timerText =
            storeName: timerLines:
            pkgs.writeText storeName (
              "[Unit]\n\n[Timer]\n"
              + lib.concatStringsSep "\n" timerLines
              + "\n\n[Install]\nWantedBy=timers.target\n"
            );
          expectedPollTimer = timerText "fugu-bot-timer" [
            "OnBootSec=2min"
            "OnUnitInactiveSec=30s"
          ];
          expectedVerifyTimer = timerText "fugu-bot-verify-timer" [
            "OnCalendar=daily"
            "Persistent=true"
            "RandomizedDelaySec=30min"
          ];

          fuguUnitList = [
            "fugu-bot.service"
            "fugu-bot.timer"
            "fugu-bot-verify.service"
            "fugu-bot-verify.timer"
          ];
          joinLines = xs: lib.concatStringsSep "\n" xs;
          fuguNamesOf =
            sys:
            joinLines (
              lib.filter (n: lib.hasInfix "fugu" n) (lib.attrNames sys.config.systemd.units)
            );
          socketNamesOf =
            sys:
            joinLines (
              lib.filter (n: lib.hasSuffix ".socket" n) (lib.attrNames sys.config.systemd.units)
            );
          strategiesOf =
            sys:
            joinLines (
              map (n: "${n}=${sys.config.systemd.units.${n}.overrideStrategy}") fuguUnitList
            );
          aliasesOf =
            sys:
            joinLines (
              map (n: lib.concatStringsSep "," (sys.config.systemd.units.${n}.aliases or [ ])) fuguUnitList
            );
          # Drop-ins added as their own environment.etc entries, outside the
          # generated systemd/system directory.
          etcFuguOf =
            sys:
            joinLines (
              lib.filter (
                n:
                lib.hasInfix "fugu" n
                || lib.hasInfix ".service.d/" n
                || lib.hasInfix ".timer.d/" n
                || lib.hasInfix ".socket.d/" n
              ) (lib.attrNames sys.config.environment.etc)
            );
          unitsDirOf = sys: sys.config.environment.etc."systemd/system".source;
          expFuguNames = joinLines [
            "fugu-bot-verify.service"
            "fugu-bot-verify.timer"
            "fugu-bot.service"
            "fugu-bot.timer"
          ];
          # Sockets the minimal NixOS module set emits. An added socket fails.
          # A nixpkgs bump that adds a default socket fails this pin too.
          expSocketNames = joinLines [
            "nix-daemon.socket"
            "systemd-journald-audit.socket"
            "systemd-pcrextend.socket"
          ];

          # Payloads of systemd-run -p flags. One entry per -p. Lists other
          # than SystemCallFilter are space-joined; SystemCallFilter is one
          # -p per element, in module list order (the order is pinned).
          # User, Group and ExecStartPre are not -p flags.
          ctlCommon = [
            "AmbientCapabilities="
            "CapabilityBoundingSet="
            "LockPersonality=true"
            "MemoryDenyWriteExecute=true"
            "NoNewPrivileges=true"
            "PrivateDevices=true"
            "PrivateTmp=true"
            "ProtectClock=true"
            "ProtectControlGroups=true"
            "ProtectHome=true"
            "ProtectKernelModules=true"
            "ProtectProc=invisible"
            "ProtectSystem=strict"
            "RemoveIPC=true"
            "RestrictRealtime=true"
            "RestrictSUIDSGID=true"
            "StateDirectory=fugu-bot"
            "StateDirectoryMode=0700"
            "SystemCallArchitectures=native"
            "SystemCallErrorNumber=EPERM"
            "UMask=0077"
            "UnsetEnvironment=FUGU_SHELL_ALLOW_UNSANDBOXED"
          ];
          ctlStrict = ctlCommon ++ [
            "PrivateUsers=true"
            "ProcSubset=pid"
            "ProtectHostname=true"
            "ProtectKernelLogs=true"
            "ProtectKernelTunables=true"
            "RestrictAddressFamilies=AF_UNIX AF_INET AF_INET6"
            "RestrictNamespaces=true"
            "SystemCallFilter=@system-service"
            "SystemCallFilter=~@privileged"
            "SystemCallFilter=~@resources"
          ];
          ctlShell = ctlCommon ++ [
            "PrivateUsers=false"
            "ProcSubset=all"
            "ProtectHostname=false"
            "ProtectKernelLogs=false"
            "ProtectKernelTunables=false"
            "RestrictAddressFamilies=AF_UNIX AF_INET AF_INET6 AF_NETLINK"
            "RestrictNamespaces=user mnt pid net"
            "SystemCallFilter=@system-service"
            "SystemCallFilter=@mount"
          ];
          expectedCtl = {
            strict = lines "fugu-bot-ctl-p-strict" ctlStrict;
            shell = lines "fugu-bot-ctl-p-shell" ctlShell;
            strictEnv = lines "fugu-bot-ctl-p-strict-env" (ctlStrict ++ [ "EnvironmentFile=${envFilePath}" ]);
            shellEnv = lines "fugu-bot-ctl-p-shell-env" (ctlShell ++ [ "EnvironmentFile=${envFilePath}" ]);
          };
          # -E payloads. PATH is the ctl PATH, not the unit PATH. LOCALE_ARCHIVE
          # and TZDIR are systemd globalEnvironment and are not passed with -E.
          ctlEnv =
            allow: path:
            [
              "FUGU_APPROVAL_TTL_SECONDS=900"
              "FUGU_BOT_DB=/var/lib/fugu-bot/fugu.db"
              "FUGU_BOT_STATE_DIR=/var/lib/fugu-bot"
              "FUGU_DEEP_OPT_IN=0"
              "FUGU_EGRESS_PERMIT_SENSITIVITIES="
              "FUGU_EGRESS_PERMIT_TAGS="
              "FUGU_HOSTED_OPT_IN=0"
              "FUGU_MAX_COST_USD=1"
              "FUGU_MAX_STEPS=8"
              "FUGU_MAX_WALL_SECONDS=120"
              "FUGU_READ_ROOTS="
              "FUGU_ROUTINE_TIER=local"
              "FUGU_SHELL_ALLOWLIST=${allow}"
              "FUGU_SHELL_ALLOW_UNSANDBOXED=0"
              "PATH=${path}"
              "SPARK_BASE_URL=http://localhost:8001/v1"
              "SPARK_MODEL=spark-local"
              "TELEGRAM_ALLOWED_USER_IDS="
              "TELEGRAM_DRY_RUN=1"
            ];
          expectedE = {
            strict = lines "fugu-bot-ctl-e-strict" (ctlEnv "" "/run/current-system/sw/bin");
            shell = lines "fugu-bot-ctl-e-shell" (
              ctlEnv "ls" "/run/current-system/sw/bin:${pkgs.bubblewrap}/bin:${pkgs.coreutils}/bin"
            );
          };
          # Not -p or -E. Kept as whole fragments so a dropped pin still fails.
          ctlRest = lines "fugu-bot-ctl-rest" [
            "--expand-environment=no"
            "--uid=fugu-bot --gid=fugu-bot"
            "${pin} ${pkg}/bin/fugu-bot \"$@\""
          ];

          failedMsgs =
            sys:
            lib.concatMapStringsSep "\n" (a: a.message) (
              builtins.filter (a: !a.assertion) sys.config.assertions
            );
          storeEnv = builtins.storeDir + "/eeeeeeeeeeeeeeeeeeeeeeeeeeeeeeee-env";
          negCases = [
            {
              name = "nullPackage";
              extra.package = null;
              msg = "services.fugu-bot.package must be set (fugu-bot has no Nix package yet).";
            }
            {
              name = "storeEnvFile";
              extra.environmentFile = storeEnv;
              msg = "services.fugu-bot.environmentFile must be an absolute host path outside the Nix store.";
            }
            {
              name = "hostedNoEnvFile";
              extra.hostedOptIn = true;
              msg = "services.fugu-bot.hostedOptIn needs environmentFile (SAKANA_API_KEY).";
            }
            {
              name = "deepNoHosted";
              extra.deepOptIn = true;
              msg = "services.fugu-bot.deepOptIn requires hostedOptIn.";
            }
            {
              name = "liveTelegram";
              extra.telegram = {
                enable = true;
                dryRun = false;
              };
              msg = "services.fugu-bot.telegram live polling needs environmentFile and a non-empty allowedUserIds.";
            }
            {
              name = "pathAllowlist";
              extra.shellAllowlist = [ "/bin/ls" ];
              msg = "services.fugu-bot.shellAllowlist entries must be bare command names (fugu-bot rejects paths).";
            }
            {
              name = "dotAllowlist";
              extra.shellAllowlist = [ ".sh" ];
              msg = "services.fugu-bot.shellAllowlist entries must be bare command names (fugu-bot rejects paths).";
            }
            {
              name = "relativeReadRoot";
              extra.readRoots = [ "relative/dir" ];
              msg = "services.fugu-bot.readRoots must be absolute paths.";
            }
            # Conjuncts the cases above do not isolate. Each one still passes
            # if that conjunct is deleted and only the older negatives run.
            {
              name = "relativeEnvFile";
              extra.environmentFile = "secrets.env";
              msg = "services.fugu-bot.environmentFile must be an absolute host path outside the Nix store.";
            }
            {
              name = "emptyAllowlist";
              extra.shellAllowlist = [ "" ];
              msg = "services.fugu-bot.shellAllowlist entries must be bare command names (fugu-bot rejects paths).";
            }
            {
              name = "liveTelegramNoIds";
              extra = {
                environmentFile = envFilePath;
                telegram = {
                  enable = true;
                  dryRun = false;
                };
              };
              msg = "services.fugu-bot.telegram live polling needs environmentFile and a non-empty allowedUserIds.";
            }
            {
              name = "liveTelegramNoEnv";
              extra.telegram = {
                enable = true;
                dryRun = false;
                allowedUserIds = [ 1 ];
              };
              msg = "services.fugu-bot.telegram live polling needs environmentFile and a non-empty allowedUserIds.";
            }
          ];
          negEnv = lib.listToAttrs (
            map (c: lib.nameValuePair "neg_${c.name}" (failedMsgs (mkFugu c.extra))) negCases
          );
          negChecks = lib.concatMapStringsSep "\n" (c: ''
            [ "$neg_${c.name}" = ${lib.escapeShellArg c.msg} ] || fail "negative case ${c.name}: got: $neg_${c.name}"
          '') negCases;

          nullPkg = mkFugu { package = null; };
          nullToplevelFails =
            !(builtins.tryEval (builtins.stringLength nullPkg.config.system.build.toplevel.drvPath)).success;
          nullUnitEvals =
            (builtins.tryEval (builtins.stringLength nullPkg.config.systemd.units."fugu-bot.service".text)).success;
        in
        pkgs.runCommand "fugu-bot-eval"
          (
            {
              strictToplevelOk = toplevelOk strict;
              shellToplevelOk = toplevelOk shell;
              strictEnvToplevelOk = toplevelOk strictEnv;
              shellEnvToplevelOk = toplevelOk shellEnv;
              strictService = unit strict "fugu-bot.service";
              strictVerify = unit strict "fugu-bot-verify.service";
              shellService = unit shell "fugu-bot.service";
              shellVerify = unit shell "fugu-bot-verify.service";
              strictEnvService = unit strictEnv "fugu-bot.service";
              strictEnvVerify = unit strictEnv "fugu-bot-verify.service";
              shellEnvService = unit shellEnv "fugu-bot.service";
              shellEnvVerify = unit shellEnv "fugu-bot-verify.service";
              strictTimer = unit strict "fugu-bot.timer";
              strictVerifyTimer = unit strict "fugu-bot-verify.timer";
              shellTimer = unit shell "fugu-bot.timer";
              shellVerifyTimer = unit shell "fugu-bot-verify.timer";
              strictEnvTimer = unit strictEnv "fugu-bot.timer";
              strictEnvVerifyTimer = unit strictEnv "fugu-bot-verify.timer";
              shellEnvTimer = unit shellEnv "fugu-bot.timer";
              shellEnvVerifyTimer = unit shellEnv "fugu-bot-verify.timer";
              expPollTimer = expectedPollTimer;
              expVerifyTimer = expectedVerifyTimer;
              strictFuguNames = fuguNamesOf strict;
              shellFuguNames = fuguNamesOf shell;
              strictEnvFuguNames = fuguNamesOf strictEnv;
              shellEnvFuguNames = fuguNamesOf shellEnv;
              strictSocketNames = socketNamesOf strict;
              shellSocketNames = socketNamesOf shell;
              strictEnvSocketNames = socketNamesOf strictEnv;
              shellEnvSocketNames = socketNamesOf shellEnv;
              strictStrategies = strategiesOf strict;
              shellStrategies = strategiesOf shell;
              strictEnvStrategies = strategiesOf strictEnv;
              shellEnvStrategies = strategiesOf shellEnv;
              strictAliases = aliasesOf strict;
              shellAliases = aliasesOf shell;
              strictEnvAliases = aliasesOf strictEnv;
              shellEnvAliases = aliasesOf shellEnv;
              strictEtcFugu = etcFuguOf strict;
              shellEtcFugu = etcFuguOf shell;
              strictEnvEtcFugu = etcFuguOf strictEnv;
              shellEnvEtcFugu = etcFuguOf shellEnv;
              strictUnitsDir = unitsDirOf strict;
              shellUnitsDir = unitsDirOf shell;
              strictEnvUnitsDir = unitsDirOf strictEnv;
              shellEnvUnitsDir = unitsDirOf shellEnv;
              inherit expFuguNames expSocketNames;
              strictCtl = ctlOf strict;
              shellCtl = ctlOf shell;
              strictEnvCtl = ctlOf strictEnv;
              shellEnvCtl = ctlOf shellEnv;
              expStrictService = expected.strictService;
              expShellService = expected.shellService;
              expStrictVerify = expected.strictVerify;
              expShellVerify = expected.shellVerify;
              expStrictEnvService = expected.strictEnvService;
              expShellEnvService = expected.shellEnvService;
              expStrictEnvVerify = expected.strictEnvVerify;
              expShellEnvVerify = expected.shellEnvVerify;
              expStrictP = expectedCtl.strict;
              expShellP = expectedCtl.shell;
              expStrictEnvP = expectedCtl.strictEnv;
              expShellEnvP = expectedCtl.shellEnv;
              expStrictE = expectedE.strict;
              expShellE = expectedE.shell;
              expCtlRest = ctlRest;
              okStrict = failedMsgs strict;
              okShell = failedMsgs shell;
              okStrictEnv = failedMsgs strictEnv;
              okShellEnv = failedMsgs shellEnv;
              nullToplevelFails = lib.boolToString nullToplevelFails;
              nullUnitEvals = lib.boolToString nullUnitEvals;
            }
            // negEnv
          )
          ''
            set -eu -o pipefail
            fail() { echo "fugu-bot-eval: $*" >&2; exit 1; }

            [ "$strictToplevelOk" = true ] || fail "strict toplevel did not evaluate"
            [ "$shellToplevelOk" = true ] || fail "shell toplevel did not evaluate"
            [ "$strictEnvToplevelOk" = true ] || fail "strict environmentFile toplevel did not evaluate"
            [ "$shellEnvToplevelOk" = true ] || fail "shell environmentFile toplevel did not evaluate"

            # Full unit text. Every section is a multiset of Key=value lines.
            # SystemCallFilter order is pinned. A line that is not a comment, a blank,
            # a section header, or a column-0 Key=value fails (indented keys and
            # "Key = value" included).
            parse_unit() {
              awk '
                function fail(msg) {
                  print "fugu-bot-eval: " FILENAME ": " msg > "/dev/stderr"
                  exit 1
                }
                BEGIN { sec = "" }
                /^[[:space:]]*$/ { next }
                /^[[:space:]]*[;#]/ { next }
                /^\[[A-Za-z][A-Za-z0-9]*\][[:space:]]*$/ {
                  line = $0
                  sub(/[[:space:]]*$/, "", line)
                  name = substr(line, 2, length(line) - 2)
                  if (name in seen) fail("duplicate section [" name "]")
                  seen[name] = 1
                  sec = name
                  print "S " name
                  next
                }
                {
                  if (sec == "") fail("line outside a section: " $0)
                  if ($0 ~ /^[A-Za-z][A-Za-z0-9-]*=/) {
                    print "K " $0
                    next
                  }
                  fail("not a plain Key=value at column 0: " $0)
                }
              ' "$1"
            }
            sections_of() { awk '$1 == "S" { print $2 }' "$1" | LC_ALL=C sort; }
            keys_of() {
              awk -v sec="$2" '
                $1 == "S" { cur = $2; next }
                $1 == "K" && cur == sec { print substr($0, 3) }
              ' "$1" | LC_ALL=C sort
            }
            scf_of() {
              awk '
                $1 == "S" { cur = $2; next }
                $1 == "K" && cur == "Service" && index($0, "K SystemCallFilter=") == 1 {
                  print substr($0, 3)
                }
              ' "$1"
            }
            check_unit() {
              local got_p want_p got_secs want_secs sec got_k want_k got_scf want_scf got_env want_env
              got_p=$(mktemp)
              want_p=$(mktemp)
              parse_unit "$1" > "$got_p"
              parse_unit "$2" > "$want_p"
              got_secs=$(sections_of "$got_p")
              want_secs=$(sections_of "$want_p")
              if [ "$got_secs" != "$want_secs" ]; then
                echo "fugu-bot-eval: $1 sections differ" >&2
                diff -u <(printf '%s\n' "$want_secs") <(printf '%s\n' "$got_secs") >&2 || true
                exit 1
              fi
              for sec in $want_secs; do
                got_k=$(keys_of "$got_p" "$sec")
                want_k=$(keys_of "$want_p" "$sec")
                if [ "$got_k" != "$want_k" ]; then
                  got_env=$(printf '%s\n' "$got_k" | grep -c '^Environment=' || true)
                  want_env=$(printf '%s\n' "$want_k" | grep -c '^Environment=' || true)
                  echo "fugu-bot-eval: $1 [$sec] differs (Environment= lines: got $got_env, expected $want_env)" >&2
                  diff -u <(printf '%s\n' "$want_k") <(printf '%s\n' "$got_k") >&2 || true
                  exit 1
                fi
              done
              if printf '%s\n' "$want_secs" | grep -qx Service; then
                got_scf=$(scf_of "$got_p")
                want_scf=$(scf_of "$want_p")
                if [ "$got_scf" != "$want_scf" ]; then
                  echo "fugu-bot-eval: $1 SystemCallFilter order differs" >&2
                  diff -u <(printf '%s\n' "$want_scf") <(printf '%s\n' "$got_scf") >&2 || true
                  exit 1
                fi
              fi
              rm -f "$got_p" "$want_p"
            }

            # systemd-run argv. Only a separate -p or -E token before the command is
            # accepted. Attached forms, --property, --setenv, and any of those after
            # the command or a -- boundary are rejected.
            tokenize() {
              awk '
                function flush() {
                  if (buf != "") { print buf; buf = "" }
                }
                BEGIN { buf = ""; quote = "" }
                {
                  n = length($0)
                  i = 1
                  cont = 0
                  while (i <= n) {
                    c = substr($0, i, 1)
                    if (quote == "" && c == "\\" && i == n) { cont = 1; break }
                    if (quote == "") {
                      if (c == "\\") {
                        buf = buf substr($0, i + 1, 1)
                        i += 2
                        continue
                      }
                      if (c == "'"'"'" || c == "\"") { quote = c; i++; continue }
                      if (c == " " || c == "\t") { flush(); i++; continue }
                      buf = buf c
                      i++
                      continue
                    }
                    if (quote == "'"'"'" && c == "'"'"'") { quote = ""; i++; continue }
                    if (quote == "\"" && c == "\\") {
                      buf = buf substr($0, i + 1, 1)
                      i += 2
                      continue
                    }
                    if (quote == "\"" && c == "\"") { quote = ""; i++; continue }
                    buf = buf c
                    i++
                  }
                  if (!cont && quote == "") flush()
                }
                END { if (quote == "") flush() }
              ' "$1"
            }
            parse_systemd_run() {
              local script="$1"
              local -a toks props envs scf
              mapfile -t toks < <(tokenize "$script")
              local start=-1 i t
              for i in "''${!toks[@]}"; do
                case ''${toks[$i]} in
                  */systemd-run|systemd-run) start=$i; break ;;
                esac
              done
              [ "$start" -ge 0 ] || fail "$script has no systemd-run"
              local in_cmd=0
              i=$((start + 1))
              while [ "$i" -lt "''${#toks[@]}" ]; do
                t=''${toks[$i]}
                if [ "$in_cmd" -eq 0 ] && [ "$t" = "--" ]; then
                  in_cmd=1
                  i=$((i + 1))
                  continue
                fi
                case "$t" in
                  --property|--property=*|--setenv|--setenv=*)
                    fail "$script has forbidden ctl form: $t"
                    ;;
                  -p?*)
                    fail "$script has forbidden attached -p: $t"
                    ;;
                  -E?*)
                    fail "$script has forbidden attached -E: $t"
                    ;;
                esac
                if [ "$in_cmd" -eq 1 ]; then
                  case "$t" in
                    -p|-E)
                      fail "$script has -p or -E after the command: $t"
                      ;;
                  esac
                  i=$((i + 1))
                  continue
                fi
                case "$t" in
                  -p)
                    i=$((i + 1))
                    [ "$i" -lt "''${#toks[@]}" ] || fail "$script has a dangling -p"
                    props+=("''${toks[$i]}")
                    case ''${toks[$i]} in
                      SystemCallFilter=*) scf+=("''${toks[$i]}") ;;
                    esac
                    ;;
                  -E)
                    i=$((i + 1))
                    [ "$i" -lt "''${#toks[@]}" ] || fail "$script has a dangling -E"
                    envs+=("''${toks[$i]}")
                    ;;
                  -*)
                    ;;
                  *)
                    in_cmd=1
                    ;;
                esac
                i=$((i + 1))
              done
              [ "''${#props[@]}" -gt 0 ] || fail "$script has no -p flags"
              [ "''${#envs[@]}" -gt 0 ] || fail "$script has no -E flags"
              printf '%s\n' "''${props[@]}" | LC_ALL=C sort > "$2"
              printf '%s\n' "''${envs[@]}" | LC_ALL=C sort > "$3"
              printf '%s\n' "''${scf[@]}" > "$4"
            }
            check_lists() {
              local got want
              got=$(LC_ALL=C sort "$1")
              want=$(LC_ALL=C sort "$2")
              if [ "$got" != "$want" ]; then
                echo "fugu-bot-eval: $3" >&2
                diff -u <(printf '%s\n' "$want") <(printf '%s\n' "$got") >&2 || true
                exit 1
              fi
            }
            check_ctl() { # package -p-file -E-file
              local script="$1/bin/fugu-bot-ctl" got_p got_e got_scf want_scf
              got_p=$(mktemp)
              got_e=$(mktemp)
              got_scf=$(mktemp)
              parse_systemd_run "$script" "$got_p" "$got_e" "$got_scf"
              check_lists "$got_p" "$2" "$script -p list differs from the expected multiset"
              check_lists "$got_e" "$3" "$script -E list differs from the expected multiset"
              want_scf=$(grep '^SystemCallFilter=' "$2" || true)
              got_scf_s=$(cat "$got_scf")
              if [ "$got_scf_s" != "$want_scf" ]; then
                echo "fugu-bot-eval: $script SystemCallFilter -p order differs" >&2
                diff -u <(printf '%s\n' "$want_scf") <(printf '%s\n' "$got_scf_s") >&2 || true
                exit 1
              fi
              while IFS= read -r frag; do
                [ -n "$frag" ] || continue
                grep -qF -- "$frag" "$script" || fail "$script is missing: $frag"
              done < "$expCtlRest"
              if grep -q ExecStartPre "$script"; then fail "$script has an ExecStartPre"; fi
              if grep -q -- "-p 'User=" "$script" || grep -q -- "-p 'Group=" "$script"; then
                fail "$script passes -p User= or Group="
              fi
              rm -f "$got_p" "$got_e" "$got_scf"
            }

            sorted_nonempty() {
              printf '%s\n' "$1" | sed '/^[[:space:]]*$/d' | LC_ALL=C sort
            }
            check_names() {
              local got want
              got=$(sorted_nonempty "$1")
              want=$(sorted_nonempty "$2")
              if [ "$got" != "$want" ]; then
                echo "fugu-bot-eval: $3" >&2
                diff -u <(printf '%s\n' "$want") <(printf '%s\n' "$got") >&2 || true
                exit 1
              fi
            }
            check_strategies() {
              local bad
              bad=$(printf '%s\n' "$1" | sed '/^$/d' | grep -v '=asDropinIfExists$' || true)
              [ -z "$bad" ] || fail "$2 overrideStrategy is not the default asDropinIfExists: $bad"
              [ "$(printf '%s\n' "$1" | sed '/^$/d' | wc -l)" -eq 4 ] || fail "$2 strategy count"
            }
            check_blank() {
              local hit
              hit=$(printf '%s\n' "$1" | sed '/^[[:space:]]*$/d' || true)
              [ -z "$hit" ] || fail "$2: $hit"
            }
            check_tree() {
              local dir="$1" label="$2" found want
              found=$(find "$dir" -name '*fugu*' -printf '%P\n' | LC_ALL=C sort)
              want=$(printf '%s\n' \
                fugu-bot-verify.service \
                fugu-bot-verify.timer \
                fugu-bot.service \
                fugu-bot.timer \
                timers.target.wants/fugu-bot-verify.timer \
                timers.target.wants/fugu-bot.timer | LC_ALL=C sort)
              if [ "$found" != "$want" ]; then
                echo "fugu-bot-eval: $label systemd tree fugu paths differ" >&2
                diff -u <(printf '%s\n' "$want") <(printf '%s\n' "$found") >&2 || true
                exit 1
              fi
              local n
              for n in fugu-bot.service fugu-bot.timer fugu-bot-verify.service fugu-bot-verify.timer; do
                if [ -e "$dir/$n.d" ]; then fail "$label has drop-in directory $n.d"; fi
              done
            }

            check_names "$strictFuguNames" "$expFuguNames" "strict fugu unit names differ"
            check_names "$shellFuguNames" "$expFuguNames" "shell fugu unit names differ"
            check_names "$strictEnvFuguNames" "$expFuguNames" "strict environmentFile fugu unit names differ"
            check_names "$shellEnvFuguNames" "$expFuguNames" "shell environmentFile fugu unit names differ"
            check_names "$strictSocketNames" "$expSocketNames" "strict socket unit names differ"
            check_names "$shellSocketNames" "$expSocketNames" "shell socket unit names differ"
            check_names "$strictEnvSocketNames" "$expSocketNames" "strict environmentFile socket unit names differ"
            check_names "$shellEnvSocketNames" "$expSocketNames" "shell environmentFile socket unit names differ"
            check_strategies "$strictStrategies" "strict"
            check_strategies "$shellStrategies" "shell"
            check_strategies "$strictEnvStrategies" "strict environmentFile"
            check_strategies "$shellEnvStrategies" "shell environmentFile"
            check_blank "$strictAliases" "strict fugu unit has aliases"
            check_blank "$shellAliases" "shell fugu unit has aliases"
            check_blank "$strictEnvAliases" "strict environmentFile fugu unit has aliases"
            check_blank "$shellEnvAliases" "shell environmentFile fugu unit has aliases"
            check_blank "$strictEtcFugu" "strict environment.etc has a fugu drop-in or extra unit"
            check_blank "$shellEtcFugu" "shell environment.etc has a fugu drop-in or extra unit"
            check_blank "$strictEnvEtcFugu" "strict environmentFile environment.etc has a fugu drop-in or extra unit"
            check_blank "$shellEnvEtcFugu" "shell environmentFile environment.etc has a fugu drop-in or extra unit"
            check_tree "$strictUnitsDir" "strict"
            check_tree "$shellUnitsDir" "shell"
            check_tree "$strictEnvUnitsDir" "strict environmentFile"
            check_tree "$shellEnvUnitsDir" "shell environmentFile"

            check_unit "$strictService/fugu-bot.service" "$expStrictService"
            check_unit "$shellService/fugu-bot.service" "$expShellService"
            check_unit "$strictVerify/fugu-bot-verify.service" "$expStrictVerify"
            check_unit "$shellVerify/fugu-bot-verify.service" "$expShellVerify"
            check_unit "$strictEnvService/fugu-bot.service" "$expStrictEnvService"
            check_unit "$shellEnvService/fugu-bot.service" "$expShellEnvService"
            check_unit "$strictEnvVerify/fugu-bot-verify.service" "$expStrictEnvVerify"
            check_unit "$shellEnvVerify/fugu-bot-verify.service" "$expShellEnvVerify"
            check_unit "$strictTimer/fugu-bot.timer" "$expPollTimer"
            check_unit "$shellTimer/fugu-bot.timer" "$expPollTimer"
            check_unit "$strictEnvTimer/fugu-bot.timer" "$expPollTimer"
            check_unit "$shellEnvTimer/fugu-bot.timer" "$expPollTimer"
            check_unit "$strictVerifyTimer/fugu-bot-verify.timer" "$expVerifyTimer"
            check_unit "$shellVerifyTimer/fugu-bot-verify.timer" "$expVerifyTimer"
            check_unit "$strictEnvVerifyTimer/fugu-bot-verify.timer" "$expVerifyTimer"
            check_unit "$shellEnvVerifyTimer/fugu-bot-verify.timer" "$expVerifyTimer"

            # bwrap runs only in the shell profile of fugu-bot.service.
            for u in \
              "$strictService/fugu-bot.service" \
              "$strictVerify/fugu-bot-verify.service" \
              "$shellVerify/fugu-bot-verify.service" \
              "$strictEnvService/fugu-bot.service" \
              "$strictEnvVerify/fugu-bot-verify.service" \
              "$shellEnvVerify/fugu-bot-verify.service"
            do
              if grep -q 'bubblewrap\|bwrap' "$u"; then fail "$u mentions bwrap"; fi
            done

            check_ctl "$strictCtl" "$expStrictP" "$expStrictE"
            check_ctl "$shellCtl" "$expShellP" "$expShellE"
            check_ctl "$strictEnvCtl" "$expStrictEnvP" "$expStrictE"
            check_ctl "$shellEnvCtl" "$expShellEnvP" "$expShellE"
            if grep -q bubblewrap "$strictCtl/bin/fugu-bot-ctl"; then fail "strict ctl has bubblewrap on PATH"; fi
            if grep -q bubblewrap "$strictEnvCtl/bin/fugu-bot-ctl"; then fail "strict environmentFile ctl has bubblewrap on PATH"; fi

            [ -z "$okStrict" ] || fail "strict variant fails assertions: $okStrict"
            [ -z "$okShell" ] || fail "shell variant fails assertions: $okShell"
            [ -z "$okStrictEnv" ] || fail "strict environmentFile variant fails assertions: $okStrictEnv"
            [ -z "$okShellEnv" ] || fail "shell environmentFile variant fails assertions: $okShellEnv"
            ${negChecks}
            [ "$nullToplevelFails" = true ] || fail "null package toplevel evaluated"
            [ "$nullUnitEvals" = true ] || fail "null package unit text does not evaluate (exe guard?)"

            echo ok > "$out"
          '';
      };
    };
}