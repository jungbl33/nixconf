def l [...args] {
  ls ...(if ($args | is-empty) { ["."] } else { $args })
  | sort-by type name -i
}

def ll [...args] {
  ls -l ...(if ($args | is-empty) { ["."] } else { $args })
  | sort-by type name -i
}

def la [...args] {
  ls -a ...(if ($args | is-empty) { ["."] } else { $args })
  | sort-by type name -i
}

def lla [...args] {
  ls -la ...(if ($args | is-empty) { ["."] } else { $args })
  | sort-by type name -i
}

$env.CARAPACE_BRIDGES = "fish,bash"
$env.CARAPACE_LENIENT = 1

let carapace_completer = {|spans: list<string>|
  if (which carapace | is-empty) {
    return []
  }
  ^carapace $spans.0 nushell ...$spans | from json
}

let fish_completer = {|spans|
  if (which fish | is-empty) {
    return []
  }
  ^fish --command $"complete '--do-complete=($spans | str replace --all '\' '\\' | str replace --all "'" "\\'" | str join ' ')'"
  | from tsv --flexible --noheaders --no-infer
  | rename value description
  | update value {|row|
    let value = $row.value
    let need_quote = [
      '\'
      ','
      '['
      ']'
      '('
      ')'
      ' '
      "\t"
      "'"
      '"'
      '`'
    ] | any { $in in $value }

    if ($need_quote and ($value | path exists)) {
      let expanded_path = if ($value starts-with ~) {
        $value | path expand --no-symlink
      } else {
        $value
      }

      let escaped_path = (
        $expanded_path
        | str replace --all '\' '\\'
        | str replace --all '"' '\"'
      )
      $'"($escaped_path)"'
    } else {
      $value
    }
  }
}

let zoxide_completer = {|spans|
  if (which zoxide | is-empty) {
    return []
  }
  $spans
  | skip 1
  | ^zoxide query -l ...$in
  | lines
  | where {|path| $path != $env.PWD }
}

let multiple_completers = {|place|
  # Completion providers always receive command words.
  let spans = match $place {
    {command: $command} => $command
    _ => $place
  }
  match $spans.0 {
    __zoxide_z | __zoxide_zi => $zoxide_completer
    git | nu => $fish_completer
    _ => $carapace_completer
  } | do $in $spans
}

$env.config.show_banner = false
$env.config.completions.case_sensitive = false
$env.config.completions.quick = true
$env.config.completions.partial = true
$env.config.completions.algorithm = "fuzzy"
$env.config.completions.external.enable = true
$env.config.completions.external.max_results = 100
$env.config.completions.external.completer = $multiple_completers

# Keep the main attach-or-create workflow under one short command.
alias a = tmux new-session -A -s main
alias tn = tmux new-session -A -s
alias nano = hx
alias vi = hx
alias vim = hx
