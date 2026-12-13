# Graphical workstation observations (Neumann, Torvalds, Turing).

const orion_ssh_host = "91.200.242.43"

const noctalia_community_template_ids = [
  "bat"
  "discord"
  "fastfetch"
  "lazygit"
  "obsidian"
  "yazi"
  "zed"
  "zen-browser"
]

const finger_names = [
  "left-thumb"
  "left-index-finger"
  "left-middle-finger"
  "left-ring-finger"
  "left-little-finger"
  "right-thumb"
  "right-index-finger"
  "right-middle-finger"
  "right-ring-finger"
  "right-little-finger"
]

def graphical-session-state [] {
  let result = (probe-command "systemctl" ["--user" "is-active" "graphical-session.target"])
  let trimmed = ($result.stdout | str trim)
  if ($result.exit_code == 0) and ($trimmed == "active") {
    "active"
  } else if $trimmed == "inactive" {
    "inactive"
  } else {
    "unobservable"
  }
}

def has-enrolled-fingerprint [detail: string] {
  $detail
  | lines
  | any { |line|
    let parsed = ($line | parse --regex '^\s*-\s+(?:#\d+:\s+)?(?<finger>[A-Za-z-]+)\s*$')
    if ($parsed | is-empty) {
      false
    } else {
      (($parsed | first).finger | str lowercase) in $finger_names
    }
  }
}

def ssh-option-line [lines: list<string>, key: string] {
  let matched = ($lines | where { |line| $line | str starts-with $"($key) " })
  if ($matched | is-empty) {
    $"($key) <absent>"
  } else {
    $matched | first
  }
}

def workstation-access-observations [env_ctx: record, expected_signing_key: string] {
  let ssh_context = ($env_ctx.ssh_connection | is-not-empty)
  let agent_socket = $env_ctx.ssh_auth_sock
  let expected_agent_socket = ($env_ctx.home | path join ".1password" "agent.sock")
  let expected_agent_live = (($agent_socket == $expected_agent_socket) and (is-socket $expected_agent_socket))
  let socket_check = if ($agent_socket | is-empty) {
    observation "1Password agent socket" "UNPROVEN" "SSH_AUTH_SOCK is unset"
  } else if $ssh_context and ($agent_socket != $expected_agent_socket) {
    observation "1Password agent socket" "UNPROVEN" "running inside an SSH session; local 1Password SSH_AUTH_SOCK is not active"
  } else if $agent_socket != $expected_agent_socket {
    observation "1Password agent socket" "FAIL" "SSH_AUTH_SOCK does not select ~/.1password/agent.sock"
  } else if $expected_agent_live {
    observation "1Password agent socket" "PASS" "~/.1password/agent.sock is selected and live"
  } else {
    observation "1Password agent socket" "FAIL" "~/.1password/agent.sock is not a live socket"
  }

  let key_check = if ($expected_signing_key | is-empty) {
    observation "JJ signing key in agent" "UNPROVEN" "effective JJ signing key is unavailable"
  } else if not $expected_agent_live {
    observation "JJ signing key in agent" "UNPROVEN" "expected 1Password agent socket is unavailable"
  } else {
    let agent_keys = (probe-ssh-agent-keys)
    if ($agent_keys.exit_code == 0) and (agent-exposes-signing-key $agent_keys.stdout $expected_signing_key) {
      observation "JJ signing key in agent" "PASS" "expected public key is exposed"
    } else if $agent_keys.exit_code == 0 {
      observation "JJ signing key in agent" "FAIL" "expected public key is not exposed"
    } else if $agent_keys.exit_code == 124 {
      observation "JJ signing key in agent" "UNPROVEN" "1Password agent did not respond within 3s"
    } else {
      observation "JJ signing key in agent" "UNPROVEN" (command-detail $agent_keys)
    }
  }

  let ssh_config = (probe-command "ssh" ["-G" "orion"])
  let ssh_lines = ($ssh_config.stdout | lines | each { |line| $line | str lowercase })
  let ssh_alias_ok = (
    ($ssh_config.exit_code == 0)
    and ($ssh_lines | any { |line| $line == $"hostname ($orion_ssh_host)" })
    and ($ssh_lines | any { |line| $line == "user jungblee" })
    and ($ssh_lines | any { |line| $line == "forwardagent yes" })
  )
  let ssh_check = if $ssh_config.exit_code != 0 {
    observation "SSH Orion contract" "UNPROVEN" (command-detail $ssh_config)
  } else if $ssh_alias_ok {
    observation "SSH Orion contract" "PASS" $"jungblee@($orion_ssh_host) with agent forwarding"
  } else {
    let observed = ([
      (ssh-option-line $ssh_lines "hostname")
      (ssh-option-line $ssh_lines "user")
      (ssh-option-line $ssh_lines "forwardagent")
    ] | str join ", ")
    observation "SSH Orion contract" "FAIL" $"expected hostname ($orion_ssh_host), user jungblee, forwardagent yes; observed ($observed)"
  }

  [$socket_check $key_check $ssh_check]
}

def workstation-laptop-power-observations [target_host: string] {
  if not ($target_host in ["torvalds" "turing"]) {
    return [
      (observation "Laptop power checks" "SKIP" "Neumann has no declared laptop suspend or power-button policy")
    ]
  }

  let mem_sleep = try { open /sys/power/mem_sleep | str trim } catch { "" }
  let sleep_check = if ($mem_sleep | is-empty) {
    observation "Deep suspend" "UNPROVEN" "/sys/power/mem_sleep is unreadable"
  } else if ($mem_sleep | str contains "[deep]") {
    observation "Deep suspend" "PASS" $mem_sleep
  } else {
    observation "Deep suspend" "FAIL" $mem_sleep
  }

  let power_key = (
    probe-command "busctl" [
      "get-property"
      "org.freedesktop.login1"
      "/org/freedesktop/login1"
      "org.freedesktop.login1.Manager"
      "HandlePowerKey"
    ]
  )
  let power_check = if $power_key.exit_code != 0 {
    observation "Power-button suspend" "UNPROVEN" (command-detail $power_key)
  } else if ($power_key.stdout | str contains '"suspend"') {
    observation "Power-button suspend" "PASS" "logind reports suspend"
  } else {
    observation "Power-button suspend" "FAIL" ($power_key.stdout | str trim)
  }

  [$sleep_check $power_check]
}

def t3-workstation-desktop-settings-valid [settings: record] {
  (
    ($settings.localEnvironmentEnabled? == false)
    and ($settings.serverExposureMode? == "local-only")
    and ($settings.tailscaleServeEnabled? == false)
  )
}

def workstation-t3-observations [env_ctx: record] {
  let t3_state = ($env_ctx.home | path join ".t3")
  let t3_service = (systemd-unit-state --user "t3code.service")
  let t3_service_check = (service-state-observation "T3 Code user service" $t3_service ["running"])
  let t3_listener_check = if not $t3_service.observable {
    observation "T3 Code loopback listener" "UNPROVEN" "T3 Code user service state is unobservable"
  } else if not (unit-active-running $t3_service) {
    observation "T3 Code loopback listener" "UNPROVEN" "t3code.service is not running"
  } else {
    t3-running-listener-observation 3773
  }

  let desktop_settings = (inspect-guarded-json-record ($t3_state | path join "userdata" "desktop-settings.json"))
  let desktop_guard = (guarded-record-failure-observation
    "T3 desktop settings"
    $desktop_settings
    "desktop-settings.json"
    "JSON")
  let desktop_settings_check = if $desktop_guard != null {
    $desktop_guard
  } else if (t3-workstation-desktop-settings-valid $desktop_settings.value) {
    observation "T3 desktop settings" "PASS" "localEnvironmentEnabled=false, serverExposureMode=local-only, tailscaleServeEnabled=false"
  } else {
    observation "T3 desktop settings" "FAIL" "desktop-settings.json enables local backend or non-loopback exposure"
  }

  let t3_providers_check = (
    t3-providers-observation ($t3_state | path join "userdata" "settings.json")
  )
  let t3_connect_check = (t3-connect-status-observation $t3_state)

  [$t3_service_check $t3_listener_check $desktop_settings_check $t3_providers_check $t3_connect_check]
}

def workstation-noctalia-config-observations [fingerprint_required: bool] {
  let noctalia_config = (probe-command "noctalia" ["config" "export" "full"])
  let parsed_noctalia_config = if $noctalia_config.exit_code == 0 {
    parse-toml-record $noctalia_config.stdout
  } else {
    { ok: false, value: {} }
  }
  let effective_lockscreen_raw = if $parsed_noctalia_config.ok {
    try { $parsed_noctalia_config.value | get -o lockscreen } catch { {} }
  } else {
    {}
  }
  let effective_lockscreen = if (($effective_lockscreen_raw | describe) | str starts-with "record") {
    $effective_lockscreen_raw
  } else {
    {}
  }
  let lockscreen_ok = (
    (($effective_lockscreen.enabled? | default false) == true)
    and (($effective_lockscreen.lock_before_suspend? | default false) == true)
    and (($effective_lockscreen.fingerprint? | default false) == $fingerprint_required)
  )
  let lockscreen_check = if $noctalia_config.exit_code != 0 {
    observation "Noctalia lock posture" "UNPROVEN" (command-detail $noctalia_config)
  } else if not $parsed_noctalia_config.ok {
    observation "Noctalia lock posture" "FAIL" "the effective configuration is invalid TOML"
  } else if $lockscreen_ok {
    observation "Noctalia lock posture" "PASS" (
      if $fingerprint_required {
        "lock, lock-before-suspend, and fingerprint are enabled"
      } else {
        "lock and lock-before-suspend are enabled; fingerprint is not selected"
      }
    )
  } else {
    observation "Noctalia lock posture" "UNPROVEN" "an allowed UI override differs from the configured lock defaults"
  }

  let effective_templates_raw = if $parsed_noctalia_config.ok {
    try { $parsed_noctalia_config.value | get -o theme.templates } catch { {} }
  } else {
    {}
  }
  let effective_templates = if (($effective_templates_raw | describe) | str starts-with "record") {
    $effective_templates_raw
  } else {
    {}
  }
  let selected_community_ids = try {
    let raw_ids = $effective_templates.community_ids
    if (($raw_ids | describe) | str starts-with "list") {
      $raw_ids | each { |id| $id | into string }
    } else {
      []
    }
  } catch {
    []
  }
  let expected_community_ids = $noctalia_community_template_ids
  let community_policy_ok = (
    (($effective_templates.enable_community_templates? | default false) == true)
    and ($selected_community_ids == $expected_community_ids)
  )
  let community_policy_check = if $noctalia_config.exit_code != 0 {
    observation "Noctalia community template selection" "UNPROVEN" (command-detail $noctalia_config)
  } else if not $parsed_noctalia_config.ok {
    observation "Noctalia community template selection" "FAIL" "the effective configuration is invalid TOML"
  } else if $community_policy_ok {
    observation "Noctalia community template selection" "PASS" $"all ($expected_community_ids | length) configured template IDs are effective"
  } else {
    observation "Noctalia community template selection" "SKIP" "an allowed UI override differs from the configured defaults"
  }

  [$lockscreen_check $community_policy_check]
}

def parse-systemd-inhibitors [stdout: any] {
  if (($stdout | describe) != "string") or ($stdout | str trim | is-empty) {
    { ok: false, entries: [] }
  } else {
    try {
      let parsed = ($stdout | from json --strict)
      if (($parsed | describe) =~ '^(list|table)') {
        { ok: true, entries: $parsed }
      } else {
        { ok: false, entries: [] }
      }
    } catch {
      { ok: false, entries: [] }
    }
  }
}

def has-noctalia-sleep-inhibitor-entries [entries: list<any>] {
  $entries
  | any { |entry|
    if not (($entry | describe) | str starts-with "record") {
      false
    } else {
      let who = try { $entry.who | into string | str lowercase } catch { "" }
      let comm = try { $entry.comm | into string | str lowercase } catch { "" }
      let what_ops = try { $entry.what | into string | str lowercase | split row ":" } catch { [] }
      let why = try { $entry.why | into string | str lowercase } catch { "" }
      let mode = try { $entry.mode | into string | str lowercase } catch { "" }
      (
        (($who | str contains "noctalia") or ($comm | str contains "noctalia"))
        and ("sleep" in $what_ops)
        and ($why | str contains "lock before sleep")
        and ($mode == "delay")
      )
    }
  }
}

def workstation-sleep-inhibitor-observation [graphical_session: string] {
  if $graphical_session != "active" {
    return (observation "Noctalia sleep inhibitor" "UNPROVEN" (
      if $graphical_session == "inactive" {
        "graphical-session.target is not active"
      } else {
        "graphical-session.target is unobservable"
      }
    ))
  }
  let inhibitors = (probe-command "systemd-inhibit" ["--list" "--mode=delay" "--json=short"])
  if $inhibitors.exit_code != 0 {
    observation "Noctalia sleep inhibitor" "UNPROVEN" (command-detail $inhibitors)
  } else {
    let parsed = (parse-systemd-inhibitors $inhibitors.stdout)
    if not $parsed.ok {
      observation "Noctalia sleep inhibitor" "FAIL" "systemd-inhibit returned malformed JSON"
    } else if (has-noctalia-sleep-inhibitor-entries $parsed.entries) {
      observation "Noctalia sleep inhibitor" "PASS" "delay inhibitor observed"
    } else {
      observation "Noctalia sleep inhibitor" "FAIL" "required delay inhibitor is absent"
    }
  }
}

def workstation-fingerprint-observation [fingerprint_required: bool] {
  if not $fingerprint_required {
    return (observation "Fingerprint enrollment" "SKIP" "this host has no declared fingerprint capability")
  }
  let fprintd_active = (probe-command "systemctl" ["is-active" "--quiet" "fprintd.service"])
  # fprintd is D-Bus activated and owns mutable state. Avoid making the
  # observation itself start the daemon or initialize its state directory.
  if $fprintd_active.exit_code != 0 {
    return (observation "Fingerprint enrollment" "UNPROVEN" "fprintd is not already active; enrollment query skipped")
  }
  let fingerprint = (probe-command "fprintd-list" ["jungblee"])
  let fingerprint_stdout = if ($fingerprint.stdout | describe) == "string" { $fingerprint.stdout } else { "" }
  if ($fingerprint.exit_code == 0) and (has-enrolled-fingerprint $fingerprint_stdout) {
    observation "Fingerprint enrollment" "PASS" "at least one enrolled fingerprint is observable"
  } else {
    observation "Fingerprint enrollment" "UNPROVEN" "operator enrollment or fprintd observation is unavailable"
  }
}

def workstation-noctalia-mutable-settings-observation [state_home: string] {
  let inspected = (inspect-guarded-toml-record ($state_home | path join "noctalia" "settings.toml"))
  let guard_failure = (guarded-record-failure-observation
    "Noctalia mutable settings"
    $inspected
    "settings.toml"
    "TOML")
  if $guard_failure != null {
    $guard_failure
  } else {
    observation "Noctalia mutable settings" "PASS" "valid app-managed override state"
  }
}

def workstation-theme-health-observations [env_ctx: record, graphical_session: string] {
  if $graphical_session != "active" {
    let reason = if $graphical_session == "inactive" {
      "graphical-session.target is not active"
    } else {
      "graphical-session.target is unobservable"
    }
    return [
      (observation "Noctalia theme mode" "UNPROVEN" $reason)
      (observation "GTK Noctalia palettes" "UNPROVEN" $reason)
    ]
  }

  let mode_probe = (probe-command "noctalia" ["msg" "theme-mode-get"])
  let mode_val = ($mode_probe.stdout | str trim | str lowercase)
  let mode_check = if $mode_probe.exit_code != 0 {
    observation "Noctalia theme mode" "UNPROVEN" (command-detail $mode_probe)
  } else if $mode_val in ["dark" "light"] {
    observation "Noctalia theme mode" "PASS" $"active mode is ($mode_val)"
  } else {
    observation "Noctalia theme mode" "FAIL" $"unexpected theme mode: ($mode_val)"
  }

  let gtk_paths = [
    ($env_ctx.config_home | path join "gtk-3.0" "noctalia.css")
    ($env_ctx.config_home | path join "gtk-4.0" "noctalia.css")
  ]
  let gtk_states = ($gtk_paths | each { |p| read-runtime-text $p })
  let gtk_check = if ($gtk_states | any { |s| $s.state == "unsafe" or $s.state == "invalid" }) {
    observation "GTK Noctalia palettes" "FAIL" "gtk-3.0 or gtk-4.0 noctalia.css is unsafe or invalid"
  } else if ($gtk_states | all { |s| $s.state == "ok" and ($s.text | str trim | is-not-empty) }) {
    observation "GTK Noctalia palettes" "PASS" "gtk-3.0 and gtk-4.0 noctalia.css are present"
  } else {
    observation "GTK Noctalia palettes" "UNPROVEN" "one or both GTK noctalia.css palettes are absent or unreadable"
  }

  [$mode_check $gtk_check]
}

def workstation-observations [
  target_host: string
  env_ctx: record
  expected_signing_key: string
] {
  let graphical_session = (graphical-session-state)
  let fingerprint_required = $target_host == "torvalds"
  let access_checks = (workstation-access-observations $env_ctx $expected_signing_key)
  let noctalia_checks = (
    (workstation-noctalia-config-observations $fingerprint_required)
    ++ [
      (workstation-sleep-inhibitor-observation $graphical_session)
      (workstation-fingerprint-observation $fingerprint_required)
      (workstation-noctalia-mutable-settings-observation $env_ctx.state_home)
    ]
  )
  let theme_checks = (workstation-theme-health-observations $env_ctx $graphical_session)
  let laptop_power_checks = (workstation-laptop-power-observations $target_host)

  $access_checks ++ $noctalia_checks ++ $theme_checks ++ $laptop_power_checks ++ (workstation-t3-observations $env_ctx)
}
