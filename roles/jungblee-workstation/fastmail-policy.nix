# Pure Nix recipient policy shared by fastmail-secrets.nix (evaluation-time
# NixOS assertions) and host-setup-fastmail.sh (runtime nix-instantiate checks).
let
  isAgeRecipient =
    key: builtins.isString key && builtins.match "age1[02-9ac-hj-np-z]{58}" key != null;

  validEnrollment =
    enrollment:
    builtins.isAttrs enrollment
    && (enrollment ? hosts)
    && builtins.isAttrs enrollment.hosts
    && (enrollment ? recovery)
    && builtins.isList enrollment.recovery
    && enrollment.recovery != [ ]
    && (
      let
        hostKeys = builtins.attrValues enrollment.hosts;
        recoveryKeys = enrollment.recovery;
      in
      builtins.all isAgeRecipient hostKeys
      && builtins.all isAgeRecipient recoveryKeys
      && builtins.all (key: !(builtins.elem key hostKeys)) recoveryKeys
    );

  validRecipients =
    enrollment: recipients:
    validEnrollment enrollment
    && builtins.isList recipients
    && builtins.all isAgeRecipient recipients
    && (
      let
        expected = builtins.attrValues enrollment.hosts ++ enrollment.recovery;
      in
      builtins.all (key: builtins.elem key recipients) expected
      && builtins.all (key: builtins.elem key expected) recipients
    );
in
{
  inherit
    isAgeRecipient
    validEnrollment
    validRecipients
    ;
}
