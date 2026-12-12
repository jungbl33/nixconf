# Orion host observations (forwarded SSH agent, T3 Code, Rex, Tailscale exposure).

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

def parse-tailscale-serve-config [text: any] {
  if ($text | describe) != "string" {
    { ok: false, value: {} }
  } else if ($text | str trim) == "null" {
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
    observation "T3 Code private state roots" "PASS" "both runtime roots are non-symlink directories with mode 0700"
  } else {
    observation "T3 Code private state roots" "FAIL" $"invalid roots: ($t3_bad_roots | str join ', ')"
  }
}

def orion-t3-observations [env_ctx: record] {
  let t3_state = ($env_ctx.home | path join ".local" "state" "t3code" "orion")
  let t3_codex_home = ($env_ctx.home | path join ".local" "state" "codex" "t3-orion")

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
    ++ (orion-t3-observations $env_ctx)
    ++ (orion-tailscale-exposure-observations)
    ++ (orion-rex-observations)
  )
}
