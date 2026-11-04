# Read one Aven 0.1.56 StatusReport with jq -ersf. Only a peer join has
# a server before enrollment completes. Each interrupted operation resumes itself.
if length != 1 then error("expected one Aven sync status report") else .[0] end
| if type != "object" or .version != 1 or (.state | type) != "string" or (has("server") | not) then
    error("invalid Aven sync status report")
  elif .state == "not-set-up" or .state == "setup-incomplete" then
    if .server == null then .state else error("unexpected server before Aven setup") end
  elif (.server | type) != "string" or (.server | test("\\S") | not) then
    error("missing or invalid Aven sync server")
  elif .state == "ready" or .state == "join-incomplete" then
    .state
  elif .state == "key-change-pending" or .state == "access-refused" or .state == "vault-deleted" then
    error("Aven sync blocked: \(.state). Check aven sync status before continuing.")
  else
    error("unknown Aven sync state")
  end
