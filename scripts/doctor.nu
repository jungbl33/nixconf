#!/usr/bin/env nu

# Read-only post-activation observations for Orion and the graphical hosts. These checks
# cover selected runtime boundaries; they are not proof of end-to-end health.

const known_hosts = ["neumann" "orion" "torvalds" "turing"]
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

def jj-publication-signing-observation [extra_configs: list<string>] {
  # Only a built-in default proves support: older jj accepts unknown user keys.
  # Query outside the repository so this observation cannot snapshot it.
  let support = (do {
    cd /tmp
    ^jj ...$extra_configs config list --include-defaults --include-overridden revsets.git-sign-on-push -T 'if(source == "default", "supported")' | complete
  })
  let capability = ($support.stdout | str trim)
  if ($support.exit_code != 0) or not ($capability in ["" "supported"]) {
    observation "JJ publication signing" "UNPROVEN" (command-detail $support)
  } else {
    let modern = ($capability == "supported")
    let key = if $modern { "revsets.git-sign-on-push" } else { "git.sign-on-push" }
    let expected = if $modern { "~signed() & mine()" } else { "true" }
    let result = (do { cd /tmp; ^jj ...$extra_configs config get $key | complete })
    if ($result.exit_code == 0) and (($result.stdout | str trim) == $expected) {
      observation "JJ publication signing" "PASS" $"($key)=($expected)"
    } else {
      observation "JJ publication signing" "FAIL" (command-detail $result)
    }
  }
}

def parse-json-record [text: string] {
  if ($text | str trim | is-empty) {
    { ok: false, value: {} }
  } else {
    try {
      let value = ($text | from json)
      {
        ok: (($value | describe) | str starts-with "record")
        value: $value
      }
    } catch {
      { ok: false, value: {} }
    }
  }
}

def parse-tailscale-serve-config [text: string] {
  if ($text | str trim) == "null" {
    # Tailscale serializes the absence of any background Serve config as JSON
    # null. Treat that documented empty state as an observable empty record.
    { ok: true, value: {} }
  } else {
    parse-json-record $text
  }
}

def system-service-state [unit: string] {
  if not (command-exists "systemctl") {
    {
      observable: false
      detail: "systemctl is absent from PATH"
      load: ""
      active: ""
      sub: ""
      service_result: ""
    }
  } else {
    let result = (
      ^systemctl show $unit \
        --property=LoadState \
        --property=ActiveState \
        --property=SubState \
        --property=Result \
      | complete
    )
    let properties = ($result.stdout | lines | parse --regex '^(?<key>[^=]+)=(?<value>.*)$')
    let load = try { $properties | where key == "LoadState" | first | get value } catch { "" }
    {
      # A missing retired unit can still report LoadState=not-found alongside
      # a nonzero exit; retain that explicit absence as an observable result.
      observable: (($result.exit_code == 0) or ($load == "not-found"))
      detail: (command-detail $result)
      load: $load
      active: (try { $properties | where key == "ActiveState" | first | get value } catch { "" })
      sub: (try { $properties | where key == "SubState" | first | get value } catch { "" })
      service_result: (try { $properties | where key == "Result" | first | get value } catch { "" })
    }
  }
}

def user-service-state [unit: string] {
  if not (command-exists "systemctl") {
    {
      observable: false
      detail: "systemctl is absent from PATH"
      load: ""
      active: ""
      sub: ""
      service_result: ""
      main_pid: 0
      exec_main_status: 0
    }
  } else {
    let result = (
      ^systemctl --user show $unit \
        --property=LoadState \
        --property=ActiveState \
        --property=SubState \
        --property=MainPID \
        --property=Result \
        --property=ExecMainStatus \
      | complete
    )
    let properties = if $result.exit_code == 0 {
      $result.stdout | lines | parse --regex '^(?<key>[^=]+)=(?<value>.*)$'
    } else {
      []
    }
    let load = try { $properties | where key == "LoadState" | first | get value } catch { "" }
    {
      observable: ($result.exit_code == 0)
      detail: (command-detail $result)
      load: $load
      active: (try { $properties | where key == "ActiveState" | first | get value } catch { "" })
      sub: (try { $properties | where key == "SubState" | first | get value } catch { "" })
      service_result: (try { $properties | where key == "Result" | first | get value } catch { "" })
      main_pid: (try { $properties | where key == "MainPID" | first | get value | into int } catch { 0 })
      exec_main_status: (try { $properties | where key == "ExecMainStatus" | first | get value | into int } catch { 0 })
    }
  }
}

def service-state-observation [name: string, state: record, accepted_substates: list<string>] {
  if not $state.observable {
    observation $name "UNPROVEN" $state.detail
  } else if $state.load != "loaded" {
    observation $name "FAIL" $"($state.load)/($state.active)/($state.sub); the declared unit is not loaded"
  } else if ($state.active == "failed") or ($state.service_result == "failed") {
    observation $name "FAIL" $"($state.active)/($state.sub), Result=($state.service_result)"
  } else if ($state.active == "active") and ($state.sub in $accepted_substates) {
    observation $name "PASS" $"($state.active)/($state.sub)"
  } else {
    observation $name "FAIL" $"($state.active)/($state.sub), Result=($state.service_result)"
  }
}

def tailscale-observations [target_host: string] {
  let daemon_state = (system-service-state "tailscaled.service")
  let daemon_check = (
    service-state-observation "Tailscale daemon" $daemon_state ["running"]
  )
  let status_result = if (external-command-exists "tailscale") {
    ^tailscale status --json | complete
  } else {
    { exit_code: 127, stdout: "", stderr: "tailscale is absent from PATH" }
  }
  let parsed_status = (parse-json-record $status_result.stdout)
  let backend_state = if $parsed_status.ok {
    try { $parsed_status.value.BackendState | into string } catch { "" }
  } else {
    ""
  }
  let status_detail = (command-detail $status_result)
  let backend_check = if not (external-command-exists "tailscale") {
    observation "Tailscale backend" "FAIL" "tailscale is absent from PATH"
  } else if not $parsed_status.ok {
    if $status_result.exit_code == 0 {
      observation "Tailscale backend" "FAIL" "tailscale status returned malformed JSON"
    } else {
      observation "Tailscale backend" "UNPROVEN" $status_detail
    }
  } else if $backend_state == "Running" {
    observation "Tailscale backend" "PASS" "BackendState=Running"
  } else if $backend_state == "NeedsLogin" {
    observation "Tailscale backend" "UNPROVEN" "BackendState=NeedsLogin; external identity-provider enrollment is required"
  } else if $backend_state == "NeedsMachineAuth" {
    observation "Tailscale backend" "UNPROVEN" "BackendState=NeedsMachineAuth; external tailnet administrator approval is required"
  } else if $backend_state in ["NoState" "Starting"] {
    observation "Tailscale backend" "UNPROVEN" $"BackendState=($backend_state); enrollment or control-plane convergence is not established"
  } else {
    observation "Tailscale backend" "FAIL" $"BackendState=($backend_state)"
  }

  let self_hostname = if $parsed_status.ok {
    try { $parsed_status.value.Self.HostName | into string | str downcase | str trim } catch { "" }
  } else {
    ""
  }
  let self_dns_name = if $parsed_status.ok {
    try { $parsed_status.value.Self.DNSName | into string | str downcase | str trim --char '.' } catch { "" }
  } else {
    ""
  }
  let self_check = if not $parsed_status.ok {
    observation "Tailscale self hostname" "UNPROVEN" "tailscale status JSON is unavailable"
  } else if $backend_state != "Running" {
    observation "Tailscale self hostname" "UNPROVEN" $"BackendState=($backend_state); enrolled self identity is not established"
  } else if $self_hostname == $target_host {
    let dns_detail = if ($self_dns_name | is-empty) { "DNSName unavailable" } else { $"DNSName=($self_dns_name)" }
    observation "Tailscale self hostname" "PASS" $"HostName=($self_hostname), ($dns_detail)"
  } else if ($self_hostname | is-empty) {
    observation "Tailscale self hostname" "FAIL" "BackendState=Running but Self.HostName is absent"
  } else {
    observation "Tailscale self hostname" "FAIL" $"expected ($target_host), observed ($self_hostname)"
  }

  {
    checks: [$daemon_check $backend_check $self_check]
    backend_state: $backend_state
    enrolled: ($parsed_status.ok and ($backend_state == "Running"))
  }
}

def t3-port-absent-from-serve [config: any] {
  # Inspect destinations rather than reserving a hostname, path or HTTPS port:
  # other applications may continue to own Serve, including port 443 and Rex.
  try {
    let web = ($config.Web? | default {})
    let tcp = ($config.TCP? | default {})
    let foreground = ($config.Foreground? | default {})
    if not ([$config $web $tcp $foreground] | all { |value|
      ($value | describe) | str starts-with "record"
    }) {
      false
    } else {
      let tcp_ok = ($tcp | transpose port handler | all { |entry|
        let forward = ($entry.handler.TCPForward? | default "")
        (
          (($entry.handler | describe) | str starts-with "record")
          and (($forward | describe) == "string")
          and ($forward !~ '^(?:127\.0\.0\.1|localhost|\[::1\]):39773$')
        )
      })
      let web_ok = ($web | transpose host server | all { |entry|
        let handlers = ($entry.server.Handlers? | default {})
        (
          (($entry.server | describe) | str starts-with "record")
          and (($handlers | describe) | str starts-with "record")
          and ($handlers | transpose path handler | all { |route|
            let proxy = ($route.handler.Proxy? | default "")
            (
              (($route.handler | describe) | str starts-with "record")
              and (($proxy | describe) == "string")
              and ($proxy !~ '^https?://(?:127\.0\.0\.1|localhost|\[::1\]):39773(?:[/?#]|$)')
            )
          })
        )
      })
      $tcp_ok and $web_ok and ($foreground | transpose session config | all { |entry|
        t3-port-absent-from-serve $entry.config
      })
    }
  } catch {
    false
  }
}

def tailscale-funnel-disabled [config: any] {
  let funnel_entries = try { $config.AllowFunnel | transpose host_port enabled } catch { [] }
  let foreground_entries = try { $config.Foreground | transpose session config } catch { [] }
  (
    ($funnel_entries | all { |entry| $entry.enabled != true })
    and ($foreground_entries | all { |entry| tailscale-funnel-disabled $entry.config })
  )
}

def orion-tailscale-exposure-observations [] {
  # Persistent Serve state can outlive NixOS units. Check that loopback T3
  # (port 39773) is never exposed through Serve and Funnel remains disabled.
  let serve_status = if (external-command-exists "tailscale") {
    ^tailscale serve status --json | complete
  } else {
    { exit_code: 127, stdout: "", stderr: "tailscale is unavailable" }
  }
  let parsed_serve = if $serve_status.exit_code == 0 {
    parse-tailscale-serve-config $serve_status.stdout
  } else {
    { ok: false, value: {} }
  }
  let targets_check = if $serve_status.exit_code != 0 {
    observation "T3 Code Serve isolation" "UNPROVEN" "persistent Serve state is unobservable"
  } else if not $parsed_serve.ok {
    observation "T3 Code Serve isolation" "FAIL" "tailscale serve status returned malformed JSON"
  } else if (t3-port-absent-from-serve $parsed_serve.value) {
    observation "T3 Code Serve isolation" "PASS" "no Serve target forwards to loopback port 39773"
  } else {
    observation "T3 Code Serve isolation" "FAIL" "persistent Serve state exposes port 39773 or its shape is unreadable"
  }
  let funnel_check = if not $parsed_serve.ok {
    observation "Tailscale Funnel absence" "UNPROVEN" "the Serve configuration is unavailable"
  } else if (tailscale-funnel-disabled $parsed_serve.value) {
    observation "Tailscale Funnel absence" "PASS" "no enabled AllowFunnel entry is present"
  } else {
    observation "Tailscale Funnel absence" "FAIL" "one or more AllowFunnel entries are enabled"
  }
  [$targets_check $funnel_check]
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

def resolved-template-text [text: string] {
  let unresolved = [
    ($text =~ '\{\{[^{}\n]+\}\}')
    ($text =~ '\{%[^%\n]+%\}')
    ($text =~ '<\*[^*\n]+\*>')
  ] | any { |matched| $matched }
  (
    ($text | str trim | is-not-empty)
    and not $unresolved
  )
}

def contains-all [text: string, markers: list<string>] {
  $markers | all { |marker| $text | str contains $marker }
}

def strip-css-comments [text: string] {
  $text
  | str replace --all --regex '(?s)/\*.*?\*/' ''
  | str replace --regex '(?s)/\*.*$' ''
}

def parse-ini-document [text: string] {
  let parsed = (
    $text
    | lines
    | reduce --fold { section: "", entries: [], ok: true } { |line, state|
        let active = ($line | str trim)
        if (
          ($active | is-empty)
          or ($active | str starts-with "#")
          or ($active | str starts-with ";")
        ) {
          $state
        } else {
          let header = ($active | parse --regex '^\[(?<section>[^]]+)\]$')
          if not ($header | is-empty) {
            {
              section: (($header | first).section | str trim)
              entries: $state.entries
              ok: $state.ok
            }
          } else {
            let assignment = ($active | parse --regex '^(?<key>[^=]+?)\s*=\s*(?<value>.*)$')
            if ($assignment | is-empty) or ($state.section | is-empty) {
              $state | upsert ok false
            } else {
              let pair = ($assignment | first)
              {
                section: $state.section
                entries: ($state.entries | append {
                  section: $state.section
                  key: ($pair.key | str trim)
                  value: ($pair.value | str trim)
                })
                ok: $state.ok
              }
            }
          }
        }
      }
  )
  { ok: $parsed.ok, entries: $parsed.entries }
}

def ini-values [document: record, section: string, key: string] {
  $document.entries
  | where { |entry| $entry.section == $section and $entry.key == $key }
  | get value
}

def active-store-projection [path: string] {
  if not ($path | path exists) or (($path | path type) != "symlink") {
    false
  } else {
    let resolved = try { $path | path expand --strict } catch { "" }
    $resolved | str starts-with "/nix/store/"
  }
}

def guarded-runtime-file-state [path: string] {
  let kind = try { $path | path type } catch { "" }
  if $kind == "symlink" {
    { state: "unsafe", kind: $kind }
  } else if not ($path | path exists) {
    { state: "absent", kind: $kind }
  } else if $kind == "file" {
    { state: "file", kind: $kind }
  } else {
    { state: "unsafe", kind: $kind }
  }
}

def resolved-css-variable-count [text: string, variable: string] {
  let pattern = ('(?m)^\s*' + $variable + ':\s*#[0-9A-Fa-f]{6}(?:[0-9A-Fa-f]{2})?\s*;')
  $text | parse --regex $pattern | length
}

def text-projection-valid [text: string, markers: list<string>] {
  (resolved-template-text $text) and (contains-all $text $markers)
}

def css-projection-valid [
  text: string
  markers: list<string>
  variables: list<string>
  --each-variable-count: int = 1
] {
  let active_css = (strip-css-comments $text)
  (
    (resolved-template-text $text)
    and (contains-all $active_css $markers)
    and ($variables | all { |variable|
      (resolved-css-variable-count $active_css $variable) == $each_variable_count
    })
  )
}

def yazi-flavor-toml-valid [text: string] {
  if not (resolved-template-text $text) {
    false
  } else {
    let parsed = try { { ok: true, value: ($text | from toml) } } catch { { ok: false, value: {} } }
    if not $parsed.ok {
      false
    } else {
      let colors = try {
        [
          $parsed.value.mgr.cwd.fg
          $parsed.value.status.overall.fg
          $parsed.value.mode.normal_main.bg
          $parsed.value.input.border.fg
          $parsed.value.tabs.active.bg
        ]
      } catch {
        []
      }
      (($colors | length) == 5) and ($colors | all { |color|
        (($color | describe) == "string") and ($color =~ '^#[0-9A-Fa-f]{6}(?:[0-9A-Fa-f]{2})?$')
      })
    }
  }
}

def tmtheme-valid [text: string] {
  let doctype = '<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">'
  if not (
    (resolved-template-text $text)
    and ($text | lines | any { |line| ($line | str trim) == $doctype })
  ) {
    false
  } else {
    # Nushell deliberately rejects DTDs by default. Remove only the exact,
    # fixed Apple plist declaration in memory and keep DTD expansion disabled.
    let without_doctype = (
      $text
      | lines
      | where { |line| ($line | str trim) != $doctype }
      | str join "\n"
    )
    try {
      let parsed = ($without_doctype | from xml)
      let active_xml = ($without_doctype | str replace --all --regex '(?s)<!--.*?-->' '')
      let color_values = (
        $active_xml
        | parse --regex '<string>(#[0-9A-Fa-f]{6}(?:[0-9A-Fa-f]{2})?)</string>'
        | length
      )
      let root_ok = ($parsed.tag == "plist")
      let markers_ok = (contains-all $active_xml [
        '<key>name</key>'
        '<string>Noctalia</string>'
        '<key>semanticClass</key>'
        '<string>theme.noctalia</string>'
        '<key>settings</key>'
        '<array>'
      ])
      $root_ok and $markers_ok and ($color_values > 0)
    } catch { false }
  }
}

def lazygit-theme-yaml-valid [text: string] {
  if not (resolved-template-text $text) {
    false
  } else {
    let parsed = try { { ok: true, value: ($text | from yaml) } } catch { { ok: false, value: {} } }
    let colors = try {
      [
        ($parsed.value.gui.theme.activeBorderColor | first)
        ($parsed.value.gui.theme.inactiveBorderColor | first)
        ($parsed.value.gui.theme.searchingActiveBorderColor | first)
        ($parsed.value.gui.theme.defaultFgColor | first)
      ]
    } catch {
      []
    }
    (
      $parsed.ok
      and (($colors | length) == 4)
      and ($colors | all { |color| $color =~ '^#[0-9A-Fa-f]{6}(?:[0-9A-Fa-f]{2})?$' })
    )
  }
}

def zed-theme-json-valid [text: string] {
  if not (resolved-template-text $text) {
    false
  } else {
    let parsed = try { { ok: true, value: ($text | from json) } } catch { { ok: false, value: {} } }
    let themes = try { $parsed.value.themes } catch { [] }
    let dark = ($themes | where name == "Noctalia Dark")
    let light = ($themes | where name == "Noctalia Light")
    let dark_transparent = ($themes | where name == "Noctalia Dark Transparent")
    let light_transparent = ($themes | where name == "Noctalia Light Transparent")
    let dark_ok = try { (
      (($dark | length) == 1)
      and (($dark | first).appearance == "dark")
      and (($dark | first).style.background =~ '^#[0-9A-Fa-f]{6}(?:[0-9A-Fa-f]{2})?$')
    )
    } catch {
      false
    }
    let light_ok = try { (
      (($light | length) == 1)
      and (($light | first).appearance == "light")
      and (($light | first).style.background =~ '^#[0-9A-Fa-f]{6}(?:[0-9A-Fa-f]{2})?$')
    )
    } catch {
      false
    }
    let transparent_ok = try { (
      (($dark_transparent | length) == 1)
      and (($dark_transparent | first).appearance == "dark")
      and (($dark_transparent | first).style.background =~ '^#[0-9A-Fa-f]{8}$')
      and (($light_transparent | length) == 1)
      and (($light_transparent | first).appearance == "light")
      and (($light_transparent | first).style.background =~ '^#[0-9A-Fa-f]{8}$')
    ) } catch {
      false
    }
    $parsed.ok and (($themes | length) == 4) and $dark_ok and $light_ok and $transparent_ok
  }
}

def vesktop-css-valid [text: string] {
  ($text | str contains "@name Noctalia Midnight") and (css-projection-valid $text [
      "@import url('https://refact0r.github.io/midnight-discord/build/midnight.css');"
      "body {"
      ":root {"
    ] ["--text-0" "--bg-4" "--accent-1"])
}

def zen-chrome-css-valid [text: string] {
  css-projection-valid $text [
    "@media (prefers-color-scheme: dark)"
    "@media (prefers-color-scheme: light)"
    ":root {"
    "--zen-primary-color: var(--primary) !important;"
    "#navigator-toolbox,"
  ] ["--base" "--primary"] --each-variable-count 2
}

def zen-content-css-valid [text: string] {
  css-projection-valid $text [
    "@media (prefers-color-scheme: dark)"
    "@media (prefers-color-scheme: light)"
    '@-moz-document url-prefix("about:")'
    "--in-content-page-background: var(--overlay) !important;"
  ] ["--base" "--primary"] --each-variable-count 2
}

def obsidian-css-valid [text: string] {
  let active_css = (strip-css-comments $text)
  (
    ($active_css =~ '\.theme-dark\s*\{')
    and ($active_css =~ '\.theme-light\s*\{')
    and (css-projection-valid $text [] ["--background-primary" "--text-normal" "--interactive-accent"] --each-variable-count 2)
  )
}

def fastfetch-theme-record-valid [theme: record] {
  let colors = try {
    [
      $theme.logo.color."1"
      $theme.logo.color."2"
      $theme.display.color.keys
      $theme.display.color.title
      $theme.display.percent.color.green
      $theme.display.percent.color.yellow
      $theme.display.percent.color.red
    ]
  } catch {
    []
  }
  (($colors | length) == 7) and ($colors | all { |color|
    (($color | describe) == "string") and ($color =~ '^#[0-9A-Fa-f]{6}$')
  })
}

def inspect-rendered-file [path: string, validator: closure] {
  if not ($path | path exists) {
    { exists: false, ok: false }
  } else if (($path | path type) != "file") {
    { exists: true, ok: false }
  } else {
    let text = try { { ok: true, value: (open --raw $path) } } catch { { ok: false, value: "" } }
    {
      exists: true
      ok: ($text.ok and (try { do $validator $text.value } catch { false }))
    }
  }
}

def inspect-store-projection [path: string, validator: closure] {
  let exists = ($path | path exists)
  let store_backed = (active-store-projection $path)
  let text = if $store_backed {
    try { { ok: true, value: (open --raw $path) } } catch { { ok: false, value: "" } }
  } else {
    { ok: false, value: "" }
  }
  {
    path: $path
    exists: $exists
    store_backed: $store_backed
    ok: ($store_backed and $text.ok and (try { do $validator $text.value } catch { false }))
  }
}

def store-backed-selector-observation [name: string, inspections: list<record>] {
  let invalid = ($inspections | where ok == false)
  if ($inspections | is-not-empty) and ($invalid | is-empty) {
    observation $name "PASS" $"all ($inspections | length) selector roots are active store-backed projections"
  } else {
    let paths = ($invalid | get path | str join ", ")
    observation $name "FAIL" $"missing, overridden, unreadable, or invalid selector roots: ($paths)"
  }
}

def strict-json-object-inspection [path: string] {
  if not ($path | path exists) {
    { exists: false, ok: false, value: {} }
  } else if (($path | path type) != "file") {
    { exists: true, ok: false, value: {} }
  } else if not (external-command-exists "jq") {
    { exists: true, ok: false, value: {} }
  } else {
    let strict = (^jq -e 'type == "object"' $path | complete)
    if $strict.exit_code != 0 {
      { exists: true, ok: false, value: {} }
    } else {
      try {
        { exists: true, ok: true, value: (open --raw $path | from json) }
      } catch {
        { exists: true, ok: false, value: {} }
      }
    }
  }
}

def nudge-fastfetch-logo-color [color: string] {
  let normalized = ($color | str trim | str downcase)
  if not ($normalized =~ '^#[0-9a-f]{6}$') {
    ""
  } else {
    let raw = ($normalized | str substring 1..6)
    let r_hex = ($raw | str substring 0..1)
    let g_hex = ($raw | str substring 2..3)
    let b_hex = ($raw | str substring 4..5)
    let r = ($r_hex | into int --radix 16)
    let g = ($g_hex | into int --radix 16)
    let b = ($b_hex | into int --radix 16)
    if ($r >= 100) and ($g >= 100) and ($b >= 100) {
      if ($r <= $g) and ($r <= $b) {
        $"#63($g_hex)($b_hex)"
      } else if ($g <= $r) and ($g <= $b) {
        $"#($r_hex)63($b_hex)"
      } else {
        $"#($r_hex)($g_hex)63"
      }
    } else {
      $normalized
    }
  }
}

def fastfetch-theme-applied [root: record, theme: record] {
  let theme_logo_1 = try { $theme.logo.color."1" | into string } catch { "" }
  let theme_logo_2 = try { $theme.logo.color."2" | into string } catch { "" }
  let expected_logo_1 = (nudge-fastfetch-logo-color $theme_logo_1)
  let expected_logo_2 = (nudge-fastfetch-logo-color $theme_logo_2)
  if ($expected_logo_1 | is-empty) or ($expected_logo_2 | is-empty) {
    false
  } else {
    let expected_logo = (
      $theme.logo
      | upsert color."1" $expected_logo_1
      | upsert color."2" $expected_logo_2
    )
    try {
      ($root.logo == $expected_logo) and ($root.display == $theme.display)
    } catch {
      false
    }
  }
}

def bat-theme-selector-valid [text: string] {
  let selectors = (
    $text
    | lines
    | each { |line| $line | str trim }
    | where { |line| (
      ($line | is-not-empty)
      and not ($line | str starts-with "#")
      and ($line =~ '^--theme(?:=|\s+)')
    ) }
  )
  (($selectors | length) == 1) and (($selectors | first) == "--theme=noctalia")
}

def exact-trimmed-line-count [text: string, expected: string] {
  (strip-css-comments $text)
  | lines
  | each { |line| $line | str trim }
  | where { |line| $line == $expected }
  | length
}

def zen-user-pref-valid [text: string, key: string] {
  let active_text = (strip-css-comments $text)
  let escaped_key = ($key | str replace --all "." '\.')
  let assignment_pattern = ('(?m)^\s*user_pref\s*\(\s*"' + $escaped_key + '"\s*,')
  let enabled_pattern = ($assignment_pattern + '\s*true\s*\)\s*;\s*$')
  let assignment_count = ($active_text | parse --regex $assignment_pattern | length)
  let enabled_count = ($active_text | parse --regex $enabled_pattern | length)
  ($assignment_count == 1) and ($enabled_count == 1)
}

def rendered-projection-observation [
  name: string
  cache_observed: bool
  inspections: list<record>
] {
  let existing_count = ($inspections | where exists == true | length)
  let invalid_count = ($inspections | where ok == false | length)

  if ($inspections | is-not-empty) and ($invalid_count == 0) {
    observation $name "PASS" $"all ($inspections | length) rendered outputs pass their format-specific representative structure checks"
  } else if $existing_count > 0 {
    observation $name "FAIL" "one or more rendered outputs are absent, unreadable, unresolved, or structurally invalid"
  } else if not $cache_observed {
    observation $name "UNPROVEN" "the selected community template cache has not been observed"
  } else {
    observation $name "FAIL" $"all ($inspections | length) expected rendered outputs are absent"
  }
}

def community-cache-inspection [
  helper: string
  root: string
  ids: list<string>
] {
  if not (external-command-exists "python3") {
    { ok: false, reason: "python3 is absent", catalog_observed: false, catalog_valid: false, states: [] }
  } else if not ($helper | path exists) {
    { ok: false, reason: "the repository cache inspector is absent", catalog_observed: false, catalog_valid: false, states: [] }
  } else {
    let result = (^python3 $helper --json $root ...$ids | complete)
    if $result.exit_code != 0 {
      { ok: false, reason: "the repository cache inspector failed", catalog_observed: false, catalog_valid: false, states: [] }
    } else {
      let parsed = try { { ok: true, value: ($result.stdout | from json) } } catch { { ok: false, value: {} } }
      let reported_ids = try { $parsed.value.ids } catch { [] }
      let selected_ids = try { $parsed.value.selected_ids } catch { [] }
      let catalog_observed = try { $parsed.value.catalog_observed } catch { false }
      let catalog_valid = try { $parsed.value.catalog_valid } catch { false }
      let states = ($reported_ids | each { |state|
        try {
          let flags = [
            $state.observed
            $state.rerender_ready
            $state.catalog_current
            $state.metadata_current
            $state.bytes_current
            $state.current
          ]
          {
            id: ($state.id | into string)
            observed: ($state.observed == true)
            rerender_ready: ($state.rerender_ready == true)
            catalog_current: ($state.catalog_current == true)
            metadata_current: ($state.metadata_current == true)
            bytes_current: ($state.bytes_current == true)
            content_fingerprint: ($state.content_fingerprint | into string)
            reason: ($state.reason | into string)
            current: (
              ($state.rerender_ready == true)
              and ($state.catalog_current == true)
              and ($state.metadata_current == true)
              and ($state.bytes_current == true)
              and ($state.current == true)
            )
            valid: (
              ($flags | all { |flag| ($flag | describe) == "bool" })
              and (
                ($state.current != true)
                or (($state.content_fingerprint | into string) =~ '^[0-9a-f]{64}$')
              )
            )
          }
        } catch {
          {
            id: ""
            observed: false
            rerender_ready: false
            catalog_current: false
            metadata_current: false
            bytes_current: false
            content_fingerprint: ""
            current: false
            reason: "invalid_inspector_state"
            valid: false
          }
        }
      })
      let state_ids = ($states | get id)
      let shape_ok = (
        $parsed.ok
        and (($parsed.value.version? | default 0) == 1)
        and ($selected_ids == $ids)
        and ($state_ids == $ids)
        and (($states | where id == "") | is-empty)
        and ($states | all { |state| $state.valid })
        and (($catalog_observed | describe) == "bool")
        and (($catalog_valid | describe) == "bool")
        and ($catalog_observed or not $catalog_valid)
      )
      if $shape_ok {
        {
          ok: true
          reason: ""
          catalog_observed: $catalog_observed
          catalog_valid: $catalog_valid
          states: ($states | reject valid)
        }
      } else {
        { ok: false, reason: "the cache inspector returned an invalid contract", catalog_observed: false, catalog_valid: false, states: [] }
      }
    }
  }
}

def community-state-flag [states: list<record>, id: string, field: string] {
  let matching = ($states | where { |state| $state.id == $id })
  if ($matching | is-empty) {
    false
  } else {
    try { (($matching | first) | get $field) == true } catch { false }
  }
}

def community-cache-observation [inspection: record] {
  if not $inspection.ok {
    observation "Noctalia community template cache" "FAIL" $inspection.reason
  } else if $inspection.catalog_observed and not $inspection.catalog_valid {
    observation "Noctalia community template cache" "FAIL" "the observed community catalog is invalid"
  } else if not $inspection.catalog_observed {
    observation "Noctalia community template cache" "UNPROVEN" "the community catalog has not been observed"
  } else {
    let contract_failure_reasons = [
      "invalid_selected_id"
      "catalog_invalid"
      "catalog_entry_absent"
      "catalog_entry_ambiguous"
      "catalog_entry_invalid"
      "inline_catalog_topology_unsupported"
    ]
    let contract_failures = ($inspection.states | where { |state|
      ($state.reason? | default "") in $contract_failure_reasons
    })
    let observed = ($inspection.states | where observed == true)
    let unobserved = ($inspection.states | where observed == false)
    let drifted = ($observed | where current == false)
    if not ($contract_failures | is-empty) {
      let details = ($contract_failures | each { |state|
        $"($state.id):($state.reason)"
      } | str join ", ")
      observation "Noctalia community template cache" "FAIL" $details
    } else if not ($drifted | is-empty) {
      let details = ($drifted | each { |state|
        let reason = ($state.reason? | default "not_current")
        $"($state.id):($reason)"
      } | str join ", ")
      observation "Noctalia community template cache" "FAIL" $details
    } else if not ($unobserved | is-empty) {
      observation "Noctalia community template cache" "UNPROVEN" $"($unobserved | length) selected caches have no initialized artifacts"
    } else {
      observation "Noctalia community template cache" "PASS" $"all ($inspection.states | length) selected caches match catalog, metadata, and actual bytes"
    }
  }
}

def theme-apply-receipt-valid [value: any] {
  let mode = try { $value.mode | into string } catch { "" }
  let inspector_candidate = try { $value.inspector_sha256 } catch { null }
  let inspector_sha256 = if (($inspector_candidate | describe) == "string") {
    $inspector_candidate
  } else {
    ""
  }
  let colors = try {
    [
      $value.palette.primary
      $value.palette.on_primary
      $value.palette.background
      $value.palette.on_background
      $value.palette.surface
      $value.palette.on_surface
      $value.palette.error
    ]
  } catch {
    []
  }
  let frontier = try { $value.frontier } catch { [] }
  let frontier_is_list = ($frontier | describe | str starts-with "list")
  let frontier_entries_ok = if $frontier_is_list {
    $frontier | all { |entry|
      (($entry | describe) == "string") and ($entry =~ '^[A-Za-z0-9_.-]+:[0-9a-f]{64}$')
    }
  } else {
    false
  }
  let frontier_sorted_unique = if $frontier_is_list {
    [
      (($frontier | sort) == $frontier)
      (($frontier | uniq | length) == ($frontier | length))
    ] | all { |valid| $valid }
  } else {
    false
  }
  [
    (($value.schema? | default 0) == 1)
    ($mode in ["dark" "light"])
    (($colors | length) == 7)
    ($colors | all { |color|
      (($color | describe) == "string") and ($color =~ '^#[0-9A-Fa-f]{6}$')
    })
    $frontier_is_list
    $frontier_entries_ok
    $frontier_sorted_unique
    ($inspector_sha256 =~ '^[0-9a-f]{64}$')
  ] | all { |valid| $valid }
}

def theme-bootstrap-status-valid [value: any] {
  let frontier = try { $value.frontier } catch { [] }
  let inspector_candidate = try { $value.inspector_sha256 } catch { null }
  let receipt_candidate = try { $value.receipt_sha256 } catch { null }
  let inspector = if (($inspector_candidate | describe) == "string") {
    $inspector_candidate
  } else {
    ""
  }
  let receipt = if (($receipt_candidate | describe) == "string") {
    $receipt_candidate
  } else {
    ""
  }
  let strings_ok = [
    (($inspector_candidate | describe) == "string")
    (($receipt_candidate | describe) == "string")
  ] | all { |valid| $valid }
  let frontier_is_list = ($frontier | describe | str starts-with "list")
  let frontier_entries_ok = if $frontier_is_list {
    $frontier | all { |entry|
      (($entry | describe) == "string") and ($entry =~ '^[A-Za-z0-9_.-]+:[0-9a-f]{64}$')
    }
  } else {
    false
  }
  let frontier_sorted_unique = if $frontier_is_list {
    [
      (($frontier | sort) == $frontier)
      (($frontier | uniq | length) == ($frontier | length))
    ] | all { |valid| $valid }
  } else {
    false
  }
  [
    (($value.schema? | default 0) == 1)
    $strings_ok
    ($inspector =~ '^[0-9a-f]{64}$')
    ($receipt =~ '^[0-9a-f]{64}$')
    $frontier_is_list
    $frontier_entries_ok
    $frontier_sorted_unique
  ] | all { |valid| $valid }
}

def community-current-frontier [states: list<record>] {
  $states
  | where current == true
  | each { |state| $"($state.id):($state.content_fingerprint)" }
  | sort
}

def btop-theme-valid [text: string] {
  (resolved-template-text $text) and ([
      'theme[main_bg]="'
      'theme[main_fg]="'
      'theme[title]="'
    ] | all { |marker|
      let escaped = ($marker | str replace --all "[" '\[' | str replace --all "]" '\]')
      ($text | parse --regex ('(?m)^' + $escaped + '#[0-9A-Fa-f]{6}"$') | length) == 1
    })
}

def ghostty-theme-valid [text: string] {
  let palette_count = ($text | parse --regex '(?m)^palette = (?:[0-9]|1[0-5])=#[0-9A-Fa-f]{6}$' | length)
  let scalar_count = ($text | parse --regex '(?m)^(?:background|foreground|cursor-color|cursor-text) = #[0-9A-Fa-f]{6}$' | length)
  (resolved-template-text $text) and ($palette_count == 16) and ($scalar_count == 4)
}

def gtk-theme-valid [text: string] {
  let active = (strip-css-comments $text)
  (resolved-template-text $text) and ([
      "accent_color"
      "window_bg_color"
      "window_fg_color"
    ] | all { |name|
      ($active | parse --regex ('(?m)^@define-color\s+' + $name + '\s+#[0-9A-Fa-f]{6};$') | length) == 1
    })
}

def gtk-settings-valid [text: string] {
  let document = (parse-ini-document $text)
  let stable_settings = [
    ((ini-values $document "Settings" "gtk-font-name") == ["Sarasa Gothic J 12"])
    ((ini-values $document "Settings" "gtk-icon-theme-name") == ["WhiteSur"])
    ((ini-values $document "Settings" "gtk-cursor-theme-name") == ["Maple"])
    ((ini-values $document "Settings" "gtk-cursor-theme-size") == ["64"])
  ]
  let runtime_owned_settings = [
    (ini-values $document "Settings" "gtk-theme-name")
    (ini-values $document "Settings" "gtk-application-prefer-dark-theme")
    (ini-values $document "Settings" "gtk-interface-color-scheme")
  ]
  (
    $document.ok
    and ($stable_settings | all { |valid| $valid })
    and ($runtime_owned_settings | all { |values| $values | is-empty })
  )
}

def gtk-root-css-valid [text: string] {
  let quoted_leaf = r#'(?:"noctalia\.css"|'noctalia\.css')'#
  let target = ('(?:' + $quoted_leaf + '|url\(\s*(?:' + $quoted_leaf + '|noctalia\.css)\s*\))')
  (strip-css-comments $text) =~ ('\A\s*@import\s+' + $target + '\s*;\s*\z')
}

def helix-theme-valid [text: string] {
  if not (resolved-template-text $text) {
    false
  } else {
    let parsed = try { { ok: true, value: ($text | from toml) } } catch { { ok: false, value: {} } }
    let colors = try {
      [
        $parsed.value.palette.primary
        $parsed.value.palette.background
        $parsed.value.palette.error
        $parsed.value.palette.onSurface
      ]
    } catch {
      []
    }
    $parsed.ok and (($colors | length) == 4) and ($colors | all { |color|
      (($color | describe) == "string") and ($color =~ '^#[0-9A-Fa-f]{6}$')
    })
  }
}

def niri-theme-valid [text: string] {
  let color_count = ($text | parse --regex '(?m)^\s*(?:active|inactive|urgent)-color\s+"#[0-9A-Fa-f]{6}"' | length)
  (
    (resolved-template-text $text)
    and (contains-all $text ["layout {" "focus-ring {" "border {"])
    and ($color_count >= 6)
  )
}

def qt-theme-valid [text: string] {
  (
    (resolved-template-text $text)
    and ($text | str contains "[ColorScheme]")
    and (["active_colors" "disabled_colors" "inactive_colors"] | all { |name|
      ($text | parse --regex ('(?m)^' + $name + '=.*#[0-9A-Fa-f]{6}.*$') | length) == 1
    })
  )
}

def qtct-settings-valid [text: string, expected_color_path: string, qt_version: int] {
  let document = (parse-ini-document $text)
  let fonts = { fixed: "Sarasa Term J", general: "Sarasa Gothic J" }
  let fonts_ok = ($fonts | transpose key family | all { |entry|
    let values = (ini-values $document "Fonts" $entry.key)
    if ($values | length) != 1 {
      false
    } else {
      let fields = ($values | first | str trim --char '"' | split row ",")
      let field_count = ($fields | length)
      # Qt 6 interprets weight on the OpenType scale only in its extended format.
      let weight = if ($qt_version == 6) and ($field_count >= 16) { "400" } else { "50" }
      let valid_shape = if $qt_version == 5 { $field_count in [10 11] } else { $field_count in 10..17 }
      let size = try { $fields | get 1 | into float } catch { 0 }
      let pixels = try { $fields | get 2 | into int } catch { 1 }
      let style_name = if $field_count in [11 17] { $fields | last } else { "" }
      (
        $valid_shape
        and (($fields | first) == $entry.family)
        and ($size == 12)
        and ($pixels <= 0)
        and (($fields | get 4) == $weight)
        and (($fields | get 5) == "0")
        and ($style_name in ["" "Regular"])
      )
    }
  })
  (
    $document.ok
    and ((ini-values $document "Appearance" "style") == ["Fusion"])
    and ((ini-values $document "Appearance" "custom_palette") == ["true"])
    and ((ini-values $document "Appearance" "color_scheme_path") == [$expected_color_path])
    and ((ini-values $document "Appearance" "icon_theme") == ["WhiteSur"])
    and ((ini-values $document "Appearance" "standard_dialogs") == ["xdgdesktopportal"])
    and $fonts_ok
  )
}

def gsettings-string-value [result: record] {
  $result.stdout | str trim | str trim --char "'"
}

def gtk-appearance-observation [
  graphical_session: string
  receipt_current: bool
  receipt_mode: string
  gtk_theme_result: record
  color_scheme_result: record
] {
  if $graphical_session != "active" {
    observation "GTK appearance selection" "UNPROVEN" (
      if $graphical_session == "inactive" {
        "graphical-session.target is not active"
      } else {
        "graphical-session.target is unobservable"
      }
    )
  } else if not $receipt_current or not ($receipt_mode in ["dark" "light"]) {
    observation "GTK appearance selection" "UNPROVEN" "no current terminal theme receipt supplies the expected mode"
  } else if ($gtk_theme_result.exit_code != 0) or ($color_scheme_result.exit_code != 0) {
    let detail = ([
      (command-detail $gtk_theme_result)
      (command-detail $color_scheme_result)
    ] | where { |part| $part | is-not-empty } | str join ", ")
    observation "GTK appearance selection" "UNPROVEN" (
      if ($detail | is-empty) { "GSettings values are unobservable" } else { $detail }
    )
  } else {
    let expected_theme = if $receipt_mode == "dark" { "adw-gtk3-dark" } else { "adw-gtk3" }
    let expected_scheme = $"prefer-($receipt_mode)"
    let observed_theme = (gsettings-string-value $gtk_theme_result)
    let observed_scheme = (gsettings-string-value $color_scheme_result)
    if ($observed_theme == $expected_theme) and ($observed_scheme == $expected_scheme) {
      observation "GTK appearance selection" "PASS" $"($observed_theme) with ($observed_scheme) matches the current receipt"
    } else {
      observation "GTK appearance selection" "FAIL" $"expected ($expected_theme) with ($expected_scheme), observed ($observed_theme) with ($observed_scheme)"
    }
  }
}

def starship-theme-valid [value: any] {
  let palette = try { $value.palettes.noctalia } catch { {} }
  let colors = try {
    [
      $palette.blue
      $palette.red
      $palette.green
      $palette.yellow
      $palette.cyan
      $palette.magenta
      $palette.white
      $palette.black
      $palette.text
      $palette.base
    ]
  } catch {
    []
  }
  (
    (($value.palette? | default "") == "noctalia")
    and (($colors | length) == 10)
    and ($colors | all { |color|
      (($color | describe) == "string") and ($color =~ '^#[0-9A-Fa-f]{6}$')
    })
  )
}

def css-variable-value [text: string, variable: string] {
  let active = (strip-css-comments $text)
  let matches = ($active | parse --regex ('(?m)^\s*' + $variable + ':\s*(?P<color>#[0-9A-Fa-f]{6})\s*;'))
  if ($matches | length) == 1 {
    ($matches | first).color | str downcase
  } else {
    ""
  }
}

def live-theme-projections-match-receipt [receipt: any, vesktop_text: string, zed_text: string] {
  if not (theme-apply-receipt-valid $receipt) {
    false
  } else {
    let mode = ($receipt.mode | into string)
    let theme_name = if $mode == "dark" { "Noctalia Dark" } else { "Noctalia Light" }
    let zed = try { $zed_text | from json } catch { {} }
    let selected = try { $zed.themes | where name == $theme_name } catch { [] }
    let zed_background = if ($selected | length) == 1 {
      try { ($selected | first | get style.background | str downcase) } catch { "" }
    } else {
      ""
    }
    let primary = ($receipt.palette.primary | str downcase)
    let background = ($receipt.palette.background | str downcase)
    let surface = ($receipt.palette.surface | str downcase)
    let on_background = ($receipt.palette.on_background | str downcase)
    (
      (css-variable-value $vesktop_text "--accent-1") == $primary
      and (css-variable-value $vesktop_text "--bg-4") == $surface
      and (css-variable-value $vesktop_text "--text-1") == $on_background
      # The selected standard variant keeps an opaque palette background.
      and ($zed_background =~ '^#[0-9a-f]{6}(?:ff)?$')
      and (($zed_background | str substring 0..6) == $background)
    )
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

def parse-process-row [line: string] {
  let parsed = ($line | parse --regex '^\s*(?<pid>\d+)\s+(?<ppid>\d+)\s+(?<command>.*)$')
  if ($parsed | is-empty) {
    null
  } else {
    let row = ($parsed | first)
    { pid: ($row.pid | into int), ppid: ($row.ppid | into int), command: $row.command }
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

def t3-native-process-valid [executable: string, argv: list<string>] {
  # Electron may publish its process title as one NUL-delimited argument.
  # The declared store paths and option contain no spaces, so only that form
  # needs splitting; ordinary argv keeps its original argument boundaries.
  let arguments = if ($argv | length) == 1 {
    $argv | first | split row " " | where { |argument| $argument | is-not-empty }
  } else {
    $argv
  }
  try {
    let tail = ($arguments | skip 1)
    let app_paths = ($tail | where { |argument|
      $argument =~ '^/nix/store/[0-9abcdfghijklmnpqrsvwxyz]{32}-t3code-[^/]+-desktop/libexec/t3code/apps/desktop$'
    })
    let forbidden_flags = ($tail | any { |argument|
      (
        ($argument == "--no-sandbox")
        or ($argument == "--password-store=basic")
        or ($argument == "--mode")
        or ($argument | str starts-with "--mode=")
      )
    })
    (
      ($executable =~ '^/nix/store/[0-9abcdfghijklmnpqrsvwxyz]{32}-electron(?:-unwrapped)?-[^/]+/libexec/electron/electron$')
      and (($arguments | length) >= 3)
      and (($arguments | first) == $executable)
      and (($app_paths | length) == 1)
      and ("--password-store=gnome-libsecret" in $tail)
      and (not $forbidden_flags)
    )
  } catch {
    false
  }
}

def t3-runner-process-valid [executable: string, argv: list<string>] {
  # The runner remains MainPID while its child waits for keyring readiness.
  # This shape proves only that Electron has not replaced the runner yet.
  try {
    (
      ($executable =~ '^/nix/store/[0-9abcdfghijklmnpqrsvwxyz]{32}-bash(?:-interactive)?-[^/]+/bin/bash$')
      and (($argv | length) == 2)
      and (($argv | first) == $executable)
      and (($argv | get 1) =~ '^/nix/store/[0-9abcdfghijklmnpqrsvwxyz]{32}-t3-orion$')
    )
  } catch {
    false
  }
}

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
    if ($result.exit_code == 0) and (command-detail $result | str starts-with "Python 3.") {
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
    jj-publication-signing-observation $jj_extra_configs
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

  let tailscale = (tailscale-observations $target_host)

  let common_checks = [
    $python_check
    $helix_check
    $repo_check
    $ownership_check
    $jj_signing_key_check
    $jj_behavior_check
    $jj_push_check
    $user_units_check
  ] ++ $tailscale.checks

  # region Workstation checks
  let host_checks = if $target_host in ["neumann" "torvalds" "turing"] {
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
    let receipt_document = if $receipt_guard.state != "file" {
      { ok: false, value: {} }
    } else {
      try { { ok: true, value: (open --raw $receipt_path | from json) } } catch { { ok: false, value: {} } }
    }
    let receipt_sha256 = if $receipt_document.ok {
      try { open --raw $receipt_path | hash sha256 } catch { "" }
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
    let gtk_theme_result = if ($graphical_session == "active") and (external-command-exists "gsettings") {
      ^gsettings get org.gnome.desktop.interface gtk-theme | complete
    } else {
      { exit_code: 127, stdout: "", stderr: "an active graphical session and gsettings are required" }
    }
    let color_scheme_result = if ($graphical_session == "active") and (external-command-exists "gsettings") {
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
      try { { ok: true, value: (open --raw $bootstrap_status_path | from json) } } catch { { ok: false, value: {} } }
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

    let bat_cache_observed = (community-state-flag $community_cache_states "bat" "observed")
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

    let fastfetch_cache_observed = (community-state-flag $community_cache_states "fastfetch" "observed")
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
    } else if not (external-command-exists "jq") {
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

    let lazygit_cache_observed = (community-state-flag $community_cache_states "lazygit" "observed")
    let lazygit_root = ($config_home | path join "lazygit")
    let lazygit_config = ($lazygit_root | path join "config.yml")
    let lazygit_theme = ($lazygit_root | path join "themes" "noctalia.yml")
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
      [(inspect-rendered-file $lazygit_theme { |text| lazygit-theme-yaml-valid $text })]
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
      (community-state-flag $community_cache_states "discord" "observed")
      [(inspect-rendered-file $vesktop_theme { |text| vesktop-css-valid $text })]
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
    let zed_theme = ($zed_root | path join "themes" "noctalia.json")
    let zed_projection_check = (rendered-projection-observation
      "Zed theme projection"
      (community-state-flag $community_cache_states "zed" "observed")
      [(inspect-rendered-file $zed_theme { |text| zed-theme-json-valid $text })]
    )
    let receipt_projection_check = if not $bootstrap_status_matches {
      observation "Receipt-to-live-leaf palette" "UNPROVEN" "no completed bootstrap status matches the active inspector, receipt, and cache frontier"
    } else if not ($vesktop_theme | path exists) or not ($zed_theme | path exists) {
      observation "Receipt-to-live-leaf palette" "UNPROVEN" "Vesktop or Zed has not initialized its rendered leaf"
    } else {
      let vesktop_text = try { { ok: true, value: (open --raw $vesktop_theme) } } catch { { ok: false, value: "" } }
      let zed_text = try { { ok: true, value: (open --raw $zed_theme) } } catch { { ok: false, value: "" } }
      if not $vesktop_text.ok or not $zed_text.ok {
        observation "Receipt-to-live-leaf palette" "FAIL" "a rendered live leaf is unreadable"
      } else if (live-theme-projections-match-receipt $receipt_document.value $vesktop_text.value $zed_text.value) {
        observation "Receipt-to-live-leaf palette" "PASS" "Vesktop and the receipt-selected Zed variant agree with the terminal receipt palette"
      } else {
        observation "Receipt-to-live-leaf palette" "FAIL" "Vesktop or the receipt-selected Zed variant differs from the terminal receipt palette"
      }
    }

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
      (community-state-flag $community_cache_states "yazi" "observed")
      [
        (inspect-rendered-file ($yazi_flavor_root | path join "flavor.toml") { |text| yazi-flavor-toml-valid $text })
        (inspect-rendered-file ($yazi_flavor_root | path join "tmtheme.xml") { |text| tmtheme-valid $text })
      ]
    )

    let zen_cache_observed = (community-state-flag $community_cache_states "zen-browser" "observed")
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
    let obsidian_cache_observed = (community-state-flag $community_cache_states "obsidian" "observed")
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

    let starship_config = ($env.STARSHIP_CONFIG? | default ($state_home | path join "noctalia" "starship.toml"))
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

    let laptop_power_checks = if $target_host in ["torvalds" "turing"] {
      [
        $sleep_check
        $power_check
      ]
    } else {
      [
        (observation "Laptop power checks" "SKIP" "Neumann has no declared laptop suspend or power-button policy")
      ]
    }

    [
      $socket_check
      $key_check
      $ssh_check
      $lockscreen_check
      $community_policy_check
      $inhibitor_check
      $fingerprint_check
      $mutable_check
      $community_cache_check
      $receipt_check
      $bootstrap_status_check
      $selector_check
      $gtk_appearance_check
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
      $receipt_projection_check
      $yazi_selector_check
      $yazi_projection_check
      $zen_projection_check
      $zen_consumer_check
      $obsidian_projection_check
      $obsidian_selector_check
    ] ++ $laptop_power_checks
  } else {
    # region Orion checks
    let ssh_context = (($env.SSH_CONNECTION? | default "") | is-not-empty)
    let agent_socket = ($env.SSH_AUTH_SOCK? | default "")
    let forwarded_agent_check = if not $ssh_context {
      observation "Forwarded SSH agent" "UNPROVEN" "not running inside an SSH connection"
    } else if ($agent_socket | is-empty) or not (is-socket $agent_socket) {
      observation "Forwarded SSH agent" "FAIL" "SSH connection has no live agent socket"
    } else {
      let keys = if (command-exists "ssh-add") {
        if (command-exists "timeout") {
          ^timeout 3 ssh-add -L | complete
        } else {
          ^ssh-add -L | complete
        }
      } else {
        { exit_code: 127, stdout: "", stderr: "ssh-add is absent from PATH" }
      }
      if ($expected_signing_key | is-empty) {
        observation "Forwarded SSH agent" "UNPROVEN" "effective JJ signing key is unavailable"
      } else if ($keys.exit_code == 0) and ($keys.stdout | str contains $expected_signing_key) {
        observation "Forwarded SSH agent" "PASS" "expected public key is exposed in SSH context"
      } else if $keys.exit_code == 0 {
        observation "Forwarded SSH agent" "FAIL" "forwarded agent lacks the expected public key"
      } else if $keys.exit_code == 124 {
        observation "Forwarded SSH agent" "UNPROVEN" "forwarded agent did not respond within 3s"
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
    let expected_vault_path = ($env.HOME | path join "Projects" "SecondBrain" | path expand)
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
    let expected_vault_configured = ($expected_vault_path in $configured_vault_paths)
    let vaults_check = if not $ob_available {
      observation "SecondBrain sync mapping" "UNPROVEN" "ob is unavailable"
    } else if not $local_vaults_parse.ok {
      observation "SecondBrain sync mapping" "UNPROVEN" "local vault JSON is unavailable or invalid"
    } else if $expected_vault_configured {
      observation "SecondBrain sync mapping" "PASS" "the expected local vault is configured; identifiers and paths suppressed"
    } else {
      observation "SecondBrain sync mapping" "FAIL" "the expected local vault is not configured"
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
      observation "Obsidian vault status" "PASS" $"configuration status observed for ($vault_count) vaults; provider exposes no last-success or replication-lag contract"
    }

    let ob_executable = ($env.HOME | path join ".local" "bin" "ob")
    let executable_probe = (^test -x $ob_executable | complete)
    let vault_directory_ready = try { ($expected_vault_path | path type) == "dir" } catch { false }
    let runtime_prerequisites_ready = (
      ($executable_probe.exit_code == 0)
      and ($auth_token | path exists)
      and $vault_directory_ready
      and $expected_vault_configured
    )

    let linger_result = if (command-exists "loginctl") and ($uid | is-not-empty) {
      ^loginctl show-user $uid --property=Linger --value | complete
    } else {
      { exit_code: 127, stdout: "", stderr: "loginctl or numeric user ID is unavailable" }
    }
    let linger_value = ($linger_result.stdout | str trim | str downcase)
    let linger_check = if $linger_result.exit_code != 0 {
      observation "Orion user-manager persistence" "UNPROVEN" "login linger state is unobservable"
    } else if $linger_value == "yes" {
      observation "Orion user-manager persistence" "PASS" "the user manager is enabled independently of SSH login sessions"
    } else {
      observation "Orion user-manager persistence" "FAIL" "login linger is not enabled"
    }

    let sync_service = (user-service-state "obsidian-sync.service")
    let main_pid = $sync_service.main_pid
    let service_running = (
      $sync_service.observable
      and ($sync_service.load == "loaded")
      and ($sync_service.active == "active")
      and ($sync_service.sub == "running")
      and ($main_pid > 0)
    )

    let process_table = if (external-command-exists "ps") {
      ^ps -u $uid -o pid=,ppid=,args= | complete
    } else {
      { exit_code: 127, stdout: "", stderr: "ps is unavailable" }
    }
    let processes = if $process_table.exit_code == 0 {
      $process_table.stdout | lines | each { |line| parse-process-row $line } | compact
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
          let invokes_ob = (
            $argv
            | any { |argument|
              (
                ($argument == "ob")
                or ($argument | str ends-with "/ob")
                or ($argument | str ends-with "/cli.js")
              )
            }
          )
          let is_sync = (
            ($argv | any { |argument| $argument == "sync" })
            and ($argv | any { |argument| $argument == "--continuous" })
            and $invokes_ob
          )
          if $is_sync {
            let cwd_result = (^readlink -f $"/proc/($process.pid)/cwd" | complete)
            $process | merge {
              sync_path: (explicit-sync-path $argv)
              cwd: (if $cwd_result.exit_code == 0 { $cwd_result.stdout | str trim } else { "" })
            }
          } else {
            null
          }
        }
      | compact
    )
    let service_processes = ($continuous_syncs | where pid == $main_pid)
    let exact_service_processes = (
      $service_processes
      | where { |process|
          (
            (try { ($process.sync_path | path expand) == $expected_vault_path } catch { false })
            and ($process.cwd == $expected_vault_path)
          )
        }
    )
    let sync_process_check = if not $ob_available {
      observation "Obsidian sync service" "UNPROVEN" "ob is unavailable"
    } else if not $runtime_prerequisites_ready {
      observation "Obsidian sync service" "UNPROVEN" "one or more mutable runtime prerequisites are absent"
    } else if not $sync_service.observable {
      observation "Obsidian sync service" "UNPROVEN" "the user service state is unobservable"
    } else if $sync_service.load != "loaded" {
      observation "Obsidian sync service" "FAIL" "the declared user service is not loaded"
    } else if ($sync_service.active == "failed") or ($sync_service.service_result == "failed") {
      observation "Obsidian sync service" "FAIL" "the user service reports a failed result"
    } else if not $service_running {
      observation "Obsidian sync service" "FAIL" $"the user service is ($sync_service.active)/($sync_service.sub), not active/running"
    } else if $process_table.exit_code != 0 {
      observation "Obsidian sync service" "UNPROVEN" "the user process table is unobservable"
    } else if ($continuous_syncs | length) != 1 {
      observation "Obsidian sync service" "FAIL" $"expected one continuous-sync process but observed (($continuous_syncs | length))"
    } else if ($exact_service_processes | length) == 1 {
      observation "Obsidian sync service" "PASS" "one active user service owns the explicit SecondBrain continuous-sync process"
    } else {
      observation "Obsidian sync service" "FAIL" "the service process, explicit vault path, or working directory differs from the contract"
    }

    let t3_state = ($env.HOME | path join ".local" "state" "t3code" "orion")
    let t3_codex_home = ($env.HOME | path join ".local" "state" "codex" "t3-orion")
    let t3_secondbrain_state = ($env.HOME | path join ".local" "state" "secondbrain" "orion-v1")
    let t3_workspace = ($env.HOME | path join ".local" "share" "t3code" "workspaces" "conversation")

    let t3_service = (user-service-state "t3code.service")
    let t3_pid = $t3_service.main_pid
    let t3_running = (
      $t3_service.observable
      and ($t3_service.load == "loaded")
      and ($t3_service.active == "active")
      and ($t3_service.sub == "running")
      and ($t3_pid > 0)
    )
    let t3_cmdline = if $t3_running {
      let cmdline_path = $"/proc/($t3_pid)/cmdline"
      let executable = (^readlink -f $"/proc/($t3_pid)/exe" | complete)
      if ($cmdline_path | path exists) and ($executable.exit_code == 0) {
        try {
          {
            observable: true
            executable: ($executable.stdout | str trim)
            argv: (
              open --raw $cmdline_path
              | split row (char nul)
              | where { |argument| $argument | is-not-empty }
            )
          }
        } catch {
          { observable: false, executable: "", argv: [] }
        }
      } else {
        { observable: false, executable: "", argv: [] }
      }
    } else {
      { observable: false, executable: "", argv: [] }
    }
    let t3_argv_ok = (t3-native-process-valid $t3_cmdline.executable $t3_cmdline.argv)
    let t3_waiting = (
      $t3_running
      and $t3_cmdline.observable
      and (t3-runner-process-valid $t3_cmdline.executable $t3_cmdline.argv)
    )
    let t3_service_check = if not $t3_service.observable {
      observation "T3 Code user service" "UNPROVEN" "the user service state is unobservable"
    } else if $t3_service.load != "loaded" {
      observation "T3 Code user service" "FAIL" "the declared user service is not loaded"
    } else if ($t3_service.active == "failed") or ($t3_service.service_result == "failed") {
      if $t3_service.exec_main_status == 78 {
        observation "T3 Code user service" "FAIL" "the user service failed with exit 78 (invalid keyring bootstrap credential)"
      } else {
        observation "T3 Code user service" "FAIL" $"the user service reports a failed result: Result=($t3_service.service_result), status=($t3_service.exec_main_status)"
      }
    } else if $t3_waiting {
      observation "T3 Code user service" "UNPROVEN" "the service runner is active but has not reached Electron; keyring unlock or desktop startup is pending"
    } else if $t3_running {
      observation "T3 Code user service" "PASS" "the user service is active/running with one MainPID; process and listener readiness are checked separately"
    } else {
      observation "T3 Code user service" "FAIL" $"the user service is ($t3_service.active)/($t3_service.sub), not active/running"
    }
    let t3_process_check = if not $t3_running {
      observation "T3 Code process contract" "UNPROVEN" "the service is not running"
    } else if not $t3_cmdline.observable {
      observation "T3 Code process contract" "UNPROVEN" "MainPID argv or executable is unreadable"
    } else if $t3_waiting {
      observation "T3 Code process contract" "UNPROVEN" "the declared runner is waiting for keyring readiness or desktop startup"
    } else if $t3_argv_ok {
      observation "T3 Code process contract" "PASS" "MainPID is pinned Electron with the cached T3 desktop, gnome-libsecret and no extra sandbox-disabling arguments"
    } else {
      observation "T3 Code process contract" "FAIL" "MainPID executable or argv differs from the native T3 desktop contract"
    }

    let t3_roots = [
      { role: "T3 state", path: $t3_state }
      { role: "T3 Codex home", path: $t3_codex_home }
      { role: "SecondBrain state", path: $t3_secondbrain_state }
      { role: "conversation workspace", path: $t3_workspace }
    ]
    let t3_root_states = if (external-command-exists "stat") {
      $t3_roots | each { |root|
        # `path type` rejects symlinks; `stat -L` is used only to read the mode
        # after the directory kind has been observed independently.
        let kind = try { $root.path | path type } catch { "" }
        let mode = (^stat -Lc '%a' $root.path | complete)
        $root | merge {
          ok: (
            ($kind == "dir")
            and ($mode.exit_code == 0)
            and (($mode.stdout | str trim) == "700")
          )
        }
      }
    } else {
      []
    }
    let t3_bad_roots = (
      $t3_root_states
      | where ok == false
      | each { |root| $root.role }
    )
    let t3_state_roots_check = if not (external-command-exists "stat") {
      observation "T3 Code private state roots" "UNPROVEN" "stat is unavailable"
    } else if ($t3_bad_roots | is-empty) {
      observation "T3 Code private state roots" "PASS" "all four runtime roots are non-symlink directories with mode 0700"
    } else {
      observation "T3 Code private state roots" "FAIL" $"invalid roots: ($t3_bad_roots | str join ', ')"
    }

    let t3_socket = if (external-command-exists "ss") {
      ^ss -H --tcp --listening --numeric "sport = :39773" | complete
    } else {
      { exit_code: 127, stdout: "", stderr: "ss is unavailable" }
    }
    let t3_listener_lines = (
      $t3_socket.stdout
      | lines
      | where { |line| $line | str trim | is-not-empty }
    )
    let t3_loopback_lines = (
      $t3_listener_lines
      | where { |line|
          $line =~ '^\s*LISTEN\s+\d+\s+\d+\s+127\.0\.0\.1:39773\s+'
        }
    )
    let t3_listener_check = if not $t3_running {
      observation "T3 Code loopback listener" "UNPROVEN" "the service is not running"
    } else if (
      ($t3_socket.exit_code != 0)
      or (($t3_socket.stderr | str trim | is-not-empty) and ($t3_listener_lines | is-empty))
    ) {
      observation "T3 Code loopback listener" "UNPROVEN" (command-detail $t3_socket)
    } else if $t3_waiting and ($t3_listener_lines | is-empty) {
      observation "T3 Code loopback listener" "UNPROVEN" "the runner has not reached Electron and port 39773 is not ready"
    } else if $t3_waiting {
      observation "T3 Code loopback listener" "FAIL" "port 39773 is occupied while the declared service is still in its startup runner"
    } else if (($t3_listener_lines | length) == 1) and (($t3_loopback_lines | length) == 1) {
      observation "T3 Code loopback listener" "PASS" "port 39773 listens only on 127.0.0.1"
    } else {
      observation "T3 Code loopback listener" "FAIL" "port 39773 is absent or has a non-loopback/additional listener"
    }

    let t3_connect_check = if not (external-command-exists "t3") {
      observation "T3 Connect" "UNPROVEN" "t3 CLI is absent from PATH"
    } else {
      let connect = (^t3 connect status --base-dir $t3_state | complete)
      let connect_lines = ($connect.stdout | lines | where { |line| $line | str trim | is-not-empty })
      let summary_line = if ($connect_lines | is-empty) {
        command-detail $connect
      } else {
        $connect_lines | last | str trim
      }
      if $connect.exit_code != 0 {
        observation "T3 Connect" "UNPROVEN" (command-detail $connect)
      } else if ($connect.stdout | str contains "Exposure: enabled") and ($connect.stdout | str contains "Tunnel connected") {
        observation "T3 Connect" "PASS" $summary_line
      } else if ($connect.stdout | str contains "Exposure: disabled") {
        observation "T3 Connect" "FAIL" "T3 Connect exposure is disabled"
      } else {
        observation "T3 Connect" "UNPROVEN" $summary_line
      }
    }

    let scheduled_units = [
      "secondbrain-activity-capture.timer"
      "secondbrain-activity-capture.path"
      "secondbrain-maintenance.timer"
      "secondbrain-weekly-secretary.timer"
    ]
    let scheduled_unit_checks = (
      $scheduled_units | each { |unit|
        let state = (user-service-state $unit)
        { unit: $unit, check: (service-state-observation $unit $state ["waiting" "running"]) }
      }
    )
    let failed_scheduled = ($scheduled_unit_checks | where { |item| $item.check.status == "FAIL" })
    let unproven_scheduled = ($scheduled_unit_checks | where { |item| $item.check.status == "UNPROVEN" })
    let secondbrain_timers_check = if not ($failed_scheduled | is-empty) {
      let details = ($failed_scheduled | each { |item| $"($item.unit): ($item.check.detail)" } | str join "; ")
      observation "SecondBrain scheduled triggers" "FAIL" $details
    } else if not ($unproven_scheduled | is-empty) {
      observation "SecondBrain scheduled triggers" "UNPROVEN" ($unproven_scheduled | first | get check.detail)
    } else {
      observation "SecondBrain scheduled triggers" "PASS" $"all ($scheduled_units | length) declared timer and path triggers are active"
    }

    [
      $forwarded_agent_check
      $ob_check
      $login_check
      $vaults_check
      $vault_status_check
      $linger_check
      $sync_process_check
      $t3_service_check
      $t3_process_check
      $t3_state_roots_check
      $t3_listener_check
      $t3_connect_check
      $secondbrain_timers_check
    ] ++ (orion-tailscale-exposure-observations)
    # endregion Orion checks
  }

  let skipped_host = if $target_host == "orion" { "graphical workstation" } else { "Orion" }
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
