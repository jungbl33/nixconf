let
  # Classic X25519 administrator recovery recipient held outside managed hosts.
  recipient = "age1969vgcyam6kg2pgh4gplwdr08vgxu6pqraw9qm58p9sm33t394uskfs4lz";
  isClassicAgeRecipient =
    key: builtins.isString key && builtins.match "^age1[02-9ac-hj-np-z]{58}$" key != null;
  isSshEd25519Recipient =
    key: builtins.isString key && builtins.match "ssh-ed25519 [A-Za-z0-9+/]{68}( .*)?" key != null;
in
{
  inherit
    isClassicAgeRecipient
    isSshEd25519Recipient
    recipient
    ;
  recipients = [ recipient ];
}
