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
      # profile (shellAllowlist = [ "ls" ]), with a stub package, and pins:
      #   - the full hardening directive set of fugu-bot.service (both
      #     profiles) and fugu-bot-verify.service (both variants), as exact
      #     unit lines, with no duplicate or missing keys;
      #   - the exact bwrap ExecStartPre probe (shell profile only), the
      #     allowlist, FUGU_SHELL_ALLOW_UNSANDBOXED=0 and UnsetEnvironment;
      #   - the systemd-run -p flags that fugu-bot-ctl renders;
      #   - the module assertions (negative cases) and the null-package case.
      # It does not run systemd or bwrap, so it does not prove the sandbox works
      # at runtime. The pins live in the builder, so nix flake check --no-build
      # skips them; CI runs a plain nix flake check, which builds this.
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
          unit = sys: name: sys.config.systemd.units.${name}.unit;
          toplevel = sys: builtins.unsafeDiscardStringContext sys.config.system.build.toplevel.drvPath;
          ctlOf =
            sys:
            builtins.head (
              builtins.filter (p: (p.name or "") == "fugu-bot-ctl") sys.config.environment.systemPackages
            );
          lines = name: l: pkgs.writeText name (lib.concatStringsSep "\n" l + "\n");

          # Expected unit lines. Literal on purpose: deriving them from the
          # module would make the check agree with whatever the module says.
          pkg = strict.config.services.fugu-bot.package;
          pin = "${pkgs.coreutils}/bin/env FUGU_SHELL_ALLOW_UNSANDBOXED=0";
          probe = "${pkgs.bubblewrap}/bin/bwrap --unshare-net --unshare-pid --die-with-parent --proc /proc --dev /dev --ro-bind / / -- ${pkgs.coreutils}/bin/true";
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
          strictProfile = [
            "PrivateUsers=true"
            "ProcSubset=pid"
            "ProtectHostname=true"
            "ProtectKernelLogs=true"
            "ProtectKernelTunables=true"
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
          env = allow: [
            ''Environment="FUGU_SHELL_ALLOWLIST=${allow}"''
            ''Environment="FUGU_SHELL_ALLOW_UNSANDBOXED=0"''
          ];
          expected = {
            strictService = lines "fugu-bot-strict-service" (
              hardening
              ++ strictProfile
              ++ afBase
              ++ identity
              ++ env ""
              ++ [
                "TimeoutStartSec=180"
                "ExecStart=${pin} ${pkg}/bin/fugu-bot telegram"
              ]
            );
            shellService = lines "fugu-bot-shell-service" (
              hardening
              ++ shellProfile
              ++ afNetlink
              ++ identity
              ++ env "ls"
              ++ [
                "TimeoutStartSec=180"
                "ExecStart=${pin} ${pkg}/bin/fugu-bot telegram"
                "ExecStartPre=${probe}"
              ]
            );
            strictVerify = lines "fugu-bot-strict-verify" (
              hardening
              ++ strictProfile
              ++ afBase
              ++ identity
              ++ env ""
              ++ [
                "TimeoutStartSec=10min"
                "ExecStart=${pin} ${pkg}/bin/fugu-bot verify"
              ]
            );
            # Observed, not endorsed: the module's common set adds AF_NETLINK
            # whenever shellAllowlist is non-empty, so verify gets it too even
            # though verify never runs bwrap. Pinned as generated today.
            shellVerify = lines "fugu-bot-shell-verify" (
              hardening
              ++ strictProfile
              ++ afNetlink
              ++ identity
              ++ env "ls"
              ++ [
                "TimeoutStartSec=10min"
                "ExecStart=${pin} ${pkg}/bin/fugu-bot verify"
              ]
            );
          };

          # fugu-bot-ctl renders the service hardening as systemd-run -p flags.
          # Unit-only keys are left out; RestrictAddressFamilies is one -p with
          # a space-joined value; SystemCallFilter is one -p per element.
          ctlFlags =
            profile: af: path:
            map (l: "-p '${l}'") (hardening ++ profile)
            ++ [
              "-E PATH=${path} \\"
              "-p 'RestrictAddressFamilies=${af}'"
              "--expand-environment=no"
              "--uid=fugu-bot --gid=fugu-bot"
              "-E 'FUGU_SHELL_ALLOW_UNSANDBOXED=0'"
              "${pin} ${pkg}/bin/fugu-bot \"$@\""
            ];
          expectedCtl = {
            strict = lines "fugu-bot-ctl-strict" (
              ctlFlags strictProfile "AF_UNIX AF_INET AF_INET6" "/run/current-system/sw/bin"
              ++ [ "-E 'FUGU_SHELL_ALLOWLIST='" ]
            );
            shell = lines "fugu-bot-ctl-shell" (
              ctlFlags shellProfile "AF_UNIX AF_INET AF_INET6 AF_NETLINK"
                "/run/current-system/sw/bin:${pkgs.bubblewrap}/bin:${pkgs.coreutils}/bin"
              ++ [ "-E 'FUGU_SHELL_ALLOWLIST=ls'" ]
            );
          };

          # Negative cases, same idea as warehouse-secret-paths: each bad
          # config must fail exactly the named assertion and nothing else.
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
          ];
          negEnv = lib.listToAttrs (
            map (c: lib.nameValuePair "neg_${c.name}" (failedMsgs (mkFugu c.extra))) negCases
          );
          negChecks = lib.concatMapStringsSep "\n" (c: ''
            [ "$neg_${c.name}" = ${lib.escapeShellArg c.msg} ] || fail "negative case ${c.name}: got: $neg_${c.name}"
          '') negCases;

          # package = null must stop at the package assertion: the toplevel
          # fails, while the unit text itself still evaluates (the module
          # guards exe), so the failure is not a "cannot coerce null" error.
          nullPkg = mkFugu { package = null; };
          nullToplevelFails = !(builtins.tryEval (toplevel nullPkg)).success;
          nullUnitEvals =
            (builtins.tryEval (builtins.stringLength nullPkg.config.systemd.units."fugu-bot.service".text))
            .success;
        in
        pkgs.runCommand "fugu-bot-eval"
          (
            {
              strictToplevel = toplevel strict;
              shellToplevel = toplevel shell;
              strictService = unit strict "fugu-bot.service";
              strictVerify = unit strict "fugu-bot-verify.service";
              shellService = unit shell "fugu-bot.service";
              shellVerify = unit shell "fugu-bot-verify.service";
              strictCtl = ctlOf strict;
              shellCtl = ctlOf shell;
              expStrictService = expected.strictService;
              expShellService = expected.shellService;
              expStrictVerify = expected.strictVerify;
              expShellVerify = expected.shellVerify;
              expStrictCtl = expectedCtl.strict;
              expShellCtl = expectedCtl.shell;
              okStrict = failedMsgs strict;
              okShell = failedMsgs shell;
              nullToplevelFails = lib.boolToString nullToplevelFails;
              nullUnitEvals = lib.boolToString nullUnitEvals;
            }
            // negEnv
          )
          ''
            set -eu -o pipefail
            fail() { echo "fugu-bot-eval: $*" >&2; exit 1; }

            test -n "$strictToplevel"
            test -n "$shellToplevel"

            # Every expected line is present verbatim in the unit.
            expect_lines() {
              while IFS= read -r want; do
                grep -qxF -- "$want" "$1" || fail "$1 is missing: $want"
              done < "$2"
            }
            # No key appears more or fewer times than expected, so a later
            # duplicate (for example NoNewPrivileges=false) cannot override.
            expect_counts() {
              cut -d= -f1 "$2" | grep -v '^Environment$' | sort -u | while IFS= read -r key; do
                want=$(grep -c "^$key=" "$2" || true)
                got=$(grep -c "^$key=" "$1" || true)
                [ "$want" = "$got" ] || fail "$1: $key= appears $got times, expected $want"
              done
            }
            expect_once() {
              n=$(grep -c -- "$2" "$1" || true)
              [ "$n" = 1 ] || fail "$1: expected exactly one line matching $2, found $n"
            }
            check_unit() { # unit-file expected-lines
              expect_lines "$1" "$2"
              expect_counts "$1" "$2"
              expect_once "$1" '^Environment="FUGU_SHELL_ALLOWLIST='
              expect_once "$1" '^Environment="FUGU_SHELL_ALLOW_UNSANDBOXED='
            }
            no_bwrap_pre() {
              if grep -q '^ExecStartPre=' "$1"; then fail "$1 has an ExecStartPre"; fi
            }

            check_unit "$strictService/fugu-bot.service" "$expStrictService"
            check_unit "$shellService/fugu-bot.service" "$expShellService"
            check_unit "$strictVerify/fugu-bot-verify.service" "$expStrictVerify"
            check_unit "$shellVerify/fugu-bot-verify.service" "$expShellVerify"

            # bwrap runs only in the shell profile of fugu-bot.service; verify
            # and the strict profile never get an ExecStartPre or bubblewrap.
            no_bwrap_pre "$strictService/fugu-bot.service"
            no_bwrap_pre "$strictVerify/fugu-bot-verify.service"
            no_bwrap_pre "$shellVerify/fugu-bot-verify.service"
            for u in "$strictService/fugu-bot.service" "$strictVerify/fugu-bot-verify.service" "$shellVerify/fugu-bot-verify.service"; do
              if grep -q 'bubblewrap\|bwrap' "$u"; then fail "$u mentions bwrap"; fi
            done

            # fugu-bot-ctl: -p flags, one SystemCallFilter per element.
            check_ctl() { # ctl-package expected-fragments syscall-filter-count
              script="$1/bin/fugu-bot-ctl"
              while IFS= read -r frag; do
                grep -qF -- "$frag" "$script" || fail "$script is missing: $frag"
              done < "$2"
              n=$(grep -o -- "-p 'SystemCallFilter=" "$script" | wc -l)
              [ "$n" = "$3" ] || fail "$script has $n SystemCallFilter -p flags, expected $3"
              if grep -q 'ExecStartPre' "$script"; then fail "$script has an ExecStartPre"; fi
              # The identity comes from --uid/--gid, not from -p User=/Group=.
              if grep -q -- "-p 'User=\|-p 'Group=" "$script"; then fail "$script passes -p User= or Group="; fi
            }
            check_ctl "$strictCtl" "$expStrictCtl" 3
            check_ctl "$shellCtl" "$expShellCtl" 2
            if grep -q bubblewrap "$strictCtl/bin/fugu-bot-ctl"; then fail "strict ctl has bubblewrap on PATH"; fi

            # Module assertions: good configs pass, each bad one fails only its own.
            [ -z "$okStrict" ] || fail "strict variant fails assertions: $okStrict"
            [ -z "$okShell" ] || fail "shell variant fails assertions: $okShell"
            ${negChecks}
            [ "$nullToplevelFails" = true ] || fail "null package toplevel evaluated"
            [ "$nullUnitEvals" = true ] || fail "null package unit text does not evaluate (exe guard?)"

            {
              echo "strict: $strictToplevel"
              echo "shell: $shellToplevel"
            } > "$out"
          '';
      };
    };
}