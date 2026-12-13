let
  # Verified against /etc/age/host.key on Torvalds.
  torvalds = "age1e6kc428x2qz2l55ya7yslsx80amg7k3nqrh957uw63kn969fhqlschmlhu";
  recovery = (import ../../profiles/recovery-key.nix).recipients;
in
{
  "tailscale-cloudflare-dns.age".publicKeys = [ torvalds ] ++ recovery;
}
