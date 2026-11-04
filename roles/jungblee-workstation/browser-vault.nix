{ zenPackage }:
{
  lib,
  pkgs,
  ...
}:
let
  # Discord Web detects DevTools via `outerWidth - innerWidth > 160` (and
  # height). Zen's persistent vertical sidebar permanently exceeds that delta,
  # causing Discord to strip `localStorage.token` during the session and lose
  # login state whenever an Essential tab unloads or Zen restarts.
  # Gecko's granular FPP target `+WindowOuterSize` clamps `outerWidth`/
  # `outerHeight` to `innerWidth`/`innerHeight` strictly for first-party
  # `discord.com` loads (including subdomains via eTLD+1) with no other RFP
  # side effects.
  discordOuterSizeOverride = builtins.toJSON [
    {
      firstPartyDomain = "discord.com";
      overrides = "+WindowOuterSize";
    }
  ];
  # Set both baseline (Standard ETP) and strict (Strict ETP / Private Browsing)
  # granular override prefs so neither protection level drops the mitigation.
  # On Linux, Firefox/Zen ships `browser.tabs.unloadOnLowMemory = false` and a
  # 200 MiB `MemAvailable` threshold, which never reclaims idle tabs before low-RAM
  # hosts (e.g. 6.5 GiB usable on Torvalds) stall on reclaim. Raising the MB
  # threshold to 1280 MiB while keeping the 5% default protects Torvalds without
  # triggering prematurely on higher-RAM workstations, and capping
  # `dom.ipc.processCount.webIsolated` to 1 keeps Fission cross-site isolation
  # intact while preventing duplicate same-origin content processes.
  # `defaultPref` keeps user `prefs.js` clean (no sticky entries if removed
  # later, and explicit `about:config` overrides still take precedence).
  # Feed via `extraPrefsFiles` rather than `extraPrefs`, because nixpkgs'
  # `wrapFirefox` writes `extraPrefs` through an unquoted bash heredoc that
  # would corrupt the escaped JSON string literals.
  zenExtraPrefsFile = pkgs.writeText "zen-autoconfig-prefs.cfg" ''
    defaultPref("privacy.baselineFingerprintingProtection.granularOverrides", ${builtins.toJSON discordOuterSizeOverride});
    defaultPref("privacy.fingerprintingProtection.granularOverrides", ${builtins.toJSON discordOuterSizeOverride});
    defaultPref("browser.tabs.unloadOnLowMemory", true);
    defaultPref("browser.low_commit_space_threshold_mb", 1280);
    defaultPref("browser.tabs.min_inactive_duration_before_unload", 300000);
    defaultPref("dom.ipc.processCount.webIsolated", 1);
    defaultPref("dom.ipc.processCount", 4);
  '';
  # `zen-browser-flake`'s package expression does not forward `wrapFirefox`
  # arguments, so AutoConfig prefs require re-wrapping `zenPackage.unwrapped`.
  # `wrapFirefox` derives the FFmpeg ABI from the unwrapped `version`
  # (`firefoxVersion`), while the outer `pname`/`version` keep Zen's own
  # package identity and `policies.json` stays empty to avoid triggering
  # Firefox's "managed by your organization" enterprise UI banner.
  configuredZenPackage =
    pkgs.wrapFirefox
      (
        zenPackage.unwrapped
        // {
          version = zenPackage.unwrapped.firefoxVersion;
        }
      )
      {
        pname = zenPackage.pname;
        version = zenPackage.version;
        extraPrefsFiles = [ zenExtraPrefsFile ];
      };
  browserProgram =
    let
      mainProgram = configuredZenPackage.meta.mainProgram or null;
    in
    if builtins.isString mainProgram && mainProgram != "" then
      mainProgram
    else
      throw "The trusted Zen package must declare meta.mainProgram.";
  browserExecutable = lib.getExe' configuredZenPackage browserProgram;
  # The pinned Zen package uses nixpkgs' Firefox wrapper, which derives both
  # its launcher and desktop item names from this same main-program contract.
  browserDesktop = "${browserProgram}.desktop";
in
{
  # The executable path and 1Password allowlist entry are derived from the
  # same package contract, so a browser rename cannot silently split them.
  environment.etc."1password/custom_allowed_browsers" = {
    text = "${browserProgram}\n";
    # 1Password requires the allowlist to be writable by root, and only root.
    mode = "0644";
  };

  home-manager.users.jungblee = {
    # home/desktop/niri.nix lists Zen in its Apps menu via profileBin without
    # pulling the full browser closure into wlr-which-key/config.yaml.
    _module.args = {
      zenBrowserProgram = browserProgram;
    };
    home.packages = [ configuredZenPackage ];
    wayland.windowManager.niri.settings = {
      binds = {
        "Mod+B" = {
          _props = {
            repeat = false;
            hotkey-overlay-title = "Open Zen Browser";
          };
          spawn = [ browserExecutable ];
        };
        "Mod+Shift+B" = {
          _props = {
            repeat = false;
            hotkey-overlay-title = "Open Little Zen quick lookup";
          };
          # Route through Zen's external-link Little Zen setting so Linux/Wayland
          # gets a global Little Zen trigger despite ZenGlobalShortcuts being
          # Windows/macOS-only.
          spawn = [
            browserExecutable
            "https://www.google.com/ai"
          ];
        };
      };

      window-rule = lib.mkAfter [
        {
          # Little Zen is an ephemeral quick-lookup window; float it centered
          # above the current workspace instead of claiming a tiling column.
          match._props = {
            app-id = "^zen$";
            title = "(^|— )Little Zen$";
          };
          open-floating = true;
          default-column-width.proportion = 0.65;
          default-window-height.proportion = 0.78;
        }
      ];
    };

    xdg.mimeApps = {
      enable = true;
      defaultApplications = {
        "text/html" = [ browserDesktop ];
        "x-scheme-handler/http" = [ browserDesktop ];
        "x-scheme-handler/https" = [ browserDesktop ];
      };
    };
  };
}
