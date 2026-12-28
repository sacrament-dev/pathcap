# What Docker and Podman have in common. The first argument is the command.

# It can hang. Then a recording should still end.
ask() { timeout -k 1 10 "$@"; }

container_engine_available() {
  local engine=$1 answer
  has "$engine" || return 1
  answer=$(ask "$engine" ps -q 2>&1 > /dev/null) && return
  answer=$(awk 'NR == 1' <<< "${answer:-It took too long.}")
  if ((EUID != 0)) && [[ $answer == *"permission denied"* ]]; then
    NAME_PROBLEMS+=("${engine^} only answers root here. Put sudo in front.")
  else
    NAME_PROBLEMS+=("${engine^} is here, but doesn't answer. It says: ${answer:0:300}")
    [[ -z ${SUDO_USER-} || $engine != docker ]] ||
      NAME_PROBLEMS[-1]+="
    If you use DOCKER_HOST: sudo --preserve-env=DOCKER_HOST"
  fi
  return 1
}

# Prints FORMAT for the containers with the IDs after it.
inspect() {
  local engine=$1 format=$2
  shift 2
  (($#)) && ask "$engine" inspect --type container --format "$format" "$@" 2> /dev/null
}

# What `inspect` prints for each container. The parts are separated by a character
# that no name has: tabs would be changed by some versions of Podman, and `read`
# takes two of them as one. The template makes JSON of the texts, so that no name
# can break the line, and cuts them, because an image can have labels of any
# length. Podman knows {{.Id}}, but not {{json .Id}}.
SEPARATOR=$'\x1f'
json_address() {
  printf '{{$address := json %s}}{{if ne $address "\\"\\""}}{{if $more}},{{end}}{{$more = true}}{{$address}}{{end}}' "$1"
}
INSPECT='{{.Id}}{{"\x1f"}}{{.State.Pid}}{{"\x1f"}}{{json .NetworkSettings.SandboxKey}}{{"\x1f"}}{{json .State.StartedAt}}{{"\x1f"}}'
INSPECT+='{{if index .Config.Labels "pathcap.helper"}}helper{{end}}{{"\x1f"}}{{.Name}}{{"\x1f"}}'
INSPECT+='{"id":"{{.Id}}","image":{{json (printf "%.200s" .Config.Image)}},"network":{{json .HostConfig.NetworkMode}}'
INSPECT+='{{with index .Config.Labels "com.docker.compose.project"}},"compose_project":{{json (printf "%.200s" .)}}{{end}}'
INSPECT+='{{with index .Config.Labels "com.docker.compose.service"}},"compose_service":{{json (printf "%.200s" .)}}{{end}}'
INSPECT+=',"addresses":[{{$more := false}}{{range .NetworkSettings.Networks}}'
INSPECT+=$(json_address .IPAddress)$(json_address .GlobalIPv6Address)'{{end}}]}'

# Adds the containers with these IDs. Returns 1 if there are none.
container_engine_add() {
  local engine=$1 id pid sandbox started helper name details found=1
  shift
  while IFS=$SEPARATOR read -r id pid sandbox started helper name details; do
    # For a container that is gone, there can be an empty line.
    [[ -n $id ]] || continue
    found=0
    name=${name#/}
    # The one of retis. Any image can have the label, but not choose the name.
    [[ $helper == helper && $name == pathcap-???????? ]] && continue
    started=$(date -d "${started//\"/}" +%s%N 2> /dev/null)
    [[ $started == [1-9]* ]] || started=$(now)
    add_container "$engine" "$id" "$pid" "${sandbox//\"/}" "$started" "$name" "$details"
  done < <(inspect "$engine" "$INSPECT" "$@")
  return "$found"
}

# What can be read now is right. What was read early is only for a container that
# is gone. ENGINE ID PID SANDBOX STARTED NAME DETAILS
add_container() {
  local path=/proc/$3/ns/net
  if is_process_of "$1" "$2" "$3" "$4"; then
    add_name "$1" container "$2" "$path" "$5" "$6" "$7" quietly && return
  fi
  # Before it starts and right after it ended, it has no process, but there is a
  # file for its namespace.
  if [[ -n $4 ]]; then
    add_name "$1" container "$2" "$4" "$5" "$6" "$7" quietly && return
  fi
  if [[ -n ${EARLY[$2]-} ]]; then
    write_name "$1" container "$2" "${EARLY[$2]% *}" "${EARLY[$2]#* }" "$5" "$6" "$7"
  elif (($3)) && [[ ! -e /proc/$3 && $(inspect "$1" '{{.State.Pid}}' "$2") == "$3" ]]; then
    # It still runs, but not here.
    note_foreign "$1"
  elif ! grep -x "$1" "$WORK/names.foreign" > /dev/null; then
    miss_name "$6"
  fi
}

note_foreign() { printf '%s\n' "$1" >> "$WORK/names.foreign"; }

# Docker can be on another computer, or in a virtual machine. Then its numbers of
# processes mean something else here.
is_process_of() {
  local id=$2 pid=$3 sandbox=$4 inodes
  ((pid)) && [[ -e /proc/$pid/ns/net ]] || return 1
  grep -F "$id" "/proc/$pid/cgroup" > /dev/null 2>&1 && return
  # A container can be in a cgroup with another name.
  mapfile -t inodes < <(stat -Lc %i "/proc/$pid/ns/net" "${sandbox:-/nowhere}" 2> /dev/null)
  ((${#inodes[@]} == 2 && inodes[0] == inodes[1])) && return
  # It can have ended just now.
  [[ ! -e /proc/$pid/ns/net ]] || note_foreign "$1"
  return 1
}

container_engine_ids() { ask "$1" ps -q --no-trunc; }

container_engine_names() {
  local ids
  mapfile -t ids < <(container_engine_ids "$1")
  ((${#ids[@]} == 0)) || container_engine_add "$1" "${ids[@]}"
}

# Docker doesn't answer about a container until it has started, and a short one
# is gone then. But it tells that a container gets its network a moment before,
# and the namespace has a file in this folder by then. That file has no name of
# the container. So this is only done if it is the only new one, if it was made just
# before, and at once: the file is there for longer than that.
# EARLY has "INODE COOKIE" for the ID of a container.
DOCKER_NAMESPACES=/run/docker/netns
declare -gA EARLY=() ASKED_EARLY=() SEEN_NAMESPACES=()
EARLY_AGAIN=0

see_namespaces() {
  local path
  NEW_NAMESPACES=()
  for path in "$DOCKER_NAMESPACES"/*; do
    [[ -z ${SEEN_NAMESPACES[$path]-} ]] && NEW_NAMESPACES+=("$path")
    SEEN_NAMESPACES[$path]=1
  done
}

read_early() {
  local id=$1 time=$2 network=$3 inode='' cookie='' late made
  # Only the first network makes the namespace.
  [[ -z ${ASKED_EARLY[$id]-} ]] || return
  ASKED_EARLY[$id]=1
  late=$(($(now) - time))
  see_namespaces
  # These two networks tell nothing. But "none" has a file, which is seen now.
  [[ $network != host && $network != none ]] || return
  if ((${#NEW_NAMESPACES[@]} != 1)); then
    # The others are about to tell their names. Nobody can say then which is whose.
    EARLY_AGAIN=$((time + 1000000000))
    return
  fi
  made=$(stat -Lc %.9Y "${NEW_NAMESPACES[0]}" 2> /dev/null) || return
  made=${made/./}
  ((late < 60000000 && time > EARLY_AGAIN && made <= time && time - made < 1000000000)) || return
  read -r inode cookie < <(read_namespace "${NEW_NAMESPACES[0]}")
  [[ -n $inode ]] && EARLY[$id]="$inode ${cookie:--}"
}

# A line of the events: ACTION ID TIME NAME
container_engine_event() {
  local engine=$1 action id time name
  read -r action id time name <<< "$2"
  [[ $id =~ ^[0-9a-f]+$ ]] || return
  [[ $time =~ ^[0-9]{19}$ ]] || time=$(now)
  case $action in
    connect) grep -F "$id" "$WORK/names.tsv" > /dev/null || read_early "$id" "$time" "$name" ;;
    # At once, and next to each other: a container can be gone in a moment.
    start) { container_engine_add "$engine" "$id" || add_gone "$engine" "$id" "$time" "$name"; } & ;;
    die*)
      # It can start again, with another namespace.
      unset 'EARLY[$id]' 'ASKED_EARLY[$id]'
      end_name "$engine" "$id" "$time"
      ;;
  esac
}

# With --rm, nobody can ask about a container that ended.
add_gone() {
  local early=${EARLY[$2]-}
  if [[ -n $early ]]; then
    write_name "$1" container "$2" "${early% *}" "${early#* }" "$3" "$4" "{\"id\":\"$2\"}"
  else
    miss_name "${4:-${2:0:12}}"
  fi
}

container_engine_running() { ask "$1" ps --format '{{.Names}}'; }

# The IDs of the containers with this name, ID, or service of Compose. The
# label of the service can be any text, so it is compared as JSON.
container_engine_find() {
  local engine=$1 ids id name service wanted by_name=() by_service=()
  wanted=$(json_string "$2")
  mapfile -t ids < <(ask "$engine" ps -q --no-trunc ${3:+"$3"})
  while read -r id name service; do
    if [[ ${name#/} == "$2" || ($2 =~ ^[0-9a-f]{4,64}$ && $id == "$2"*) ]]; then
      by_name+=("$id")
    elif [[ $service == "$wanted" ]]; then
      by_service+=("$id")
    fi
  done < <(inspect "$engine" '{{.Id}} {{.Name}} {{json (index .Config.Labels "com.docker.compose.service")}}' "${ids[@]}")
  if ((${#by_name[@]})); then
    printf '%s\n' "${by_name[@]}"
  elif ((${#by_service[@]})); then
    printf '%s\n' "${by_service[@]}"
  fi
}

container_engine_container() {
  local engine=$1 wanted=$2 ids id name mode state
  mapfile -t ids < <(container_engine_find "$engine" "$wanted")
  if ((${#ids[@]} == 0)); then
    mapfile -t ids < <(container_engine_find "$engine" "$wanted" --all)
    ((${#ids[@]})) || return 1
    read -r name state < <(inspect "$engine" '{{.Name}} {{.State.Status}}' "${ids[0]}")
    say "pathcap: The container ${name#/} is there, but does not run ($state). Start it first."
    return 2
  fi
  for id in "${ids[@]}"; do
    read -r mode name < <(inspect "$engine" '{{.HostConfig.NetworkMode}} {{.Name}}' "$id")
    if [[ $mode == host ]]; then
      say "pathcap: ${name#/} is on the network of the host, so it has no address of its own. Use --port instead."
      return 2
    fi
    # It is in the network of another container, which has the address.
    [[ $mode == container:* ]] && id=${mode#container:}
    print_ways_in "$engine" "$id" "${name#/}" || {
      say "pathcap: ${name#/} has no address. Is it on a network?"
      return 2
    }
  done
}

# Prints "NAME address ADDRESS" and "NAME port PORT" for a container.
print_ways_in() {
  local engine=$1 id=$2 name=$3 word found=1
  for word in $(inspect "$engine" '{{range .NetworkSettings.Networks}}{{json .IPAddress}} {{json .GlobalIPv6Address}} {{end}}' "$id" | tr -d '"'); do
    printf '%s address %s\n' "$name" "$word"
    found=0
  done
  for word in $(inspect "$engine" '{{range .NetworkSettings.Ports}}{{range .}}{{.HostPort}} {{end}}{{end}}' "$id" | tr ' ' '\n' | sort -un); do
    printf '%s port %s\n' "$name" "$word"
  done
  return "$found"
}

# Prints "ADDRESS INSIDE NAME" for each container behind the port $2.
container_engine_published() {
  local ids
  mapfile -t ids < <(container_engine_ids "$1")
  # Without an address, such as for IPv6 on a network without it, the line has
  # fewer words.
  inspect "$1" '{{$name := .Name}}{{$networks := .NetworkSettings.Networks}}{{range $port, $published := .NetworkSettings.Ports}}{{range $published}}{{$outside := .HostPort}}{{range $networks}}{{$outside}} {{json .IPAddress}} {{$port}} {{$name}}{{"\n"}}{{$outside}} {{json .GlobalIPv6Address}} {{$port}} {{$name}}{{"\n"}}{{end}}{{end}}{{end}}' "${ids[@]}" |
    tr -d '"' | awk -v wanted="$2" 'NF == 4 && $1 == wanted { sub("/.*", "", $3); sub("^/", "", $4); print $2, $3, $4 }' | sort -u
}

container_engine_ports_known() {
  local engine=$1 ids
  mapfile -t ids < <(container_engine_ids "$engine")
  {
    inspect "$engine" '{{$name := .Name}}{{range $inside, $published := .NetworkSettings.Ports}}{{range $published}}{{.HostPort}} published {{$name}}{{"\n"}}{{$inside}} inside {{$name}} {{.HostPort}}{{"\n"}}{{else}}{{$inside}} inside {{$name}}{{"\n"}}{{end}}{{end}}{{range $inside, $_ := .Config.ExposedPorts}}{{$inside}} inside {{$name}}{{"\n"}}{{end}}' "${ids[@]}"
    mapfile -t ids < <(ask "$engine" ps -aq --no-trunc --filter status=exited --filter status=created)
    inspect "$engine" '{{$name := .Name}}{{range .HostConfig.PortBindings}}{{range .}}{{.HostPort}} stopped {{$name}}{{"\n"}}{{end}}{{end}}' "${ids[@]}"
  } | awk 'NF == 3 || NF == 4 { sub("/.*", "", $1); sub("^/", "", $3); print }' | sort -u
}
