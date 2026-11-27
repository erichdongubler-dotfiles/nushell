export def init-os-env []: nothing -> record<set: record, remove: list<string>> {
  use std

  let paths = match $nu.os-info.name {
    "macos" => [
      '~/.local/bin'
      '/opt/homebrew/opt/rustup/bin'
      '~/.cargo/bin'
      '~/.volta/bin'
      '~/Library/pnpm/bin'
      '~/.rvm/bin'
      '/opt/homebrew/bin'
    ]
    "linux" => [
      '~/.local/bin'
      '/home/linuxbrew/.linuxbrew/opt/rustup/bin'
      '~/.cargo/bin'
      '~/.volta/bin'
      '~/.local/share/pnpm/bin'
      '/home/linuxbrew/.linuxbrew/bin'
    ]
    "android" => [
      '~/.local/bin'
      '~/.cargo/bin'
      '~/.volta/bin'
      '~/.local/share/pnpm/bin'
    ]
    "windows" => [
      '~/.local/bin'
      '~/.cargo/bin'
      '~/.volta/bin'
      '~/AppData/Local/pnpm/bin'
      '~/AppData/Local/Programs/Meld'
    ]
    _ => []
  }

  let paths = with-env { PATH: $env.PATH } {
    if ($paths | is-not-empty) {
      std path add --ret ...$paths
    } else {
      $env.PATH
    }
  }

  let found_editor = with-env { PATH: $paths } {
    which ...[
      'nvim'
      'vim'
      'vi'
      'msedit'
    ] | first | get path
  }
  if ($found_editor | path basename) not-in ['nvim' 'nvim.exe'] {
    print --stderr $"warning: `EDITOR` is not `nvim`; setting to ($found_editor | to nuon)"
  }

  let env_vars = {
    EDITOR: ($found_editor | default 'nvim'),
    MACH_TRY_REMOTE: 'git@github.com:mozilla-firefox/firefox-dev.git'
    MOZ_SKIP_PATH_PERFORMANCE_CHECK: 1
    PATH: $paths
  }

  systemctl-session-env-diff --set-editor $found_editor | update set {
    reject --optional PWD | merge $env_vars
  }
}

def systemctl-session-env-diff [
  --set-editor: oneof<path, nothing> = null,
]: nothing -> record<set: record, remove: list<string>> {
  if $nu.os-info.name != "linux" or (which systemctl | is-empty) {
    return { set: {} remove: [] }
  }

  let manager_env = systemctl --user show-environment | complete
  if $manager_env.exit_code != 0 {
    return { set: {} remove: [] }
  }

  let env_vars = $manager_env.stdout
    | lines
    | parse --regex "^(?<key>[A-Za-z_][A-Za-z0-9_]*)=(?<value>.*)$"
    | update value {
      let original = $in
      let replaced = $original | str replace --regex "^\\$'(.*)'$" '$1'
      if $replaced == $original {
        $original
      } else {
        $replaced | str replace --regex --all '\\(.)' {|c|
          match $c {
            '\' => '\'
            "'" => "'"
            'n' => "\n"
            'r' => "\r"
            't' => "\t"
            '0' => "\0"
            $other => {
              use std assert
              assert false $"unrecognized escape sequence replace '\\($other)'"
            }
          }
        }
      }
    }
    | reduce --fold {} {|it, acc| $acc | insert $it.key $it.value }

  if $set_editor != null and $env_vars.EDITOR? != $set_editor {
    print --stderr ([
      $"warning: user `systemctl` environment's `EDITOR` didn't match, setting it to match"
      $"  expected: ($set_editor | to nuon)"
      $"  actual: ($env_vars.EDITOR? | to nuon)"
    ] | str join "\n")
    systemctl --user set-environment $'EDITOR=($set_editor)'
  }
  let env_vars = $env_vars | reject EDITOR?

  const MUST_BE_REMOVED_IF_NOT_REPLACED = [
    DISPLAY
    SSH_AUTH_SOCK
    WAYLAND_DISPLAY
    XAUTHORITY
    XDG_CURRENT_DESKTOP
    XDG_SESSION_DESKTOP
    XDG_SESSION_TYPE
  ]

  {
    set: $env_vars
    remove: ($MUST_BE_REMOVED_IF_NOT_REPLACED | where { $in not-in $env_vars })
  }
}
