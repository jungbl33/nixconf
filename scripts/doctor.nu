#!/usr/bin/env nu

# Torvalds post-activation smoke test. It checks the boundaries where Nix
# configuration meets mutable session state without changing repository data.

def check [name: string, ok: bool, detail: string] {
  {
    name: $name
    ok: $ok
    detail: $detail
  }
}

let repo = ($env.NH_FLAKE? | default "")
let agent_socket = ($env.SSH_AUTH_SOCK? | default "")
let config_home = ($env.XDG_CONFIG_HOME? | default ($env.HOME | path join ".config"))
let state_home = ($env.XDG_STATE_HOME? | default ($env.HOME | path join ".local" "state"))

let helix = (^hx --health nix | complete)
let socket = if ($agent_socket | is-empty) {
  { exit_code: 1, stdout: "", stderr: "SSH_AUTH_SOCK is unset" }
} else {
  (^test -S $agent_socket | complete)
}
let agent_keys = (^ssh-add -L | complete)
let expected_signing_key = "AAAAC3NzaC1lZDI1NTE5AAAAIBMcC3Kw9vXOtBbZXf2Xb1M06E58weWBzSupj6gCElA6"

let ssh_config = (^ssh -G orion | complete)
let ssh_lines = ($ssh_config.stdout | lines | each { |line| $line | str downcase })
let ssh_alias_ok = (
  ($ssh_config.exit_code == 0)
  and ($ssh_lines | any { |line| $line == "hostname 91.200.242.43" })
  and ($ssh_lines | any { |line| $line == "user jungblee" })
  and ($ssh_lines | any { |line| $line == "forwardagent yes" })
)

let jj_behavior = if ($repo | is-empty) {
  { exit_code: 1, stdout: "", stderr: "NH_FLAKE is unset" }
} else {
  (^jj -R $repo config get signing.behavior | complete)
}
let jj_push_signing = if ($repo | is-empty) {
  { exit_code: 1, stdout: "", stderr: "NH_FLAKE is unset" }
} else {
  (^jj -R $repo config get git.sign-on-push | complete)
}
let git_metadata = ($repo | path join ".git")
let jj_metadata = ($repo | path join ".jj")
let root_owned = if (($repo | is-empty) or not ($repo | path exists)) {
  { exit_code: 1, stdout: "repository path is missing", stderr: "" }
} else {
  (^find $git_metadata $jj_metadata -user root -print -quit | complete)
}
let ownership_detail = (
  [$root_owned.stdout $root_owned.stderr]
  | each { |part| $part | str trim }
  | where { |part| $part | is-not-empty }
  | str join ", "
)

let noctalia_state = ($state_home | path join "noctalia" "settings.toml")
let runtime_contract_overrides = if ($noctalia_state | path exists) {
  try {
    let state = (open $noctalia_state)
    let theme = ($state.theme? | default {})
    let lockscreen = ($state.lockscreen? | default {})
    let theme_overrides = if (($theme | columns) | any { |name| $name == "templates" }) {
      ["theme.templates"]
    } else {
      []
    }
    let lockscreen_overrides = ["enabled" "lock_before_suspend" "fingerprint"]
      | where { |name| ($lockscreen | columns) | any { |column| $column == $name } }
      | each { |name| $"lockscreen.($name)" }

    $theme_overrides ++ $lockscreen_overrides
  } catch {
    ["invalid Noctalia state"]
  }
} else {
  []
}
let runtime_contracts_clean = ($runtime_contract_overrides | is-empty)
let apply_theme = if $runtime_contracts_clean {
  (^noctalia msg templates-apply | complete)
} else {
  {
    exit_code: 1
    stdout: ""
    stderr: $"mutable contract overrides found in ($noctalia_state): ($runtime_contract_overrides | str join ', ')"
  }
}
let starship_config = ($env.STARSHIP_CONFIG? | default ($state_home | path join "noctalia" "starship.toml"))
let starship_valid = try {
  let parsed = (open $starship_config)
  (($parsed.palette? | default "") == "noctalia")
  and (($parsed.palettes? | default { }) | columns | any { |name| $name == "noctalia" })
} catch {
  false
}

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
let missing_theme_outputs = ($theme_outputs | where { |path| not ($path | path exists) })

let failed_units = (^systemctl --user --failed --no-legend --plain | complete)
let mem_sleep = try {
  open /sys/power/mem_sleep | str trim
} catch {
  ""
}
let power_key = (
  ^busctl get-property
    org.freedesktop.login1
    /org/freedesktop/login1
    org.freedesktop.login1.Manager
    HandlePowerKey
  | complete
)
let noctalia_config = (^noctalia config export full | complete)
let effective_lockscreen = if ($noctalia_config.exit_code == 0) {
  try {
    $noctalia_config.stdout | from toml | get -o lockscreen | default {}
  } catch {
    {}
  }
} else {
  {}
}
let lockscreen_contract_ok = (
  (($effective_lockscreen.enabled? | default false) == true)
  and (($effective_lockscreen.lock_before_suspend? | default false) == true)
  and (($effective_lockscreen.fingerprint? | default false) == true)
)
let delay_inhibitors = (^systemd-inhibit --list --mode=delay | complete)
let delay_inhibitor_text = ($delay_inhibitors.stdout | str downcase)
let noctalia_sleep_inhibitor_ok = (
  ($delay_inhibitors.exit_code == 0)
  and ($delay_inhibitor_text | str contains "noctalia")
  and ($delay_inhibitor_text | str contains "sleep")
  and ($delay_inhibitor_text | str contains "lock before sleep")
)
let fingerprint = (^fprintd-list jungblee | complete)
let fingerprint_detail = (
  [$fingerprint.stdout $fingerprint.stderr]
  | each { |part| $part | str trim }
  | where { |part| $part | is-not-empty }
  | str join ", "
)

let checks = [
  (check "Helix Nix tooling" ($helix.exit_code == 0) ($helix.stderr | str trim))
  (check "1Password agent socket" ($socket.exit_code == 0) $agent_socket)
  (check "JJ signing key in agent" (
    ($agent_keys.exit_code == 0) and ($agent_keys.stdout | str contains $expected_signing_key)
  ) "expected public key must be exposed by the selected agent")
  (check "ssh orion contract" $ssh_alias_ok "jungblee@91.200.242.43 with agent forwarding")
  (check "NH_FLAKE repository" (($repo | is-not-empty) and ($repo | path exists)) $repo)
  (check "repository ownership" (
    ($root_owned.exit_code == 0) and ($root_owned.stdout | str trim | is-empty)
  ) $ownership_detail)
  (check "JJ rewrite signing" (
    ($jj_behavior.exit_code == 0) and (($jj_behavior.stdout | str trim) == "drop")
  ) ($jj_behavior.stdout | str trim))
  (check "JJ publication signing" (
    ($jj_push_signing.exit_code == 0) and (($jj_push_signing.stdout | str trim) == "true")
  ) ($jj_push_signing.stdout | str trim))
  (check "deep suspend" ($mem_sleep | str contains "[deep]") $mem_sleep)
  (check "power-button suspend" (
    ($power_key.exit_code == 0) and ($power_key.stdout | str contains '"suspend"')
  ) ($power_key.stdout | str trim))
  (check "lock-before-suspend policy" $lockscreen_contract_ok (
    $effective_lockscreen | to json
  ))
  (check "Noctalia sleep inhibitor" $noctalia_sleep_inhibitor_ok (
    $delay_inhibitors.stdout | str trim
  ))
  (check "fingerprint enrollment" ($fingerprint.exit_code == 0) $fingerprint_detail)
  (check "Noctalia runtime contracts" $runtime_contracts_clean (
    $runtime_contract_overrides | str join ", "
  ))
  (check "Noctalia template apply" ($apply_theme.exit_code == 0) ($apply_theme.stderr | str trim))
  (check "dynamic theme outputs" ($missing_theme_outputs | is-empty) (
    $missing_theme_outputs | str join ", "
  ))
  (check "atomic Starship projection" $starship_valid $starship_config)
  (check "systemd user services" (
    ($failed_units.exit_code == 0) and ($failed_units.stdout | str trim | is-empty)
  ) ($failed_units.stdout | str trim))
]

$checks
| update ok { |row| if $row.ok { "ok" } else { "FAILED" } }
| table --expand

let failures = ($checks | where { |row| not $row.ok })
if not ($failures | is-empty) {
  exit 1
}
