let
  recoveryKey = import ../../profiles/recovery-key.nix;
in
{
  # Verified workstation /etc/age/host.key public keys.
  # Add neumann / turing here after `host-setup age-key`, then run
  # `host-setup jmap-mail --rekey` and `nh os switch <flake-dir>`.
  hosts = {
    torvalds = "age1e6kc428x2qz2l55ya7yslsx80amg7k3nqrh957uw63kn969fhqlschmlhu";
  };
  # Independent administrator recovery key for rekeying outside any workstation.
  recovery = [ recoveryKey.recipient ];
}
