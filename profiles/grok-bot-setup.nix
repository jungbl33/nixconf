{
  lib,
  pkgs,
  grokBotPackage,
  routingPolicy,
  userName ? "jungblee",
}:
pkgs.writeShellApplication {
  name = "host-setup-grok-bot";
  runtimeInputs = [
    pkgs.coreutils
    pkgs.jq
    pkgs.procps
  ];
  runtimeEnv = {
    GROK_BOT_BIN = lib.getExe grokBotPackage;
    ROUTING_POLICY = routingPolicy;
    USER_NAME = userName;
  };
  text = builtins.readFile ./host-setup-grok-bot.sh;
}
