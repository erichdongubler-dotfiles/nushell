use std/log

use (path self './gh.nu') [GH_IDENT_RE, GH_OWNER_AND_REPO_RE]

const EFFECTIVE_WC_REVSET = "heads(@- | present(@ ~ (empty() & description(exact:''))))"

export def "advance" [
  bookmark: string@"nu-complete jj bookmark list"
] {
  jj bookmark move $bookmark --to $"($bookmark)+"
}

export def --wrapped "blame-stack" [
  --fileset: path,
  --fileset-pattern: oneof<nothing, string>@[
    "cwd"
    "file"
    "cwd-file"
    "glob"
    "cwd-glob"
    "root"
    "root-file"
    "root-glob"
  ] = null,
  --revisions (-r): string = 'immutable()..@',
  --template (-T): string = 'erichdongubler_log_compact',
  ...args
] {
  use std/log [] # set up `log` cmd. state

  let pattern_prefix = $fileset_pattern
    | each { $"($in):" }
    | default ""

  let revset = $"--revisions=($revisions) & files\(($pattern_prefix)($fileset | to nuon)\)"

  let args = [log $revset --template $template ...$args]

  log debug $"Running `jj ($args | each { to nuon } | str join ' ')`"
  jj ...$args
}

# Clone `upstream` and add `origin` as another repo, with the latter being treated as a fork.
#
# - `--upstream` must be of the format `<owner>/<repo>`.
# - `--origin` must be of the format `<owner>[/<repo>]`. If `repo` is omitted, then the same `repo`
#   name from `--upstream` is assumed.
export def --wrapped "git clone-contrib" [
  --upstream: oneof<string, nothing> = null,
  --origin: oneof<string, nothing> = null,
  # --fork: oneof<string, nothing> = null, # TODO: create fork on popular platforms :D
  destination: oneof<path, nothing> = null,
  ...clone_args,
] {
  use std/log [] # set up `log` cmd. state

  let upstream = $upstream
    | each {|upstream|
      if ($upstream =~ $'^($GH_OWNER_AND_REPO_RE)$') {
        return $'https://github.com/($upstream)'
      } else {
        error make {
          msg: "`--upstream` should be of the format `<owner>/<repo>`"
          span: (metadata $upstream).span
        }
      }
    }
    | default {
      error make --unspanned {
        msg: "no `--upstream` provided"
      }
    }

  let last_upstream_path_segment = $upstream
    | url parse
    | get path
    | split row '/'
    | reject 0
    | last
    | str replace --regex '.git$' ''

  log debug $"inferred repo name to be `($last_upstream_path_segment)`"

  let matches_single_gh_ident = {
    $in =~ $'^($GH_IDENT_RE)$'
  }

  let origin = $origin
    | each {|origin|
      if ($origin | do $matches_single_gh_ident) {
        return $'git@github.com:($origin)/($last_upstream_path_segment)'
      }
      if ($origin =~ $GH_OWNER_AND_REPO_RE) {
        return $'git@github.com:($origin)'
      } else {
        error make {
          msg: "`--upstream` should be of the format `<owner>[/<repo>]`"
          label: {
            span: (metadata $origin).span
          }
        }
      }
    }
    | default {
      log info "no `--origin` provided; cloning with only an `upstream` remote…"
    }

  let destination = $destination | default $last_upstream_path_segment

  jj git clone --remote upstream $upstream $destination ...$clone_args

  if $origin != null {
    cd $destination

    jj git remote add origin $origin

    jj config set --repo 'git.fetch' '["upstream", "origin"]'

    let bookmarks_at_trunk = (
      jj bookmark list --revisions 'trunk()' --template 'name ++ "\n"'
    ) | lines
    if ($bookmarks_at_trunk | length) == 1 {
      let trunk_bookmark_name = $bookmarks_at_trunk | first
      jj bookmark track --remote origin $trunk_bookmark_name
    } else {
      log warning "unable to determine which `origin` mainline bookmark to track"
    }

    jj git fetch
  }
}

export def "bookmark resolve" [
] {
  let template = '
    if(
      conflict &&
      self.added_targets().filter(|t| t).filter(|t| !t.hidden()).len() == 1,
      self.added_targets().filter(|t| t).filter(|t| !t.hidden()).map(|t| separate(" ", self.name(), t.commit_id().short()) ++ "\n")
    )
  '
  let conflicted_bookmarks_with_single_visible_added_target = (
    jj bookmark list --conflicted --quiet --template $template
      | lines
      | parse '{bookmark} {commit}'
  )
  for entry in $conflicted_bookmarks_with_single_visible_added_target {
    jj bookmark set $entry.bookmark --revision $entry.commit
  }
}

export alias "b resolve" = bookmark resolve

# An instrumented `commit` that auto-populates the first line with an autosquash-compatible message.
#
# NOTE: Like with most tooling, no effort is made to determine that the fixup commit applies
# cleanly.
export def "fixup" [
  --revisions (-r): string = "@-",
  # The revisions being "fixed up".
  --interactive (-i),
  # Open the hunk editor to select the changes to `commit`.
  --no-edit,
  # Do not open an editor; just populate the message with `jj fixup-line`.
] {
  mut args = []

  if $interactive {
    $args = $args | append ['--interactive']
  }

  if not $no_edit {
    # NOTE: Normally, `commit` opens an editor by default, but we're providing a `--message`, so we
    # have to explicitly ask for it.
    $args = $args | append ['--editor']
  }

  let fixup_line = jj fixup-line $revisions

  jj commit --message $fixup_line ...$args
}

# Run `gh pr view …` and `git fetch …` to create a branch locally for `pr_ish`.
export def "gh pr checkout" [
  # TODO: check this
  pr_ish: oneof<string, nothing> = null,
  --repo: oneof<string, nothing> = null,
  --force, # Whether the local copy of the PR's branch should be overwritten.
] {
  use std/log [] # set up `log` cmd. state

  mut args = []
  if $repo != null {
    $args = $args | append [--repo $repo]
  }

  load-env {
    GIT_DIR: (jj git root)
  }

  let pr_view = try {
    (
      gh pr view
        --json headRepositoryOwner,headRepository,headRefName,headRefOid
        $pr_ish
        ...$args
    )
  } catch {
    error make --unspanned {
      msg: "failed to fetch pull request metadata; maybe the ref. or auth. are incorrect?"
    }
  }
  let pr_view = $pr_view | from json

  let branch_name = $pr_view.headRefName
  let head_commit = $pr_view.headRefOid
  let repo = $pr_view.headRepository.name
  let owner = $pr_view.headRepositoryOwner.login

  load-env {
    GIT_WORK_TREE: (jj workspace root)
  }

  let bin = 'git'
  let args = [
    fetch
    $'https://github.com/($owner)/($repo).git'
    $'($branch_name):($branch_name)'
    ...(if $force { ['--force'] } else { [] })
  ]
  log info $"Running `([$bin ...$args] | str join ' ')`"
  run-external $bin ...$args

  jj git import
  jj new $head_commit
}

export def "gh pr push" [
  # TODO: check this
  pr_ish: oneof<string, nothing> = null,
  --repo: oneof<string, nothing> = null,
] {
  use std/log [] # set up `log` cmd. state

  mut args = []
  if $repo != null {
    $args = $args | append [--repo $repo]
  }

  load-env {
    GIT_DIR: (jj git root)
  }

  let pr_view = try {
    (
      gh pr view
        --json headRepositoryOwner,headRepository,headRefName
        $pr_ish
        ...$args
    )
  } catch {
    error make --unspanned {
      msg: "failed to fetch pull request metadata; maybe the ref. or auth. are incorrect?"
    }
  }
  let pr_view = $pr_view | from json

  let branch_name = $pr_view.headRefName
  let repo = $pr_view.headRepository.name
  let owner = $pr_view.headRepositoryOwner.login
  let local_branch_rev = jj rev-parse $branch_name

  load-env {
    GIT_WORK_TREE: (jj workspace root)
  }

  let bin = 'git'
  let args = [
    push
    --force
    $'git@github.com:($owner)/($repo).git'
    $'($local_branch_rev):($branch_name)'
  ]
  log info $"Running `([$bin ...$args] | str join ' ')`"
  run-external $bin ...$args
}

export def "hoist" [
  --revisions(-r): string,
  --before(-B): string = "@",
] {
  if $revisions == null {
    error make --unspanned {
      msg: "no `--revisions` specified"
    }
  }
  jj rebase --revisions $revisions --before $"roots\(immutable\(\)..\(($before)\)\)"
}

def "nu-complete blame-stack fileset pattern" [] {
  [
    "cwd"
    "file"
    "cwd-file"
    "glob"
    "cwd-glob"
    "root"
    "root-file"
    "root-glob"
  ]
}

# NOTE: This is `export`ed for the sake of `CTRL + G` completion.
export def "nu-complete jj bookmark list" [] {
  jj bookmark list --quiet --template 'name ++ "\n"' | lines | uniq
}

export def "nu-complete jj workspace create add-options" [buffer: string] {
  let base_cmd = 'jj workspace add '
  $'($base_cmd)($buffer)'
    | commandline complete --detailed
    | select value description?
}

# `jj split` a revision, then `jj restring` it--that is, put it "after" the current change's
# immutable roots.
#
# Particularly useful for breaking a change out into its own.
export def "peel" [
  --before(-B): oneof<string, nothing> = null,
  # Forwarded to `jj restring`.
  --interactive(-i),
  # Forwarded to `jj split`.
  --revision(-r): string = '@',
  # Forwarded to `jj split`.
  ...paths: path,
  # Forwarded to `jj split`.
] {
  let revisions = (
    jj log --revision $revision --template 'change_id ++ "\n"' --no-graph
  ) | lines

  let revision = match ($revisions | length) {
    1 => {
      $revisions | first --strict
    }
    $count => {
      error make {
        msg: $"expected 1 revision; got revision\(($count)\) instead"
        labels: [
          {
            text: ""
            span: (metadata $revision).span
          }
        ]
      }
    }
  }

  mut options = []

  if $interactive {
    $options = $options | append ['--interactive']
  }

  jj split --revision $revision ...$options ...$paths

  # NOTE: The first revision is the one where selected hunks go, which keeps the same change ID we
  # resolved before.
  restring --revisions $revision --before $before
}

export def "promote" [
  --revisions(-r): string = (["immutable()..(" $EFFECTIVE_WC_REVSET ")"] | str join),
  --after-common-linear-root=true,
] {
  let straggler_revset = ([
    "roots(reachable(" $revisions ", mutable()) ~ (immutable()..(" $revisions ")))"
  ] | str join)

  jj rebase --source $straggler_revset --after $"heads\(($revisions)\)"
}

const REVERSI_SQUASH_EXPECTED_VALUES = ["neither" "start" "end" "both"]

# Creates a new revert of either `@` (if not empty) or `@-`, optionally rebasing siblings of the
# reverted change on top of the reversion.
export def "reversi" [
  --rebase-revisions: oneof<nothing, string> = null,
  # Choose revisions to automatically rebase onto the reversed change.
  # TODO: Completion?
  --squash: string@$REVERSI_SQUASH_EXPECTED_VALUES = "both",
  # How to handle squashing of the start change and its reversed end.
] {
  use std/log [] # set up `log` cmd. state

  mut squash_start = false
  mut squash_end = false
  match $squash {
    "neither" => {}
    "start" => {
      $squash_start = true
    }
    "end" => {
      $squash_end = true
    }
    "both" => {
      $squash_start = true
      $squash_end = true
    }
    $other => {
      error make {
        msg: ([
          $"expected one of ($REVERSI_SQUASH_EXPECTED_VALUES | to nuon) for `--squash`, "
          $"got ($squash | to nuon)"
        ] | str join)
        labels: [{
          span: (metadata $squash).span
          text: ''
        }]
      }
    }
  }

  let resolve_revset_change_ids = {|revset|
    (
      jj log
        --quiet
        --ignore-working-copy
        --no-integrate-operation
        --revision $revset
        --template 'json(change_id) ++ "\n"'
        --no-graph
    ) | from json --objects
  }

  let nonempty_wc_or_parents_revset = 'exactly(heads((@ | @-) ~ (@ & empty() & description(""))), 1)'
  let change_to_revert = do $resolve_revset_change_ids $nonempty_wc_or_parents_revset
    | first --strict
  # let nonempty_wc_or_parents_revset = 'heads((@ | @-) ~ (@ & empty() & description("")))'
  # let nonempty_wc_or_parents = do $resolve_revset_change_ids $nonempty_wc_or_parents_revset
  # let change_to_revert = if ($nonempty_wc_or_parents | length) == 1 {
  #   $nonempty_wc_or_parents | first --strict
  # } else {
  #   error make {
  #     msg: ([
  #       $"revset `($nonempty_wc_or_parents_revset)` "
  #       "resolves to more than one change, which doesn't make sense"
  #     ] | str join)
  #   }
  # }

  # NOTE: Resolve a user-specified `--rebase-revisions` before we do something that might change
  # the meaning of short change IDs.
  let rebase_revisions = $rebase_revisions | default {
    let make_siblings_revset = { $"($in)-+ ~ ($in)" }
    $nonempty_wc_or_parents_revset | do $make_siblings_revset
  }
  let resolved_rebase_revisions = do $resolve_revset_change_ids $rebase_revisions
  log info $"rebasing ($resolved_rebase_revisions | to nuon --no-commas)"

  jj new --quiet $change_to_revert

  jj revert --quiet --revisions $change_to_revert --before '@'
  jj describe --quiet '@-' --message ''

  (
    jj rebase
      --quiet
      --source ($resolved_rebase_revisions | str join ' | ')
      --onto '@-'
  )

  if $squash_start {
    jj squash --quiet --revision '@--'
  }

  if $squash_end {
    jj abandon --quiet --restore-descendants '@-'
    jj abandon --quiet '@' # …because `--restore-descendants` changed it.
  }

  # TODO: diagnostic output?
}

# Rebases the specified revisions to be parents `@` and children of the first immutable commits in
# `@`'s lineage.
export def "restring" [
  # TODO: make singular
  --revisions(-r): oneof<string, nothing> = null,
  --before(-B): oneof<string, nothing> = null,
] {
  let before = $before | default '@'
  let after = $"roots\(immutable\(\)..\(($before)\)\)-"
  jj rebase --revision $revisions --before $before --after $after
}

export def "util gen-completions nushell" [] {
  jj util completion nushell o> $'($nu.default-config-dir)/autoload/jj-completion.nu'
}

def "wc-is-empty" []: nothing -> bool {
  jj log --no-graph --revisions '@' --template "self.empty()" | into bool
}

# Delete the current workspace and its files, `cd`'ing to this workspace's parent (if it exists).
export def "workspace abandon" --env [] {
  let cwd_workspace = (workspace roots).cwd_workspace
  if $cwd_workspace.name == 'default' {
    error make --unspanned {
      msg: "abandoning `default` is not supported"
    }
  }

  jj workspace forget $cwd_workspace.name
  cd ([$cwd_workspace.root '..'] | path join)
  rm -r $cwd_workspace.root
}

# Conveniently create a workspace using `jj workspace add`.
#
# See flags for more description of conveniences.
#
# NOTE: Options are based on `jj` 0.46.0.
export def "workspace create" --env --wrapped [
  --no-change-cwd,
  # Don't change CWD to the new workspace.
  --name: oneof<string, nothing> = null,
  # The name of the workspace to create.
  #
  # If unspecified, it uses the first fallback that succeeds, tried in the following order:
  #
  # 1. If the `ZELLIJ_SESSION_NAME` environment variable is available, use it,  stripping
  #    `<default-workspace-root-dir-name>-` from the start, if present.
  --parent-dir: oneof<directory, nothing> = null,
  # The directory in which the new workspace should be placed.
  #
  # If unspecified, the parent of root directory of the current repo (i.e., `jj workspace root`) is
  # used.
  --sparse-patterns-set: list<path> = [],
  # The set of sparse patterns to add when `--sparse-patterns` is set to `copy` or `empty`.
  #
  # A convenience for calling `jj sparse set --add …` for each path under the hood.
  ...args: string@"nu-complete jj workspace create add-options",
  # Additional forwarded to the initial `jj workspace add…` command.
] {
  use std/assert
  use std/log [] # set up `log` cmd. state

  let specified_parent_dir = $parent_dir

  let default_workspace_dir_name = (workspace roots).items
    | where name == 'default'
    | first --strict
    | get root
    | path basename

  let strip_prepended_default_parent_dir_name = {||
    (
      str replace --regex
        ([
          '^'
          ($default_workspace_dir_name | str escape-regex)
          '-(.+)'
        ] | str join)
        '$1'
    )
  }
  let prepend_default_parent_dir_name = {||
    $'($default_workspace_dir_name)-($in)'
  }

  let name = $name
    | default {
      let env_var_name = 'ZELLIJ_SESSION_NAME'
      let zellij_session_name = $env
        | get --optional $env_var_name
        | do $strip_prepended_default_parent_dir_name
      if $zellij_session_name == null {
        log debug $"tried to infer `--name` from `$env.($env_var_name)`, but it was undefined"
      } else {
        log info $"inferred `--name` from `$env.($env_var_name)`: ($zellij_session_name)"
      }
      $zellij_session_name
    }
    | default {
      error make --unspanned {
        msg: "`--name` was not provided, and no fallbacks yielded a value"
      }
    }

  let parent_dir = $specified_parent_dir | default { jj workspace root | path dirname }

  if $parent_dir == "" {
    mut msg: oneof<string, nothing> = null
    mut hints: oneof<list<string>, nothing> = null
    mut span = null

    if $specified_parent_dir == null {
      $msg = "inferred `--parent-dir` value came up empty"
      $hints = [
        ([
          "`--parent-dir` was unspecified, so this path was inferred: "
          $parent_dir
        ] | str join)
        "you can probably resolve this by explicitly specifying `--parent-dir`"
      ]
    } else {
      $msg = "`--parent-dir` cannot be an empty string"
      $span = ($specified_parent_dir | metadata).span
    }

    error make {
      msg: $msg
      label: {
        span: $span
      }
      help: ($hints | str join "\n\n")
    }
  }
  assert ($parent_dir != "") "internal error: no `$dir` specified"

  let dir = [$parent_dir ($name | do $prepend_default_parent_dir_name)] | path join

  ^jj workspace add --name $name $dir ...$args
  # NOTE: `jj workspace add` should have informed the user of the end of this step already.

  cd $dir

  if ($sparse_patterns_set | is-not-empty) {
    let patterns_args = $sparse_patterns_set | each --flatten { ['--add' $in] }
    jj sparse set ...$patterns_args
  }

  if $no_change_cwd {
    cd -
  }
}

def "workspace roots" [
]: nothing -> record<cwd_workspace: record<name: string, root: directory>, items: table<name: string, root: oneof<nothing, directory>>> {
  let root = jj workspace root
  let workspace_list = jj workspace list --template 'json({"name" => name, "root" => root}) ++ "\n"'
    | from json --objects
  {
    cwd_workspace: {
      name: (
        $workspace_list
          | where root == $root
          | first
          | get --optional name
          | default 'default'
      )
      root: $root
    }
    items: $workspace_list
  }
}

export def "workspace fix-root-path" [
] {
  use std/assert
  use std/log

  try {
    log info "attempting to get the root path for the `default` workspace …"
    jj workspace root --name default
    log info "no problematic root path found for `default`"
    exit 1
  } catch {
    log debug "problematic root path found, proceeding"
  }

  log debug "confirming we're in the `default` workspace…"
  let workspace_roots = workspace roots
  let cwd_workspace = $workspace_roots.cwd_workspace
  if $cwd_workspace.name != 'default' {
    error make --unspanned {
      msg: 'CWD not currently in the `default` repo, bailing'
    }
  }
  log debug "confirmed we're in the `default` workspace"
  let default_workspace_entry = $workspace_roots.items | where name == 'default' | first --strict
  assert ($default_workspace_entry.root == '' or $default_workspace_entry.root == null) "the `default` workspace has a recorded `root` already, bailing"
  assert ($cwd_workspace.root != null) ""

  let index_file_path = '.jj/repo/workspace_store/index'
  log debug $"writing fix to `default` workspace's `($index_file_path)`…"
  cd $cwd_workspace.root
  mkdir ($index_file_path | path dirname)
  "\x0a\x11\x0a\x07default\x12\x06../../" o>> $index_file_path

  log info $"wrote fix to: ($index_file_path | path expand)"
}

# Push new (randomized) bookmark(s) for heads of the provided revisions.
export def "yeet" [
  --revisions (-r): string = $EFFECTIVE_WC_REVSET,
  # Revision(s) to push.
  #
  # The name is plural to be consistent with other CLIs.
  --allow-empty-description,
  # Forwards to `jj git push …`.
  --dry-run,
  # Forwards to `jj git push …`.
] {
  (
    yeet push
      --revisions $revisions
      --allow-empty-description=$allow_empty_description
      --dry-run=$dry_run
  )
}

# Push all unsync'd work with random branch names.
#
# A convenience wrapper for `yeet` that attempts to push all unsynchronized work found via the
# following revset:
#
# ```
# mutable() ~ ancestors(remote_bookmarks()) ~ (working_copies() & empty() & description(exact:""))
# ```
export def "yeet all" [
  --allow-empty-description,
  # Forwards to `jj git push …`.
  --dry-run,
  # Forwards to `jj git push …`.
] {
  (
    yeet push
      --revisions 'mutable() ~ ancestors(remote_bookmarks()) ~ (working_copies() & empty() & description(exact:""))'
      --allow-empty-description=$allow_empty_description
      --dry-run=$dry_run
  )
}

def "yeet push" [
  --revisions: oneof<string, nothing> = null,
  --allow-empty-description,
  # Forwards to `jj git push …`.
  --dry-run,
  # Forwards to `jj git push …`.
] {
  use erichdongubler/random
  (
    jj log
      --revisions (['heads(' $revisions ')' ] | str join)
      --no-graph
      --template 'change_id.shortest() ++ "\n"'
  )
    | lines
    | each --flatten {|change_id|
      let name = $"erichdongubler-push-(random phrase | str join '-')"
      [
        '--named'
        $"($name)=($change_id)"
      ]
    }
    | if $allow_empty_description {
      $in | prepend ['--allow-empty-description']
    } else {
      $in
    }
    | if $dry_run {
      $in | prepend ['--dry-run']
    } else {
      $in
    }
    | jj git push ...$in
}
