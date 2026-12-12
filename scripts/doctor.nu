#!/usr/bin/env nu

# Read-only post-activation observations for Orion and the graphical hosts. These checks
# cover selected runtime boundaries; they are not proof of end-to-end health.

source ./doctor/common.nu
source ./doctor/t3.nu
source ./doctor/theme-formats.nu
source ./doctor/theme-pipeline.nu
source ./doctor/workstation.nu
source ./doctor/orion.nu

def main [
  --host: string = "auto" # auto, neumann, orion, torvalds, or turing
] {
  if not ($host in (["auto"] ++ $known_hosts)) {
    error make { msg: $"invalid host '($host)'; expected auto, neumann, orion, torvalds, or turing" }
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
        msg: $"cannot infer a supported host from observed hostname '($observed_host)'; use --host neumann, --host orion, --host torvalds, or --host turing"
      }
    }
  } else {
    $host
  }

  let home = $env.HOME
  let user_id = (probe-command "id" ["-u"])
  let env_ctx = {
    home: $home
    uid: (if $user_id.exit_code == 0 { $user_id.stdout | str trim } else { "" })
    repo: ($env.NH_FLAKE? | default "")
    config_home: ($env.XDG_CONFIG_HOME? | default ($home | path join ".config"))
    cache_home: ($env.XDG_CACHE_HOME? | default ($home | path join ".cache"))
    state_home: ($env.XDG_STATE_HOME? | default ($home | path join ".local" "state"))
    ssh_connection: ($env.SSH_CONNECTION? | default "")
    ssh_auth_sock: ($env.SSH_AUTH_SOCK? | default "")
    starship_config: ($env.STARSHIP_CONFIG? | default "")
    bat_theme: ($env.BAT_THEME? | default "")
    bat_config_path: ($env.BAT_CONFIG_PATH? | default "")
  }

  let common = (common-observations $target_host $env_ctx)
  let host_checks = match $target_host {
    "neumann" | "torvalds" | "turing" => (
      workstation-observations $target_host $env_ctx $common.expected_signing_key
    )
    "orion" => (orion-observations $env_ctx $common.expected_signing_key)
    _ => {
      error make { msg: $"unhandled host '($target_host)'" }
    }
  }

  let skipped_host = if $target_host == "orion" { "graphical workstation" } else { "Orion" }
  let checks = $common.checks ++ $host_checks ++ [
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
