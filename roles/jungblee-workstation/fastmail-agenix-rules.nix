let
  enrollment = import ./fastmail-enrollment.nix;
  publicKeys = builtins.attrValues enrollment.hosts ++ enrollment.recovery;
in
{
  "fastmail-jmap-notify.age".publicKeys = publicKeys;
  "fastmail-jmap-mail.age".publicKeys = publicKeys;
}
