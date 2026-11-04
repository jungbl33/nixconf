# Shared by NixOS, agenix and host-setup-fastmail. The setup command also
# asks age to verify the checksums before reading any tokens.
let
  isAgeRecipient =
    key: builtins.isString key && builtins.match "age1[02-9ac-hj-np-z]{58}" key != null;

  recipients = enrollment: builtins.attrValues enrollment.hosts ++ enrollment.recovery;

  validEnrollment =
    enrollment:
    builtins.isAttrs enrollment
    && builtins.isAttrs (enrollment.hosts or null)
    && builtins.isList (enrollment.recovery or null)
    && enrollment.recovery != [ ]
    && builtins.all isAgeRecipient (recipients enrollment)
    && builtins.all (
      key: !(builtins.elem key (builtins.attrValues enrollment.hosts))
    ) enrollment.recovery;

  validRules =
    enrollment: rules:
    let
      expected = recipients enrollment;
      matches =
        keys:
        builtins.isList keys
        && builtins.all (key: builtins.elem key keys) expected
        && builtins.all (key: builtins.elem key expected) keys;
    in
    validEnrollment enrollment
    && matches (rules."fastmail-jmap-notify.age".publicKeys or [ ])
    && matches (rules."fastmail-jmap-mail.age".publicKeys or [ ]);
in
{
  inherit validEnrollment validRules recipients;
}
