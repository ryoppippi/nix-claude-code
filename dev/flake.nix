{
  description = "Development environment for nix-claude-code";

  nixConfig = {
    extra-substituters = [ "https://ryoppippi.cachix.org" ];
    extra-trusted-public-keys = [
      "ryoppippi.cachix.org-1:b2LbtWNvJeL/qb1B6TYOMK+apaCps4SCbzlPRfSQIms="
    ];
  };

  inputs = {
    nixpkgs.url = "github:NixOS/nixpkgs/nixos-unstable";
    flake-parts.url = "github:hercules-ci/flake-parts";

    # Keep repo-hooks on its own nixpkgs so its hk matches the build on ryoppippi.cachix.org
    # instead of compiling locally.
    repo-hooks.url = "github:x-ryoppippi/repo-hooks.nix";

    treefmt-nix = {
      url = "github:numtide/treefmt-nix";
      inputs.nixpkgs.follows = "nixpkgs";
    };
  };

  outputs =
    inputs@{ flake-parts, ... }:
    flake-parts.lib.mkFlake { inherit inputs; } {
      imports = [
        inputs.treefmt-nix.flakeModule
        inputs.repo-hooks.flakeModules.default
      ];

      systems = import ../systems.nix;

      perSystem =
        {
          config,
          pkgs,
          ...
        }:
        let
          # Shared by the gitleaks flake check (full `detect`) and the
          # commit-time pre-commit hook (`protect --staged`), so both stages
          # honour the same rules.
          gitleaksConfig = ./../.gitleaks.toml;
          treefmt = pkgs.lib.getExe config.treefmt.build.wrapper;
        in
        {
          treefmt = {
            # Format-check the whole repository, not just `dev/`, so the
            # `treefmt` flake check covers every tracked file. `cleanSource`
            # strips `.git`, so anchor the project root on `flake.nix`.
            projectRoot = pkgs.lib.cleanSource ./..;
            projectRootFile = "flake.nix";
            programs = {
              nixfmt.enable = true;
              deadnix.enable = true;
              statix.enable = true;
              typos.enable = true;
              oxfmt.enable = true;
            };

            # treefmt-nix ships no nufmt module, so declare the formatter by
            # hand. Without it `update.nu` is the one tracked source file that
            # no formatter checks.
            settings.formatter.nufmt = {
              command = pkgs.lib.getExe pkgs.nufmt;
              includes = [ "*.nu" ];
            };
          };

          checks = {
            # Expose a full gitleaks scan as a flake check so `nix flake check`
            # covers secret detection. The flake sandbox has no `.git`, so we
            # scan the cleaned working tree with `--no-git` rather than history.
            gitleaks =
              pkgs.runCommand "gitleaks"
                {
                  nativeBuildInputs = [ pkgs.gitleaks ];
                }
                ''
                  gitleaks detect \
                    --source ${pkgs.lib.cleanSource ./..} \
                    --config ${gitleaksConfig} \
                    --no-git \
                    --redact
                  touch "$out"
                '';

            # Validate the Renovate config in CI. The matching pre-commit hook
            # only runs on `git commit`, so a dedicated check keeps the config
            # covered by `nix flake check` once the repo-hooks check is disabled.
            renovate-config =
              pkgs.runCommand "renovate-config"
                {
                  nativeBuildInputs = [ pkgs.renovate ];
                }
                ''
                  renovate-config-validator --strict ${./../.github/renovate.json5}
                  touch "$out"
                '';
          };

          repo-hooks = {
            # These hooks run on `git commit` via the dev shell. `nix flake
            # check` covers the same ground through the dedicated `treefmt`,
            # `gitleaks` and `renovate-config` checks, so disable the
            # repo-hooks flake check to avoid running them twice.
            check.enable = false;
            settings.hooks.pre-commit = {
              fix = true;
              stash = "git";
              steps = {
                treefmt = {
                  glob = "**/*";
                  check = "${treefmt} --fail-on-change --no-cache {{files}}";
                  fix = "${treefmt} {{files}}";
                };
                renovate-config-validator = {
                  glob = [
                    "**/renovate.json"
                    "**/renovate.json5"
                  ];
                  check = "${pkgs.lib.getExe' pkgs.renovate "renovate-config-validator"} {{files}}";
                };
                gitleaks = {
                  depends = [ "treefmt" ];
                  check = "${pkgs.lib.getExe pkgs.gitleaks} protect --staged --redact --verbose --config ${gitleaksConfig}";
                };
              };
            };
          };

          packages = {
            inherit (pkgs) typos typos-lsp;
          };

          devShells.default = pkgs.mkShellNoCC {
            inherit (config.repo-hooks) shellHook;
            packages = [
              config.repo-hooks.runner
              config.packages.typos
              config.packages.typos-lsp
              pkgs.gitleaks
            ];
          };
        };
    };
}
