# Noctalia theme, toolkit, and community-template parsers and validators.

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
