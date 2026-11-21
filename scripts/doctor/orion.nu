# Orion host observations (forwarded SSH agent, Obsidian Sync, T3 Code, Tailscale exposure).

def t3-port-absent-from-serve [config: any] {
  # Inspect destinations rather than reserving a hostname, path or HTTPS port:
  # other applications may continue to own Serve, including port 443 and Rex.
  try {
    let web = ($config.Web? | default {})
    let tcp = ($config.TCP? | default {})
    let foreground = ($config.Foreground? | default {})
    if not ([$config $web $tcp $foreground] | all { |value|
      ($value | describe) | str starts-with "record"
    }) {
      false
    } else {
      let tcp_ok = ($tcp | transpose port handler | all { |entry|
        let forward = ($entry.handler.TCPForward? | default "")
        (
          (($entry.handler | describe) | str starts-with "record")
          and (($forward | describe) == "string")
          and ($forward !~ '^(?:127\.0\.0\.1|localhost|\[::1\]):39773$')
        )
      })
      let web_ok = ($web | transpose host server | all { |entry|
        let handlers = ($entry.server.Handlers? | default {})
        (
          (($entry.server | describe) | str starts-with "record")
          and (($handlers | describe) | str starts-with "record")
          and ($handlers | transpose path handler | all { |route|
            let proxy = ($route.handler.Proxy? | default "")
            (
              (($route.handler | describe) | str starts-with "record")
              and (($proxy | describe) == "string")
              and ($proxy !~ '^https?://(?:127\.0\.0\.1|localhost|\[::1\]):39773(?:[/?#]|$)')
            )
          })
        )
      })
      $tcp_ok and $web_ok and ($foreground | transpose session config | all { |entry|
        t3-port-absent-from-serve $entry.config
      })
    }
  } catch {
    false
  }
}

def tailscale-funnel-disabled [config: any] {
  try {
    let allow_funnel = ($config.AllowFunnel? | default {})
    let foreground = ($config.Foreground? | default {})
    if not ([$config $allow_funnel $foreground] | all { |value|
      ($value | describe) | str starts-with "record"
    }) {
      false
    } else {
      let funnel_ok = ($allow_funnel | transpose host_port enabled | all { |entry|
        (($entry.enabled | describe) == "bool") and (not $entry.enabled)
      })
      $funnel_ok and ($foreground | transpose session config | all { |entry|
        tailscale-funnel-disabled $entry.config
      })
    }
  } catch {
    false
  }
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
  let serve_status = if (command-exists "tailscale") {
    ^tailscale serve status --json | complete
  } else {
    { exit_code: 127, stdout: "", stderr: "tailscale is unavailable" }
  }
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
    observation "Tailscale Funnel absence" "FAIL" "one or more AllowFunnel entries are enabled"
  }
  [$targets_check $funnel_check]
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

def explicit-sync-path [argv: list<string>] {
  let separate = ($argv | enumerate | where item == "--path")
  if not ($separate | is-empty) {
    let index = (($separate | first).index + 1)
    if $index < ($argv | length) { $argv | get $index } else { "" }
  } else {
    let joined = ($argv | where { |argument| $argument | str starts-with "--path=" })
    if ($joined | is-empty) {
      ""
    } else {
      $joined | first | str replace --regex '^--path=' ''
    }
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
  try {
    let tail = ($arguments | skip 1)
    let app_paths = ($tail | where { |argument|
      $argument =~ '^/nix/store/[0-9abcdfghijklmnpqrsvwxyz]{32}-t3code-[^/]+-desktop/libexec/t3code/apps/desktop$'
    })
    let forbidden_flags = ($tail | any { |argument|
      (
        ($argument == "--no-sandbox")
        or ($argument == "--password-store=basic")
        or ($argument == "--mode")
        or ($argument | str starts-with "--mode=")
      )
    })
    (
      ($executable =~ '^/nix/store/[0-9abcdfghijklmnpqrsvwxyz]{32}-electron(?:-unwrapped)?-[^/]+/libexec/electron/electron$')
      and (($arguments | length) >= 3)
      and (($arguments | first) == $executable)
      and (($app_paths | length) == 1)
      and ("--password-store=gnome-libsecret" in $tail)
      and (not $forbidden_flags)
    )
  } catch {
    false
  }
}

def t3-runner-process-valid [executable: string, argv: list<string>] {
  # The runner remains MainPID while its child waits for keyring readiness.
  # This shape proves only that Electron has not replaced the runner yet.
  try {
    (
      ($executable =~ '^/nix/store/[0-9abcdfghijklmnpqrsvwxyz]{32}-bash(?:-interactive)?-[^/]+/bin/bash$')
      and (($argv | length) == 2)
      and (($argv | first) == $executable)
      and (($argv | get 1) =~ '^/nix/store/[0-9abcdfghijklmnpqrsvwxyz]{32}-t3-orion$')
    )
  } catch {
    false
  }
}

def orion-obsidian-sync-observations [uid: string, config_home: string] {
  let ob_available = (command-exists "ob")
  let ob_check = if not $ob_available {
    observation "Obsidian Headless executable" "UNPROVEN" "ob is not installed in mutable operator state"
  } else {
    let result = (^ob --version | complete)
    if $result.exit_code == 0 {
      observation "Obsidian Headless executable" "PASS" $"ob version ($result.stdout | str trim)"
    } else {
      observation "Obsidian Headless executable" "FAIL" (command-detail $result)
    }
  }

  let auth_token = ($config_home | path join "obsidian-headless" "auth_token")
  let login_check = if not $ob_available {
    observation "Obsidian login" "UNPROVEN" "ob is unavailable"
  } else if not ($auth_token | path exists) {
    observation "Obsidian login" "UNPROVEN" "local login credential is absent"
  } else {
    let result = (^ob sync-list-remote --json | complete)
    if $result.exit_code == 0 {
      let valid_json = try { $result.stdout | from json | ignore; true } catch { false }
      if $valid_json {
        observation "Obsidian login" "PASS" "authenticated remote-vault listing succeeded"
      } else {
        observation "Obsidian login" "UNPROVEN" "remote listing returned invalid JSON"
      }
    } else {
      observation "Obsidian login" "UNPROVEN" "remote authentication or network status is unobservable"
    }
  }

  let local_vaults_result = if $ob_available {
    ^ob sync-list-local --json | complete
  } else {
    { exit_code: 127, stdout: "", stderr: "ob is unavailable" }
  }
  let local_vaults_parse = if $local_vaults_result.exit_code == 0 {
    try { { ok: true, vaults: ($local_vaults_result.stdout | from json | get -o vaults | default []) } } catch { { ok: false, vaults: [] } }
  } else {
    { ok: false, vaults: [] }
  }
  let vault_count = ($local_vaults_parse.vaults | length)
  let expected_vault_path = ($env.HOME | path join "Projects" "SecondBrain" | path expand)
  let configured_vault_paths = if $local_vaults_parse.ok {
    $local_vaults_parse.vaults
    | each { |vault|
        if (($vault | describe) | str starts-with "record") and ("path" in ($vault | columns)) and (($vault.path | describe) == "string") and ($vault.path | is-not-empty) {
          try { $vault.path | path expand } catch { "" }
        } else {
          ""
        }
      }
    | where { |path| $path | is-not-empty }
    | uniq
  } else {
    []
  }
  let expected_vault_configured = ($expected_vault_path in $configured_vault_paths)
  let vaults_check = if not $ob_available {
    observation "SecondBrain sync mapping" "UNPROVEN" "ob is unavailable"
  } else if not $local_vaults_parse.ok {
    observation "SecondBrain sync mapping" "UNPROVEN" "local vault JSON is unavailable or invalid"
  } else if $expected_vault_configured {
    observation "SecondBrain sync mapping" "PASS" "the expected local vault is configured; identifiers and paths suppressed"
  } else {
    observation "SecondBrain sync mapping" "FAIL" "the expected local vault is not configured"
  }

  let vault_status_results = if $local_vaults_parse.ok {
    $local_vaults_parse.vaults | each { |vault|
      if not ((($vault | describe) | str starts-with "record") and ("path" in ($vault | columns))) {
        { ok: false, reason: "local vault entry lacks a path" }
      } else {
        let result = (^ob sync-status --path $vault.path --json | complete)
        if $result.exit_code != 0 {
          { ok: false, reason: "status command failed" }
        } else {
          let parsed = (parse-json-record $result.stdout)
          let status_columns = ($parsed.value | columns)
          {
            ok: ($parsed.ok and ("vaultId" in $status_columns) and ("vaultPath" in $status_columns))
            reason: (if $parsed.ok { "status JSON observed" } else { "invalid status JSON" })
          }
        }
      }
    }
  } else {
    []
  }
  let bad_statuses = ($vault_status_results | where { |item| not $item.ok })
  let vault_status_check = if not $ob_available {
    observation "Obsidian vault status" "UNPROVEN" "ob is unavailable"
  } else if not $local_vaults_parse.ok {
    observation "Obsidian vault status" "UNPROVEN" "local vault configuration is unobservable"
  } else if $vault_count == 0 {
    observation "Obsidian vault status" "UNPROVEN" "no configured vault is available to inspect"
  } else if not ($bad_statuses | is-empty) {
    observation "Obsidian vault status" "UNPROVEN" $"status was unobservable for ($bad_statuses | length) of ($vault_count) vaults"
  } else {
    observation "Obsidian vault status" "PASS" $"configuration status observed for ($vault_count) vaults; provider exposes no last-success or replication-lag contract"
  }

  let ob_executable = ($env.HOME | path join ".local" "bin" "ob")
  let executable_probe = (^test -x $ob_executable | complete)
  let vault_directory_ready = try { ($expected_vault_path | path type) == "dir" } catch { false }
  let runtime_prerequisites_ready = (
    ($executable_probe.exit_code == 0)
    and ($auth_token | path exists)
    and $vault_directory_ready
    and $expected_vault_configured
  )

  let sync_service = (systemd-unit-state --user "obsidian-sync.service")
  let main_pid = $sync_service.main_pid
  let service_running = (
    $sync_service.observable
    and ($sync_service.load == "loaded")
    and ($sync_service.active == "active")
    and ($sync_service.sub == "running")
    and ($main_pid > 0)
  )

  let process_table = if (command-exists "ps") {
    ^ps -u $uid -o pid=,ppid=,args= | complete
  } else {
    { exit_code: 127, stdout: "", stderr: "ps is unavailable" }
  }
  let processes = if $process_table.exit_code == 0 {
    $process_table.stdout | lines | each { |line| parse-process-row $line } | compact
  } else {
    []
  }
  let continuous_syncs = (
    $processes
    | each { |process|
        let cmdline = $"/proc/($process.pid)/cmdline"
        let argv = if ($cmdline | path exists) {
          try {
            open --raw $cmdline
            | split row (char nul)
            | where { |argument| $argument | is-not-empty }
          } catch { [] }
        } else {
          []
        }
        let invokes_ob = (
          $argv
          | any { |argument|
            (
              ($argument == "ob")
              or ($argument | str ends-with "/ob")
              or ($argument | str ends-with "/cli.js")
            )
          }
        )
        let is_sync = (
          ($argv | any { |argument| $argument == "sync" })
          and ($argv | any { |argument| $argument == "--continuous" })
          and $invokes_ob
        )
        if $is_sync {
          let cwd_result = (^readlink -f $"/proc/($process.pid)/cwd" | complete)
          $process | merge {
            sync_path: (explicit-sync-path $argv)
            cwd: (if $cwd_result.exit_code == 0 { $cwd_result.stdout | str trim } else { "" })
          }
        } else {
          null
        }
      }
    | compact
  )
  let service_processes = ($continuous_syncs | where pid == $main_pid)
  let exact_service_processes = (
    $service_processes
    | where { |process|
        (
          ($process.sync_path | str starts-with "/")
          and (try { ($process.sync_path | path expand) == $expected_vault_path } catch { false })
          and ($process.cwd == $expected_vault_path)
        )
      }
  )
  let sync_process_check = if not $ob_available {
    observation "Obsidian sync service" "UNPROVEN" "ob is unavailable"
  } else if not $runtime_prerequisites_ready {
    observation "Obsidian sync service" "UNPROVEN" "one or more mutable runtime prerequisites are absent"
  } else if not $sync_service.observable {
    observation "Obsidian sync service" "UNPROVEN" "the user service state is unobservable"
  } else if $sync_service.load != "loaded" {
    observation "Obsidian sync service" "FAIL" "the declared user service is not loaded"
  } else if (service-state-failed $sync_service) {
    observation "Obsidian sync service" "FAIL" "the user service reports a failed result"
  } else if not $service_running {
    observation "Obsidian sync service" "FAIL" $"the user service is ($sync_service.active)/($sync_service.sub), not active/running"
  } else if $process_table.exit_code != 0 {
    observation "Obsidian sync service" "UNPROVEN" "the user process table is unobservable"
  } else if ($continuous_syncs | length) != 1 {
    observation "Obsidian sync service" "FAIL" $"expected one continuous-sync process but observed (($continuous_syncs | length))"
  } else if ($exact_service_processes | length) == 1 {
    observation "Obsidian sync service" "PASS" "one active user service owns the explicit SecondBrain continuous-sync process"
  } else {
    observation "Obsidian sync service" "FAIL" "the service process, explicit vault path, or working directory differs from the contract"
  }

  [$ob_check $login_check $vaults_check $vault_status_check $sync_process_check]
}

def orion-t3-observations [] {
  let t3_state = ($env.HOME | path join ".local" "state" "t3code" "orion")
  let t3_codex_home = ($env.HOME | path join ".local" "state" "codex" "t3-orion")
  let t3_secondbrain_state = ($env.HOME | path join ".local" "state" "secondbrain" "orion-v1")
  let t3_workspace = ($env.HOME | path join ".local" "share" "t3code" "workspaces" "conversation")

  let t3_service = (systemd-unit-state --user "t3code.service")
  let t3_pid = $t3_service.main_pid
  let t3_running = (
    $t3_service.observable
    and ($t3_service.load == "loaded")
    and ($t3_service.active == "active")
    and ($t3_service.sub == "running")
    and ($t3_pid > 0)
  )
  let t3_cmdline = if $t3_running {
    let cmdline_path = $"/proc/($t3_pid)/cmdline"
    let executable = (^readlink -f $"/proc/($t3_pid)/exe" | complete)
    if ($cmdline_path | path exists) and ($executable.exit_code == 0) {
      try {
        {
          observable: true
          executable: ($executable.stdout | str trim)
          argv: (
            open --raw $cmdline_path
            | split row (char nul)
            | where { |argument| $argument | is-not-empty }
          )
        }
      } catch {
        { observable: false, executable: "", argv: [] }
      }
    } else {
      { observable: false, executable: "", argv: [] }
    }
  } else {
    { observable: false, executable: "", argv: [] }
  }
  let t3_argv_ok = (t3-native-process-valid $t3_cmdline.executable $t3_cmdline.argv)
  let t3_waiting = (
    $t3_running
    and $t3_cmdline.observable
    and (t3-runner-process-valid $t3_cmdline.executable $t3_cmdline.argv)
  )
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
  } else if $t3_waiting {
    observation "T3 Code user service" "UNPROVEN" "the service runner is active but has not reached Electron; keyring unlock or desktop startup is pending"
  } else if $t3_running {
    observation "T3 Code user service" "PASS" "the user service is active/running with one MainPID; process and listener readiness are checked separately"
  } else {
    observation "T3 Code user service" "FAIL" $"the user service is ($t3_service.active)/($t3_service.sub), not active/running"
  }
  let t3_process_check = if not $t3_running {
    observation "T3 Code process contract" "UNPROVEN" "the service is not running"
  } else if not $t3_cmdline.observable {
    observation "T3 Code process contract" "UNPROVEN" "MainPID argv or executable is unreadable"
  } else if $t3_waiting {
    observation "T3 Code process contract" "UNPROVEN" "the declared runner is waiting for keyring readiness or desktop startup"
  } else if $t3_argv_ok {
    observation "T3 Code process contract" "PASS" "MainPID is pinned Electron with the cached T3 desktop, gnome-libsecret and no extra sandbox-disabling arguments"
  } else {
    observation "T3 Code process contract" "FAIL" "MainPID executable or argv differs from the native T3 desktop contract"
  }

  let t3_roots = [
    { role: "T3 state", path: $t3_state }
    { role: "T3 Codex home", path: $t3_codex_home }
    { role: "SecondBrain state", path: $t3_secondbrain_state }
    { role: "conversation workspace", path: $t3_workspace }
  ]
  let t3_root_states = if (command-exists "stat") {
    $t3_roots | each { |root|
      let stat_result = (^stat -c '%F:%a' $root.path | complete)
      $root | merge {
        ok: (
          ($stat_result.exit_code == 0)
          and (($stat_result.stdout | str trim) == "directory:700")
        )
      }
    }
  } else {
    []
  }
  let t3_bad_roots = (
    $t3_root_states
    | where ok == false
    | each { |root| $root.role }
  )
  let t3_state_roots_check = if not (command-exists "stat") {
    observation "T3 Code private state roots" "UNPROVEN" "stat is unavailable"
  } else if ($t3_bad_roots | is-empty) {
    observation "T3 Code private state roots" "PASS" "all four runtime roots are non-symlink directories with mode 0700"
  } else {
    observation "T3 Code private state roots" "FAIL" $"invalid roots: ($t3_bad_roots | str join ', ')"
  }

  let t3_listener = if $t3_running {
    loopback-tcp-listener-state 39773
  } else {
    null
  }
  let t3_listener_check = if not $t3_running {
    observation "T3 Code loopback listener" "UNPROVEN" "the service is not running"
  } else if not $t3_listener.observable {
    observation "T3 Code loopback listener" "UNPROVEN" $t3_listener.detail
  } else if $t3_waiting and ($t3_listener.listener_count == 0) {
    observation "T3 Code loopback listener" "UNPROVEN" "the runner has not reached Electron and port 39773 is not ready"
  } else if $t3_waiting {
    observation "T3 Code loopback listener" "FAIL" "port 39773 is occupied while the declared service is still in its startup runner"
  } else if $t3_listener.loopback_only {
    observation "T3 Code loopback listener" "PASS" "port 39773 listens only on 127.0.0.1"
  } else {
    observation "T3 Code loopback listener" "FAIL" "port 39773 is absent or has a non-loopback/additional listener"
  }

  let t3_antigravity_check = (do {
    let settings_path = ($t3_state | path join "userdata" "settings.json")
    let settings_guard = (guarded-runtime-file-state $settings_path)
    if $settings_guard.state == "absent" {
      observation "T3 Antigravity provider" "UNPROVEN" "T3 settings.json is absent"
    } else if $settings_guard.state == "unsafe" {
      observation "T3 Antigravity provider" "FAIL" "T3 settings.json is not a regular non-symlink file"
    } else {
      let parsed = (parse-json-record (try { open --raw $settings_path } catch { "" }))
      if not $parsed.ok {
        observation "T3 Antigravity provider" "FAIL" "T3 settings.json is invalid JSON"
      } else {
        let enabled = try { $parsed.value.providerInstances.antigravity.enabled == true } catch { false }
        let bin = try { $parsed.value.providerInstances.antigravity.config.binaryPath | into string } catch { "" }
        if $enabled and ($bin | str starts-with "/nix/store/") and ((^test -x $bin | complete).exit_code == 0) {
          observation "T3 Antigravity provider" "PASS" "providerInstances.antigravity is enabled with an executable Nix store binary"
        } else {
          observation "T3 Antigravity provider" "FAIL" "providerInstances.antigravity is disabled or lacks an executable Nix store binary"
        }
      }
    }
  })

  let t3_connect_check = (t3-connect-status-observation "T3 Connect" $t3_state)

  [$t3_service_check $t3_process_check $t3_state_roots_check $t3_listener_check $t3_antigravity_check $t3_connect_check]
}

def orion-observations [
  uid: string
  config_home: string
  expected_signing_key: string
] {
  let ssh_context = (($env.SSH_CONNECTION? | default "") | is-not-empty)
  let agent_socket = ($env.SSH_AUTH_SOCK? | default "")
  let forwarded_agent_check = if not $ssh_context {
    observation "Forwarded SSH agent" "UNPROVEN" "not running inside an SSH connection"
  } else if ($agent_socket | is-empty) or not (is-socket $agent_socket) {
    observation "Forwarded SSH agent" "FAIL" "SSH connection has no live agent socket"
  } else {
    let keys = if (command-exists "ssh-add") {
      if (command-exists "timeout") {
        ^timeout 3 ssh-add -L | complete
      } else {
        ^ssh-add -L | complete
      }
    } else {
      { exit_code: 127, stdout: "", stderr: "ssh-add is absent from PATH" }
    }
    if ($expected_signing_key | is-empty) {
      observation "Forwarded SSH agent" "UNPROVEN" "effective JJ signing key is unavailable"
    } else if ($keys.exit_code == 0) and ($keys.stdout | str contains $expected_signing_key) {
      observation "Forwarded SSH agent" "PASS" "expected public key is exposed in SSH context"
    } else if $keys.exit_code == 0 {
      observation "Forwarded SSH agent" "FAIL" "forwarded agent lacks the expected public key"
    } else if $keys.exit_code == 124 {
      observation "Forwarded SSH agent" "UNPROVEN" "forwarded agent did not respond within 3s"
    } else {
      observation "Forwarded SSH agent" "UNPROVEN" (command-detail $keys)
    }
  }

  let linger_result = if (command-exists "loginctl") and ($uid | is-not-empty) {
    ^loginctl show-user $uid --property=Linger --value | complete
  } else {
    { exit_code: 127, stdout: "", stderr: "loginctl or numeric user ID is unavailable" }
  }
  let linger_value = ($linger_result.stdout | str trim | str downcase)
  let linger_check = if $linger_result.exit_code != 0 {
    observation "Orion user-manager persistence" "UNPROVEN" "login linger state is unobservable"
  } else if $linger_value == "yes" {
    observation "Orion user-manager persistence" "PASS" "the user manager is enabled independently of SSH login sessions"
  } else {
    observation "Orion user-manager persistence" "FAIL" "login linger is not enabled"
  }

  let obsidian_sync_checks = (orion-obsidian-sync-observations $uid $config_home)
  let t3_checks = (orion-t3-observations)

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
  let secondbrain_timers_check = if not ($failed_scheduled | is-empty) {
    let details = ($failed_scheduled | each { |item| $"($item.unit): ($item.check.detail)" } | str join "; ")
    observation "SecondBrain scheduled triggers" "FAIL" $details
  } else if not ($unproven_scheduled | is-empty) {
    observation "SecondBrain scheduled triggers" "UNPROVEN" ($unproven_scheduled | first | get check.detail)
  } else {
    observation "SecondBrain scheduled triggers" "PASS" $"all ($scheduled_units | length) declared timer and path triggers are active"
  }

  (
    [$forwarded_agent_check]
    ++ ($obsidian_sync_checks | slice 0..3)
    ++ [$linger_check]
    ++ [$obsidian_sync_checks.4]
    ++ $t3_checks
    ++ [$secondbrain_timers_check]
    ++ (orion-tailscale-exposure-observations)
  )
}
