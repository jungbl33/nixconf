let
  # Verified against /etc/age/host.key on Torvalds.
  torvalds = "age1e6kc428x2qz2l55ya7yslsx80amg7k3nqrh957uw63kn969fhqlschmlhu";
  # Administrator recovery key for use outside Torvalds.
  recovery = [ "age1969vgcyam6kg2pgh4gplwdr08vgxu6pqraw9qm58p9sm33t394uskfs4lz" ];
in
{
  "tailscale-cloudflare-dns.age".publicKeys = [ torvalds ] ++ recovery;
}
