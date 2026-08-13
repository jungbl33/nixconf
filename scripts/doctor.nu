#!/usr/bin/env nu

# Read-only post-activation observations for Orion and Torvalds. These checks
# cover selected runtime boundaries; they are not proof of end-to-end health.

const known_hosts = ["orion" "torvalds"]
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

def command-exists [name: string] {
  not (which $name | is-empty)
}

def external-command-exists [name: string] {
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

def config-columns [value: any] {
  try { $value | columns } catch { [] }
}

def helix-health-confirms-tools [health: string] {
  let normalized = ($health | ansi strip | str downcase)
  [
    ($normalized | str contains "nixd:")
    ($normalized | str contains "nixfmt")
    (not ($normalized | str contains "not found"))
  ] | all { |value| $value }
}

def has-enrolled-fingerprint [detail: string] {
  let normalized = ($detail | str downcase)
  $finger_names | any { |finger| $normalized | str contains $finger }
}

def rendered-projection-observation [
  name: string
  cache_initialized: bool
  outputs: list<string>
  markers: list<string> = []
  --json
  --yaml
] {
  let existing = ($outputs | where { |path| $path | path exists })
  let inspected = ($existing | each { |path|
    try {
      let text = (open --raw $path)
      let parsed = if $json {
        try { $text | from json | ignore; true } catch { false }
      } else if $yaml {
        try { $text | from yaml | ignore; true } catch { false }
      } else {
        true
      }
      {
        ok: (
          ($text | str trim | is-not-empty)
          and not ($text | str contains "{{")
          and not ($text | str contains "{%")
          and not ($text | str contains "<*")
          and $parsed
        )
        text: $text
      }
    } catch {
      { ok: false, text: "" }
    }
  })
  let combined = ($inspected | each { |item| $item.text } | str join "\n")
  let markers_ok = ($markers | all { |marker| $combined | str contains $marker })
  let invalid_count = ($inspected | where ok == false | length)

  if (($existing | length) == ($outputs | length)) and ($invalid_count == 0) and $markers_ok {
    observation $name "PASS" $"($outputs | length) rendered outputs are readable and structurally complete"
  } else if ($existing | is-not-empty) {
    observation $name "FAIL" "one or more rendered outputs are absent, unreadable, unresolved, or lack required markers"
  } else if not $cache_initialized {
    observation $name "UNPROVEN" "the selected community template cache is not initialized"
  } else {
    observation $name "FAIL" $"all ($outputs | length) expected rendered outputs are absent"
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

def main [
  --host: string = "auto" # auto, orion, or torvalds
] {
  if not ($host in (["auto"] ++ $known_hosts)) {
    error make { msg: $"invalid host '($host)'; expected auto, orion, or torvalds" }
  }

  let observed_host = (short-hostname)
  let observed_is_known = ($observed_host in $known_hosts)

  if ($host != "auto") and $observed_is_known and ($host != $observed_host) {
    error make {
      msg: $"host mismatch: observed '($observed_host)' but --host requested '($host)'"
    }
  }

  let target_host = if $host == "auto" {
    if $observed_is_known {
      $observed_host
    } else {
      error make {
        msg: $"cannot infer a supported host from observed hostname '($observed_host)'; use --host orion or --host torvalds"
      }
    }
  } else {
    $host
  }

  let repo = ($env.NH_FLAKE? | default "")
  let user_name = ($env.USER? | default "")
  let user_id = (^id -u | complete)
  let uid = if $user_id.exit_code == 0 { $user_id.stdout | str trim } else { "" }
  let config_home = ($env.XDG_CONFIG_HOME? | default ($env.HOME | path join ".config"))
  let cache_home = ($env.XDG_CACHE_HOME? | default ($env.HOME | path join ".cache"))
  let state_home = ($env.XDG_STATE_HOME? | default ($env.HOME | path join ".local" "state"))

  let python_check = if not (command-exists "python3") {
    observation "Python 3 executable" "FAIL" "python3 is absent from PATH"
  } else {
    let result = (^python3 --version | complete)
    if ($result.exit_code == 0) and ((command-detail $result) starts-with "Python 3.") {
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
  } else if not (external-command-exists "find") {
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
    let result = (do { cd /tmp; ^jj ...$jj_extra_configs config get git.sign-on-push | complete })
    if ($result.exit_code == 0) and (($result.stdout | str trim) == "true") {
      observation "JJ publication signing" "PASS" "git.sign-on-push=true"
    } else {
      observation "JJ publication signing" "FAIL" (command-detail $result)
    }
  }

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

  let common_checks = [
    $python_check
    $helix_check
    $repo_check
    $ownership_check
    $jj_signing_key_check
    $jj_behavior_check
    $jj_push_check
    $user_units_check
  ]

  let host_checks = if $target_host == "torvalds" {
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
      and (($effective_lockscreen.fingerprint? | default false) == true)
    )
    let lockscreen_check = if $noctalia_config.exit_code != 0 {
      observation "Noctalia lock contract" "UNPROVEN" (command-detail $noctalia_config)
    } else if not $parsed_noctalia_config.ok {
      observation "Noctalia lock contract" "FAIL" "the effective configuration is invalid TOML"
    } else if $lockscreen_ok {
      observation "Noctalia lock contract" "PASS" "lock, lock-before-suspend, and fingerprint are enabled"
    } else {
      observation "Noctalia lock contract" "FAIL" "effective lock contract differs from policy"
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
      observation "Noctalia community template policy" "UNPROVEN" (command-detail $noctalia_config)
    } else if not $parsed_noctalia_config.ok {
      observation "Noctalia community template policy" "FAIL" "the effective configuration is invalid TOML"
    } else if $community_policy_ok {
      observation "Noctalia community template policy" "PASS" $"all ($expected_community_ids | length) selected template IDs are effective"
    } else {
      observation "Noctalia community template policy" "FAIL" "the effective community template selection differs from policy"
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
    let fingerprint_check = if $fprintd_active.exit_code != 0 {
      observation "Fingerprint enrollment" "UNPROVEN" "fprintd is not already active; enrollment query skipped"
    } else if ($fingerprint.exit_code == 0) and $enrolled_fingerprint {
      observation "Fingerprint enrollment" "PASS" "at least one enrolled fingerprint is observable"
    } else {
      observation "Fingerprint enrollment" "UNPROVEN" "operator enrollment or fprintd observation is unavailable"
    }

    let noctalia_state = ($state_home | path join "noctalia" "settings.toml")
    let mutable_check = if not ($noctalia_state | path exists) {
      observation "Noctalia mutable overrides" "UNPROVEN" "settings.toml is absent"
    } else {
      let parsed = try { { ok: true, value: (open $noctalia_state) } } catch { { ok: false, value: {} } }
      if not $parsed.ok {
        observation "Noctalia mutable overrides" "FAIL" "settings.toml is invalid"
      } else {
        let theme = ($parsed.value.theme? | default {})
        let lockscreen = ($parsed.value.lockscreen? | default {})
        let overrides = (
          (if "templates" in (config-columns $theme) { ["theme.templates"] } else { [] })
          ++ (["enabled" "lock_before_suspend" "fingerprint"] | where { |name| $name in (config-columns $lockscreen) } | each { |name| $"lockscreen.($name)" })
        )
        if ($overrides | is-empty) {
          observation "Noctalia mutable overrides" "PASS" "no forbidden mutable keys found"
        } else {
          observation "Noctalia mutable overrides" "FAIL" ($overrides | str join ", ")
        }
      }
    }

    let marker = ($state_home | path join "noctalia" ".nixconf-runtime-contracts-v2")
    let marker_check = if ($marker | path exists) {
      observation "Noctalia migration marker" "PASS" "runtime-contracts-v2 migration was observed"
    } else {
      observation "Noctalia migration marker" "UNPROVEN" "migration marker is absent"
    }

    let community_cache_root = ($state_home | path join "noctalia" "community-templates")
    let community_manifest_states = ($noctalia_community_template_ids | each { |id|
      let manifest = ($community_cache_root | path join $id "template.toml")
      if not ($manifest | path exists) {
        { id: $id, state: "uninitialized" }
      } else {
        let parsed = try { { ok: true, value: (open $manifest) } } catch { { ok: false, value: {} } }
        let catalog = ($parsed.value.catalog? | default {})
        let templates = ($parsed.value.templates? | default {})
        let structurally_valid = (
          $parsed.ok
          and ($id in (config-columns $catalog))
          and not ((config-columns $templates) | is-empty)
        )
        if $structurally_valid {
          { id: $id, state: "ready" }
        } else {
          { id: $id, state: "broken" }
        }
      }
    })
    let ready_community_ids = ($community_manifest_states | where state == "ready" | get id)
    let initialized_community_ids = ($community_manifest_states | where state != "uninitialized" | get id)
    let uninitialized_manifests = ($community_manifest_states | where state == "uninitialized" | length)
    let broken_manifests = ($community_manifest_states | where state == "broken" | length)
    let community_cache_check = if $broken_manifests > 0 {
      observation "Noctalia community template cache" "FAIL" $"($broken_manifests) selected manifests are invalid"
    } else if $uninitialized_manifests > 0 {
      observation "Noctalia community template cache" "UNPROVEN" $"($uninitialized_manifests) selected manifests are not initialized"
    } else {
      observation "Noctalia community template cache" "PASS" $"all ($ready_community_ids | length) selected manifests are structurally valid"
    }

    let bat_cache_initialized = ("bat" in $initialized_community_ids)
    let bat_root = ($config_home | path join "bat")
    let bat_config = ($bat_root | path join "config")
    let bat_selector_check = if not ($bat_config | path exists) {
      if $bat_cache_initialized {
        observation "Bat theme selector" "FAIL" "the selected cache is ready but Bat's theme selector is absent"
      } else {
        observation "Bat theme selector" "UNPROVEN" "the community cache has not initialized Bat's selector"
      }
    } else {
      let config_text = try { { ok: true, value: (open --raw $bat_config) } } catch { { ok: false, value: "" } }
      let selector_ok = (
        $config_text.ok
        and ($config_text.value | lines | any { |line| $line == "--theme=noctalia" })
      )
      if not $config_text.ok {
        observation "Bat theme selector" "FAIL" "Bat's configuration is unreadable"
      } else if $selector_ok {
        observation "Bat theme selector" "PASS" "the noctalia theme is selected"
      } else if $bat_cache_initialized {
        observation "Bat theme selector" "FAIL" "Bat's exact noctalia theme selector is absent"
      } else {
        observation "Bat theme selector" "UNPROVEN" "the community cache has not initialized Bat's selector"
      }
    }
    let bat_theme = ($bat_root | path join "themes" "noctalia.tmTheme")
    let bat_projection_check = (rendered-projection-observation
      "Bat theme projection"
      $bat_cache_initialized
      [$bat_theme]
      ["<plist" "<string>Noctalia</string>"]
    )

    let fastfetch_cache_initialized = ("fastfetch" in $initialized_community_ids)
    let fastfetch_root = ($config_home | path join "fastfetch")
    let fastfetch_config = ($fastfetch_root | path join "config.jsonc")
    let fastfetch_theme = ($fastfetch_root | path join "themes" "noctalia.jsonc")
    let parsed_fastfetch_config = if ($fastfetch_config | path exists) {
      try {
        { ok: true, value: (open --raw $fastfetch_config | from json) }
      } catch {
        { ok: false, value: {} }
      }
    } else {
      { ok: false, value: {} }
    }
    let parsed_fastfetch_theme = if ($fastfetch_theme | path exists) {
      try {
        { ok: true, value: (open --raw $fastfetch_theme | from json) }
      } catch {
        { ok: false, value: {} }
      }
    } else {
      { ok: false, value: {} }
    }
    let fastfetch_theme_applied = if $parsed_fastfetch_config.ok and $parsed_fastfetch_theme.ok {
      let logo_colors = try { $parsed_fastfetch_config.value.logo.color } catch { {} }
      let logo_slots_ok = ["1" "2"] | all { |slot| $slot in (config-columns $logo_colors) }
      let display_matches = try {
        $parsed_fastfetch_config.value.display == $parsed_fastfetch_theme.value.display
      } catch {
        false
      }
      $logo_slots_ok and $display_matches
    } else {
      false
    }
    let fastfetch_selector_check = if not ($fastfetch_config | path exists) {
      if $fastfetch_cache_initialized {
        observation "Fastfetch theme root" "FAIL" "the selected cache is ready but Fastfetch's strict JSON root is absent"
      } else {
        observation "Fastfetch theme root" "UNPROVEN" "Fastfetch's strict JSON root has not been initialized"
      }
    } else if not $parsed_fastfetch_config.ok {
      observation "Fastfetch theme root" "FAIL" "Fastfetch's root is not strict JSON"
    } else if not ($fastfetch_theme | path exists) {
      if $fastfetch_cache_initialized {
        observation "Fastfetch theme root" "FAIL" "the rendered theme needed to verify Fastfetch's root is absent"
      } else {
        observation "Fastfetch theme root" "UNPROVEN" "the community cache has not initialized Fastfetch's theme"
      }
    } else if not $parsed_fastfetch_theme.ok {
      observation "Fastfetch theme root" "FAIL" "the rendered Fastfetch theme is not strict JSON"
    } else if $fastfetch_theme_applied {
      observation "Fastfetch theme root" "PASS" "the strict JSON root contains the rendered display theme and logo color slots"
    } else {
      observation "Fastfetch theme root" "FAIL" "the strict JSON root does not contain the rendered theme structure"
    }
    let fastfetch_projection_check = (rendered-projection-observation
      "Fastfetch theme projection"
      $fastfetch_cache_initialized
      [$fastfetch_theme]
      ["\"logo\"" "\"display\""]
      --json
    )

    let lazygit_cache_initialized = ("lazygit" in $initialized_community_ids)
    let lazygit_root = ($config_home | path join "lazygit")
    let lazygit_config = ($lazygit_root | path join "config.yml")
    let lazygit_theme = ($lazygit_root | path join "themes" "noctalia.yml")
    let lazygit_selector_check = if not ($lazygit_config | path exists) {
      if $lazygit_cache_initialized {
        observation "Lazygit theme root" "FAIL" "the selected cache is ready but Lazygit's configuration is absent"
      } else {
        observation "Lazygit theme root" "UNPROVEN" "the community cache has not initialized Lazygit's theme block"
      }
    } else {
      let parsed_config = try {
        { ok: true, value: (open --raw $lazygit_config | from yaml) }
      } catch {
        { ok: false, value: {} }
      }
      let parsed_theme = if ($lazygit_theme | path exists) {
        try {
          { ok: true, value: (open --raw $lazygit_theme | from yaml) }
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
        and not ((config-columns $rendered_theme) | is-empty)
        and ($config_theme == $rendered_theme)
      )
      if not $parsed_config.ok {
        observation "Lazygit theme root" "FAIL" "Lazygit's configuration is invalid YAML"
      } else if not ($lazygit_theme | path exists) {
        if $lazygit_cache_initialized {
          observation "Lazygit theme root" "FAIL" "the rendered theme needed to verify Lazygit's root is absent"
        } else {
          observation "Lazygit theme root" "UNPROVEN" "the community cache has not initialized Lazygit's rendered theme"
        }
      } else if not $parsed_theme.ok {
        observation "Lazygit theme root" "FAIL" "the rendered Lazygit theme is invalid YAML"
      } else if $theme_matches {
        observation "Lazygit theme root" "PASS" "the effective gui.theme exactly matches the rendered theme block"
      } else if $lazygit_cache_initialized {
        observation "Lazygit theme root" "FAIL" "the effective gui.theme differs from the rendered theme block"
      } else {
        observation "Lazygit theme root" "UNPROVEN" "the community cache has not initialized Lazygit's theme block"
      }
    }
    let lazygit_projection_check = (rendered-projection-observation
      "Lazygit theme projection"
      $lazygit_cache_initialized
      [$lazygit_theme]
      ["gui:" "  theme:"]
      --yaml
    )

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
    let vesktop_theme = ($vesktop_root | path join "themes" "noctalia.theme.css")
    let vesktop_projection_check = (rendered-projection-observation
      "Vesktop theme projection"
      ("discord" in $initialized_community_ids)
      [$vesktop_theme]
      ["@name Noctalia Midnight"]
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
        observation "Zed theme selector" "PASS" "system mode selects Noctalia Dark and Light"
      } else {
        observation "Zed theme selector" "FAIL" "mode, dark, or light theme selection differs from policy"
      }
    }
    let zed_theme = ($zed_root | path join "themes" "noctalia.json")
    let zed_projection_check = (rendered-projection-observation
      "Zed theme projection"
      ("zed" in $initialized_community_ids)
      [$zed_theme]
      ["Noctalia Dark" "Noctalia Light"]
      --json
    )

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
      ("yazi" in $initialized_community_ids)
      [
        ($yazi_flavor_root | path join "flavor.toml")
        ($yazi_flavor_root | path join "tmtheme.xml")
      ]
    )

    let zen_cache_initialized = ("zen-browser" in $initialized_community_ids)
    let zen_projection_root = ($cache_home | path join "noctalia" "zen-browser")
    let zen_chrome_leaf = ($zen_projection_root | path join "zen-userChrome.css")
    let zen_content_leaf = ($zen_projection_root | path join "zen-userContent.css")
    let zen_projection_check = (rendered-projection-observation
      "Zen Browser theme projection"
      $zen_cache_initialized
      [$zen_chrome_leaf $zen_content_leaf]
    )
    let zen_profile_scan = if (external-command-exists "find") {
      ^find ($config_home | path join "zen") ($env.HOME | path join ".zen") -mindepth 2 -maxdepth 2 -type f -name "prefs.js" -print | complete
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
        'user_pref("devtools.chrome.enabled", true);'
        'user_pref("toolkit.legacyUserProfileCustomizations.stylesheets", true);'
      ]
      let profile_states = ($zen_profile_prefs | each { |prefs|
        let profile_root = ($prefs | path dirname)
        let user_chrome = ($profile_root | path join "chrome" "userChrome.css")
        let user_content = ($profile_root | path join "chrome" "userContent.css")
        let user_js = ($profile_root | path join "user.js")
        let chrome_text = try { { ok: true, value: (open --raw $user_chrome) } } catch { { ok: false, value: "" } }
        let content_text = try { { ok: true, value: (open --raw $user_content) } } catch { { ok: false, value: "" } }
        let user_text = try { { ok: true, value: (open --raw $user_js) } } catch { { ok: false, value: "" } }
        let chrome_ok = $chrome_text.ok and ($chrome_text.value | lines | any { |line| $line == $expected_chrome_import })
        let content_ok = $content_text.ok and ($content_text.value | lines | any { |line| $line == $expected_content_import })
        let prefs_ok = $user_text.ok and ($expected_prefs | all { |pref| $user_text.value | lines | any { |line| $line == $pref } })
        { ok: ($chrome_ok and $content_ok and $prefs_ok) }
      })
      let broken_profiles = ($profile_states | where ok == false | length)
      if $broken_profiles == 0 {
        observation "Zen Browser theme consumer" "PASS" $"all ($profile_states | length) discovered profiles import both leaves and enable both stylesheet preferences"
      } else if $zen_cache_initialized {
        observation "Zen Browser theme consumer" "FAIL" $"($broken_profiles) discovered profiles have incomplete imports or stylesheet preferences"
      } else {
        observation "Zen Browser theme consumer" "UNPROVEN" "the community cache has not initialized discovered Zen Browser profiles"
      }
    }

    # The community Obsidian resolver creates snippet directories while
    # discovering outputs. Mirror only its read side here so doctor never
    # initializes a vault merely by observing it.
    let obsidian_vault_scan = if (external-command-exists "find") {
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
    let obsidian_cache_initialized = ("obsidian" in $initialized_community_ids)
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
        $obsidian_cache_initialized
        $snippets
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
      } else if $obsidian_cache_initialized {
        observation "Obsidian theme selector" "FAIL" $"($broken_vaults) discovered vaults have a missing, invalid, or disabled CSS snippet selector"
      } else {
        observation "Obsidian theme selector" "UNPROVEN" "the community cache has not initialized discovered vault selectors"
      }
    }

    let starship_config = ($env.STARSHIP_CONFIG? | default ($state_home | path join "noctalia" "starship.toml"))
    let theme_outputs = [
      ($config_home | path join "btop" "themes" "noctalia.theme")
      ($config_home | path join "ghostty" "themes" "noctalia")
      ($config_home | path join "gtk-3.0" "noctalia.css")
      ($config_home | path join "gtk-4.0" "noctalia.css")
      ($config_home | path join "helix" "themes" "noctalia.toml")
      ($config_home | path join "niri" "noctalia.kdl")
      ($config_home | path join "qt5ct" "colors" "noctalia.conf")
      ($config_home | path join "qt6ct" "colors" "noctalia.conf")
      $starship_config
    ]
    let missing_outputs = ($theme_outputs | where { |path| not ($path | path exists) })
    let output_check = if ($missing_outputs | is-empty) {
      observation "Dynamic theme outputs" "PASS" "all declared projection files exist"
    } else {
      observation "Dynamic theme outputs" "FAIL" $"($missing_outputs | length) declared projection files are absent"
    }

    let starship = try { { ok: true, value: (open $starship_config) } } catch { { ok: false, value: {} } }
    let starship_ok = (
      $starship.ok
      and (($starship.value.palette? | default "") == "noctalia")
      and ("noctalia" in (config-columns ($starship.value.palettes? | default {})))
    )
    let starship_check = if $starship_ok {
      observation "Starship projection structure" "PASS" "Noctalia palette document is structurally present"
    } else if not ($starship_config | path exists) {
      observation "Starship projection structure" "FAIL" "Starship projection is absent"
    } else {
      observation "Starship projection structure" "FAIL" "Starship projection is invalid or incomplete"
    }

    [
      $socket_check
      $key_check
      $ssh_check
      $sleep_check
      $power_check
      $lockscreen_check
      $community_policy_check
      $inhibitor_check
      $fingerprint_check
      $mutable_check
      $marker_check
      $community_cache_check
      $output_check
      $starship_check
      $bat_selector_check
      $bat_projection_check
      $fastfetch_selector_check
      $fastfetch_projection_check
      $lazygit_selector_check
      $lazygit_projection_check
      $vesktop_selector_check
      $vesktop_projection_check
      $zed_selector_check
      $zed_projection_check
      $yazi_selector_check
      $yazi_projection_check
      $zen_projection_check
      $zen_consumer_check
      $obsidian_projection_check
      $obsidian_selector_check
    ]
  } else {
    let ssh_context = (($env.SSH_CONNECTION? | default "") | is-not-empty)
    let agent_socket = ($env.SSH_AUTH_SOCK? | default "")
    let forwarded_agent_check = if not $ssh_context {
      observation "Forwarded SSH agent" "UNPROVEN" "not running inside an SSH connection"
    } else if ($agent_socket | is-empty) or not (is-socket $agent_socket) {
      observation "Forwarded SSH agent" "FAIL" "SSH connection has no live agent socket"
    } else {
      let keys = if (command-exists "ssh-add") {
        ^ssh-add -L | complete
      } else {
        { exit_code: 127, stdout: "", stderr: "ssh-add is absent from PATH" }
      }
      if ($expected_signing_key | is-empty) {
        observation "Forwarded SSH agent" "UNPROVEN" "effective JJ signing key is unavailable"
      } else if ($keys.exit_code == 0) and ($keys.stdout | str contains $expected_signing_key) {
        observation "Forwarded SSH agent" "PASS" "expected public key is exposed in SSH context"
      } else if $keys.exit_code == 0 {
        observation "Forwarded SSH agent" "FAIL" "forwarded agent lacks the expected public key"
      } else {
        observation "Forwarded SSH agent" "UNPROVEN" (command-detail $keys)
      }
    }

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
    let configured_vault_paths = if $local_vaults_parse.ok {
      $local_vaults_parse.vaults
      | each { |vault|
          if "path" in (config-columns $vault) {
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
    let complete_vault_inventory = (($configured_vault_paths | length) == $vault_count)
    let vaults_check = if not $ob_available {
      observation "Obsidian local vaults" "UNPROVEN" "ob is unavailable"
    } else if not $local_vaults_parse.ok {
      observation "Obsidian local vaults" "UNPROVEN" "local vault JSON is unavailable or invalid"
    } else if $vault_count == 0 {
      observation "Obsidian local vaults" "UNPROVEN" "no local vault is configured"
    } else {
      observation "Obsidian local vaults" "PASS" $"($vault_count) configured vaults observed; identifiers and paths suppressed"
    }

    let vault_status_results = if $local_vaults_parse.ok {
      $local_vaults_parse.vaults | each { |vault|
        let columns = (config-columns $vault)
        if not ("path" in $columns) {
          { ok: false, reason: "local vault entry lacks a path" }
        } else {
          let result = (^ob sync-status --path $vault.path --json | complete)
          if $result.exit_code != 0 {
            { ok: false, reason: "status command failed" }
          } else {
            let parsed = try { { ok: true, value: ($result.stdout | from json) } } catch { { ok: false, value: {} } }
            let status_columns = (config-columns $parsed.value)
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
      observation "Obsidian vault status" "PASS" $"configuration status observed for ($vault_count) vaults; not an end-to-end sync-health claim"
    }

    let tmux_available = (command-exists "tmux")
    let socket_parent = if ($uid | is-empty) { "" } else { $"/tmp/tmux-($uid)" }
    let expected_tmux_socket = if ($socket_parent | is-empty) { "" } else { $socket_parent | path join "default" }
    let socket_parent_exists = (($socket_parent | is-not-empty) and ($socket_parent | path exists))
    let expected_socket_live = ($socket_parent_exists and (is-socket $expected_tmux_socket))
    # A default tmux client creates its socket parent even for a failed query.
    # Probe only the already-existing Orion socket by its explicit path.
    let main_panes = if $tmux_available and $expected_socket_live {
      ^tmux -S $expected_tmux_socket list-panes -t main -F "#{pane_pid}" | complete
    } else {
      { exit_code: 127, stdout: "", stderr: "expected tmux socket is unavailable" }
    }
    let main_exists = ($main_panes.exit_code == 0)
    let main_error = (command-detail $main_panes | str downcase)
    let main_known_absent = not $main_exists and (
      ($tmux_available and ($uid | is-not-empty) and not $expected_socket_live)
      or (
        ($main_error | str contains "can't find session")
        or ($main_error | str contains "no server running")
        or ($main_error | str contains "no such file or directory")
      )
    )
    let tmux_check = if not $tmux_available {
      observation "Tmux main session" "UNPROVEN" "tmux is absent from PATH"
    } else if $main_exists {
      observation "Tmux main session" "PASS" "main session is observable"
    } else if $main_known_absent and ($vault_count > 0) {
      observation "Tmux main session" "FAIL" "configured vault exists but main session is absent"
    } else if $main_known_absent {
      observation "Tmux main session" "UNPROVEN" "main session has not been initialized"
    } else {
      observation "Tmux main session" "UNPROVEN" "main session state is unobservable"
    }

    let main_socket = if $main_exists {
      ^tmux -S $expected_tmux_socket display-message -p -t main "#{socket_path}" | complete
    } else {
      { exit_code: 1, stdout: "", stderr: "main session is unavailable" }
    }
    let main_socket_path = ($main_socket.stdout | str trim)
    let socket_path_check = if not $main_exists {
      observation "Tmux main socket path" "UNPROVEN" "main session is unavailable"
    } else if $main_socket.exit_code != 0 {
      observation "Tmux main socket path" "FAIL" "tmux could not report the main session socket"
    } else {
      let expected_path = ($main_socket_path == $expected_tmux_socket)
      let live_socket = (is-socket $main_socket_path)
      if $expected_path and $live_socket {
        observation "Tmux main socket path" "PASS" "main uses the expected live /tmp/tmux-UID/default socket"
      } else {
        observation "Tmux main socket path" "FAIL" "main does not use the expected /tmp/tmux-UID/default socket"
      }
    }
    let socket_parent_check = if ($uid | is-empty) {
      observation "Tmux socket parent" "UNPROVEN" "numeric user ID is unavailable"
    } else if not ($socket_parent | path exists) {
      if $vault_count > 0 {
        observation "Tmux socket parent" "FAIL" "configured vault exists but socket parent is absent"
      } else {
        observation "Tmux socket parent" "UNPROVEN" "socket parent has not been initialized"
      }
    } else {
      let stat_result = (^stat -c "%U:%u:%a:%F" $socket_parent | complete)
      let fields = ($stat_result.stdout | str trim | split row ":")
      let owner_ok = (($fields | length) >= 4) and (($fields | get 1) == $uid) and (($fields | get 2) == "700") and (($fields | get 3) == "directory")
      if ($stat_result.exit_code == 0) and $owner_ok {
        observation "Tmux socket parent" "PASS" $"owned by ($user_name), mode 0700"
      } else {
        observation "Tmux socket parent" "FAIL" "socket parent owner, type, or mode differs from the contract"
      }
    }

    let pane_pids = if $main_exists {
      $main_panes.stdout | lines | each { |line| try { $line | into int } catch { -1 } } | where { |pid| $pid >= 0 }
    } else {
      []
    }
    let process_table = if (external-command-exists "ps") {
      ^ps -u $uid -o pid=,ppid=,args= | complete
    } else {
      { exit_code: 127, stdout: "", stderr: "ps is unavailable" }
    }
    let processes = if $process_table.exit_code == 0 {
      $process_table.stdout | lines | each { |line|
        let parsed = ($line | parse --regex '^\\s*(?<pid>\\d+)\\s+(?<ppid>\\d+)\\s+(?<command>.*)$')
        if ($parsed | is-empty) {
          null
        } else {
          let row = ($parsed | first)
          { pid: ($row.pid | into int), ppid: ($row.ppid | into int), command: $row.command }
        }
      } | compact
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
          let is_sync = (
            ($argv | any { |argument| $argument == "sync" })
            and ($argv | any { |argument| $argument == "--continuous" })
            and ($process.command =~ '(?:^|/)(?:ob|cli\\.js)(?:\\s|$)')
          )
          if $is_sync {
            $process | merge { sync_path: (explicit-sync-path $argv) }
          } else {
            null
          }
        }
      | compact
    )
    let ancestry = if ($process_table.exit_code == 0) {
      $continuous_syncs | each { |process|
        mut parent = $process.ppid
        mut seen = []
        mut reaches_pane = false
        for _ in 1..64 {
          if $parent in $pane_pids {
            $reaches_pane = true
            break
          }
          if ($parent <= 1) or ($parent in $seen) {
            break
          }
          $seen = ($seen | append $parent)
          let parent_rows = ($processes | where pid == $parent)
          if ($parent_rows | is-empty) {
            break
          }
          $parent = ($parent_rows | first | get ppid)
        }
        {
          reaches_pane: $reaches_pane
          sync_path: (try { $process.sync_path | path expand } catch { "" })
        }
      }
    } else {
      []
    }
    let sync_descendants = ($ancestry | where reaches_pane == true)
    let covered_vault_paths = (
      $sync_descendants
      | get sync_path
      | where { |path| $path | is-not-empty }
      | uniq
    )
    let uncovered_vaults = if $complete_vault_inventory {
      $configured_vault_paths | where { |path| $path not-in $covered_vault_paths }
    } else {
      []
    }
    let sync_process_check = if not $ob_available {
      observation "Continuous Obsidian sync" "UNPROVEN" "ob is unavailable"
    } else if not $local_vaults_parse.ok {
      observation "Continuous Obsidian sync" "UNPROVEN" "local vault configuration is unobservable"
    } else if $vault_count == 0 {
      observation "Continuous Obsidian sync" "UNPROVEN" "no configured vault is available for continuous sync"
    } else if not $tmux_available {
      observation "Continuous Obsidian sync" "UNPROVEN" "tmux is unavailable"
    } else if $main_known_absent {
      observation "Continuous Obsidian sync" "FAIL" "configured vault exists but main tmux session is absent"
    } else if not $main_exists {
      observation "Continuous Obsidian sync" "UNPROVEN" "main tmux session state is unobservable"
    } else if $process_table.exit_code != 0 {
      observation "Continuous Obsidian sync" "UNPROVEN" "process ancestry is unobservable"
    } else if not $complete_vault_inventory {
      observation "Continuous Obsidian sync" "UNPROVEN" "configured vault paths are incomplete"
    } else if ($uncovered_vaults | is-empty) {
      observation "Continuous Obsidian sync" "PASS" $"all ($vault_count) configured vaults have an explicit continuous sync descendant; not end-to-end health"
    } else {
      observation "Continuous Obsidian sync" "FAIL" $"($uncovered_vaults | length) configured vaults lack an explicit continuous sync descendant of a main pane"
    }

    [
      $forwarded_agent_check
      $ob_check
      $login_check
      $vaults_check
      $vault_status_check
      $tmux_check
      $socket_path_check
      $socket_parent_check
      $sync_process_check
    ]
  }

  let skipped_host = if $target_host == "torvalds" { "Orion" } else { "Torvalds" }
  let checks = $common_checks ++ $host_checks ++ [
    (observation $"($skipped_host) checks" "SKIP" $"not applicable to ($target_host)")
  ]

  print $"Observed host: ($observed_host); check contract: ($target_host)"
  print "These are read-only boundary observations, not full end-to-end health."
  $checks | table --expand | print

  let result = (result-exit-code $checks)
  if $result != 0 {
    exit $result
  }
}
