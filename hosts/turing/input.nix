{ lib, pkgs, ... }:
let
  wpctl = lib.getExe' pkgs.wireplumber "wpctl";
  kdlArgs = args: lib.concatStringsSep " " (map builtins.toJSON args);
  volumeBind =
    key: repeat: title: arguments:
    "    ${key} allow-inhibiting=false allow-when-locked=true hotkey-overlay-title=${builtins.toJSON title} repeat=${lib.boolToString repeat} { spawn ${
          kdlArgs ([ wpctl ] ++ arguments)
        }; }";
in
{
  # The GX701GX keyboard emits spontaneous mute and volume events. Suppress
  # those semantic keys for every keyboard-class input on Turing, before they
  # reach the greeter, compositor, or applications. Merge into the workstation's
  # `default` keyd profile so Turing keeps a single `[ids] *` file alongside the
  # shared Caps Lock -> Left Ctrl remap. This intentionally also disables the
  # same three keys on an attached external keyboard; remove this host-local
  # exception when the built-in keyboard is repaired or replaced.
  services.keyd = {
    enable = true;
    keyboards.default.settings.main = {
      mute = "noop";
      volumeup = "noop";
      volumedown = "noop";
    };
  };

  # Replacements for the three keys disabled above.
  hjem.users.jungblee.programs.niri.extraBinds = ''
    ${volumeBind "Mod+Equal" true "Raise volume" [
      "set-volume"
      "@DEFAULT_AUDIO_SINK@"
      "5%+"
      "--limit"
      "1.0"
    ]}
    ${volumeBind "Mod+Minus" true "Lower volume" [
      "set-volume"
      "@DEFAULT_AUDIO_SINK@"
      "5%-"
    ]}
    ${volumeBind "Mod+BackSpace" false "Toggle mute" [
      "set-mute"
      "@DEFAULT_AUDIO_SINK@"
      "toggle"
    ]}
  '';
}
