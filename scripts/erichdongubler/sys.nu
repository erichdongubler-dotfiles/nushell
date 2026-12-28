# Return a list of ports currently bound on all adapters.
#
# Note determining ports to bind based off of this is subject to TOCTOU bugs.
export def "bound-ports" []: nothing -> list<int> {
  let platform = $nu.os-info.name
  match $platform {
    "macos" => {
      netstat -a -n -p tcp
        | lines
        | skip 1
        | str join "\n"
        | from ssv
        | get '(state)'
        | each { parse --regex '^.*\.(\d+)$' }
        | flatten
        | rename port
        | get port
        | each { into int }
    }
    "windows" => {
      netstat -aon
        | lines
        | skip 2
        | str join "\n"
        | from ssv
        | each {
          if PID not-in ($in | columns) {
            merge { State: null PID: $in.State }
          } else {}
        }
        | where State == LISTENING
        | update PID { into int }
        | get 'Local Address'
        | each { parse --regex '^.*\:(\d+)$' }
        | flatten
        | rename port
        | get port
        | each { into int }
    }
    "linux" => {
      # `ss` ships with iproute2 and is present on essentially every modern
      # distro; net-tools' `netstat` is deprecated and frequently absent.
      # `-l` = listening only (matches the Windows branch; drop it to also
      # report local ports of established connections, as macOS's -a does).
      let out = if not (which ss | is-empty) {
        ss -ltn | lines
      } else if not (which netstat | is-empty) {
        netstat -ltn | lines
      } else {
        error make --unspanned {
          msg: "neither `ss` nor `netstat` found; cannot enumerate bound ports"
        }
      }
      $out
      # Header lines and any non-matching row simply produce nothing.
      # Greedy \S+ cannot cross whitespace, so the port captured is the local
      # one (the peer address ends in `*` and has no digits after `:`).
      | each {|line| $line | parse --regex '\s\d+\s\d+\s\S+:(\d+)\s' }
      | flatten
      | get capture0
      | into int
    }
    _ => {
      error make --unspanned {
        msg: $"platform support not present for querying bound ports from `($platform)`"
      }
    }
  }
  | uniq
  | sort
}
