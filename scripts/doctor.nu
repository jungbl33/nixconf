#!/usr/bin/env nu

# Read-only post-activation observations for Orion and Torvalds. These checks
# cover selected runtime boundaries; they are not proof of end-to-end health.

const known_hosts = ["orion" "torvalds"]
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
    let effective_lockscreen = if $noctalia_config.exit_code == 0 {
      try { $noctalia_config.stdout | from toml | get -o lockscreen | default {} } catch { {} }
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
    } else if $lockscreen_ok {
      observation "Noctalia lock contract" "PASS" "lock, lock-before-suspend, and fingerprint are enabled"
    } else {
      observation "Noctalia lock contract" "FAIL" "effective lock contract differs from policy"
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
      ($config_home | path join "vesktop" "themes" "noctalia.theme.css")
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
      $inhibitor_check
      $fingerprint_check
      $mutable_check
      $marker_check
      $output_check
      $starship_check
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
