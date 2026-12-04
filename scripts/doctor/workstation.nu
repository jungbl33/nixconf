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
  } else {
    if (is-socket $agent_socket) {
      observation "1Password agent socket" "PASS" "~/.1password/agent.sock is selected and live"
    } else {
      observation "1Password agent socket" "FAIL" "~/.1password/agent.sock is not a live socket"
    }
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

def t3-workstation-desktop-settings-valid [settings: record] {
  (
    ($settings.localEnvironmentEnabled? == false)
    and ($settings.serverExposureMode? == "local-only")
    and ($settings.tailscaleServeEnabled? == false)
  )
}

def workstation-t3-observations [] {
  let t3_state = ($env.HOME | path join ".t3")
  let t3_service = (systemd-unit-state --user "t3code.service")
  let t3_service_check = (service-state-observation "T3 Code user service" $t3_service ["running"])
  let t3_running = (
    $t3_service.observable
    and ($t3_service.load == "loaded")
    and ($t3_service.active == "active")
    and ($t3_service.sub == "running")
  )

  let t3_socket = if (command-exists "ss") {
    ^ss -H --tcp --listening --numeric "sport = :3773" | complete
  } else {
    { exit_code: 127, stdout: "", stderr: "ss is unavailable" }
  }
  let t3_listener_lines = ($t3_socket.stdout | lines | where { |line| $line | str trim | is-not-empty })
  let t3_loopback_lines = ($t3_listener_lines | where { |line| $line =~ '^\s*LISTEN\s+\d+\s+\d+\s+127\.0\.0\.1:3773\s+' })
  let t3_listener_check = if not $t3_running {
    observation "T3 Code loopback listener" "UNPROVEN" "t3code.service is not running"
  } else if ($t3_socket.exit_code != 0) or (($t3_socket.stderr | str trim | is-not-empty) and ($t3_listener_lines | is-empty)) {
    observation "T3 Code loopback listener" "UNPROVEN" (command-detail $t3_socket)
  } else if (($t3_listener_lines | length) == 1) and (($t3_loopback_lines | length) == 1) {
    observation "T3 Code loopback listener" "PASS" "port 3773 listens only on 127.0.0.1"
  } else {
    observation "T3 Code loopback listener" "FAIL" "port 3773 is absent or has a non-loopback/additional listener"
  }

  let desktop_settings_path = ($t3_state | path join "userdata" "desktop-settings.json")
  let desktop_settings_guard = (guarded-runtime-file-state $desktop_settings_path)
  let desktop_settings_check = if $desktop_settings_guard.state == "absent" {
    observation "T3 desktop settings" "UNPROVEN" "desktop-settings.json is absent"
  } else if $desktop_settings_guard.state == "unsafe" {
    observation "T3 desktop settings" "FAIL" "desktop-settings.json is not a regular non-symlink file"
  } else {
    let parsed = (parse-json-record (try { open --raw $desktop_settings_path } catch { "" }))
    if not $parsed.ok {
      observation "T3 desktop settings" "FAIL" "desktop-settings.json is invalid JSON"
    } else if (t3-workstation-desktop-settings-valid $parsed.value) {
      observation "T3 desktop settings" "PASS" "localEnvironmentEnabled=false, serverExposureMode=local-only, tailscaleServeEnabled=false"
    } else {
      observation "T3 desktop settings" "FAIL" "desktop-settings.json enables local backend or non-loopback exposure"
    }
  }

  let t3_providers_check = (
    t3-providers-observation
      "T3 providers"
      ($t3_state | path join "userdata" "settings.json")
      ["codex" "antigravity" "claudeAgent"]
  )
  let t3_connect_check = (t3-connect-status-observation "T3 Connect" $t3_state)

  [$t3_service_check $t3_listener_check $desktop_settings_check $t3_providers_check $t3_connect_check]
}

def workstation-session-observations [target_host: string, state_home: string] {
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
  let fingerprint_required = $target_host == "torvalds"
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
  let inhibitor_check = if $inhibitors.exit_code != 0 {
    observation "Noctalia sleep inhibitor" "UNPROVEN" (command-detail $inhibitors)
  } else if $inhibitor_ok {
    observation "Noctalia sleep inhibitor" "PASS" "delay inhibitor observed"
  } else {
    observation "Noctalia sleep inhibitor" "FAIL" "required delay inhibitor is absent"
  }

  let fingerprint_check = if not $fingerprint_required {
    observation "Fingerprint enrollment" "SKIP" "this host has no declared fingerprint capability"
  } else {
    let fprintd_active = if (command-exists "systemctl") {
      ^systemctl is-active --quiet fprintd.service | complete
    } else {
      { exit_code: 127, stdout: "", stderr: "systemctl is unavailable" }
    }
    # fprintd is D-Bus activated and owns mutable state. Avoid making the
    # observation itself start the daemon or initialize its state directory.
    let fingerprint = if ($fprintd_active.exit_code == 0) and (command-exists "fprintd-list") {
      ^fprintd-list jungblee | complete
    } else {
      { exit_code: 127, stdout: "", stderr: "active fprintd or fprintd-list is unavailable" }
    }
    let fingerprint_output = ((command-detail $fingerprint) | str downcase)
    let enrolled_fingerprint = (has-enrolled-fingerprint $fingerprint_output)
    if $fprintd_active.exit_code != 0 {
      observation "Fingerprint enrollment" "UNPROVEN" "fprintd is not already active; enrollment query skipped"
    } else if ($fingerprint.exit_code == 0) and $enrolled_fingerprint {
      observation "Fingerprint enrollment" "PASS" "at least one enrolled fingerprint is observable"
    } else {
      observation "Fingerprint enrollment" "UNPROVEN" "operator enrollment or fprintd observation is unavailable"
    }
  }

  let noctalia_state = ($state_home | path join "noctalia" "settings.toml")
  let noctalia_state_guard = (guarded-runtime-file-state $noctalia_state)
  let mutable_check = if $noctalia_state_guard.state == "absent" {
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

  [$lockscreen_check $community_policy_check $inhibitor_check $fingerprint_check $mutable_check]
}

def workstation-pinned-theme-observations [config_home: string, state_home: string] {
  let selector_inspections = [
    (inspect-store-projection
      ($config_home | path join "gtk-3.0" "settings.ini")
      { |text| gtk-settings-valid $text })
    (inspect-store-projection
      ($config_home | path join "gtk-4.0" "settings.ini")
      { |text| gtk-settings-valid $text })
    (inspect-store-projection
      ($config_home | path join "gtk-3.0" "gtk.css")
      { |text| gtk-root-css-valid $text })
    (inspect-store-projection
      ($config_home | path join "gtk-4.0" "gtk.css")
      { |text| gtk-root-css-valid $text })
    (inspect-store-projection
      ($config_home | path join "qt5ct" "qt5ct.conf")
      { |text| qtct-settings-valid $text ($config_home | path join "qt5ct" "colors" "noctalia.conf") 5 })
    (inspect-store-projection
      ($config_home | path join "qt6ct" "qt6ct.conf")
      { |text| qtct-settings-valid $text ($config_home | path join "qt6ct" "colors" "noctalia.conf") 6 })
  ]
  let selector_check = (store-backed-selector-observation
    "GTK and Qt theme selectors"
    $selector_inspections)
  let output_inspections = [
    (inspect-rendered-file ($config_home | path join "btop" "themes" "noctalia.theme") { |text| btop-theme-valid $text })
    (inspect-rendered-file ($config_home | path join "ghostty" "themes" "noctalia") { |text| ghostty-theme-valid $text })
    (inspect-rendered-file ($config_home | path join "gtk-3.0" "noctalia.css") { |text| gtk-theme-valid $text })
    (inspect-rendered-file ($config_home | path join "gtk-4.0" "noctalia.css") { |text| gtk-theme-valid $text })
    (inspect-rendered-file ($config_home | path join "helix" "themes" "noctalia.toml") { |text| helix-theme-valid $text })
    (inspect-rendered-file ($config_home | path join "niri" "noctalia.kdl") { |text| niri-theme-valid $text })
    (inspect-rendered-file ($config_home | path join "qt5ct" "colors" "noctalia.conf") { |text| qt-theme-valid $text })
    (inspect-rendered-file ($config_home | path join "qt6ct" "colors" "noctalia.conf") { |text| qt-theme-valid $text })
  ]
  let output_check = (rendered-projection-observation
    "Pinned theme projection structure"
    true
    $output_inspections
  )

  let starship_config = ($env.STARSHIP_CONFIG? | default ($state_home | path join "noctalia" "starship.toml"))
  let starship = if not ($starship_config | path exists) or (($starship_config | path type) != "file") {
    { ok: false, value: {} }
  } else {
    try { { ok: true, value: (open $starship_config) } } catch { { ok: false, value: {} } }
  }
  let starship_ok = $starship.ok and (starship-theme-valid $starship.value)
  let starship_check = if $starship_ok {
    observation "Starship projection structure" "PASS" "Noctalia selects a representative complete hex palette"
  } else if not ($starship_config | path exists) {
    observation "Starship projection structure" "FAIL" "Starship projection is absent"
  } else {
    observation "Starship projection structure" "FAIL" "Starship projection is invalid or incomplete"
  }

  {
    selector_check: $selector_check
    tail_checks: [$output_check $starship_check]
  }
}

def workstation-bat-observations [cache_states: list<record>, config_home: string] {
  let bat_cache_observed = (community-cache-observed $cache_states "bat")
  let bat_root = ($config_home | path join "bat")
  let bat_config = ($bat_root | path join "config")
  let bat_environment_ok = (
    (($env.BAT_THEME? | default "") in ["" "noctalia"])
    and (($env.BAT_CONFIG_PATH? | default "") in ["" $bat_config])
  )
  let bat_selector_check = if not $bat_environment_ok {
    observation "Bat theme selector" "FAIL" "BAT_THEME or BAT_CONFIG_PATH competes with the contracted selector"
  } else if not ($bat_config | path exists) {
    if $bat_cache_observed {
      observation "Bat theme selector" "FAIL" "cache artifacts exist but Bat's theme selector is absent"
    } else {
      observation "Bat theme selector" "UNPROVEN" "the community cache has not initialized Bat's selector"
    }
  } else {
    let config_text = try { { ok: true, value: (open --raw $bat_config) } } catch { { ok: false, value: "" } }
    let selector_ok = (
      $config_text.ok
      and $bat_environment_ok
      and (bat-theme-selector-valid $config_text.value)
    )
    if not $config_text.ok {
      observation "Bat theme selector" "FAIL" "Bat's configuration is unreadable"
    } else if $selector_ok {
      observation "Bat theme selector" "PASS" "the sole Bat theme selector is noctalia"
    } else {
      observation "Bat theme selector" "FAIL" "Bat must have one noctalia selector and no competing environment override"
    }
  }
  let bat_theme = ($bat_root | path join "themes" "noctalia.tmTheme")
  let bat_projection_check = (rendered-projection-observation
    "Bat theme projection"
    $bat_cache_observed
    [(inspect-rendered-file $bat_theme { |text| tmtheme-valid $text })]
  )
  [$bat_selector_check $bat_projection_check]
}

def workstation-fastfetch-observations [cache_states: list<record>, config_home: string] {
  let fastfetch_cache_observed = (community-cache-observed $cache_states "fastfetch")
  let fastfetch_root = ($config_home | path join "fastfetch")
  let fastfetch_config = ($fastfetch_root | path join "config.jsonc")
  let fastfetch_theme = ($fastfetch_root | path join "themes" "noctalia.jsonc")
  let parsed_fastfetch_config = (strict-json-object-inspection $fastfetch_config)
  let parsed_fastfetch_theme = (strict-json-object-inspection $fastfetch_theme)
  let fastfetch_theme_structure_ok = (
    $parsed_fastfetch_theme.ok
    and (fastfetch-theme-record-valid $parsed_fastfetch_theme.value)
  )
  let fastfetch_theme_applied_ok = (
    $parsed_fastfetch_config.ok
    and $fastfetch_theme_structure_ok
    and (fastfetch-theme-applied $parsed_fastfetch_config.value $parsed_fastfetch_theme.value)
  )
  let fastfetch_selector_check = if not ($fastfetch_config | path exists) {
    if $fastfetch_cache_observed {
      observation "Fastfetch theme root" "FAIL" "cache artifacts exist but Fastfetch's strict JSON root is absent"
    } else {
      observation "Fastfetch theme root" "UNPROVEN" "Fastfetch's strict JSON root has not been initialized"
    }
  } else if not (command-exists "jq") {
    observation "Fastfetch theme root" "FAIL" "jq is absent; the strict-JSON hook prerequisite cannot be verified"
  } else if not $parsed_fastfetch_config.ok {
    observation "Fastfetch theme root" "FAIL" "Fastfetch's root is not a strict JSON object"
  } else if not ($fastfetch_theme | path exists) {
    if $fastfetch_cache_observed {
      observation "Fastfetch theme root" "FAIL" "the rendered theme needed to verify Fastfetch's root is absent"
    } else {
      observation "Fastfetch theme root" "UNPROVEN" "the community cache has not initialized Fastfetch's theme"
    }
  } else if not $fastfetch_theme_structure_ok {
    observation "Fastfetch theme root" "FAIL" "the rendered Fastfetch theme is not a complete strict JSON theme object"
  } else if $fastfetch_theme_applied_ok {
    observation "Fastfetch theme root" "PASS" "root logo and display exactly match the rendered theme after the upstream logo nudge"
  } else {
    observation "Fastfetch theme root" "FAIL" "the strict JSON root does not contain the rendered theme structure"
  }
  let fastfetch_projection_check = (rendered-projection-observation
    "Fastfetch theme projection"
    $fastfetch_cache_observed
    [{
      exists: $parsed_fastfetch_theme.exists
      ok: $fastfetch_theme_structure_ok
    }]
  )
  [$fastfetch_selector_check $fastfetch_projection_check]
}

def workstation-lazygit-observations [cache_states: list<record>, config_home: string] {
  let lazygit_cache_observed = (community-cache-observed $cache_states "lazygit")
  let lazygit_root = ($config_home | path join "lazygit")
  let lazygit_config = ($lazygit_root | path join "config.yml")
  let lazygit_theme = ($lazygit_root | path join "themes" "noctalia.yml")
  let lazygit_theme_leaf = (inspect-rendered-file $lazygit_theme { |text| lazygit-theme-yaml-valid $text })
  let lazygit_selector_check = if not ($lazygit_config | path exists) {
    if $lazygit_cache_observed {
      observation "Lazygit theme root" "FAIL" "cache artifacts exist but Lazygit's configuration is absent"
    } else {
      observation "Lazygit theme root" "UNPROVEN" "the community cache has not initialized Lazygit's theme block"
    }
  } else {
    let parsed_config = try {
      { ok: true, value: (open --raw $lazygit_config | from yaml) }
    } catch {
      { ok: false, value: {} }
    }
    let parsed_theme = if $lazygit_theme_leaf.readable {
      try {
        { ok: true, value: ($lazygit_theme_leaf.text | from yaml) }
      } catch {
        { ok: false, value: {} }
      }
    } else {
      { ok: false, value: {} }
    }
    let config_theme = try { $parsed_config.value.gui.theme } catch { {} }
    let rendered_theme = try { $parsed_theme.value.gui.theme } catch { {} }
    let theme_matches = (
      $parsed_config.ok
      and $parsed_theme.ok
      and (($rendered_theme | describe) | str starts-with "record")
      and (not ($rendered_theme | columns | is-empty))
      and ($config_theme == $rendered_theme)
    )
    if not $parsed_config.ok {
      observation "Lazygit theme root" "FAIL" "Lazygit's configuration is invalid YAML"
    } else if not $lazygit_theme_leaf.exists {
      if $lazygit_cache_observed {
        observation "Lazygit theme root" "FAIL" "the rendered theme needed to verify Lazygit's root is absent"
      } else {
        observation "Lazygit theme root" "UNPROVEN" "the community cache has not initialized Lazygit's rendered theme"
      }
    } else if not $parsed_theme.ok {
      observation "Lazygit theme root" "FAIL" "the rendered Lazygit theme is invalid YAML"
    } else if $theme_matches {
      observation "Lazygit theme root" "PASS" "the effective gui.theme exactly matches the rendered theme block"
    } else if $lazygit_cache_observed {
      observation "Lazygit theme root" "FAIL" "the effective gui.theme differs from the rendered theme block"
    } else {
      observation "Lazygit theme root" "UNPROVEN" "the community cache has not initialized Lazygit's theme block"
    }
  }
  let lazygit_projection_check = (rendered-projection-observation
    "Lazygit theme projection"
    $lazygit_cache_observed
    [$lazygit_theme_leaf]
  )
  [$lazygit_selector_check $lazygit_projection_check]
}

def workstation-yazi-observations [cache_states: list<record>, config_home: string] {
  let yazi_root = ($config_home | path join "yazi")
  let yazi_settings = ($yazi_root | path join "theme.toml")
  let yazi_selector_check = if not ($yazi_root | path exists) {
    observation "Yazi flavor selector" "UNPROVEN" "Yazi has not initialized its configuration"
  } else if not ($yazi_settings | path exists) {
    observation "Yazi flavor selector" "FAIL" "the Yazi theme document is absent"
  } else {
    let parsed = try { { ok: true, value: (open $yazi_settings) } } catch { { ok: false, value: {} } }
    let selector_ok = try {
      ($parsed.value.flavor.dark == "noctalia")
      and ($parsed.value.flavor.light == "noctalia")
    } catch {
      false
    }
    if not $parsed.ok {
      observation "Yazi flavor selector" "FAIL" "the Yazi theme document is invalid"
    } else if $selector_ok {
      observation "Yazi flavor selector" "PASS" "the noctalia flavor is selected for both modes"
    } else {
      observation "Yazi flavor selector" "FAIL" "dark or light flavor selection differs from policy"
    }
  }
  let yazi_flavor_root = ($yazi_root | path join "flavors" "noctalia.yazi")
  let yazi_projection_check = (rendered-projection-observation
    "Yazi flavor projection"
    (community-cache-observed $cache_states "yazi")
    [
      (inspect-rendered-file ($yazi_flavor_root | path join "flavor.toml") { |text| yazi-flavor-toml-valid $text })
      (inspect-rendered-file ($yazi_flavor_root | path join "tmtheme.xml") { |text| tmtheme-valid $text })
    ]
  )
  [$yazi_selector_check $yazi_projection_check]
}

def workstation-zen-observations [cache_states: list<record>, config_home: string, cache_home: string] {
  let zen_cache_observed = (community-cache-observed $cache_states "zen-browser")
  let zen_projection_root = ($cache_home | path join "noctalia" "zen-browser")
  let zen_chrome_leaf = ($zen_projection_root | path join "zen-userChrome.css")
  let zen_content_leaf = ($zen_projection_root | path join "zen-userContent.css")
  let zen_projection_check = (rendered-projection-observation
    "Zen Browser theme projection"
    $zen_cache_observed
    [
      (inspect-rendered-file $zen_chrome_leaf { |text| zen-chrome-css-valid $text })
      (inspect-rendered-file $zen_content_leaf { |text| zen-content-css-valid $text })
    ]
  )
  let zen_profile_roots = (
    [
      ($config_home | path join "zen")
      ($env.HOME | path join ".zen")
    ]
    | where { |path| ($path | path exists) and (($path | path type) == "dir") }
  )
  let zen_profile_scan = if ($zen_profile_roots | is-empty) {
    { exit_code: 0, stdout: "", stderr: "" }
  } else if (command-exists "find") {
    ^find ...$zen_profile_roots -mindepth 2 -maxdepth 2 -type f -name "prefs.js" -print | complete
  } else {
    { exit_code: 127, stdout: "", stderr: "find is unavailable" }
  }
  let zen_profile_prefs = (
    $zen_profile_scan.stdout
    | lines
    | where { |path| $path | is-not-empty }
    | uniq
  )
  let zen_consumer_check = if ($zen_profile_prefs | is-empty) {
    observation "Zen Browser theme consumer" "UNPROVEN" (
      if $zen_profile_scan.exit_code == 0 {
        "no Zen Browser profile has initialized prefs.js"
      } else {
        "Zen Browser profiles are unobservable"
      }
    )
  } else {
    let expected_chrome_import = $"@import \"($zen_chrome_leaf)\";"
    let expected_content_import = $"@import \"($zen_content_leaf)\";"
    let expected_prefs = [
      "devtools.chrome.enabled"
      "toolkit.legacyUserProfileCustomizations.stylesheets"
    ]
    let profile_states = ($zen_profile_prefs | each { |prefs|
      let profile_root = ($prefs | path dirname)
      let user_chrome = ($profile_root | path join "chrome" "userChrome.css")
      let user_content = ($profile_root | path join "chrome" "userContent.css")
      let user_js = ($profile_root | path join "user.js")
      let chrome_text = try { { ok: true, value: (open --raw $user_chrome) } } catch { { ok: false, value: "" } }
      let content_text = try { { ok: true, value: (open --raw $user_content) } } catch { { ok: false, value: "" } }
      let user_text = try { { ok: true, value: (open --raw $user_js) } } catch { { ok: false, value: "" } }
      let chrome_ok = $chrome_text.ok and ((exact-trimmed-line-count $chrome_text.value $expected_chrome_import) == 1)
      let content_ok = $content_text.ok and ((exact-trimmed-line-count $content_text.value $expected_content_import) == 1)
      let prefs_ok = $user_text.ok and ($expected_prefs | all { |key|
        zen-user-pref-valid $user_text.value $key
      })
      { ok: ($chrome_ok and $content_ok and $prefs_ok) }
    })
    let broken_profiles = ($profile_states | where ok == false | length)
    if $broken_profiles == 0 {
      observation "Zen Browser theme consumer" "PASS" $"all ($profile_states | length) discovered profiles import both leaves and enable both stylesheet preferences"
    } else if $zen_cache_observed {
      observation "Zen Browser theme consumer" "FAIL" $"($broken_profiles) discovered profiles have incomplete imports or stylesheet preferences"
    } else {
      observation "Zen Browser theme consumer" "UNPROVEN" "the community cache has not initialized discovered Zen Browser profiles"
    }
  }
  [$zen_projection_check $zen_consumer_check]
}

def workstation-obsidian-observations [cache_states: list<record>] {
  # The community Obsidian resolver creates snippet directories while
  # discovering outputs. Mirror only its read side here so doctor never
  # initializes a vault merely by observing it.
  let obsidian_vault_scan = if (command-exists "find") {
    ^find $env.HOME -maxdepth 4 -name ".obsidian" -type d -print | complete
  } else {
    { exit_code: 127, stdout: "", stderr: "find is unavailable" }
  }
  let obsidian_vaults = (
    $obsidian_vault_scan.stdout
    | lines
    | where { |path| $path | is-not-empty }
    | uniq
  )
  let obsidian_cache_observed = (community-cache-observed $cache_states "obsidian")
  let obsidian_projection_check = if ($obsidian_vaults | is-empty) {
    observation "Obsidian theme projection" "UNPROVEN" (
      if $obsidian_vault_scan.exit_code == 0 {
        "no Obsidian vault has initialized a configuration"
      } else {
        "Obsidian vault configuration is unobservable"
      }
    )
  } else {
    let snippets = ($obsidian_vaults | each { |vault|
      $vault | path join "snippets" "noctalia.css"
    })
    (rendered-projection-observation
      "Obsidian theme projection"
      $obsidian_cache_observed
      ($snippets | each { |snippet|
        inspect-rendered-file $snippet { |text| obsidian-css-valid $text }
      })
    )
  }
  let obsidian_selector_check = if ($obsidian_vaults | is-empty) {
    observation "Obsidian theme selector" "UNPROVEN" (
      if $obsidian_vault_scan.exit_code == 0 {
        "no Obsidian vault has initialized a configuration"
      } else {
        "Obsidian vault configuration is unobservable"
      }
    )
  } else {
    let appearance_states = ($obsidian_vaults | each { |vault|
      let appearance = ($vault | path join "appearance.json")
      if not ($appearance | path exists) {
        { ok: false }
      } else {
        let parsed = try { { ok: true, value: (open $appearance) } } catch { { ok: false, value: {} } }
        let enabled = try { $parsed.value.enabledCssSnippets } catch { [] }
        let enabled_ok = try { $enabled | any { |snippet| $snippet == "noctalia" } } catch { false }
        { ok: ($parsed.ok and $enabled_ok) }
      }
    })
    let broken_vaults = ($appearance_states | where ok == false | length)
    if $broken_vaults == 0 {
      observation "Obsidian theme selector" "PASS" $"all ($appearance_states | length) discovered vaults enable the noctalia CSS snippet"
    } else if $obsidian_cache_observed {
      observation "Obsidian theme selector" "FAIL" $"($broken_vaults) discovered vaults have a missing, invalid, or disabled CSS snippet selector"
    } else {
      observation "Obsidian theme selector" "UNPROVEN" "the community cache has not initialized discovered vault selectors"
    }
  }
  [$obsidian_projection_check $obsidian_selector_check]
}

def workstation-theme-pipeline-observations [
  config_home: string
  cache_home: string
  state_home: string
  pinned: record
] {
  let community_cache_root = ($state_home | path join "noctalia" "community-templates")
  let community_cache_helper = ($config_home | path join "nixconf" "community-cache-ready.py")
  let helper_is_active = (active-store-projection $community_cache_helper)
  let helper_sha256 = if $helper_is_active {
    try { open --raw $community_cache_helper | hash sha256 } catch { "" }
  } else {
    ""
  }
  let community_cache = if $helper_is_active {
    (community-cache-inspection
      $community_cache_helper
      $community_cache_root
      $noctalia_community_template_ids)
  } else {
    {
      ok: false
      reason: "the active Home Manager generation does not expose a store-backed cache inspector"
      catalog_observed: false
      catalog_valid: false
      states: []
    }
  }
  let community_cache_states = $community_cache.states
  let community_cache_check = (community-cache-observation $community_cache)
  let current_cache_frontier = (community-current-frontier $community_cache_states)

  let receipt_path = ($state_home | path join "noctalia" "theme-apply-receipt.json")
  let receipt_guard = (guarded-runtime-file-state $receipt_path)
  let receipt_raw = if $receipt_guard.state != "file" {
    { ok: false, text: "" }
  } else {
    try { { ok: true, text: (open --raw $receipt_path) } } catch { { ok: false, text: "" } }
  }
  let receipt_document = if not $receipt_raw.ok {
    { ok: false, value: {} }
  } else {
    parse-json-record $receipt_raw.text
  }
  let receipt_sha256 = if $receipt_document.ok {
    $receipt_raw.text | hash sha256
  } else {
    ""
  }
  let receipt_matches_cache = (
    $receipt_document.ok
    and (theme-apply-receipt-valid $receipt_document.value)
    and ($receipt_document.value.inspector_sha256 == $helper_sha256)
    and ($receipt_document.value.frontier == $current_cache_frontier)
  )
  let receipt_check = if $receipt_guard.state == "absent" {
    observation "Noctalia theme apply receipt" "UNPROVEN" "the render worker has not published a terminal receipt"
  } else if $receipt_guard.state == "unsafe" {
    observation "Noctalia theme apply receipt" "FAIL" "the render worker receipt is not a regular non-symlink file"
  } else if not $receipt_document.ok {
    observation "Noctalia theme apply receipt" "FAIL" "the render worker receipt is invalid JSON"
  } else if not (theme-apply-receipt-valid $receipt_document.value) {
    observation "Noctalia theme apply receipt" "FAIL" "the render worker receipt has an invalid schema, mode, palette, inspector, or frontier"
  } else if ($receipt_document.value.inspector_sha256 != $helper_sha256) {
    observation "Noctalia theme apply receipt" "UNPROVEN" "the structurally valid receipt belongs to a different cache-inspector generation"
  } else if ($receipt_document.value.frontier != $current_cache_frontier) {
    observation "Noctalia theme apply receipt" "UNPROVEN" "the structurally valid receipt records a different cache frontier"
  } else {
    observation "Noctalia theme apply receipt" "PASS" "a terminal batch receipt sampled the active inspector and current cache frontier; request-start correlation, hook success, and live refresh remain unproven"
  }

  let graphical_session_result = if (command-exists "systemctl") {
    ^systemctl --user is-active graphical-session.target | complete
  } else {
    { exit_code: 127, stdout: "", stderr: "systemctl is absent from PATH" }
  }
  let graphical_session = if (
    ($graphical_session_result.exit_code == 0)
    and (($graphical_session_result.stdout | str trim) == "active")
  ) {
    "active"
  } else if ($graphical_session_result.stdout | str trim) == "inactive" {
    "inactive"
  } else {
    "unobservable"
  }
  let gtk_theme_result = if ($graphical_session == "active") and (command-exists "gsettings") {
    ^gsettings get org.gnome.desktop.interface gtk-theme | complete
  } else {
    { exit_code: 127, stdout: "", stderr: "an active graphical session and gsettings are required" }
  }
  let color_scheme_result = if ($graphical_session == "active") and (command-exists "gsettings") {
    ^gsettings get org.gnome.desktop.interface color-scheme | complete
  } else {
    { exit_code: 127, stdout: "", stderr: "an active graphical session and gsettings are required" }
  }
  let gtk_appearance_check = (gtk-appearance-observation
    $graphical_session
    $receipt_matches_cache
    (try { $receipt_document.value.mode | into string } catch { "" })
    $gtk_theme_result
    $color_scheme_result)

  let bootstrap_status_path = ($state_home | path join "noctalia" "theme-bootstrap-status.json")
  let bootstrap_status_guard = (guarded-runtime-file-state $bootstrap_status_path)
  let bootstrap_status_document = if $bootstrap_status_guard.state != "file" {
    { ok: false, value: {} }
  } else {
    try { parse-json-record (open --raw $bootstrap_status_path) } catch { { ok: false, value: {} } }
  }
  let bootstrap_status_matches = (
    $bootstrap_status_document.ok
    and (theme-bootstrap-status-valid $bootstrap_status_document.value)
    and $receipt_matches_cache
    and ($bootstrap_status_document.value.inspector_sha256 == $helper_sha256)
    and ($bootstrap_status_document.value.receipt_sha256 == $receipt_sha256)
    and ($bootstrap_status_document.value.frontier == $current_cache_frontier)
  )
  let bootstrap_status_check = if $bootstrap_status_guard.state == "absent" {
    observation "Noctalia theme bootstrap status" "UNPROVEN" "the bootstrap has not published a completed request frontier"
  } else if $bootstrap_status_guard.state == "unsafe" {
    observation "Noctalia theme bootstrap status" "FAIL" "the bootstrap status is not a regular non-symlink file"
  } else if not $bootstrap_status_document.ok or not (theme-bootstrap-status-valid $bootstrap_status_document.value) {
    observation "Noctalia theme bootstrap status" "FAIL" "the bootstrap status has invalid JSON or schema"
  } else if $bootstrap_status_matches {
    observation "Noctalia theme bootstrap status" "PASS" "current frontier matches inspector and receipt (upstream exposes no per-request queue ID)"
  } else {
    observation "Noctalia theme bootstrap status" "UNPROVEN" "the scheduling status belongs to another inspector, receipt, or cache frontier"
  }

  let vesktop_root = ($config_home | path join "vesktop")
  let vesktop_settings = ($vesktop_root | path join "settings" "settings.json")
  let vesktop_selector_check = if not ($vesktop_root | path exists) {
    observation "Vesktop theme selector" "UNPROVEN" "Vesktop has not initialized its configuration"
  } else if not ($vesktop_settings | path exists) {
    observation "Vesktop theme selector" "FAIL" "the Vencord settings document is absent"
  } else {
    let parsed = try { { ok: true, value: (open $vesktop_settings) } } catch { { ok: false, value: {} } }
    let enabled_themes = try {
      $parsed.value.enabledThemes | each { |theme| $theme | into string }
    } catch {
      []
    }
    if not $parsed.ok {
      observation "Vesktop theme selector" "FAIL" "the Vencord settings document is invalid"
    } else if $enabled_themes == ["noctalia.theme.css"] {
      observation "Vesktop theme selector" "PASS" "only the Noctalia color theme is enabled"
    } else {
      observation "Vesktop theme selector" "FAIL" "enabledThemes differs from the single-theme contract"
    }
  }
  let vesktop_theme_leaf = (
    inspect-rendered-file ($vesktop_root | path join "themes" "noctalia.theme.css") { |text| vesktop-css-valid $text }
  )
  let vesktop_projection_check = (rendered-projection-observation
    "Vesktop theme projection"
    (community-cache-observed $community_cache_states "discord")
    [$vesktop_theme_leaf]
  )

  let zed_root = ($config_home | path join "zed")
  let zed_settings = ($zed_root | path join "settings.json")
  let zed_selector_check = if not ($zed_root | path exists) {
    observation "Zed theme selector" "UNPROVEN" "Zed has not initialized its configuration"
  } else if not ($zed_settings | path exists) {
    observation "Zed theme selector" "FAIL" "the Zed settings document is absent"
  } else {
    let parsed = try { { ok: true, value: (open $zed_settings) } } catch { { ok: false, value: {} } }
    let selector_ok = try {
      ($parsed.value.theme.mode == "system")
      and ($parsed.value.theme.dark == "Noctalia Dark")
      and ($parsed.value.theme.light == "Noctalia Light")
    } catch {
      false
    }
    if not $parsed.ok {
      observation "Zed theme selector" "FAIL" "the Zed settings document is invalid"
    } else if $selector_ok {
      observation "Zed theme selector" "PASS" "system mode selects standard Noctalia Dark and Light"
    } else {
      observation "Zed theme selector" "FAIL" "mode, dark, or light theme selection differs from policy"
    }
  }
  let zed_theme_leaf = (
    inspect-rendered-file ($zed_root | path join "themes" "noctalia.json") { |text| zed-theme-json-valid $text }
  )
  let zed_projection_check = (rendered-projection-observation
    "Zed theme projection"
    (community-cache-observed $community_cache_states "zed")
    [$zed_theme_leaf]
  )
  let receipt_projection_check = if not $bootstrap_status_matches {
    observation "Receipt-to-live-leaf palette" "UNPROVEN" "no completed bootstrap status matches the active inspector, receipt, and cache frontier"
  } else if not $vesktop_theme_leaf.exists or not $zed_theme_leaf.exists {
    observation "Receipt-to-live-leaf palette" "UNPROVEN" "Vesktop or Zed has not initialized its rendered leaf"
  } else if not $vesktop_theme_leaf.readable or not $zed_theme_leaf.readable {
    observation "Receipt-to-live-leaf palette" "FAIL" "a rendered live leaf is unreadable or not a regular file"
  } else if (live-theme-projections-match-receipt $receipt_document.value $vesktop_theme_leaf.text $zed_theme_leaf.text) {
    observation "Receipt-to-live-leaf palette" "PASS" "Vesktop and the receipt-selected Zed variant agree with the terminal receipt palette"
  } else {
    observation "Receipt-to-live-leaf palette" "FAIL" "Vesktop or the receipt-selected Zed variant differs from the terminal receipt palette"
  }

  (
    [
      $community_cache_check
      $receipt_check
      $bootstrap_status_check
      $pinned.selector_check
      $gtk_appearance_check
    ]
    ++ $pinned.tail_checks
    ++ (workstation-bat-observations $community_cache_states $config_home)
    ++ (workstation-fastfetch-observations $community_cache_states $config_home)
    ++ (workstation-lazygit-observations $community_cache_states $config_home)
    ++ [
      $vesktop_selector_check
      $vesktop_projection_check
      $zed_selector_check
      $zed_projection_check
      $receipt_projection_check
    ]
    ++ (workstation-yazi-observations $community_cache_states $config_home)
    ++ (workstation-zen-observations $community_cache_states $config_home $cache_home)
    ++ (workstation-obsidian-observations $community_cache_states)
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
  let pinned = (workstation-pinned-theme-observations $config_home $state_home)
  let theme_checks = (workstation-theme-pipeline-observations $config_home $cache_home $state_home $pinned)
  let laptop_power_checks = (workstation-laptop-power-observations $target_host)

  $access_checks ++ $session_checks ++ $theme_checks ++ $laptop_power_checks ++ (workstation-t3-observations)
}
