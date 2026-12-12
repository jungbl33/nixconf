# Shared doctor observation primitives and fleet-wide checks.

const known_hosts = ["neumann" "orion" "torvalds" "turing"]
const t3_required_providers = ["codex" "antigravity" "claudeAgent"]
const jj_expected_sign_on_push = '~signed() & mine() & (::bookmarks(exact:"main") | ::bookmarks(exact:"master") | ::bookmarks(exact:"trunk") | bookmarks())'

def observation [name: string, status: string, detail: string] {
  {
    name: $name
    status: $status
    detail: $detail
  }
}

def command-detail [result: record] {
  [$result.stdout $result.stderr]
  | each { |part| $part | str trim }
  | where { |part| $part | is-not-empty }
  | str join ", "
}

def parse-json-record [text: string] {
  if ($text | str trim | is-empty) {
    { ok: false, value: {} }
  } else {
    try {
      let value = ($text | from json)
      let is_record = (($value | describe) | str starts-with "record")
      {
        ok: $is_record
        value: (if $is_record { $value } else { {} })
      }
    } catch {
      { ok: false, value: {} }
    }
  }
}

def systemd-unit-state [unit: string, --user] {
  if not (command-exists "systemctl") {
    {
      observable: false
      detail: "systemctl is absent from PATH"
      load: ""
      active: ""
      sub: ""
      service_result: ""
      main_pid: 0
      exec_main_status: 0
    }
  } else {
    let scope_args = if $user { ["--user"] } else { [] }
    let result = (
      ^systemctl ...$scope_args show $unit
        --property=LoadState
        --property=ActiveState
        --property=SubState
        --property=MainPID
        --property=Result
        --property=ExecMainStatus
      | complete
    )
    let properties = ($result.stdout | lines | parse --regex '^(?<key>[^=]+)=(?<value>.*)$')
    let load = try { $properties | where key == "LoadState" | first | get value } catch { "" }
    {
      # A missing unit can still report LoadState=not-found alongside a nonzero
      # exit; retain that explicit absence as an observable FAIL instead of UNPROVEN.
      observable: (($result.exit_code == 0) or ($load == "not-found"))
      detail: (command-detail $result)
      load: $load
      active: (try { $properties | where key == "ActiveState" | first | get value } catch { "" })
      sub: (try { $properties | where key == "SubState" | first | get value } catch { "" })
      service_result: (try { $properties | where key == "Result" | first | get value } catch { "" })
      main_pid: (try { $properties | where key == "MainPID" | first | get value | into int } catch { 0 })
      exec_main_status: (try { $properties | where key == "ExecMainStatus" | first | get value | into int } catch { 0 })
    }
  }
}

def service-state-failed [state: record] {
  ($state.active == "failed") or ($state.service_result not-in ["" "success"])
}

def unit-active-running [state: record, --require-pid] {
  (
    $state.observable
    and ($state.load == "loaded")
    and ($state.active == "active")
    and ($state.sub == "running")
    and ((not $require_pid) or ($state.main_pid > 0))
  )
}

def graphical-session-state [] {
  let result = if (command-exists "systemctl") {
    ^systemctl --user is-active graphical-session.target | complete
  } else {
    { exit_code: 127, stdout: "", stderr: "systemctl is absent from PATH" }
  }
  if ($result.exit_code == 0) and (($result.stdout | str trim) == "active") {
    "active"
  } else if ($result.stdout | str trim) == "inactive" {
    "inactive"
  } else {
    "unobservable"
  }
}

def user-linger-observation [uid: string] {
  let linger_result = if (command-exists "loginctl") and ($uid | is-not-empty) {
    ^loginctl show-user $uid --property=Linger --value | complete
  } else {
    { exit_code: 127, stdout: "", stderr: "loginctl or numeric user ID is unavailable" }
  }
  let linger_value = ($linger_result.stdout | str trim | str downcase)
  if $linger_result.exit_code != 0 {
    observation "User-manager persistence" "UNPROVEN" "login linger state is unobservable"
  } else if $linger_value == "yes" {
    observation "User-manager persistence" "PASS" "the user manager stays enabled independently of interactive sessions"
  } else {
    observation "User-manager persistence" "FAIL" "login linger is not enabled"
  }
}

def ssh-key-identity [raw: string] {
  let parts = ($raw | str trim | split row -r '\s+' | where { |part| $part | is-not-empty })
  if ($parts | length) >= 2 {
    $"($parts.0) ($parts.1)"
  } else {
    ""
  }
}

def agent-exposes-signing-key [agent_stdout: string, expected_signing_key: string] {
  let expected_id = (ssh-key-identity $expected_signing_key)
  if ($expected_id | is-empty) {
    false
  } else {
    $agent_stdout
    | lines
    | any { |line| (ssh-key-identity $line) == $expected_id }
  }
}

def service-state-observation [name: string, state: record, accepted_substates: list<string>] {
  if not $state.observable {
    observation $name "UNPROVEN" $state.detail
  } else if $state.load != "loaded" {
    observation $name "FAIL" $"($state.load)/($state.active)/($state.sub); the declared unit is not loaded"
  } else if (service-state-failed $state) {
    observation $name "FAIL" $"($state.active)/($state.sub), Result=($state.service_result)"
  } else if ($state.active == "active") and ($state.sub in $accepted_substates) {
    observation $name "PASS" $"($state.active)/($state.sub)"
  } else {
    observation $name "FAIL" $"($state.active)/($state.sub), Result=($state.service_result)"
  }
}

def loopback-tcp-listener-state [port: int] {
  let socket = if (command-exists "ss") {
    ^ss -H --tcp --listening --numeric $"sport = :($port)" | complete
  } else {
    { exit_code: 127, stdout: "", stderr: "ss is unavailable" }
  }
  let listener_lines = (
    $socket.stdout
    | lines
    | where { |line| $line | str trim | is-not-empty }
  )
  let loopback_pattern = ('^\s*LISTEN\s+\d+\s+\d+\s+127\.0\.0\.1:' + ($port | into string) + '\s+')
  let loopback_lines = (
    $listener_lines
    | where { |line| $line =~ $loopback_pattern }
  )
  {
    observable: (not (
      ($socket.exit_code != 0)
      or (($socket.stderr | str trim | is-not-empty) and ($listener_lines | is-empty))
    ))
    detail: (command-detail $socket)
    listener_count: ($listener_lines | length)
    loopback_only: ((($listener_lines | length) == 1) and (($loopback_lines | length) == 1))
  }
}

def loopback-listener-observation [name: string, port: int, running: bool, --waiting] {
  if not $running {
    return (observation $name "UNPROVEN" "t3code.service is not running")
  }
  let listener = (loopback-tcp-listener-state $port)
  if not $listener.observable {
    observation $name "UNPROVEN" $listener.detail
  } else if $waiting and ($listener.listener_count == 0) {
    observation $name "UNPROVEN" $"the runner has not reached Electron and port ($port) is not ready"
  } else if $waiting {
    observation $name "FAIL" $"port ($port) is occupied while the declared service is still in its startup runner"
  } else if $listener.loopback_only {
    observation $name "PASS" $"port ($port) listens only on 127.0.0.1"
  } else {
    observation $name "FAIL" $"port ($port) is absent or has a non-loopback/additional listener"
  }
}

def tailscale-observations [target_host: string] {
  let daemon_state = (systemd-unit-state "tailscaled.service")
  let daemon_check = (
    service-state-observation "Tailscale daemon" $daemon_state ["running"]
  )
  let status_result = if (command-exists "tailscale") {
    ^tailscale status --json | complete
  } else {
    { exit_code: 127, stdout: "", stderr: "tailscale is absent from PATH" }
  }
  let parsed_status = (parse-json-record $status_result.stdout)
  let backend_state = if $parsed_status.ok {
    try { $parsed_status.value.BackendState | into string } catch { "" }
  } else {
    ""
  }
  let status_detail = (command-detail $status_result)
  let backend_check = if not (command-exists "tailscale") {
    observation "Tailscale backend" "FAIL" "tailscale is absent from PATH"
  } else if not $parsed_status.ok {
    if $status_result.exit_code == 0 {
      observation "Tailscale backend" "FAIL" "tailscale status returned malformed JSON"
    } else {
      observation "Tailscale backend" "UNPROVEN" $status_detail
    }
  } else if $backend_state == "Running" {
    observation "Tailscale backend" "PASS" "BackendState=Running"
  } else if $backend_state == "NeedsLogin" {
    observation "Tailscale backend" "UNPROVEN" "BackendState=NeedsLogin; external identity-provider enrollment is required"
  } else if $backend_state == "NeedsMachineAuth" {
    observation "Tailscale backend" "UNPROVEN" "BackendState=NeedsMachineAuth; external tailnet administrator approval is required"
  } else if $backend_state in ["NoState" "Starting"] {
    observation "Tailscale backend" "UNPROVEN" $"BackendState=($backend_state); enrollment or control-plane convergence is not established"
  } else {
    observation "Tailscale backend" "FAIL" $"BackendState=($backend_state)"
  }

  let self_hostname = if $parsed_status.ok {
    try { $parsed_status.value.Self.HostName | into string | str downcase | str trim } catch { "" }
  } else {
    ""
  }
  let self_dns_name = if $parsed_status.ok {
    try { $parsed_status.value.Self.DNSName | into string | str downcase | str trim --char '.' } catch { "" }
  } else {
    ""
  }
  let self_check = if not $parsed_status.ok {
    observation "Tailscale self hostname" "UNPROVEN" "tailscale status JSON is unavailable"
  } else if $backend_state != "Running" {
    observation "Tailscale self hostname" "UNPROVEN" $"BackendState=($backend_state); enrolled self identity is not established"
  } else if $self_hostname == $target_host {
    let dns_detail = if ($self_dns_name | is-empty) { "DNSName unavailable" } else { $"DNSName=($self_dns_name)" }
    observation "Tailscale self hostname" "PASS" $"HostName=($self_hostname), ($dns_detail)"
  } else if ($self_hostname | is-empty) {
    observation "Tailscale self hostname" "FAIL" "BackendState=Running but Self.HostName is absent"
  } else {
    observation "Tailscale self hostname" "FAIL" $"expected ($target_host), observed ($self_hostname)"
  }

  [$daemon_check $backend_check $self_check]
}

def command-exists [name: string] {
  which --all $name | any { |entry| $entry.type == "external" }
}

def is-socket [path: string] {
  # Unlike `path type`, POSIX `test -S` follows the stable symlink used for
  # Orion's forwarded agent socket.
  (^test -S $path | complete).exit_code == 0
}

def short-hostname [] {
  let hostname = (sys host | get hostname | str downcase | str trim)
  $hostname | split row "." | first
}

def helix-health-confirms-tools [health: string] {
  let normalized = ($health | ansi strip | str downcase)
  [
    ($normalized | str contains "nixd:")
    ($normalized | str contains "nixfmt")
    (not ($normalized | str contains "not found"))
  ] | all { |value| $value }
}

def active-store-projection [path: string] {
  if not ($path | path exists) or (($path | path type) != "symlink") {
    false
  } else {
    let resolved = try { $path | path expand --strict } catch { "" }
    $resolved | str starts-with "/nix/store/"
  }
}

def guarded-runtime-file-state [path: string] {
  let kind = try { $path | path type } catch { "" }
  if $kind == "symlink" {
    { state: "unsafe", kind: $kind }
  } else if not ($path | path exists) {
    { state: "absent", kind: $kind }
  } else if $kind == "file" {
    { state: "file", kind: $kind }
  } else {
    { state: "unsafe", kind: $kind }
  }
}

def inspect-guarded-json-record [path: string] {
  let guard = (guarded-runtime-file-state $path)
  if $guard.state != "file" {
    return { state: $guard.state, raw: "", value: {} }
  }
  let raw_read = try { { ok: true, text: (open --raw $path) } } catch { { ok: false, text: "" } }
  if not $raw_read.ok {
    return { state: "unreadable", raw: "", value: {} }
  }
  let parsed = (parse-json-record $raw_read.text)
  if not $parsed.ok {
    { state: "invalid", raw: $raw_read.text, value: {} }
  } else {
    { state: "ok", raw: $raw_read.text, value: $parsed.value }
  }
}

def result-exit-code [checks: list<record>] {
  if not ($checks | where status == "FAIL" | is-empty) {
    1
  } else if not ($checks | where status == "UNPROVEN" | is-empty) {
    2
  } else {
    0
  }
}

def t3-connect-status-observation [name: string, state_dir: string] {
  if not (command-exists "t3") {
    return (observation $name "UNPROVEN" "t3 CLI is absent from PATH")
  }

  let result = (^t3 connect status --base-dir $state_dir --json | complete)
  if $result.exit_code != 0 {
    return (observation $name "UNPROVEN" (command-detail $result))
  }

  let parsed = (parse-json-record $result.stdout)
  if not $parsed.ok {
    return (observation $name "FAIL" "t3 connect status --json returned invalid JSON")
  }

  let value = $parsed.value
  let desired = (try { ($value.desired? | default false) == true } catch { false })
  let authenticated = (try { ($value.authenticated? | default false) == true } catch { false })
  let linked = (try { ($value.linked? | default false) == true } catch { false })
  let revoked = (try { ($value.revoked? | default false) == true } catch { false })
  let relay_url = (try { $value.relayUrl? | default "" | into string } catch { "" })
  let relay_client = (try { $value.relayClient?.status? | default "unknown" | into string } catch { "unknown" })
  let link_mode = (try { $value.linkMode? | default "unknown" | into string } catch { "unknown" })
  let reachability = (try { $value.reachability?.status? | default "none" | into string } catch { "none" })

  if $revoked {
    observation $name "FAIL" "T3 Connect link is revoked"
  } else if (not $desired) and ($authenticated or $linked) {
    observation $name "FAIL" "T3 Connect exposure is disabled"
  } else if (not $authenticated) or (not $linked) {
    let detail = if $desired {
      $"T3 Connect link is incomplete: desired=true, authenticated=($authenticated), linked=($linked)"
    } else {
      $"T3 Connect is not linked: desired=false, authenticated=($authenticated), linked=($linked)"
    }
    observation $name "UNPROVEN" $detail
  } else if $relay_client != "available" {
    observation $name "FAIL" $"T3 Connect relay client is unavailable: status=($relay_client)"
  } else if ($reachability == "reachable") or ($link_mode == "publish-only") {
    let summary = $"mode=($link_mode), reachability=($reachability)"
    let detail = if ($relay_url | is-not-empty) { $"($relay_url), ($summary)" } else { $summary }
    observation $name "PASS" $detail
  } else {
    observation $name "UNPROVEN" $"T3 Connect reachability=($reachability), mode=($link_mode)"
  }
}

def jj-publication-signing-observation [extra_configs: list<string>] {
  # Query outside the repository so this observation cannot snapshot it.
  let key = "revsets.git-sign-on-push"
  let result = (do { cd /tmp; ^jj ...$extra_configs config get $key | complete })
  if $result.exit_code != 0 {
    observation "JJ publication signing" "UNPROVEN" (command-detail $result)
  } else if ($result.stdout | str trim) == $jj_expected_sign_on_push {
    observation "JJ publication signing" "PASS" $"($key)=($jj_expected_sign_on_push)"
  } else {
    observation "JJ publication signing" "FAIL" (command-detail $result)
  }
}

def jj-signing-observations [repo: string, config_home: string] {
  # Loading a Jujutsu repository can snapshot its working copy, even for a
  # config query. Resolve any already-created repo/workspace config files and
  # evaluate them from /tmp so this observation cannot advance repository
  # state or create a config mapping.
  let jj_config_id_files = [
    ($repo | path join ".jj" "repo" "config-id")
    ($repo | path join ".jj" "working_copy" "config-id")
  ]
  let jj_extra_configs = if ($repo | is-empty) or not ($repo | path exists) {
    []
  } else {
    $jj_config_id_files
    | where { |path| $path | path exists }
    | each { |path|
        let config_id = (open --raw $path | str trim)
        $config_home | path join "jj" "repos" $config_id "config.toml"
      }
    | where { |path| $path | path exists }
    | each { |path| ["--config-file" $path] }
    | flatten
  }
  let jj_available = (command-exists "jj") and ($repo | is-not-empty) and ($repo | path exists)
  let jj_signing_key_result = if $jj_available {
    do { cd /tmp; ^jj ...$jj_extra_configs config get signing.key | complete }
  } else {
    { exit_code: 127, stdout: "", stderr: "jj or repository is unavailable" }
  }
  let expected_signing_key = if $jj_signing_key_result.exit_code == 0 {
    $jj_signing_key_result.stdout | str trim
  } else {
    ""
  }
  let jj_signing_key_check = if not $jj_available {
    observation "JJ signing key policy" "UNPROVEN" "jj or repository is unavailable"
  } else if ($expected_signing_key | str starts-with "ssh-") {
    observation "JJ signing key policy" "PASS" "effective SSH signing key is observable"
  } else {
    observation "JJ signing key policy" "FAIL" "effective signing.key is absent or is not an SSH public key"
  }
  let jj_behavior_check = if not $jj_available {
    observation "JJ rewrite signing" "UNPROVEN" "jj or repository is unavailable"
  } else {
    let result = (do { cd /tmp; ^jj ...$jj_extra_configs config get signing.behavior | complete })
    if ($result.exit_code == 0) and (($result.stdout | str trim) == "drop") {
      observation "JJ rewrite signing" "PASS" "signing.behavior=drop"
    } else {
      observation "JJ rewrite signing" "FAIL" (command-detail $result)
    }
  }
  let jj_push_check = if not $jj_available {
    observation "JJ publication signing" "UNPROVEN" "jj or repository is unavailable"
  } else {
    jj-publication-signing-observation $jj_extra_configs
  }

  {
    checks: [$jj_signing_key_check $jj_behavior_check $jj_push_check]
    expected_signing_key: $expected_signing_key
  }
}
def t3-providers-observation [name: string, settings_path: string, required_providers: list<string>] {
  let inspected = (inspect-guarded-json-record $settings_path)
  if $inspected.state == "absent" {
    observation $name "UNPROVEN" "T3 settings.json is absent"
  } else if $inspected.state == "unreadable" {
    observation $name "UNPROVEN" "T3 settings.json is unreadable"
  } else if $inspected.state == "unsafe" {
    observation $name "FAIL" "T3 settings.json is not a regular non-symlink file"
  } else if $inspected.state == "invalid" {
    observation $name "FAIL" "T3 settings.json is invalid JSON"
  } else {
    let instances = (try { $inspected.value.providerInstances? | default {} } catch { {} })
    let invalid = if not (($instances | describe) | str starts-with "record") {
      $required_providers
    } else {
      $required_providers | where { |provider|
        let entry = ($instances | get -o $provider)
        if ($entry == null) or not (($entry | describe) | str starts-with "record") {
          true
        } else {
          let driver = (try { $entry.driver? | default "" | into string } catch { "" })
          let enabled = (try { ($entry.enabled? | default false) == true } catch { false })
          let bin = (try { $entry.config?.binaryPath? | default "" | into string } catch { "" })
          let exe_ok = if ($bin | str starts-with "/nix/store/") {
            (^test -x $bin | complete).exit_code == 0
          } else {
            false
          }
          not (($driver == $provider) and $enabled and $exe_ok)
        }
      }
    }
    if ($invalid | is-empty) {
      observation $name "PASS" $"($required_providers | str join ', ') enabled with executable Nix store binaries"
    } else {
      observation $name "FAIL" $"invalid or disabled providers: ($invalid | str join ', ')"
    }
  }
}
def common-observations [
  target_host: string
  uid: string
  repo: string
  config_home: string
  cache_home: string
] {
  let python_check = if not (command-exists "python3") {
    observation "Python 3 executable" "FAIL" "python3 is absent from PATH"
  } else {
    let result = (^python3 --version | complete)
    if ($result.exit_code == 0) and (command-detail $result | str starts-with "Python 3.") {
      observation "Python 3 executable" "PASS" (command-detail $result)
    } else {
      observation "Python 3 executable" "FAIL" (command-detail $result)
    }
  }

  let helix_config = ($config_home | path join "helix")
  let helix_cache = ($cache_home | path join "helix")
  let helix_check = if not (command-exists "hx") {
    observation "Helix Nix tooling" "FAIL" "hx is absent from PATH"
  } else if not ($helix_config | path exists) {
    # `hx --health` creates its config directory when none exists. Do not use
    # the observation itself to initialize mutable user state.
    observation "Helix Nix tooling" "UNPROVEN" "Helix config directory is absent"
  } else if not ($helix_cache | path exists) {
    # Helix also creates its cache directory during a health query.
    observation "Helix Nix tooling" "UNPROVEN" "Helix cache directory is absent"
  } else {
    let result = (^hx --health nix | complete)
    let health = ([$result.stdout $result.stderr] | str join "\n")
    let tools_ready = (
      (command-exists "nixd")
      and (command-exists "nixfmt")
      and (helix-health-confirms-tools $health)
    )
    if ($result.exit_code == 0) and $tools_ready {
      observation "Helix Nix tooling" "PASS" "nixd and nixfmt are configured and executable"
    } else {
      observation "Helix Nix tooling" "FAIL" "hx health does not confirm executable nixd and nixfmt providers"
    }
  }

  let repo_check = if ($repo | is-empty) {
    observation "NH_FLAKE repository" "FAIL" "NH_FLAKE is unset"
  } else if not ($repo | path exists) {
    observation "NH_FLAKE repository" "FAIL" "NH_FLAKE does not exist"
  } else {
    observation "NH_FLAKE repository" "PASS" $repo
  }

  let git_metadata = ($repo | path join ".git")
  let jj_metadata = ($repo | path join ".jj")
  let ownership_check = if ($repo | is-empty) or not ($repo | path exists) {
    observation "Repository metadata ownership" "UNPROVEN" "repository is unavailable"
  } else if not (command-exists "find") {
    observation "Repository metadata ownership" "UNPROVEN" "find is absent from PATH"
  } else {
    let existing_metadata = [$git_metadata $jj_metadata] | where { |path| $path | path exists }
    if ($existing_metadata | is-empty) {
      observation "Repository metadata ownership" "FAIL" "neither .git nor .jj exists"
    } else {
      let root_owned = (^find ...$existing_metadata -user root -print -quit | complete)
      if $root_owned.exit_code != 0 {
        observation "Repository metadata ownership" "UNPROVEN" (command-detail $root_owned)
      } else if ($root_owned.stdout | str trim | is-not-empty) {
        observation "Repository metadata ownership" "FAIL" "root-owned repository metadata found"
      } else {
        observation "Repository metadata ownership" "PASS" "no root-owned metadata found"
      }
    }
  }

  let jj_signing = (jj-signing-observations $repo $config_home)

  let user_units_check = if not (command-exists "systemctl") {
    observation "Systemd user services" "UNPROVEN" "systemctl is absent from PATH"
  } else {
    let result = (^systemctl --user --failed --no-legend --plain | complete)
    let detail = (command-detail $result)
    if $result.exit_code != 0 {
      observation "Systemd user services" "UNPROVEN" $detail
    } else if ($result.stdout | str trim | is-empty) {
      observation "Systemd user services" "PASS" "no failed user units observed"
    } else {
      observation "Systemd user services" "FAIL" ($result.stdout | str trim)
    }
  }

  let linger_check = (user-linger-observation $uid)
  let tailscale_checks = (tailscale-observations $target_host)

  let common_checks = (
    [
      $python_check
      $helix_check
      $repo_check
      $ownership_check
    ]
    ++ $jj_signing.checks
    ++ [$linger_check $user_units_check]
    ++ $tailscale_checks
  )

  {
    checks: $common_checks
    expected_signing_key: $jj_signing.expected_signing_key
  }
}
