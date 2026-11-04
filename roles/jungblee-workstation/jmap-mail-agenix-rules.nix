let
  enrollment = import ./jmap-mail-enrollment.nix;
  publicKeys = (import ./jmap-mail-policy.nix).recipients enrollment;
in
{
  "jmap-mail-notify.age".publicKeys = publicKeys;
  "jmap-mail.age".publicKeys = publicKeys;
}
