# Boot and shutdown display

Torvalds, Turing, and Neumann enable the standard NixOS Bootvine module.
Bootvine uses tty12 during boot and shutdown. The desktop greeter uses tty1.

If the display stalls, switch to a text console. When the failure begins
at boot, select an earlier NixOS generation in the boot menu. After recovery,
inspect boot and greeter logs with `journalctl -b -1 -u bootvine -u greetd`.

Use `nix eval --raw .#bootvine.outPath` to find the selected package for a
cache query without evaluating a complete system closure.
