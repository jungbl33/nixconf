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

def t3-loopback-listener-observation [name: string, port: int, stage: string] {
  if $stage == "not-running" {
    return (observation $name "UNPROVEN" "t3code.service is not running")
  }
  let listener = (loopback-tcp-listener-state $port)
  if not $listener.observable {
    observation $name "UNPROVEN" $listener.detail
  } else if $stage == "waiting-runner" {
    if $listener.listener_count == 0 {
      observation $name "UNPROVEN" $"the runner has not reached Electron and port ($port) is not ready"
    } else {
      observation $name "FAIL" $"port ($port) is occupied while the declared service is still in its startup runner"
    }
  } else if $listener.loopback_only {
    observation $name "PASS" $"port ($port) listens only on 127.0.0.1"
  } else {
    observation $name "FAIL" $"port ($port) is absent or has a non-loopback/additional listener"
  }
}

def t3-providers-observation [name: string, settings_path: string, required_providers: list<string>] {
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
      if ($entry == null) or not (($entry | describe) | str starts-with "record") {
        true
      } else {
        let driver = (try { $entry.driver? | default "" | into string } catch { "" })
        let enabled = (try { ($entry.enabled? | default false) == true } catch { false })
        let bin = (try { $entry.config?.binaryPath? | default "" | into string } catch { "" })
        let exe_ok = if ($bin | str starts-with "/nix/store/") {
          (probe-command "test" ["-x" $bin]).exit_code == 0
        } else {
          false
        }
        not (($driver == $provider) and $enabled and $exe_ok)
      }
    }
  }
  if ($invalid | is-empty) {
    observation $name "PASS" $"($required_providers | str join ', ') enabled with executable Nix store binaries"
  } else {
    observation $name "FAIL" $"invalid or disabled providers: ($invalid | str join ', ')"
  }
}

def t3-connect-status-observation [name: string, state_dir: string] {
  let result = (probe-command "t3" ["connect" "status" "--base-dir" $state_dir "--json"])
  if $result.exit_code != 0 {
    return (observation $name "UNPROVEN" (command-detail $result))
  }

  let parsed = (parse-json-record $result.stdout)
  if not $parsed.ok {
    return (observation $name "FAIL" "t3 connect status --json returned invalid JSON")
  }

  let value = $parsed.value
  let desired = (try { ($value.desired? | default false) == true } catch { false })
  let authenticated = (try { ($value.authenticated? | default false) == true } catch { false })
  let linked = (try { ($value.linked? | default false) == true } catch { false })
  let revoked = (try { ($value.revoked? | default false) == true } catch { false })
  let relay_url = (try { $value.relayUrl? | default "" | into string } catch { "" })
  let relay_client = (try { $value.relayClient?.status? | default "unknown" | into string } catch { "unknown" })
  let link_mode = (try { $value.linkMode? | default "unknown" | into string } catch { "unknown" })
  let reachability = (try { $value.reachability?.status? | default "none" | into string } catch { "none" })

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
  } else if ($reachability == "reachable") or ($link_mode == "publish-only") {
    let summary = $"mode=($link_mode), reachability=($reachability)"
    let detail = if ($relay_url | is-not-empty) { $"($relay_url), ($summary)" } else { $summary }
    observation $name "PASS" $detail
  } else {
    observation $name "UNPROVEN" $"T3 Connect reachability=($reachability), mode=($link_mode)"
  }
}
