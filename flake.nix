{
  description = "Polished screenshot utility for Hyprland built with Quickshell";

  inputs = {
    nixpkgs.url = "github:NixOS/nixpkgs/nixos-unstable";
  };

  outputs =
    { self, nixpkgs }:
    let
      supportedSystems = [
        "x86_64-linux"
        "aarch64-linux"
      ];
      forAllSystems =
        f: nixpkgs.lib.genAttrs supportedSystems (system: f (import nixpkgs { inherit system; }));

      # Define runtime dependencies once
      runtimeDeps =
        pkgs: with pkgs; [
          quickshell
          grim
          imagemagick
          wl-clipboard
          satty
          libnotify
          # Google Lens: open the browser
          xdg-utils
          util-linux
          # cmp (cursor hiding compares grabs)
          diffutils
          # Lossless shrinking (optional; ImageMagick alone works too)
          oxipng
          libjpeg_turbo
          # Upscale (upscayl-bin with the Real-ESRGAN models)
          upscayl-ncnn
          # fc-match: qss-edit finds the font for text the way Qt does
          fontconfig
        ];

      # qss-ocr, qss-copy, qss-upload, qss-edit, qss-detect, qss-qr and qss-sync-theme (Cargo.toml, scripts/*.rs)
      tools =
        pkgs:
        pkgs.rustPlatform.buildRustPackage {
          pname = "qsshot-tools";
          version = "0.6.1";
          src = pkgs.lib.fileset.toSource {
            root = ./.;
            fileset = pkgs.lib.fileset.unions [
              ./Cargo.toml
              ./Cargo.lock
              ./scripts/ocr.rs
              ./scripts/clip.rs
              ./scripts/net.rs
              ./scripts/upload.rs
              ./scripts/edit.rs
              ./scripts/detect.rs
              ./scripts/qr.rs
              ./scripts/sync_theme.rs
            ];
          };
          cargoLock.lockFile = ./Cargo.lock;
          meta.license = pkgs.lib.licenses.mit;
        };
    in
    {
      overlays.default = final: prev: {
        qsshot = self.packages.${final.system}.default;
      };

      # Home Manager module: programs.qsshot
      homeManagerModules.default =
        {
          config,
          lib,
          pkgs,
          ...
        }:
        let
          cfg = config.programs.qsshot;
          tomlFormat = pkgs.formats.toml { };
        in
        {
          options.programs.qsshot = {
            enable = lib.mkEnableOption "qsshot screenshot utility";

            package = lib.mkOption {
              type = lib.types.package;
              default = self.packages.${pkgs.stdenv.hostPlatform.system}.default;
              defaultText = lib.literalExpression "qsshot.packages.\${system}.default";
              description = "The qsshot package to install.";
            };

            settings = lib.mkOption {
              type = tomlFormat.type;
              default = { };
              example = lib.literalExpression ''
                {
                  accent = "#89b4fa";
                  animations = true;
                  bar.text = "#80FFFFFF";
                  ocr = {
                    provider = "ollama";
                    model = "qwen2.5vl:7b";
                  };
                }
              '';
              description = ''
                Contents of ~/.config/qsshot/config.toml.
                Only set the keys you want to change; every other key keeps
                the default from the shipped config.toml.
              '';
            };
          };

          config = lib.mkIf cfg.enable {
            home.packages = [ cfg.package ];

            xdg.configFile."qsshot/config.toml" = lib.mkIf (cfg.settings != { }) {
              source = tomlFormat.generate "qsshot-config.toml" cfg.settings;
            };
          };
        };

      packages = forAllSystems (pkgs: {
        tools = tools pkgs;

        default = pkgs.stdenv.mkDerivation {
          pname = "qsshot";
          version = "0.6.1";

          src = pkgs.lib.cleanSourceWith {
            src = ./.;
            filter =
              path: type:
              let
                baseName = baseNameOf path;
              in
              !(builtins.elem baseName [
                "flake.nix"
                "flake.lock"
                ".git"
                ".gitignore"
                "README.md"
                "LICENSE"
                # Rust sources and build output: built separately (tools).
                # Cargo.toml stays: the launcher reads the version from it.
                "Cargo.lock"
                "target"
              ])
              && !(pkgs.lib.hasSuffix ".rs" baseName);
          };

          nativeBuildInputs = with pkgs; [
            makeWrapper
            qt6.wrapQtAppsHook
          ];

          buildInputs = with pkgs; [
            qt6.qt5compat
          ];

          dontBuild = true;

          installPhase = ''
            runHook preInstall

            mkdir -p $out/share/qsshot
            cp -r . $out/share/qsshot/

            # The CLI launcher (bin/qsshot) is the same script
            # non-Nix users run. Point it at the store copy and the runtime tools.
            install -Dm755 bin/qsshot $out/bin/qsshot
            wrapProgram $out/bin/qsshot \
              --prefix PATH : ${pkgs.lib.makeBinPath (runtimeDeps pkgs ++ [ (tools pkgs) ])} \
              --set QSS_DIR $out/share/qsshot \
              --prefix XDG_DATA_DIRS : ${pkgs.atkinson-hyperlegible-next}/share

            # qss-sync-theme for the Noctalia hook, qss-ocr for testing models
            ln -s ${tools pkgs}/bin/qss-ocr ${tools pkgs}/bin/qss-sync-theme $out/bin/

            runHook postInstall
          '';

          meta = with pkgs.lib; {
            description = "Quickshell-based screenshot utility for Hyprland";
            homepage = "https://github.com/gravesxe/qsshot";
            license = licenses.mit;
            platforms = platforms.linux;
            mainProgram = "qsshot";
          };
        };
      });

      formatter = forAllSystems (pkgs: pkgs.nixfmt-rfc-style);

      devShells = forAllSystems (pkgs: {
        default = pkgs.mkShell {
          buildInputs =
            runtimeDeps pkgs
            ++ (with pkgs; [
              cargo
              rustc
              clippy
              rustfmt
            ]);
        };
      });
    };
}
