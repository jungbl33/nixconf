let
  # Verified against /etc/ssh/ssh_host_ed25519_key.pub on Orion.
  orion = "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIBH4I6yofOK6w8XSdLx3Q+lJjf7jj+/XrNVjpsW6BR9i";
  recovery = (import ../../profiles/recovery-key.nix).recipients;
in
{
  "aven-cloudflare-dns.age".publicKeys = [ orion ] ++ recovery;
  "aven-mcp-token.age".publicKeys = [ orion ] ++ recovery;
  "aven-mcp-tunnel-token.age".publicKeys = [ orion ] ++ recovery;
}
