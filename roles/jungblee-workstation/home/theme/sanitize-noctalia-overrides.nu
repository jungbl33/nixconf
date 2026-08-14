#!/usr/bin/env nu

# Remove only mutable overrides whose semantic authority belongs to Nix. The
# launcher supplies a same-directory staging path and validates it before an
# atomic replacement of settings.toml.
def main [path: path, next: path] {
  let data = (open $path)
  let root_columns = ($data | columns)

  let has_template_override = if "theme" in $root_columns {
    "templates" in ($data.theme | columns)
  } else {
    false
  }
  let forbidden_lockscreen_keys = if "lockscreen" in $root_columns {
    let lockscreen_columns = ($data.lockscreen | columns)
    ["enabled" "lock_before_suspend" "fingerprint"]
    | where { |name| $name in $lockscreen_columns }
  } else {
    []
  }

  if not $has_template_override and ($forbidden_lockscreen_keys | is-empty) {
    open --raw $path | save --force $next
    return
  }

  let without_templates = if $has_template_override {
    $data | upsert theme ($data.theme | reject templates)
  } else {
    $data
  }

  let cleaned = if ($forbidden_lockscreen_keys | is-empty) {
    $without_templates
  } else {
    let lockscreen = $without_templates.lockscreen
    let without_enabled = if "enabled" in ($lockscreen | columns) {
      $lockscreen | reject enabled
    } else {
      $lockscreen
    }
    let without_suspend = if "lock_before_suspend" in ($without_enabled | columns) {
      $without_enabled | reject lock_before_suspend
    } else {
      $without_enabled
    }
    let without_fingerprint = if "fingerprint" in ($without_suspend | columns) {
      $without_suspend | reject fingerprint
    } else {
      $without_suspend
    }
    $without_templates | upsert lockscreen $without_fingerprint
  }

  $cleaned | to toml | save --force $next
}
