{
  lib,
  pkgs,
  grokBotPackage,
  routingPolicy,
}:
assert builtins.elem routingPolicy [
  "off"
  "optional-on"
];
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
    USER_NAME = "jungblee";
  };
  text = builtins.readFile ./host-setup-grok-bot.sh;
}
