{
  # Verified workstation /etc/age/host.key public keys.
  # Add neumann / turing here after `host-setup age-key`, then run
  # `host-setup fastmail --rekey` and `nh os switch`.
  hosts = {
    torvalds = "age1e6kc428x2qz2l55ya7yslsx80amg7k3nqrh957uw63kn969fhqlschmlhu";
  };
  # Independent administrator recovery key for rekeying outside any workstation.
  recovery = [ "age1969vgcyam6kg2pgh4gplwdr08vgxu6pqraw9qm58p9sm33t394uskfs4lz" ];
}
