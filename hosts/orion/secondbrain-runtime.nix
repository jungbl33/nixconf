{ lib, pkgs, ... }:

let
  userName = "jungblee";
  homeDirectory = "/home/${userName}";
  vaultPath = "${homeDirectory}/Projects/SecondBrain";
  obExecutable = "${homeDirectory}/.local/bin/ob";
  authToken = "${homeDirectory}/.config/obsidian-headless/auth_token";
in
{
  # The user manager must exist independently of SSH sessions so the sync
  # transport can recover after boot and ordinary process failure.
  users.users.${userName}.linger = true;

  home-manager.users.${userName}.systemd.user.services.obsidian-sync = {
    Unit = {
      Description = "Continuously synchronize the SecondBrain Obsidian vault";
      ConditionPathIsExecutable = obExecutable;
      ConditionPathIsDirectory = vaultPath;
      ConditionPathExists = authToken;
      StartLimitIntervalSec = 300;
      StartLimitBurst = 5;
    };

    Service = {
      Type = "simple";
      ExecStart = "${lib.getExe pkgs.nodejs_22} ${lib.escapeShellArg obExecutable} sync --path ${lib.escapeShellArg vaultPath} --continuous";
      WorkingDirectory = vaultPath;
      Restart = "always";
      RestartSec = 15;
      TimeoutStopSec = 30;
    };

    Install.WantedBy = [ "default.target" ];
  };
}
