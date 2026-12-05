# Graphical workstation observations (Neumann, Torvalds, Turing).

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

def has-enrolled-fingerprint [detail: string] {
  let normalized = ($detail | str downcase)
  $finger_names | any { |finger| $normalized | str contains $finger }
}

def workstation-access-observations [expected_signing_key: string] {
  let agent_socket = ($env.SSH_AUTH_SOCK? | default "")
  let expected_agent_socket = ($env.HOME | path join ".1password" "agent.sock")
  let expected_agent_live = (($agent_socket == $expected_agent_socket) and (is-socket $expected_agent_socket))
  let socket_check = if ($agent_socket | is-empty) {
    observation "1Password agent socket" "UNPROVEN" "SSH_AUTH_SOCK is unset"
  } else if $agent_socket != $expected_agent_socket {
    observation "1Password agent socket" "FAIL" "SSH_AUTH_SOCK does not select ~/.1password/agent.sock"
  } else if (is-socket $agent_socket) {
    observation "1Password agent socket" "PASS" "~/.1password/agent.sock is selected and live"
  } else {
    observation "1Password agent socket" "FAIL" "~/.1password/agent.sock is not a live socket"
  }

  let agent_keys = if $expected_agent_live and (command-exists "ssh-add") {
    ^ssh-add -L | complete
  } else {
    { exit_code: 127, stdout: "", stderr: "expected 1Password agent or ssh-add is unavailable" }
  }
  let key_check = if ($expected_signing_key | is-empty) {
    observation "JJ signing key in agent" "UNPROVEN" "effective JJ signing key is unavailable"
  } else if not $expected_agent_live {
    observation "JJ signing key in agent" "UNPROVEN" "expected 1Password agent socket is unavailable"
  } else if ($agent_keys.exit_code == 0) and ($agent_keys.stdout | str contains $expected_signing_key) {
    observation "JJ signing key in agent" "PASS" "expected public key is exposed"
  } else if $agent_keys.exit_code == 0 {
    observation "JJ signing key in agent" "FAIL" "expected public key is not exposed"
  } else {
    observation "JJ signing key in agent" "UNPROVEN" (command-detail $agent_keys)
  }

  let ssh_config = if (command-exists "ssh") {
    ^ssh -G orion | complete
  } else {
    { exit_code: 127, stdout: "", stderr: "ssh is absent from PATH" }
  }
  let ssh_lines = ($ssh_config.stdout | lines | each { |line| $line | str downcase })
  let ssh_alias_ok = (
    ($ssh_config.exit_code == 0)
    and ($ssh_lines | any { |line| $line == "hostname 91.200.242.43" })
    and ($ssh_lines | any { |line| $line == "user jungblee" })
    and ($ssh_lines | any { |line| $line == "forwardagent yes" })
  )
  let ssh_check = if $ssh_alias_ok {
    observation "SSH Orion contract" "PASS" "jungblee@91.200.242.43 with agent forwarding"
  } else {
    observation "SSH Orion contract" "FAIL" (command-detail $ssh_config)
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

  let power_key = if (command-exists "busctl") {
    ^busctl get-property org.freedesktop.login1 /org/freedesktop/login1 org.freedesktop.login1.Manager HandlePowerKey | complete
  } else {
    { exit_code: 127, stdout: "", stderr: "busctl is absent from PATH" }
  }
  let power_check = if $power_key.exit_code != 0 {
    observation "Power-button suspend" "UNPROVEN" (command-detail $power_key)
  } else if ($power_key.stdout | str contains '"suspend"') {
    observation "Power-button suspend" "PASS" "logind reports suspend"
  } else {
    observation "Power-button suspend" "FAIL" ($power_key.stdout | str trim)
  }

  [$sleep_check $power_check]
}

def workstation-noctalia-config-observations [fingerprint_required: bool] {
  let noctalia_config = if (command-exists "noctalia") {
    ^noctalia config export full | complete
  } else {
    { exit_code: 127, stdout: "", stderr: "noctalia is absent from PATH" }
  }
  let parsed_noctalia_config = if $noctalia_config.exit_code == 0 {
    try {
      { ok: true, value: ($noctalia_config.stdout | from toml) }
    } catch {
      { ok: false, value: {} }
    }
  } else {
    { ok: false, value: {} }
  }
  let effective_lockscreen = if $parsed_noctalia_config.ok {
    $parsed_noctalia_config.value | get -o lockscreen | default {}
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

  let effective_templates = if $parsed_noctalia_config.ok {
    $parsed_noctalia_config.value | get -o theme.templates | default {}
  } else {
    {}
  }
  let selected_community_ids = try {
    $effective_templates.community_ids
    | each { |id| $id | into string }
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

def workstation-sleep-inhibitor-observation [] {
  let inhibitors = if (command-exists "systemd-inhibit") {
    ^systemd-inhibit --list --mode=delay | complete
  } else {
    { exit_code: 127, stdout: "", stderr: "systemd-inhibit is absent from PATH" }
  }
  let inhibitor_text = ($inhibitors.stdout | str downcase)
  let inhibitor_ok = (
    ($inhibitors.exit_code == 0)
    and ($inhibitor_text | str contains "noctalia")
    and ($inhibitor_text | str contains "sleep")
    and ($inhibitor_text | str contains "lock before sleep")
  )
  if $inhibitors.exit_code != 0 {
    observation "Noctalia sleep inhibitor" "UNPROVEN" (command-detail $inhibitors)
  } else if $inhibitor_ok {
    observation "Noctalia sleep inhibitor" "PASS" "delay inhibitor observed"
  } else {
    observation "Noctalia sleep inhibitor" "FAIL" "required delay inhibitor is absent"
  }
}

def workstation-fingerprint-observation [fingerprint_required: bool] {
  if not $fingerprint_required {
    return (observation "Fingerprint enrollment" "SKIP" "this host has no declared fingerprint capability")
  }
  let fprintd_active = if (command-exists "systemctl") {
    ^systemctl is-active --quiet fprintd.service | complete
  } else {
    { exit_code: 127, stdout: "", stderr: "systemctl is unavailable" }
  }
  # fprintd is D-Bus activated and owns mutable state. Avoid making the
  # observation itself start the daemon or initialize its state directory.
  if $fprintd_active.exit_code != 0 {
    return (observation "Fingerprint enrollment" "UNPROVEN" "fprintd is not already active; enrollment query skipped")
  }
  let fingerprint = if (command-exists "fprintd-list") {
    ^fprintd-list jungblee | complete
  } else {
    { exit_code: 127, stdout: "", stderr: "fprintd-list is unavailable" }
  }
  let fingerprint_output = ((command-detail $fingerprint) | str downcase)
  if ($fingerprint.exit_code == 0) and (has-enrolled-fingerprint $fingerprint_output) {
    observation "Fingerprint enrollment" "PASS" "at least one enrolled fingerprint is observable"
  } else {
    observation "Fingerprint enrollment" "UNPROVEN" "operator enrollment or fprintd observation is unavailable"
  }
}

def workstation-noctalia-mutable-settings-observation [state_home: string] {
  let noctalia_state = ($state_home | path join "noctalia" "settings.toml")
  let noctalia_state_guard = (guarded-runtime-file-state $noctalia_state)
  if $noctalia_state_guard.state == "absent" {
    observation "Noctalia mutable settings" "UNPROVEN" "settings.toml is absent"
  } else if $noctalia_state_guard.state == "unsafe" {
    observation "Noctalia mutable settings" "FAIL" "settings.toml is not a mutable regular non-symlink file"
  } else {
    let parsed = try { { ok: true, value: (open $noctalia_state) } } catch { { ok: false, value: {} } }
    if not $parsed.ok {
      observation "Noctalia mutable settings" "FAIL" "settings.toml is invalid"
    } else {
      observation "Noctalia mutable settings" "PASS" "valid app-managed override state"
    }
  }
}

def workstation-session-observations [target_host: string, state_home: string] {
  let fingerprint_required = $target_host == "torvalds"
  (
    (workstation-noctalia-config-observations $fingerprint_required)
    ++ [
      (workstation-sleep-inhibitor-observation)
      (workstation-fingerprint-observation $fingerprint_required)
      (workstation-noctalia-mutable-settings-observation $state_home)
    ]
  )
}

def workstation-observations [
  target_host: string
  config_home: string
  cache_home: string
  state_home: string
  expected_signing_key: string
] {
  let access_checks = (workstation-access-observations $expected_signing_key)
  let session_checks = (workstation-session-observations $target_host $state_home)
  let theme_checks = (workstation-theme-pipeline-observations $config_home $cache_home $state_home)
  let laptop_power_checks = (workstation-laptop-power-observations $target_host)

  $access_checks ++ $session_checks ++ $theme_checks ++ $laptop_power_checks
}
