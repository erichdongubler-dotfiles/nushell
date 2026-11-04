export const ENV_DIR = path self './env/mod.nu'

use $ENV_DIR os init-os-env
let { $set, $remove } = init-os-env
$set | load-env
hide-env --ignore-errors ...$remove
hide init-os-env

let init_jobs = [
  {
    use $ENV_DIR atuin init-atuin
    init-atuin
  }
  {
    use $ENV_DIR mise init-mise
    init-mise
  }
  {
    use $ENV_DIR mise gen-completions-mise
    gen-completions-mise
  }
  {
    use $ENV_DIR zoxide init-zoxide
    init-zoxide
  }
  {
    use $ENV_DIR starship init-starship
    init-starship
  }
  {
    use $ENV_DIR starship gen-completions-starship
    gen-completions-starship
  }
]
# NOTE: Catch errors inside each job, so that one failing job doesn't discard the others' env. vars.
# (`par-each` would otherwise yield the error as an `error` _value_, which gets raised as soon as
# it's consumed, while other jobs might still be running.)
let init_results = $init_jobs
  | par-each --threads ($init_jobs | length) {|job|
    try {
      {
        env: (do $job)
      }
    } catch {|e|
      {
        error: {
          details: $e.details
          span: (metadata $job).span
        }
      }
    }
  }
$init_results
  | get --optional env
  | compact
  | reduce --fold {} {|env_vars, acc| $acc | merge $env_vars }
  | reject --optional PWD
  | load-env
let init_errors = $init_results | get --optional error | compact
if ($init_errors | is-not-empty) {
  error make {
    msg: $'($init_errors | length) of ($init_jobs | length) init jobs failed'
    labels: ($init_errors | each {|e| { text: 'this job failed', span: $e.span } })
    inner: ($init_errors | get details)
  }
}

export const SCRIPTS_DIR = ($nu.config-path | path dirname | path join scripts)
# NOTE: No need to `mkdir` or `touch …/mod.nu` here, since this should be created by my dotfiles
# history.
