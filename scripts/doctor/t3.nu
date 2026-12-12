# Shared T3 Code observations used across Orion and graphical workstations.

const t3_required_providers = ["codex" "antigravity" "claudeAgent"]

def loopback-tcp-listener-state [port: int] {
  let socket = (probe-command "ss" ["-H" "--tcp" "--listening" "--numeric" $"sport = :($port)"])
  let listener_lines = (
    $socket.stdout
    | lines
    | where { |line| $line | str trim | is-not-empty }
  )
  let loopback_pattern = ('^\s*LISTEN\s+\d+\s+\d+\s+127\.0\.0\.1:' + ($port | into string) + '\s+')
  let loopback_lines = (
    $listener_lines
    | where { |line| $line =~ $loopback_pattern }
  )
  {
    observable: (not (
      ($socket.exit_code != 0)
      or (($socket.stderr | str trim | is-not-empty) and ($listener_lines | is-empty))
    ))
    detail: (command-detail $socket)
    listener_count: ($listener_lines | length)
    loopback_only: ((($listener_lines | length) == 1) and (($loopback_lines | length) == 1))
  }
}

def t3-running-listener-observation [port: int] {
  let name = "T3 Code loopback listener"
  let listener = (loopback-tcp-listener-state $port)
  if not $listener.observable {
    observation $name "UNPROVEN" $listener.detail
  } else if $listener.loopback_only {
    observation $name "PASS" $"port ($port) listens only on 127.0.0.1"
  } else {
    observation $name "FAIL" $"port ($port) is absent or has a non-loopback/additional listener"
  }
}

def t3-provider-binary-valid [bin: any] {
  if (($bin | describe) != "string") or not ($bin | str starts-with "/nix/store/") or ($bin =~ '[\x00\r\n]') {
    return false
  }
  let resolved = (probe-command "realpath" ["-e" "--" $bin])
  if ($resolved.exit_code != 0) or (($resolved.stdout | describe) != "string") {
    return false
  }
  let path = ($resolved.stdout | str trim --right --char (char newline))
  (
    ($path | str starts-with "/nix/store/")
    and ((probe-command "test" ["-f" $path]).exit_code == 0)
    and ((probe-command "test" ["-x" $path]).exit_code == 0)
  )
}

def t3-providers-observation [settings_path: string] {
  let name = "T3 providers"
  let required_providers = $t3_required_providers
  let inspected = (inspect-guarded-json-record $settings_path)
  let guard_failure = (guarded-record-failure-observation $name $inspected "T3 settings.json" "JSON")
  if $guard_failure != null {
    return $guard_failure
  }
  let instances = ($inspected.value.providerInstances? | default {})
  let invalid = if not (($instances | describe) | str starts-with "record") {
    $required_providers
  } else {
    $required_providers | where { |provider|
      let entry = ($instances | get -o $provider)
      not (
        (($entry | describe) | str starts-with "record")
        and ($entry.driver? == $provider)
        and ($entry.enabled? == true)
        and (($entry.config? | describe) | str starts-with "record")
        and (t3-provider-binary-valid $entry.config.binaryPath?)
      )
    }
  }
  if ($invalid | is-empty) {
    observation $name "PASS" $"($required_providers | str join ', ') enabled with executable Nix store binaries"
  } else {
    observation $name "FAIL" $"invalid or disabled providers: ($invalid | str join ', ')"
  }
}

def t3-connect-status-observation [state_dir: string] {
  let name = "T3 Connect"
  # The CLI initializes its base directory even for a status query.
  if not ($state_dir | path exists) {
    return (observation $name "UNPROVEN" "T3 state directory is absent")
  }
  let result = (probe-command "t3" ["connect" "status" "--base-dir" $state_dir "--json"])
  if $result.exit_code != 0 {
    return (observation $name "UNPROVEN" (command-detail $result))
  }

  let parsed = (parse-json-record $result.stdout)
  let value = $parsed.value
  let valid = (
    $parsed.ok
    and ([$value.desired? $value.authenticated? $value.linked? $value.revoked?] | all { |flag| ($flag | describe) == "bool" })
    and ($value.linkMode? in ["managed" "publish_only"])
    and (($value.relayClient? | describe) | str starts-with "record")
    and ($value.relayClient.status? in ["available" "missing" "unsupported"])
    and ("reachability" in $value)
    and (($value.reachability == null) or (
      (($value.reachability | describe) | str starts-with "record")
      and ($value.reachability.status? in ["reachable" "unreachable"])
    ))
    and (($value.relayUrl? == null) or (($value.relayUrl | describe) == "string"))
  )
  if not $valid {
    return (observation $name "FAIL" "t3 connect status --json returned invalid Connect data")
  }

  let desired = $value.desired
  let authenticated = $value.authenticated
  let linked = $value.linked
  let revoked = $value.revoked
  let relay_url = ($value.relayUrl? | default "")
  let relay_client = $value.relayClient.status
  let link_mode = $value.linkMode
  let reachability = ($value.reachability.status? | default "none")

  if $revoked {
    observation $name "FAIL" "T3 Connect link is revoked"
  } else if (not $desired) and ($authenticated or $linked) {
    observation $name "FAIL" "T3 Connect exposure is disabled"
  } else if (not $authenticated) or (not $linked) {
    let detail = if $desired {
      $"T3 Connect link is incomplete: desired=true, authenticated=($authenticated), linked=($linked)"
    } else {
      $"T3 Connect is not linked: desired=false, authenticated=($authenticated), linked=($linked)"
    }
    observation $name "UNPROVEN" $detail
  } else if $relay_client != "available" {
    observation $name "FAIL" $"T3 Connect relay client is unavailable: status=($relay_client)"
  } else if ($reachability == "reachable") or ($link_mode == "publish_only") {
    let summary = $"mode=($link_mode), reachability=($reachability)"
    let detail = if ($relay_url | is-not-empty) { $"($relay_url), ($summary)" } else { $summary }
    observation $name "PASS" $detail
  } else {
    observation $name "UNPROVEN" $"T3 Connect reachability=($reachability), mode=($link_mode)"
  }
}
