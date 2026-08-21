{
  # The GX701GX keyboard emits spontaneous mute and volume events. Suppress
  # those semantic keys for every keyboard-class input on Turing, before they
  # reach the greeter, compositor, or applications. This intentionally also
  # disables the same three keys on an attached external keyboard; remove this
  # host-local exception when the built-in keyboard is repaired or replaced.
  services.keyd = {
    enable = true;
    keyboards."turing-media-keys" = {
      ids = [ "*" ];
      settings.main = {
        mute = "noop";
        volumeup = "noop";
        volumedown = "noop";
      };
    };
  };
}
