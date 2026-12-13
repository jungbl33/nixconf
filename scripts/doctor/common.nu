# Shared doctor observation primitives and fleet-wide checks.

const known_hosts = ["neumann" "orion" "torvalds" "turing"]
const jj_expected_sign_on_push = '~signed() & mine() & (::bookmarks(exact:"main") | ::bookmarks(exact:"master") | ::bookmarks(exact:"trunk") | bookmarks())'

def require-observation-status [status: string] {
  if $status not-in ["PASS" "FAIL" "UNPROVEN" "SKIP"] {
    error make { msg: $"unknown observation status: ($status)" }
  }
}

def observation [name: string, status: string, detail: string] {
  require-observation-status $status
  {
    name: $name
    status: $status
    detail: $detail
  }
}

def command-exists [name: string] {
  which --all $name | any { |entry| $entry.type == "external" }
}

def probe-command [cmd: string, args: list<string>] {
  if (command-exists $cmd) {
    run-external $cmd ...$args | complete
  } else {
    { exit_code: 127, stdout: "", stderr: $"($cmd) is absent from PATH" }
  }
}

def command-detail [result: record] {
  [$result.stdout $result.stderr]
  | each { |part| if ($part | describe) == "string" { $part | str trim } else { "" } }
  | where { |part| $part | is-not-empty }
  | str join ", "
}

def parse-json-record [text: any, --permissive] {
  if (($text | describe) != "string") or ($text | str trim | is-empty) {
    { ok: false, value: {} }
  } else {
    try {
      let value = ($text | from json --strict=(not $permissive))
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

def parse-toml-record [text: any] {
  if ($text | describe) != "string" {
    { ok: false, value: {} }
  } else {
    try {
      let value = ($text | from toml)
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

def parse-yaml-record [text: any] {
  if ($text | describe) != "string" {
    { ok: false, value: {} }
  } else {
    try {
      let value = ($text | from yaml)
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
      probe-command "systemctl" (
        $scope_args ++ [
          "show"
          $unit
          "--property=LoadState"
          "--property=ActiveState"
          "--property=SubState"
          "--property=MainPID"
          "--property=Result"
          "--property=ExecMainStatus"
        ]
      )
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

def user-linger-observation [uid: string] {
  let linger_result = if ($uid | is-not-empty) {
    probe-command "loginctl" ["show-user" $uid "--property=Linger" "--value"]
  } else {
    { exit_code: 127, stdout: "", stderr: "numeric user ID is unavailable" }
  }
  let linger_value = ($linger_result.stdout | str trim | str lowercase)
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

def probe-ssh-agent-keys [] {
  if (command-exists "ssh-add") {
    if (command-exists "timeout") {
      probe-command "timeout" ["3" "ssh-add" "-L"]
    } else {
      probe-command "ssh-add" ["-L"]
    }
  } else {
    { exit_code: 127, stdout: "", stderr: "ssh-add is absent from PATH" }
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

def tailscale-observations [target_host: string] {
  let daemon_state = (systemd-unit-state "tailscaled.service")
  let daemon_check = (
    service-state-observation "Tailscale daemon" $daemon_state ["running"]
  )
  let tailscale_installed = (command-exists "tailscale")
  let status_result = if $tailscale_installed {
    probe-command "tailscale" ["status" "--json"]
  } else {
    { exit_code: 127, stdout: "", stderr: "tailscale is absent from PATH" }
  }
  let parsed_status = if $status_result.exit_code == 0 {
    parse-json-record $status_result.stdout
  } else {
    { ok: false, value: {} }
  }
  let backend_state = if $parsed_status.ok {
    try { $parsed_status.value.BackendState | into string } catch { "" }
  } else {
    ""
  }
  let backend_check = if not $tailscale_installed {
    observation "Tailscale backend" "FAIL" "tailscale is absent from PATH"
  } else if not $parsed_status.ok {
    if $status_result.exit_code == 0 {
      observation "Tailscale backend" "FAIL" "tailscale status returned malformed JSON"
    } else {
      observation "Tailscale backend" "UNPROVEN" $"tailscale status failed with exit ($status_result.exit_code)"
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
    try { $parsed_status.value.Self.HostName | into string | str lowercase | str trim } catch { "" }
  } else {
    ""
  }
  let self_dns_name = if $parsed_status.ok {
    try { $parsed_status.value.Self.DNSName | into string | str lowercase | str trim --char '.' } catch { "" }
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

def is-socket [path: string] {
  # Unlike `path type`, POSIX `test -S` follows the stable symlink used for
  # Orion's forwarded agent socket.
  (probe-command "test" ["-S" $path]).exit_code == 0
}

def short-hostname [] {
  let hostname = (sys host | get hostname | str lowercase | str trim)
  $hostname | split row "." | first
}

def helix-health-confirms-tools [health: string] {
  let normalized = ($health | ansi strip | str lowercase)
  [
    ($normalized | str contains "nixd:")
    ($normalized | str contains "nixfmt")
    (not ($normalized | str contains "not found"))
  ] | all { |value| $value }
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

def read-runtime-text [path: string, --allow-symlink] {
  let guard = (guarded-runtime-file-state $path)
  let allowed_symlink = (
    $allow_symlink
    and ($guard.kind == "symlink")
    and (try { ($path | path expand --strict | path type) == "file" } catch { false })
  )
  if ($guard.state != "file") and (not $allowed_symlink) {
    return { state: $guard.state, text: "" }
  }
  let text = try { open --raw $path } catch { return { state: "unreadable", text: "" } }
  if (($text | describe) != "string") or ($text | str contains (char nul)) {
    { state: "invalid", text: "" }
  } else {
    { state: "ok", text: $text }
  }
}

def inspect-guarded-record [path: string, parser: closure] {
  let raw_read = (read-runtime-text $path)
  if $raw_read.state != "ok" {
    return { state: $raw_read.state, raw: "", value: {} }
  }
  let parsed = (do $parser $raw_read.text)
  if not $parsed.ok {
    { state: "invalid", raw: $raw_read.text, value: {} }
  } else {
    { state: "ok", raw: $raw_read.text, value: $parsed.value }
  }
}

def inspect-guarded-json-record [path: string, --permissive] {
  inspect-guarded-record $path { |text| parse-json-record --permissive=$permissive $text }
}

def inspect-guarded-toml-record [path: string] {
  inspect-guarded-record $path { |text| parse-toml-record $text }
}

def inspect-guarded-yaml-record [path: string] {
  inspect-guarded-record $path { |text| parse-yaml-record $text }
}

def guarded-record-failure-observation [
  name: string
  inspected: record
  subject: string
  format: string
  --absent-status: string = "UNPROVEN"
  --absent-detail: string = ""
] {
  match $inspected.state {
    "absent" => (observation $name $absent_status (
      if ($absent_detail | is-not-empty) { $absent_detail } else { $"($subject) is absent" }
    ))
    "unreadable" => (observation $name "UNPROVEN" $"($subject) is unreadable")
    "unsafe" => (observation $name "FAIL" $"($subject) is not a regular non-symlink file")
    "invalid" => (observation $name "FAIL" $"($subject) is invalid ($format)")
    _ => null
  }
}

def result-exit-code [checks: list<record>] {
  for check in $checks {
    require-observation-status $check.status
  }
  if not ($checks | where status == "FAIL" | is-empty) {
    1
  } else if not ($checks | where status == "UNPROVEN" | is-empty) {
    2
  } else {
    0
  }
}

def jj-config-get [extra_configs: list<string>, key: string] {
  # Query outside the repository so this observation cannot snapshot it.
  let result = (do { cd /tmp; probe-command "jj" ($extra_configs ++ ["config" "get" $key]) })
  let missing_key = ($result.stderr | str lowercase | str contains "no matching config key")
  {
    ok: ($result.exit_code == 0)
    missing: (($result.exit_code != 0) and $missing_key)
    value: ($result.stdout | str trim)
    detail: (command-detail $result)
  }
}

def jj-publication-signing-observation [extra_configs: list<string>] {
  let key = "revsets.git-sign-on-push"
  let query = (jj-config-get $extra_configs $key)
  if $query.missing {
    observation "JJ publication signing" "FAIL" $query.detail
  } else if not $query.ok {
    observation "JJ publication signing" "UNPROVEN" $query.detail
  } else if $query.value == $jj_expected_sign_on_push {
    observation "JJ publication signing" "PASS" $"($key)=($jj_expected_sign_on_push)"
  } else {
    observation "JJ publication signing" "FAIL" $query.detail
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
        let config_id = try { open --raw $path | str trim } catch { "" }
        if ($config_id | is-empty) {
          ""
        } else {
          $config_home | path join "jj" "repos" $config_id "config.toml"
        }
      }
    | where { |path| ($path | is-not-empty) and ($path | path exists) }
    | each { |path| ["--config-file" $path] }
    | flatten
  }
  let jj_available = (command-exists "jj") and ($repo | is-not-empty) and ($repo | path exists)
  let jj_signing_key_query = if $jj_available {
    jj-config-get $jj_extra_configs "signing.key"
  } else {
    { ok: false, missing: false, value: "", detail: "jj or repository is unavailable" }
  }
  let expected_signing_key = if $jj_signing_key_query.ok {
    $jj_signing_key_query.value
  } else {
    ""
  }
  let jj_signing_key_check = if not $jj_available {
    observation "JJ signing key policy" "UNPROVEN" "jj or repository is unavailable"
  } else if $jj_signing_key_query.missing {
    observation "JJ signing key policy" "FAIL" "effective signing.key is absent"
  } else if not $jj_signing_key_query.ok {
    observation "JJ signing key policy" "UNPROVEN" $jj_signing_key_query.detail
  } else if ($expected_signing_key | str starts-with "ssh-") {
    observation "JJ signing key policy" "PASS" "effective SSH signing key is observable"
  } else {
    observation "JJ signing key policy" "FAIL" "effective signing.key is not an SSH public key"
  }
  let jj_behavior_check = if not $jj_available {
    observation "JJ rewrite signing" "UNPROVEN" "jj or repository is unavailable"
  } else {
    let query = (jj-config-get $jj_extra_configs "signing.behavior")
    if $query.missing {
      observation "JJ rewrite signing" "FAIL" $query.detail
    } else if not $query.ok {
      observation "JJ rewrite signing" "UNPROVEN" $query.detail
    } else if $query.value == "drop" {
      observation "JJ rewrite signing" "PASS" "signing.behavior=drop"
    } else {
      observation "JJ rewrite signing" "FAIL" $query.detail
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

def common-observations [target_host: string, env_ctx: record] {
  let python_check = if not (command-exists "python3") {
    observation "Python 3 executable" "FAIL" "python3 is absent from PATH"
  } else {
    let result = (probe-command "python3" ["--version"])
    if ($result.exit_code == 0) and (command-detail $result | str starts-with "Python 3.") {
      observation "Python 3 executable" "PASS" (command-detail $result)
    } else {
      observation "Python 3 executable" "FAIL" (command-detail $result)
    }
  }

  let helix_config = ($env_ctx.config_home | path join "helix")
  let helix_cache = ($env_ctx.cache_home | path join "helix")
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
    let result = (probe-command "hx" ["--health" "nix"])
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

  let repo_check = if ($env_ctx.repo | is-empty) {
    observation "NH_FLAKE repository" "FAIL" "NH_FLAKE is unset"
  } else if not ($env_ctx.repo | path exists) {
    observation "NH_FLAKE repository" "FAIL" "NH_FLAKE does not exist"
  } else {
    observation "NH_FLAKE repository" "PASS" $env_ctx.repo
  }

  let git_metadata = ($env_ctx.repo | path join ".git")
  let jj_metadata = ($env_ctx.repo | path join ".jj")
  let ownership_check = if ($env_ctx.repo | is-empty) or not ($env_ctx.repo | path exists) {
    observation "Repository metadata ownership" "UNPROVEN" "repository is unavailable"
  } else if not (command-exists "find") {
    observation "Repository metadata ownership" "UNPROVEN" "find is absent from PATH"
  } else {
    let existing_metadata = [$git_metadata $jj_metadata] | where { |path| $path | path exists }
    if ($existing_metadata | is-empty) {
      observation "Repository metadata ownership" "FAIL" "neither .git nor .jj exists"
    } else {
      let root_owned = (probe-command "find" ($existing_metadata ++ ["-user" "root" "-print" "-quit"]))
      if $root_owned.exit_code != 0 {
        observation "Repository metadata ownership" "UNPROVEN" (command-detail $root_owned)
      } else if ($root_owned.stdout | str trim | is-not-empty) {
        observation "Repository metadata ownership" "FAIL" "root-owned repository metadata found"
      } else {
        observation "Repository metadata ownership" "PASS" "no root-owned metadata found"
      }
    }
  }

  let jj_signing = (jj-signing-observations $env_ctx.repo $env_ctx.config_home)

  let user_units_check = if not (command-exists "systemctl") {
    observation "Systemd user services" "UNPROVEN" "systemctl is absent from PATH"
  } else {
    let result = (probe-command "systemctl" ["--user" "--failed" "--no-legend" "--plain"])
    let detail = (command-detail $result)
    if $result.exit_code != 0 {
      observation "Systemd user services" "UNPROVEN" $detail
    } else if ($result.stdout | str trim | is-empty) {
      observation "Systemd user services" "PASS" "no failed user units observed"
    } else {
      observation "Systemd user services" "FAIL" ($result.stdout | str trim)
    }
  }

  let linger_check = (user-linger-observation $env_ctx.uid)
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
