{ lib, pkgs, ... }:
let
  wpctl = lib.getExe' pkgs.wireplumber "wpctl";
  volumeKey = repeat: title: arguments: {
    _props = {
      inherit repeat;
      allow-when-locked = true;
      allow-inhibiting = false;
      hotkey-overlay-title = title;
    };
    spawn = [ wpctl ] ++ arguments;
  };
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
  home-manager.users.jungblee.wayland.windowManager.niri.settings.binds = {
    "Mod+Equal" = volumeKey true "Raise volume" [
      "set-volume"
      "@DEFAULT_AUDIO_SINK@"
      "5%+"
      "--limit"
      "1.0"
    ];
    "Mod+Minus" = volumeKey true "Lower volume" [
      "set-volume"
      "@DEFAULT_AUDIO_SINK@"
      "5%-"
    ];
    "Mod+BackSpace" = volumeKey false "Toggle mute" [
      "set-mute"
      "@DEFAULT_AUDIO_SINK@"
      "toggle"
    ];
  };
}
