#!/usr/bin/env bats
# A whole recording, with a stand-in for retis. It needs root, and Perl or
# Python for the cookies. The case for Docker needs a Docker that runs.

setup() {
  ((EUID == 0)) || skip "needs root"
  export PATH="$BATS_TEST_DIRNAME/fake:$PATH"
  export FAKE_LOG="$BATS_TEST_TMPDIR/arguments"
  pathcap="$BATS_TEST_DIRNAME/unchecked"
  export PATHCAP_TEST_WORKSPACES="$BATS_TEST_TMPDIR/work"
  mkdir "$BATS_TEST_TMPDIR/out" "$PATHCAP_TEST_WORKSPACES"
  cd "$BATS_TEST_TMPDIR/out"
}

teardown() {
  [[ $BATS_TEST_DESCRIPTION == Docker:* ]] && docker version > /dev/null 2>&1 || return 0
  docker rm -f pathcap-web pathcap-side pathcap-host pathcap-short
  docker network rm pathcap-test
}

manifest() { tar -xzOf result.tar.gz recording.json | jq -er "$1"; }

nothing_left() {
  ! pgrep -f "$BATS_TEST_DIRNAME/fake/retis" && [ -z "$(ls -A "$PATHCAP_TEST_WORKSPACES")" ]
}

# Starts a recording with these arguments, and waits until it records.
start() {
  "$pathcap" -o result.tar.gz "$@" 2> log &
  pid=$!
  for _ in $(seq 100); do grep -q "Now make" log && return; sleep 0.1; done
  cat log
  return 1
}

# A stand-in for docker that runs the script $1.
fake_docker() {
  mkdir "$BATS_TEST_TMPDIR/bin"
  printf '#!/usr/bin/env bash\n%s\n' "$1" > "$BATS_TEST_TMPDIR/bin/docker"
  chmod +x "$BATS_TEST_TMPDIR/bin/docker"
  PATH="$BATS_TEST_TMPDIR/bin:$PATH"
}

@test "one file has everything" {
  run "$pathcap" --port 80 --names process --for 1 -o result.tar.gz
  [ "$status" -eq 0 ]
  [ "$(tar -tzf result.tar.gz | head -n 1)" = recording.json ]
  [ "$(manifest '.format + " " + (.version | tostring) + " " + .stopped_by')" = "pathcap 1 time" ]
  [ "$(manifest .host_namespace.inode)" = "$(stat -Lc %i /proc/self/ns/net)" ]
  [ "$(manifest '.files[] | select(.kind == "retis") | .tool_version')" = v9.9.9 ]
  # Every file is in the manifest.
  [ "$(manifest '.files[].path' | sort)" = "$(tar -tzf result.tar.gz | grep -v recording.json | sort)" ]
  [ "$(stat -c %a result.tar.gz)" = 600 ]
  nothing_left
}

@test "the file belongs to who used sudo" {
  chmod 755 "$BATS_TEST_TMPDIR" "$BATS_TEST_TMPDIR/.." "$BATS_TEST_TMPDIR/../.."
  chown 1234:1235 .
  SUDO_UID=1234 SUDO_GID=1235 run "$pathcap" --port 80 --names none --for 1 -o result.tar.gz
  [ "$(stat -c %u:%g:%a result.tar.gz)" = 1234:1235:600 ]
}

@test "with sudo, root can still save where only root may" {
  SUDO_UID=1234 SUDO_GID=1235 run "$pathcap" --port 80 --names none --for 1 -o result.tar.gz
  [ "$(stat -c %u:%g result.tar.gz)" = 0:0 ]
}

@test "it never replaces a file, and keeps what it could not save" {
  echo mine > result.tar.gz
  run "$pathcap" --port 80 --names none --for 1 -o result.tar.gz
  [ "$status" -eq 1 ]
  [[ "$output" == *"Nothing was recorded"* ]]
  rm result.tar.gz
  ln -s elsewhere result.tar.gz
  run "$pathcap" --port 80 --names none --for 1 -o result.tar.gz
  [ "$status" -eq 1 ]
  rm result.tar.gz
  run "$pathcap" --port 80 --names none --for 1 -o "$PWD/"
  [[ "$output" == *"is a folder"* ]]

  start --port 80 --names none
  echo mine > result.tar.gz
  kill -TERM "$pid"
  ! wait "$pid"
  [ "$(cat result.tar.gz)" = mine ]
  local left
  left=$(sed -n 's/^What was recorded is still in \(.*\), for root.$/\1/p' log)
  [ -s "$left/retis.data" ]
  # The next one says that it is there.
  run "$pathcap" --port 80 --names none --for 1 -o other.tar.gz
  [[ "$output" == *"could not save"*"rm -r ${left%/files}"* ]]
}

@test "it saves although who reads its messages is gone" {
  mkfifo messages
  sleep 1000 < messages &
  local reader=$!
  "$pathcap" --port 80 --names none -o result.tar.gz 2> messages &
  local pid=$!
  for _ in $(seq 100); do pgrep -f "$BATS_TEST_DIRNAME/fake/retis" > /dev/null && break; sleep 0.1; done
  sleep 1
  kill "$reader"
  kill -TERM "$pid"
  wait "$pid"
  manifest .version
  nothing_left
}

@test "Ctrl-C before it records leaves nothing" {
  FAKE_RETIS=slow "$pathcap" --port 80 --names none -o result.tar.gz 2> log &
  local pid=$!
  for _ in $(seq 100); do grep -q Starting log && break; sleep 0.1; done
  sleep 0.3
  kill -TERM "$pid"
  ! wait "$pid"
  [ ! -e result.tar.gz ]
  nothing_left
}

@test "it says why retis did not start" {
  FAKE_RETIS=broken run "$pathcap" --port 80 --names none -o result.tar.gz
  [ "$status" -eq 1 ]
  [[ "$output" == *"Could not do it"* ]]
  [ ! -e result.tar.gz ]
  nothing_left
}

# A stand-in for Docker with a node of kind, which has one pod.
fake_kind() {
  fake_docker '
    case "$*" in
      *"exec 0a1b crictl pods"*) echo ab1 ;;
      *"exec 0a1b crictl inspectp"*) printf "%s\x1f" ab1 2026-12-28T11:36:38Z /run/netns/nowhere shop/web 10.244.1.4 - ;;
      *Privileged*) echo "0a1b '"$$"' true" ;;
      *label=io.x-k8s.kind.cluster*) echo 0a1b ;;
      events*) exec sleep 15 ;;
    esac'
}

@test "what looks for pods ends with pathcap" {
  fake_kind
  FAKE_RETIS=broken run "$pathcap" --port 80 -o result.tar.gz
  [ "$status" -eq 1 ]
  sleep 2.5
  ! pgrep -f "$pathcap"
  nothing_left

  start --port 80
  kill -KILL "$pid"
  sleep 3
  ! pgrep -f "$pathcap"

  # Any image can say that it is a node, but not that it is privileged.
  sed -i 's/ true"/ false"/' "$BATS_TEST_TMPDIR/bin/docker"
  run "$pathcap" --port 80 --dry-run
  [[ "$output" != *kubernetes* ]]
}

@test "it saves what there is if retis ends by itself" {
  FAKE_RETIS=dies run "$pathcap" --port 80 --names none -o result.tar.gz
  [ "$status" -eq 1 ]
  [[ "$output" != *"no packet matched"* ]]
  [ "$(manifest .stopped_by)" = failure ]
  [[ "$(manifest '.warnings[0]')" == *"Error: gone"* ]]
}

@test "it says when something killed retis" {
  start --port 80 --names none
  pkill -KILL -f "$BATS_TEST_DIRNAME/fake/retis"
  ! wait "$pid"
  [[ "$(manifest '.warnings[0]')" == "retis was stopped by the signal KILL. Was there too little memory?" ]]
  nothing_left
}

@test "it stops when there is too much" {
  FAKE_RETIS=busy run "$pathcap" --port 80 --names none --max-size 1MB -o result.tar.gz
  [ "$(manifest .stopped_by)" = size ]
  [[ "$(manifest '.warnings[0]')" == *"--max-size"* ]]
}

@test "it says how much retis lost" {
  FAKE_LOST=17 run "$pathcap" --port 80 --names none --for 1 -o result.tar.gz
  [[ "$(manifest '.warnings[0]')" == *"lost 17 records"* ]]
}

@test "it says what a pathcap that was killed left behind, but not what is in use" {
  start --port 80 --names none
  run "$pathcap" --port 80 --names none --for 1 -o other.tar.gz
  [[ "$output" != *"was killed"* ]]
  pgrep -f "$BATS_TEST_DIRNAME/fake/retis"
  kill -KILL "$pid"
  sleep 1
  ! pgrep -f "$BATS_TEST_DIRNAME/fake/retis"
  run "$pathcap" --port 80 --names none --for 1 -o another.tar.gz
  [[ "$output" == *"was killed, or could not save"*"sudo rm -r $(ls -d "$PATHCAP_TEST_WORKSPACES"/.pathcap-*)"* ]]
}

@test "it says how often packets were seen where" {
  source "$BATS_TEST_DIRNAME/../lib/60-record.sh"
  WORK=$BATS_TEST_TMPDIR HOST_INODE=1
  mkdir "$WORK/files"
  {
    printf 'docker\tcontainer\tx\t7\t70\t1\t"web"\t{}\n'
    printf 'docker\tcontainer\tx\t7\t70\t1\t"web"\t{}\n'
    printf 'docker\tcontainer\ty\t7\t70\t1\t"side"\t{}\n'
    printf 'process\tprocess\ty\t7\t70\t1\t"nginx"\t{}\n'
    # The kernel used the number again.
    printf 'docker\tcontainer\tz\t7\t71\t1\t"later"\t{}\n'
  } > "$WORK/names.tsv"
  {
    printf '{"netns":{"cookie":%s}}\n' '1,"inum":1' '70,"inum":7' '70,"inum":7' '71,"inum":7' '9,"inum":9' '70,"inum":7'
  } > "$WORK/files/retis.data"
  [ "$(count_places | sed 's/^ *//')" = "3  web, side
1  a namespace without a name (9)
1  later
1  this computer" ]
}

@test "it says when a container got a new address" {
  source "$BATS_TEST_DIRNAME/../lib/00-say.sh"
  source "$BATS_TEST_DIRNAME/../lib/20-scope.sh"
  WORK=$BATS_TEST_TMPDIR SCOPE_HOSTS=(172.18.0.2) CHOSEN=("web 172.18.0.2")
  {
    printf 'docker\tcontainer\tx\t7\t-\t1\t"web"\t{"id":"x","addresses":["172.18.0.2"]}\n'
    printf 'docker\tcontainer\ty\t8\t-\t2\t"web"\t{"id":"y","addresses":["172.18.0.5","fd00::5"]}\n'
    printf 'docker\tcontainer\tz\t9\t-\t2\t"db"\t{"id":"z","addresses":["172.18.0.6"]}\n'
  } > "$WORK/names.tsv"
  : > "$WORK/names.ended"
  warn_about_new_addresses
  [ "${#WARNINGS[@]}" -eq 2 ]
  [[ "${WARNINGS[0]}" == *"172.18.0.5"* && "${WARNINGS[1]}" == *"fd00::5"* ]]

  # Also of one behind a port, and of a pod, which gets a new name.
  SCOPE_HOSTS=() CHOSEN=() BEHIND=("8080 172.18.0.6 80 db" "31000 10.244.1.4 80 shop/web")
  WARNINGS=()
  printf 'docker\tcontainer\tw\t9\t-\t2\t"db"\t{"addresses":["172.18.0.7"]}\n' >> "$WORK/names.tsv"
  printf 'kubernetes\tpod\tp\t9\t-\t2\t"web-1"\t{"addresses":["10.244.1.4"]}\n' >> "$WORK/names.tsv"
  printf 'kubernetes\tp\t5\n' > "$WORK/names.ended"
  warn_about_new_addresses
  [ "${#WARNINGS[@]}" -eq 2 ]
  [[ "${WARNINGS[0]}" == *"db started again"*"172.18.0.7"* && "${WARNINGS[1]}" == *"The pod web-1 ended"* ]]
}

@test "a container that started again has an end for each life" {
  source "$BATS_TEST_DIRNAME/../lib/00-say.sh"
  source "$BATS_TEST_DIRNAME/../lib/40-names.sh"
  WORK=$BATS_TEST_TMPDIR
  printf 'docker\tcontainer\tx\t%s\t-\t%s\t"web"\t{}\n' 7 10 8 30 9 50 > "$WORK/names.tsv"
  printf 'docker\tx\t%s\n' 40 20 > "$WORK/names.ended"
  [ "$(names_json | jq -c '[.[] | [.from, .until]]')" = '[["10","20"],["30","40"],["50",null]]' ]
}

@test "somebody else can neither take the result nor hold it up" {
  start --port 80 --names none
  mkfifo result.tar.gz
  kill -TERM "$pid"
  for _ in $(seq 50); do kill -0 "$pid" 2> /dev/null || break; sleep 0.1; done
  ! kill -0 "$pid"
  grep -q "could not write" log
  [ -p result.tar.gz ]
  [ "$(ls -A)" = "$(printf 'log\nresult.tar.gz')" ]
}

@test "a process with the same number on another computer has no say" {
  sleep 15 3>&- &
  local other=$!
  fake_docker '
    case "$*" in
      *inspect*) printf "%s\x1f" 0123456789ab '"$other"' "\"\"" "\"2026-01-01T00:00:00Z\"" "" /remote; echo "{}" ;;
      *"ps -q"*) echo 0123456789ab ;;
      events*) exec sleep 15 ;;
    esac'
  run "$pathcap" --port 80 --names docker --for 1 -o result.tar.gz
  kill "$other"
  [ "$(manifest '.names | length')" = 0 ]
  [[ "$(manifest '.warnings[]')" == *"Docker run on another computer"* ]]
}

@test "a name finds its records by the number if either has no cookie" {
  source "$BATS_TEST_DIRNAME/../lib/60-record.sh"
  WORK=$BATS_TEST_TMPDIR HOST_INODE=1
  mkdir "$WORK/files"
  printf 'docker\tcontainer\tx\t7\t%s\t1\t"%s"\t{}\n' 70 web 70 side 71 later > "$WORK/names.tsv"
  printf '{"netns":{"inum":7}}\n' > "$WORK/files/retis.data"
  [ "$(count_places | sed 's/^ *//')" = "1  later" ]
  # Without Perl and Python, the names have none.
  printf '{"netns":{"cookie":80,"inum":8}}\n{"netns":{"cookie":72,"inum":7}}\n' > "$WORK/files/retis.data"
  printf 'docker\tcontainer\tx\t8\t-\t1\t"api"\t{}\n' >> "$WORK/names.tsv"
  [ "$(count_places | sed 's/^ *//' | sort)" = $'1  a namespace without a name (7)\n1  api' ]
}

@test "retis in a container ends too if only docker run is killed" {
  fake_docker 'echo "$1 $2" >> '"$BATS_TEST_TMPDIR"'/calls
    [[ $1 == run ]] && echo "4 probe(s) loaded" && exec -a fake-docker-run sleep 15; exit 0'
  start --port 80 --names none --retis-image some/image
  pkill -KILL -P "$pid" -f fake-docker-run
  ! wait "$pid"
  grep -qx 'rm -f' "$BATS_TEST_TMPDIR/calls"
}

@test "without an answer from Docker, it says so" {
  fake_docker 'echo "Cannot connect to the Docker daemon" >&2; exit 1'
  run "$pathcap" --port 80 --for 1 -o result.tar.gz
  [ "$status" -eq 0 ]
  [[ "$(manifest '.warnings[0]')" == *"Cannot connect to the Docker daemon"* ]]
  run "$pathcap" --container web --for 1 -o other.tar.gz
  [ "$status" -eq 1 ]
  [[ "$output" == *"can't look for the container web."*"Docker is here, but doesn't answer. It says: Cannot connect"* ]]
}

@test "it says when the events of Docker ended early" {
  fake_docker '[[ $1 == events ]] && exit 1; exit 0'
  run "$pathcap" --port 80 --for 1 -o result.tar.gz
  [[ "$(manifest '.warnings[]')" == *"docker stopped telling me"* ]]
}

@test "retis from an image gets one network, and the hint has all arguments" {
  fake_docker '[[ $1 == run ]] && echo "4 probe(s) loaded" && sleep 5; exit 0'
  run "$pathcap" --port 80 --names none --dry-run --nft --retis-image some/image
  [ "$(grep -o -- '--net ' <<< "$output" | wc -l)" -eq 1 ]
  [[ "$output" == *"--net host"* && "$output" == *"label=disable"* ]]
  run "$pathcap" --port 80 --container 'a b' --retis missing
  [[ "$output" == *"sudo $BATS_TEST_DIRNAME/unchecked --retis-image quay.io/retis/retis --port 80 --container 'a b'"* ]]
}

@test "a restarting container is only missed if it was never there" {
  source "$BATS_TEST_DIRNAME/../lib/00-say.sh"
  source "$BATS_TEST_DIRNAME/../lib/60-record.sh"
  WORK=$BATS_TEST_TMPDIR
  printf 'docker\tcontainer\tx\t7\t-\t1\t"late"\t{}\n' > "$WORK/names.tsv"
  printf 'late\nnever\nnever\n' > "$WORK/names.missed"
  warn_about_missed_names
  [[ "${WARNINGS[*]}" == *": never" ]]
}

@test "a dry run stays away from what somebody else put there" {
  mkdir "$PATHCAP_TEST_WORKSPACES/.pathcap-XXXXXXXX"
  "$pathcap" --port 80 --names none --dry-run
  [ -d "$PATHCAP_TEST_WORKSPACES/.pathcap-XXXXXXXX" ]
}

@test "names with odd characters stay whole" {
  source "$BATS_TEST_DIRNAME/../lib/00-say.sh"
  source "$BATS_TEST_DIRNAME/../lib/40-names.sh"
  WORK=$BATS_TEST_TMPDIR
  choose_namespace_reader
  : > "$WORK/names.ended"
  local name=$'a"b\\c\td\ne\001f\u3042 $(id) `id` %s'
  add_name netns netns x /proc/self/ns/net 5 "$name" '{}'
  end_name netns x 9
  [ "$(names_json | jq -r '.[0].name')" = $'a"b\\c\td\ne?f\u3042 $(id) `id` %s' ]
  [ "$(names_json | jq -r '.[0] | .from + " " + .until')" = "5 9" ]
  # Half of a character, as in the name of a process that was cut.
  [ "$(json_string $'worker-\xe3\x81')" = '"worker-"' ]
  # A terminal can take U+009B as the start of a command.
  [ "$(json_string $'\xc2\x9b2J\xc3\xa9')" = $'"?2J\xc3\xa9"' ]
}

@test "Docker: names, published ports, and who shares a network" {
  docker version > /dev/null 2>&1 || skip "needs Docker"
  local image=${PATHCAP_TEST_IMAGE:?an image with a program that sleeps} command=${PATHCAP_TEST_COMMAND:-sleep 1000}
  docker network create pathcap-test > /dev/null
  docker run -d --name pathcap-web --network pathcap-test -p 18080:80 --label com.docker.compose.service=pathcap-shop "$image" $command
  docker run -d --name pathcap-side --network container:pathcap-web "$image" $command
  docker run -d --name pathcap-host --network host "$image" $command
  local address
  address=$(docker inspect -f '{{range .NetworkSettings.Networks}}{{.IPAddress}}{{end}}' pathcap-web)

  start --port 18080
  docker run -d --name pathcap-short "$image" ${command% *} 0.5
  docker run --rm --name pathcap-moment "$image" ${command% *} 0
  sleep 1.5
  kill -TERM "$pid"
  wait "$pid"
  grep -qxF "port 18080 or (host $address and port 80)" "$FAKE_LOG"
  grep -qF "Behind port 18080 is pathcap-web, $address port 80" log
  manifest '.names[] | select(.name == "pathcap-web") | .details.addresses == ["'"$address"'"] and .until == null'
  [ "$(manifest '[.names[] | select(.name == "pathcap-web" or .name == "pathcap-side") | .inode] | unique | length')" = 1 ]
  manifest '.host_namespace.inode as $host | .names[] | select(.name == "pathcap-host") | .inode == $host'
  if [[ -d ${PATHCAP_TEST_NAMESPACES:-/run/docker/netns} ]]; then
    manifest '.names[] | select(.name == "pathcap-moment") | .cookie'
  fi
  # It came and went while pathcap recorded.
  manifest '.names[] | select(.name == "pathcap-short") | (.until | tonumber) > (.from | tonumber)'

  for name in pathcap-web pathcap-side pathcap-shop; do
    run "$pathcap" --container "$name" --dry-run
    [[ "$output" == *"'host $address or port 18080'"* ]]
  done
  run "$pathcap" --container pathcap-nobody --dry-run
  [[ "$output" == *"There is no container pathcap-nobody. Running are:"*" pathcap-web"* ]]
  docker stop -t 0 pathcap-side
  run "$pathcap" --container pathcap-side --dry-run
  [[ "$output" == *"does not run (exited)"* ]]
  docker stop -t 0 pathcap-web
  run "$pathcap" --port 18080 --dry-run
  [[ "$output" == *"The container pathcap-web would, but it does not run"* ]]

  run "$pathcap" --container pathcap-host --dry-run
  [ "$status" -eq 1 ]
  [[ "$output" == *"on the network of the host"* ]]
}
