#!/usr/bin/env bats
# The command line, and the filters that come out of it.

setup() {
  export PATH="$BATS_TEST_DIRNAME/fake:$PATH"
  pathcap="$BATS_TEST_DIRNAME/unchecked"
  cd "$BATS_TEST_TMPDIR"
}

refused() { # MESSAGE ARGUMENTS...
  local message=$1
  shift
  run "$pathcap" "$@"
  [ "$status" -eq 2 ]
  [[ "$output" == *"$message"* ]]
}

@test "it wants to know what to record" {
  refused "Say what to record"
  refused "Say what to record" --for 3s
  refused "--all is everything" --all --port 80
}

@test "it takes only real ports, addresses, durations and sizes" {
  refused "0 is not a port" --port 0
  refused "65536 is not a port" --port 65536
  refused "80;id is not a port" --port '80;id'
  refused "example.com is not an IP address" --host example.com
  refused "256.1.1.1 is not an IP address" --host 256.1.1.1
  refused "is not an IP address" --host '1.1.1.1 or 1=1'
  refused "is not an IP address" --host 'fe80::1%eth0'
  refused "is not a duration" --port 1 --for soon
  refused "is not a duration" --port 1 --for 0
  refused "is not a size" --port 1 --max-size 5
  refused "is not the name of a kernel function" --port 1 --probe 'ip_*'
  refused "no source of names docket" --port 1 --names docket
  refused "https is not a port" --port 80,https
  refused "The most is 4GB" --port 1 --max-size 5GB
}

@test "it says which option is wrong" {
  refused "There is no option --prot" --prot 80
  refused "--port needs a value" --port
  refused "The value of --port is empty" --port=
  refused "--all takes no value" --all=1
  refused 'Do you mean --port 8080' 8080
  refused 'Do you mean --container web' web
  refused 'Use --port 8080.' --port 8080:80
}

@test "help and version work without root and without a scope" {
  run "$pathcap" --help
  [ "$status" -eq 0 ]
  [[ "$output" == *"--container web"* ]]
  run "$pathcap" --version
  [[ "$output" == pathcap\ * ]]
}

filters() {
  run "$pathcap" --names none --dry-run "$@"
  [ "$status" -eq 0 ]
}

@test "ports and hosts have to match both, and each list needs one" {
  filters --port 80 --port=0443 --host 192.0.2.1 --host fd00::1
  [[ "$output" == *"'(port 80 or port 443) and (host 192.0.2.1 or host fd00::1)'"* ]]
}

@test "several ports can be in one list" {
  filters -p "80, 443" -p53
  [[ "$output" == *"'port 80 or port 443 or port 53'"* ]]
}

@test "a dry run works without root" {
  ((EUID == 0)) || skip "the other tests are without root already"
  # Where everybody can read it.
  local one
  one=$(mktemp)
  "$BATS_TEST_DIRNAME/../scripts/bundle" > "$one"
  chmod 755 "$one"
  run setpriv --reuid 65534 --regid 65534 --clear-groups -- "$one" --port 80 --names none --dry-run -o /tmp/x.tar.gz
  rm "$one"
  [ "$status" -eq 0 ]
  [[ "$output" == *"put sudo in front"*" collect -c auto "* ]]
}

@test "a host alone is a filter of its own" {
  filters --host 192.0.2.1
  [[ "$output" == *"-f 'host 192.0.2.1'"* ]]
}

@test "everything has no filter" {
  filters --all
  [[ "$output" != *" -f "* ]]
}

@test "a dry run leaves nothing" {
  filters --port 80
  [ -z "$(ls -A)" ]
}

@test "the filters for bpf-ninja are in its language" {
  source "$BATS_TEST_DIRNAME/../lib/00-say.sh"
  source "$BATS_TEST_DIRNAME/../lib/10-options.sh"
  source "$BATS_TEST_DIRNAME/../lib/20-scope.sh"
  reset_options
  SCOPE_HOSTS=()
  [ "$(ninja_filter)" = eth ]
  PORTS=(80)
  [ "$(ninja_filter)" = "eth/vlan?/(ipv4|ipv6)/(tcp|udp) where tcp.sport == 80 or tcp.dport == 80 or udp.sport == 80 or udp.dport == 80" ]
  SCOPE_HOSTS=(fd00::1)
  [[ "$(ninja_filter)" == *") and (ipv6.src == fd00::1 or ipv6.dst == fd00::1)" ]]
  PORTS=()
  [ "$(ninja_filter)" = "eth/vlan?/(ipv4|ipv6) where ipv6.src == fd00::1 or ipv6.dst == fd00::1" ]
}

@test "a container is also behind its published ports" {
  source "$BATS_TEST_DIRNAME/../lib/00-say.sh"
  source "$BATS_TEST_DIRNAME/../lib/10-options.sh"
  source "$BATS_TEST_DIRNAME/../lib/20-scope.sh"
  reset_options
  SCOPE_HOSTS=(172.18.0.2)
  ENTRANCES=(8080)
  [ "$(retis_filter)" = "host 172.18.0.2 or port 8080" ]
  [ "$(ninja_filter)" = "eth/vlan?/(ipv4|ipv6)/tcp? where ipv4.src == 172.18.0.2 or ipv4.dst == 172.18.0.2 or tcp.sport == 8080 or tcp.dport == 8080" ]
  BEHIND=("53 172.18.0.9 5353 dns" "5300 172.18.0.9 5353 dns")
  PORTS=(53 5300)
  [ "$(retis_filter)" = "(port 53 or port 5300 or (host 172.18.0.9 and port 5353)) and (host 172.18.0.2 or port 8080)" ]
  BEHIND=()
  PORTS=(53)
  [ "$(retis_filter)" = "(port 53) and (host 172.18.0.2 or port 8080)" ]
  [[ "$(ninja_filter)" == "eth/vlan?/(ipv4|ipv6)/(tcp|udp) where "* ]]
}

@test "only addresses get into the filters" {
  source "$BATS_TEST_DIRNAME/../lib/10-options.sh"
  source "$BATS_TEST_DIRNAME/../lib/20-scope.sh"
  # Kubernetes can have names of DNS there.
  add_ways_in $'web address evil.example\nweb address 10.0.0.1\nweb address fd00::1'
  [ "${SCOPE_HOSTS[*]}" = "10.0.0.1 fd00::1" ]
}
