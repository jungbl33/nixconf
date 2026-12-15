let
  enrollment = import ./fastmail-enrollment.nix;
  publicKeys = (import ./fastmail-policy.nix).recipients enrollment;
in
{
  "fastmail-jmap-notify.age".publicKeys = publicKeys;
  "fastmail-jmap-mail.age".publicKeys = publicKeys;
}
