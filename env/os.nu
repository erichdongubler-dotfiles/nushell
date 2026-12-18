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
    PATH: $paths
  }

  {
    set: $env_vars
    remove: []
  }
}
