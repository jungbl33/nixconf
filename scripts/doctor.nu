#!/usr/bin/env nu

# Read-only post-activation observations for Orion and the graphical hosts. These checks
# cover selected runtime boundaries; they are not proof of end-to-end health.

source ./doctor/common.nu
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

  let repo = ($env.NH_FLAKE? | default "")
  let user_id = (^id -u | complete)
  let uid = if $user_id.exit_code == 0 { $user_id.stdout | str trim } else { "" }
  let config_home = ($env.XDG_CONFIG_HOME? | default ($env.HOME | path join ".config"))
  let cache_home = ($env.XDG_CACHE_HOME? | default ($env.HOME | path join ".cache"))
  let state_home = ($env.XDG_STATE_HOME? | default ($env.HOME | path join ".local" "state"))

  let common = (common-observations $target_host $uid $repo $config_home $cache_home)
  let host_checks = match $target_host {
    "neumann" | "torvalds" | "turing" => (
      workstation-observations $target_host $config_home $cache_home $state_home $common.expected_signing_key
    )
    "orion" => (orion-observations $uid $config_home $common.expected_signing_key)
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
