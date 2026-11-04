# Orion host observations (forwarded SSH agent, Obsidian Sync, T3 Code, Tailscale exposure).

def t3-port-absent-from-serve [config: any, max_depth: int = 8] {
  # Inspect destinations rather than reserving a hostname, path or HTTPS port:
  # other applications may continue to own Serve, including port 443 and Rex.
  if ($max_depth <= 0) or not (($config | describe) | str starts-with "record") {
    return false
  }
  # An omitted map is empty. A present null or scalar cannot establish isolation.
  let maps = ({ Web: {}, TCP: {}, Foreground: {}, Services: {} } | merge $config)
  if not ([$maps.Web $maps.TCP $maps.Foreground $maps.Services] | all { |value|
    ($value | describe) | str starts-with "record"
  }) {
    return false
  }
  let t3_target = '(?i)^\s*(?:(?:https?(?:\+insecure)?|h2c)://)?(?:(?:127\.0\.0\.1|localhost|\[::1\]):)?0*39773(?:[/?#]|\s*$)'
  let tcp_ok = ($maps.TCP | transpose port handler | all { |entry|
    if not (($entry.handler | describe) | str starts-with "record") {
      false
    } else {
      ("TCPForward" not-in $entry.handler) or (
        (($entry.handler.TCPForward | describe) == "string") and ($entry.handler.TCPForward !~ $t3_target)
      )
    }
  })
  let web_ok = ($maps.Web | transpose host server | all { |entry|
    if not (($entry.server | describe) | str starts-with "record") {
      false
    } else {
      let handlers = $entry.server.Handlers?
      (
        (($handlers | describe) | str starts-with "record")
        and ($handlers | transpose path handler | all { |route|
          if not (($route.handler | describe) | str starts-with "record") {
            false
          } else {
            ("Proxy" not-in $route.handler) or (
              (($route.handler.Proxy | describe) == "string") and ($route.handler.Proxy !~ $t3_target)
            )
          }
        })
      )
    }
  })
  (
    $tcp_ok and $web_ok
    and ($maps.Foreground | values | all { |child| t3-port-absent-from-serve $child ($max_depth - 1) })
    and ($maps.Services | values | all { |service|
      (
        (($service | describe) | str starts-with "record")
        and (("Web" in $service) or ("TCP" in $service) or ("Tun" in $service))
        and (("Tun" not-in $service) or (($service.Tun | describe) == "bool"))
        and (t3-port-absent-from-serve $service ($max_depth - 1))
      )
    })
  )
}

def tailscale-funnel-disabled [config: any, max_depth: int = 8] {
  if ($max_depth <= 0) or not (($config | describe) | str starts-with "record") {
    return false
  }
  let allow_funnel = ($config.AllowFunnel? | default {})
  let foreground = ($config.Foreground? | default {})
  if not ([$allow_funnel $foreground] | all { |value|
    ($value | describe) | str starts-with "record"
  }) {
    return false
  }
  let funnel_ok = ($allow_funnel | transpose host_port enabled | all { |entry|
    (($entry.enabled | describe) == "bool") and (not $entry.enabled)
  })
  $funnel_ok and ($foreground | transpose session config | all { |entry|
    tailscale-funnel-disabled $entry.config ($max_depth - 1)
  })
}

def parse-tailscale-serve-config [text: string] {
  if ($text | str trim) == "null" {
    # Tailscale serializes the absence of any background Serve config as JSON
    # null. Treat that documented empty state as an observable empty record.
    { ok: true, value: {} }
  } else {
    parse-json-record $text
  }
}

def orion-tailscale-exposure-observations [] {
  # Persistent Serve state can outlive NixOS units. Check that loopback T3
  # (port 39773) is never exposed through Serve and Funnel remains disabled.
  let serve_status = (probe-command "tailscale" ["serve" "status" "--json"])
  let parsed_serve = if $serve_status.exit_code == 0 {
    parse-tailscale-serve-config $serve_status.stdout
  } else {
    { ok: false, value: {} }
  }
  let targets_check = if $serve_status.exit_code != 0 {
    observation "T3 Code Serve isolation" "UNPROVEN" "persistent Serve state is unobservable"
  } else if not $parsed_serve.ok {
    observation "T3 Code Serve isolation" "FAIL" "tailscale serve status returned malformed JSON"
  } else if (t3-port-absent-from-serve $parsed_serve.value) {
    observation "T3 Code Serve isolation" "PASS" "no Serve target forwards to loopback port 39773"
  } else {
    observation "T3 Code Serve isolation" "FAIL" "persistent Serve state exposes port 39773 or its shape is unreadable"
  }
  let funnel_check = if $serve_status.exit_code != 0 {
    observation "Tailscale Funnel absence" "UNPROVEN" "the Serve configuration is unavailable"
  } else if not $parsed_serve.ok {
    observation "Tailscale Funnel absence" "FAIL" "tailscale serve status returned malformed JSON"
  } else if (tailscale-funnel-disabled $parsed_serve.value) {
    observation "Tailscale Funnel absence" "PASS" "no enabled AllowFunnel entry is present"
  } else {
    observation "Tailscale Funnel absence" "FAIL" "one or more AllowFunnel entries are enabled or its shape is unreadable"
  }
  [$targets_check $funnel_check]
}

def orion-rex-observations [] {
  let server_state = (systemd-unit-state "rex-login-server.service")
  let serve_state = (systemd-unit-state "rex-tailscale-serve.service")
  [
    (service-state-observation "Rex login server" $server_state ["running"])
    (service-state-observation "Rex Tailscale Serve" $serve_state ["exited" "running"])
  ]
}

def parse-process-row [line: string] {
  let parsed = ($line | parse --regex '^\s*(?<pid>\d+)\s+(?<ppid>\d+)\s+(?<command>.*)$')
  if ($parsed | is-empty) {
    null
  } else {
    let row = ($parsed | first)
    { pid: ($row.pid | into int), ppid: ($row.ppid | into int), command: $row.command }
  }
}

def read-proc-argv [pid: int] {
  let cmdline = $"/proc/($pid)/cmdline"
  try {
    let raw = (open --raw $cmdline)
    if (($raw | describe) != "string") or ($raw | is-empty) {
      { ok: false, argv: [] }
    } else {
      { ok: true, argv: ($raw | str trim --right --char (char nul) | split row (char nul)) }
    }
  } catch {
    { ok: false, argv: [] }
  }
}

def explicit-sync-path [argv: list<string>] {
  let separate = ($argv | enumerate | where item == "--path")
  let separate_values = ($separate | each { |entry|
    let index = ($entry.index + 1)
    if $index < ($argv | length) { $argv | get $index } else { "" }
  })
  let joined_values = (
    $argv
    | where { |argument| $argument | str starts-with "--path=" }
    | each { |argument| $argument | str replace --regex '^--path=' '' }
  )
  let all_values = ($separate_values ++ $joined_values)
  if ($all_values | length) == 1 {
    $all_values | first
  } else {
    ""
  }
}

def t3-native-process-valid [executable: string, argv: list<string>] {
  # Electron may publish its process title as one NUL-delimited argument.
  # The declared store paths and option contain no spaces, so only that form
  # needs splitting; ordinary argv keeps its original argument boundaries.
  let arguments = if ($argv | length) == 1 {
    $argv | first | split row " " | where { |argument| $argument | is-not-empty }
  } else {
    $argv
  }
  if ($arguments | length) < 3 {
    return false
  }
  let tail = ($arguments | skip 1)
  let app_paths = ($tail | where { |argument|
    $argument =~ '^/nix/store/[0-9abcdfghijklmnpqrsvwxyz]{32}-t3code-[^/]+-desktop/libexec/t3code/apps/desktop$'
  })
  let forbidden_flags = ($tail | any { |argument|
    ($argument == "--no-sandbox") or ($argument == "--password-store=basic")
  })
  (
    ($executable =~ '^/nix/store/[0-9abcdfghijklmnpqrsvwxyz]{32}-electron(?:-unwrapped)?-[^/]+/libexec/electron/electron$')
    and (($arguments | first) == $executable)
    and (($app_paths | length) == 1)
    and ("--password-store=gnome-libsecret" in $tail)
    and (not $forbidden_flags)
  )
}

def t3-runner-process-valid [executable: string, argv: list<string>] {
  # The runner remains MainPID while its child waits for keyring readiness.
  # This shape proves only that Electron has not replaced the runner yet.
  if ($argv | length) != 2 {
    return false
  }
  (
    ($executable =~ '^/nix/store/[0-9abcdfghijklmnpqrsvwxyz]{32}-bash(?:-interactive)?-[^/]+/bin/bash$')
    and (($argv | first) == $executable)
    and (($argv | get 1) =~ '^/nix/store/[0-9abcdfghijklmnpqrsvwxyz]{32}-t3-orion/bin/t3-orion$')
  )
}

def argv-is-ob-continuous-sync [argv: list<string>] {
  if ($argv | length) < 3 { return false }
  let program = ($argv.0 | path basename)
  let command_index = if $program == "ob" {
    1
  } else if ($program in ["node" "nodejs"]) and (
    (($argv.1 | path basename) == "ob") or ($argv.1 =~ '(?:^|/)obsidian-headless/cli\.js$')
  ) {
    2
  } else {
    return false
  }
  (($argv | get $command_index) == "sync") and ("--continuous" in ($argv | skip ($command_index + 1)))
}

def obsidian-sync-process-observation [processes: list<record>, main_pid: int, main_argv: list<string>, main_matches_contract: bool] {
  mut sync_pids = []
  for process in $processes {
    let inspected = if $process.pid == $main_pid {
      { ok: true, argv: $main_argv }
    } else {
      read-proc-argv $process.pid
    }
    if $inspected.ok {
      if (argv-is-ob-continuous-sync $inspected.argv) {
        $sync_pids = ($sync_pids | append $process.pid)
      }
    } else if (argv-is-ob-continuous-sync ($process.command | split row -r '\s+')) {
      return (observation "Obsidian sync service" "UNPROVEN" "a possible competing continuous-sync process has unreadable argv")
    }
  }
  if ($sync_pids | length) != 1 {
    observation "Obsidian sync service" "FAIL" $"expected one continuous-sync process but observed (($sync_pids | length))"
  } else if ($sync_pids.0 == $main_pid) and $main_matches_contract {
    observation "Obsidian sync service" "PASS" "one active user service owns the explicit SecondBrain continuous-sync process"
  } else {
    observation "Obsidian sync service" "FAIL" "the service process, explicit vault path, or working directory differs from the contract"
  }
}

def orion-obsidian-sync-service-observation [
  env_ctx: record
  ob_available: bool
  auth_token: string
  expected_vault_path: string
  expected_vault_configured: bool
] {
  if not $ob_available {
    return (observation "Obsidian sync service" "UNPROVEN" "ob is unavailable")
  }
  let ob_executable = ($env_ctx.home | path join ".local" "bin" "ob")
  let executable_probe = (probe-command "test" ["-x" $ob_executable])
  let vault_directory_ready = try { ($expected_vault_path | path type) == "dir" } catch { false }
  let runtime_prerequisites_ready = (
    ($executable_probe.exit_code == 0)
    and ($auth_token | path exists)
    and $vault_directory_ready
    and $expected_vault_configured
  )
  if not $runtime_prerequisites_ready {
    return (observation "Obsidian sync service" "UNPROVEN" "one or more mutable runtime prerequisites are absent")
  }

  let sync_service = (systemd-unit-state --user "obsidian-sync.service")
  if not $sync_service.observable {
    return (observation "Obsidian sync service" "UNPROVEN" "the user service state is unobservable")
  } else if $sync_service.load != "loaded" {
    return (observation "Obsidian sync service" "FAIL" "the declared user service is not loaded")
  } else if (service-state-failed $sync_service) {
    return (observation "Obsidian sync service" "FAIL" "the user service reports a failed result")
  } else if not (unit-active-running --require-pid $sync_service) {
    return (observation "Obsidian sync service" "FAIL" $"the user service is ($sync_service.active)/($sync_service.sub), not active/running")
  }

  let main_pid = $sync_service.main_pid
  let main_argv = (read-proc-argv $main_pid)
  let main_cwd = (probe-command "readlink" ["-f" $"/proc/($main_pid)/cwd"])
  if (not $main_argv.ok) or ($main_cwd.exit_code != 0) {
    return (observation "Obsidian sync service" "UNPROVEN" "the service process /proc metadata is unreadable")
  }
  let main_sync_path = (explicit-sync-path $main_argv.argv)
  let main_matches_contract = (
    (argv-is-ob-continuous-sync $main_argv.argv)
    and ($main_sync_path | str starts-with "/")
    and (try { ($main_sync_path | path expand) == $expected_vault_path } catch { false })
    and (($main_cwd.stdout | str trim) == $expected_vault_path)
  )

  let process_table = if ($env_ctx.uid | is-not-empty) {
    probe-command "ps" ["-u" $env_ctx.uid "-o" "pid=,ppid=,args="]
  } else {
    { exit_code: 127, stdout: "", stderr: "numeric user ID is unavailable" }
  }
  if $process_table.exit_code != 0 {
    return (observation "Obsidian sync service" "UNPROVEN" "the user process table is unobservable")
  }

  let processes = ($process_table.stdout | lines | each { |line| parse-process-row $line } | compact)
  obsidian-sync-process-observation $processes $main_pid $main_argv.argv $main_matches_contract
}

def obsidian-vault-ids-valid [vaults: any] {
  (($vaults | describe) =~ '^(list|table)') and ($vaults | all { |vault|
    (
      (($vault | describe) | str starts-with "record")
      and (($vault.id? | describe) == "string")
      and ($vault.id | str trim | is-not-empty)
    )
  })
}

def obsidian-vault-path [path: any] {
  if (($path | describe) != "string") or not ($path | str starts-with "/") {
    return ""
  }
  try {
    let canonical = ($path | path expand --strict)
    if ($canonical | path type) == "dir" { $canonical } else { "" }
  } catch { "" }
}

def orion-obsidian-observations [env_ctx: record] {
  let ob_available = (command-exists "ob")
  let ob_check = if not $ob_available {
    observation "Obsidian Headless executable" "UNPROVEN" "ob is not installed in mutable operator state"
  } else {
    let result = (probe-command "ob" ["--version"])
    if $result.exit_code == 0 {
      observation "Obsidian Headless executable" "PASS" $"ob version ($result.stdout | str trim)"
    } else {
      observation "Obsidian Headless executable" "FAIL" (command-detail $result)
    }
  }

  let auth_token = ($env_ctx.config_home | path join "obsidian-headless" "auth_token")
  let login_check = if not $ob_available {
    observation "Obsidian login" "UNPROVEN" "ob is unavailable"
  } else if not ($auth_token | path exists) {
    observation "Obsidian login" "UNPROVEN" "local login credential is absent"
  } else {
    let result = (probe-command "ob" ["sync-list-remote" "--json"])
    if $result.exit_code == 0 {
      let remote = (parse-json-record --strict $result.stdout)
      if $remote.ok and (obsidian-vault-ids-valid $remote.value.vaults?) and (
        ("shared" not-in $remote.value) or (obsidian-vault-ids-valid $remote.value.shared)
      ) {
        observation "Obsidian login" "PASS" "authenticated remote-vault listing succeeded"
      } else {
        observation "Obsidian login" "UNPROVEN" "remote listing returned invalid vault data"
      }
    } else {
      observation "Obsidian login" "UNPROVEN" "remote authentication or network status is unobservable"
    }
  }

  let local_vaults_result = if $ob_available {
    probe-command "ob" ["sync-list-local" "--json"]
  } else {
    { exit_code: 127, stdout: "", stderr: "ob is unavailable" }
  }
  let local = if $local_vaults_result.exit_code == 0 {
    parse-json-record --strict $local_vaults_result.stdout
  } else {
    { ok: false, value: {} }
  }
  let valid_list = $local.ok and (obsidian-vault-ids-valid $local.value.vaults?)
  let entries = if $valid_list {
    $local.value.vaults | each { |vault|
      { id: $vault.id, path: (obsidian-vault-path $vault.path?) }
    }
  } else {
    []
  }
  let vault_count = ($entries | length)
  let valid_mapping = $valid_list and ($entries | all { |entry| $entry.path != "" })
  let expected_vault_path = ($env_ctx.home | path join "Projects" "SecondBrain" | path expand)
  let expected_vault_configured = $valid_mapping and ($entries | any { |entry| $entry.path == $expected_vault_path })
  let vaults_check = if not $ob_available {
    observation "SecondBrain sync mapping" "UNPROVEN" "ob is unavailable"
  } else if not $valid_mapping {
    observation "SecondBrain sync mapping" "UNPROVEN" "local vault JSON is unavailable or invalid"
  } else if $expected_vault_configured {
    observation "SecondBrain sync mapping" "PASS" "the expected local vault is configured; identifiers and paths suppressed"
  } else {
    observation "SecondBrain sync mapping" "FAIL" "the expected local vault is not configured"
  }

  let bad_statuses = if $valid_mapping {
    $entries | where { |entry|
      let result = (probe-command "ob" ["sync-status" "--path" $entry.path "--json"])
      let parsed = (parse-json-record --strict $result.stdout)
      (
        ($result.exit_code != 0)
        or (not $parsed.ok)
        or ($parsed.value.vaultId? != $entry.id)
        or ((obsidian-vault-path $parsed.value.vaultPath?) != $entry.path)
      )
    }
  } else {
    []
  }
  let vault_status_check = if not $ob_available {
    observation "Obsidian vault status" "UNPROVEN" "ob is unavailable"
  } else if not $valid_mapping {
    observation "Obsidian vault status" "UNPROVEN" "local vault configuration is unobservable"
  } else if $vault_count == 0 {
    observation "Obsidian vault status" "UNPROVEN" "no configured vault is available to inspect"
  } else if not ($bad_statuses | is-empty) {
    observation "Obsidian vault status" "UNPROVEN" $"status was unobservable for ($bad_statuses | length) of ($vault_count) vaults"
  } else {
    observation "Obsidian vault status" "PASS" $"configuration status observed for ($vault_count) vaults; provider exposes no last-success or replication-lag contract"
  }

  let sync_service_check = (orion-obsidian-sync-service-observation
    $env_ctx
    $ob_available
    $auth_token
    $expected_vault_path
    $expected_vault_configured)

  [$ob_check $login_check $vaults_check $vault_status_check $sync_service_check]
}

def orion-t3-state-roots-observation [t3_roots: list<record>] {
  if not (command-exists "stat") {
    return (observation "T3 Code private state roots" "UNPROVEN" "stat is unavailable")
  }
  let t3_root_states = ($t3_roots | each { |root|
    let stat_result = (probe-command "stat" ["-c" "%F:%a" $root.path])
    $root | merge {
      ok: (
        ($stat_result.exit_code == 0)
        and (($stat_result.stdout | str trim) == "directory:700")
      )
    }
  })
  let t3_bad_roots = ($t3_root_states | where ok == false | each { |root| $root.role })
  if ($t3_bad_roots | is-empty) {
    observation "T3 Code private state roots" "PASS" "all four runtime roots are non-symlink directories with mode 0700"
  } else {
    observation "T3 Code private state roots" "FAIL" $"invalid roots: ($t3_bad_roots | str join ', ')"
  }
}

def orion-t3-observations [env_ctx: record] {
  let t3_state = ($env_ctx.home | path join ".local" "state" "t3code" "orion")
  let t3_codex_home = ($env_ctx.home | path join ".local" "state" "codex" "t3-orion")
  let t3_secondbrain_state = ($env_ctx.home | path join ".local" "state" "secondbrain" "orion-v1")
  let t3_workspace = ($env_ctx.home | path join ".local" "share" "t3code" "workspaces" "conversation")

  let t3_service = (systemd-unit-state --user "t3code.service")
  let t3_pid = $t3_service.main_pid
  let t3_running = (unit-active-running --require-pid $t3_service)
  let t3_cmdline = if $t3_running {
    let proc_argv = (read-proc-argv $t3_pid)
    let executable = (probe-command "readlink" ["-f" $"/proc/($t3_pid)/exe"])
    if $proc_argv.ok and ($executable.exit_code == 0) {
      {
        observable: true
        executable: ($executable.stdout | str trim)
        argv: $proc_argv.argv
      }
    } else {
      { observable: false, executable: "", argv: [] }
    }
  } else {
    { observable: false, executable: "", argv: [] }
  }
  let t3_stage = if not $t3_running {
    "not-running"
  } else if not $t3_cmdline.observable {
    "unobservable"
  } else if (t3-runner-process-valid $t3_cmdline.executable $t3_cmdline.argv) {
    "waiting-runner"
  } else if (t3-native-process-valid $t3_cmdline.executable $t3_cmdline.argv) {
    "native-electron"
  } else {
    "unexpected"
  }

  let t3_service_check = if not $t3_service.observable {
    observation "T3 Code user service" "UNPROVEN" "the user service state is unobservable"
  } else if $t3_service.load != "loaded" {
    observation "T3 Code user service" "FAIL" "the declared user service is not loaded"
  } else if (service-state-failed $t3_service) {
    if $t3_service.exec_main_status == 78 {
      observation "T3 Code user service" "FAIL" "the user service failed with exit 78 (invalid keyring bootstrap credential)"
    } else {
      observation "T3 Code user service" "FAIL" $"the user service reports a failed result: Result=($t3_service.service_result), status=($t3_service.exec_main_status)"
    }
  } else if $t3_stage == "waiting-runner" {
    observation "T3 Code user service" "UNPROVEN" "the service runner is active but has not reached Electron; keyring unlock or desktop startup is pending"
  } else if $t3_running {
    observation "T3 Code user service" "PASS" "the user service is active/running with one MainPID; process and listener readiness are checked separately"
  } else {
    observation "T3 Code user service" "FAIL" $"the user service is ($t3_service.active)/($t3_service.sub), not active/running"
  }
  let t3_process_check = match $t3_stage {
    "not-running" => (observation "T3 Code process contract" "UNPROVEN" "the service is not running")
    "unobservable" => (observation "T3 Code process contract" "UNPROVEN" "MainPID argv or executable is unreadable")
    "waiting-runner" => (observation "T3 Code process contract" "UNPROVEN" "the declared runner is waiting for keyring readiness or desktop startup")
    "native-electron" => (observation "T3 Code process contract" "PASS" "MainPID is pinned Electron with the cached T3 desktop, gnome-libsecret and no extra sandbox-disabling arguments")
    _ => (observation "T3 Code process contract" "FAIL" "MainPID executable or argv differs from the native T3 desktop contract")
  }

  let t3_state_roots_check = (orion-t3-state-roots-observation [
    { role: "T3 state", path: $t3_state }
    { role: "T3 Codex home", path: $t3_codex_home }
    { role: "SecondBrain state", path: $t3_secondbrain_state }
    { role: "conversation workspace", path: $t3_workspace }
  ])

  let t3_listener_check = match $t3_stage {
    "not-running" => (observation "T3 Code loopback listener" "UNPROVEN" "t3code.service is not running")
    "waiting-runner" => {
      let listener = (loopback-tcp-listener-state 39773)
      if not $listener.observable {
        observation "T3 Code loopback listener" "UNPROVEN" $listener.detail
      } else if $listener.listener_count == 0 {
        observation "T3 Code loopback listener" "UNPROVEN" "the runner has not reached Electron and port 39773 is not ready"
      } else {
        observation "T3 Code loopback listener" "FAIL" "port 39773 is occupied while the declared service is still in its startup runner"
      }
    }
    _ => (t3-running-listener-observation "T3 Code loopback listener" 39773)
  }

  let t3_providers_check = (
    t3-providers-observation
      "T3 providers"
      ($t3_state | path join "userdata" "settings.json")
      $t3_required_providers
  )

  let t3_connect_check = (t3-connect-status-observation "T3 Connect" $t3_state)

  [$t3_service_check $t3_process_check $t3_state_roots_check $t3_listener_check $t3_providers_check $t3_connect_check]
}

def orion-secondbrain-triggers-observation [] {
  let scheduled_units = [
    "secondbrain-activity-capture.timer"
    "secondbrain-activity-capture.path"
    "secondbrain-maintenance.timer"
    "secondbrain-weekly-secretary.timer"
  ]
  let scheduled_unit_checks = (
    $scheduled_units | each { |unit|
      let state = (systemd-unit-state --user $unit)
      { unit: $unit, check: (service-state-observation $unit $state ["waiting" "running"]) }
    }
  )
  let failed_scheduled = ($scheduled_unit_checks | where { |item| $item.check.status == "FAIL" })
  let unproven_scheduled = ($scheduled_unit_checks | where { |item| $item.check.status == "UNPROVEN" })
  if not ($failed_scheduled | is-empty) {
    let details = ($failed_scheduled | each { |item| $"($item.unit): ($item.check.detail)" } | str join "; ")
    observation "SecondBrain scheduled triggers" "FAIL" $details
  } else if not ($unproven_scheduled | is-empty) {
    observation "SecondBrain scheduled triggers" "UNPROVEN" ($unproven_scheduled | first | get check.detail)
  } else {
    observation "SecondBrain scheduled triggers" "PASS" $"all ($scheduled_units | length) declared timer and path triggers are active"
  }
}

def orion-observations [
  env_ctx: record
  expected_signing_key: string
] {
  let ssh_context = ($env_ctx.ssh_connection | is-not-empty)
  let agent_socket = $env_ctx.ssh_auth_sock
  let forwarded_agent_check = if not $ssh_context {
    observation "Forwarded SSH agent" "UNPROVEN" "not running inside an SSH connection"
  } else if ($agent_socket | is-empty) or not (is-socket $agent_socket) {
    observation "Forwarded SSH agent" "FAIL" "SSH connection has no live agent socket"
  } else if ($expected_signing_key | is-empty) {
    observation "Forwarded SSH agent" "UNPROVEN" "effective JJ signing key is unavailable"
  } else {
    let keys = (probe-ssh-agent-keys)
    if ($keys.exit_code == 0) and (agent-exposes-signing-key $keys.stdout $expected_signing_key) {
      observation "Forwarded SSH agent" "PASS" "expected public key is exposed in SSH context"
    } else if $keys.exit_code == 0 {
      observation "Forwarded SSH agent" "FAIL" "forwarded agent lacks the expected public key"
    } else if $keys.exit_code == 124 {
      observation "Forwarded SSH agent" "UNPROVEN" "forwarded agent did not respond within 3s"
    } else {
      observation "Forwarded SSH agent" "UNPROVEN" (command-detail $keys)
    }
  }

  (
    [$forwarded_agent_check]
    ++ (orion-obsidian-observations $env_ctx)
    ++ (orion-t3-observations $env_ctx)
    ++ [(orion-secondbrain-triggers-observation)]
    ++ (orion-tailscale-exposure-observations)
    ++ (orion-rex-observations)
  )
}
