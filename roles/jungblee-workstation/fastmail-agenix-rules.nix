let
  # Verified against /etc/age/host.key on Torvalds.
  # Add neumann / turing public keys here after running `host-setup age-key` and rekeying.
  enrolledHosts = {
    torvalds = "age1e6kc428x2qz2l55ya7yslsx80amg7k3nqrh957uw63kn969fhqlschmlhu";
  };
  # Independent administrator recovery key for rekeying outside any workstation.
  recovery = [ "age1969vgcyam6kg2pgh4gplwdr08vgxu6pqraw9qm58p9sm33t394uskfs4lz" ];
  publicKeys = builtins.attrValues enrolledHosts ++ recovery;
in
{
  "fastmail-jmap-notify.age".publicKeys = publicKeys;
  "fastmail-jmap-mail.age".publicKeys = publicKeys;
}
