# Turns what the person asked for into the filters of the two tools: retis takes
# those of tcpdump, and bpf-ninja has a language of its own.
#
# Docker changes addresses and ports on the way (`-p 8080:80`). A filter for the
# port outside would miss the answers inside of the container, and one for the
# address of the container would miss the packet when it arrives. So each of
# them gets the other side as well.

# The containers behind the ports in PORTS, as "PORT ADDRESS PORT-INSIDE NAME".
BEHIND=()
# The containers of --container, as "NAME ADDRESS".
CHOSEN=()
# The ports of this computer that lead to them.
ENTRANCES=()

resolve_scope() {
  local name port line
  SCOPE_HOSTS=("${HOSTS[@]}")
  ((${#CONTAINERS[@]} + ${#PORTS[@]})) && prepare_names
  for name in "${CONTAINERS[@]}"; do
    line=$(find_container "$name") || exit 1
    add_ways_in "$line"
  done
  for port in "${PORTS[@]}"; do
    while read -r line; do is_address "${line%% *}" && BEHIND+=("$port $line"); done < <(find_published "$port")
  done
}

prepare_names() {
  local source
  for source in "${NAME_SOURCES[@]}"; do
    if has "${source}_prepare"; then "${source}_prepare"; fi
  done
}

# Lines of "NAME address ADDRESS" and "NAME port PORT".
add_ways_in() {
  local container kind value
  while read -r container kind value; do
    if [[ $kind == address ]]; then
      is_address "$value" || continue
      SCOPE_HOSTS+=("$value")
      CHOSEN+=("$container $value")
    else
      ENTRANCES+=("$value")
    fi
  done <<< "$1"
}

find_container() {
  local source
  for source in "${NAME_SOURCES[@]}"; do
    has "${source}_container" || continue
    "${source}_container" "$1" && return
    (($? == 2)) && return 1 # It said what is wrong.
  done
  if ((${#NAME_PROBLEMS[@]})); then
    say "pathcap: I can't look for the container $1."
    say "  ${NAME_PROBLEMS[0]}"
  else
    say "pathcap: There is no container $1.$(list_running)"
    for source in "${NAME_NOTES[@]}"; do say "  $source"; done
  fi
  return 1
}

list_running() {
  local source names
  for source in "${NAME_SOURCES[@]}"; do
    has "${source}_running" && names+=" $("${source}_running")"
  done
  names=$(tr -s ' \n' ' ' <<< "${names-}")
  ((${#names} < 600)) || names="${names:0:600}... "
  [[ -z ${names// /} ]] || printf ' Running are:%s' "${names% }"
}

find_published() {
  local source
  for source in "${NAME_SOURCES[@]}"; do
    has "${source}_published" && "${source}_published" "$1"
  done
}

# Says which containers are meant, and what looks like a mistake.
explain_scope() {
  local entry port address inside name unknown=()
  local -A found=()
  for entry in "${CHOSEN[@]}"; do say "  ${entry% *} has the address ${entry##* }"; done
  ((${#ENTRANCES[@]})) && say "  Published on this computer: port $(join ', port ' "${ENTRANCES[@]}")"
  for entry in "${BEHIND[@]}"; do
    read -r port address inside name <<< "$entry"
    found[$port]=1
    say "  Behind port $port is $name, $address port $inside"
  done
  for port in "${PORTS[@]}"; do
    # Something else can be there, such as a container on the network of the host.
    [[ -n ${found[$port]-} || -n $(ss -Hltnu "sport = :$port" 2> /dev/null) ]] || explain_port "$port"
  done
  ((${#unknown[@]})) && explain_unknown "${unknown[@]}"
  ((${#PORTS[@]} && ${#SCOPE_HOSTS[@]})) &&
    say "  Only packets with one of the ports AND one of the hosts or containers are recorded. For all of
    either, leave the other out."
  return 0
}

explain_unknown() {
  local note
  say "  I can't tell which container uses port $(join ' or ' "$@"), but it is recorded. That is normal for
    a port that is only used inside, if the image of the container doesn't name it.$(list_published)"
  for note in "${NAME_NOTES[@]}"; do say "  $note"; done
}

# Nothing on this computer listens at the port $1. That is right for a port that
# is only in the network of the containers, or on another computer.
explain_port() {
  local source state name outside
  if [[ -z ${PORTS_KNOWN+set} ]]; then
    PORTS_KNOWN=$(for source in "${NAME_SOURCES[@]}"; do has "${source}_ports_known" && "${source}_ports_known"; done)
  fi
  [[ -n $PORTS_KNOWN ]] || return 0
  # The containers of the first state, such as "inside web, api", with a port
  # that one of them publishes, or "-".
  read -r state outside name < <(awk -v port="$1" '
    $1 == port && (state == "" || $2 == state) {
      state = $2
      if (NF == 4 && outside == "") outside = $4
      if (!seen[$3]++ && n++ < 5) names = names (n > 1 ? ", " : "") $3
    }
    END { if (n) print state, (outside == "" ? "-" : outside), names (n > 5 ? " and " n - 5 " more" : "") }' <<< "$PORTS_KNOWN")
  case $state in
    inside)
      say "  Port $1 is inside of $name"
      [[ $outside == - ]] || say "    It is published as port $outside. To see how packets come in from there: --port $outside"
      ;;
    stopped) warn "Nothing answers at port $1. The container $name would, but it does not run." ;;
    *) unknown+=("$1") ;;
  esac
}

list_published() {
  [[ $PORTS_KNOWN == *" published "* ]] || return 0
  printf '\n    Published are: %s' "$(awk '$2 == "published" { printf "%s%s (%s)", (n++ ? ", " : ""), $1, $3 }' <<< "$PORTS_KNOWN" | cut -c 1-300)"
}

# "ADDRESS PORT" for each container behind a port, once.
ways_behind() {
  ((${#BEHIND[@]} == 0)) || printf '%s\n' "${BEHIND[@]}" | cut -d ' ' -f 2,3 | sort -u
}

# The filter of retis, in the language of tcpdump. Empty for everything.
retis_filter() {
  local ports=() hosts=() ways port host entry
  mapfile -t ways < <(ways_behind)
  for port in "${PORTS[@]}"; do ports+=("port $port"); done
  for entry in "${ways[@]}"; do
    read -r host port <<< "$entry"
    ports+=("(host $host and port $port)")
  done
  for host in "${SCOPE_HOSTS[@]}"; do hosts+=("host $host"); done
  for port in "${ENTRANCES[@]}"; do hosts+=("port $port"); done
  both "$(join ' or ' "${ports[@]}")" "$(join ' or ' "${hosts[@]}")"
}

# Two conditions that both have to be met. Either can be empty.
both() {
  if [[ -n $1 && -n $2 ]]; then printf '(%s) and (%s)' "$1" "$2"; else printf '%s' "$1$2"; fi
}

# The filter of bpf-ninja for a hook that sees Ethernet frames.
ninja_filter() {
  local ports=() hosts=() ways port host entry layer='' only='' result
  if ((${#PORTS[@]})); then
    layer='/(tcp|udp)'
  elif ((${#ENTRANCES[@]})); then
    # Other protocols have to pass too, and only one layer can be optional.
    layer='/tcp?' only=tcp
  fi
  mapfile -t ways < <(ways_behind)
  for port in "${PORTS[@]}"; do ports+=("$(ninja_port "$port")"); done
  for entry in "${ways[@]}"; do
    read -r host port <<< "$entry"
    ports+=("(($(ninja_host "$host")) and ($(ninja_port "$port")))")
  done
  for host in "${SCOPE_HOSTS[@]}"; do hosts+=("$(ninja_host "$host")"); done
  for port in "${ENTRANCES[@]}"; do hosts+=("$(ninja_port "$port" $only)"); done
  result=$(both "$(join ' or ' "${ports[@]}")" "$(join ' or ' "${hosts[@]}")")
  printf 'eth%s' "${result:+/vlan?/(ipv4|ipv6)$layer where $result}"
}

ninja_port() {
  printf 'tcp.sport == %d or tcp.dport == %d' "$1" "$1"
  [[ ${2-} == tcp ]] || printf ' or udp.sport == %d or udp.dport == %d' "$1" "$1"
}

ninja_host() {
  local ip=ipv4
  is_ipv4 "$1" || ip=ipv6
  printf '%s.src == %s or %s.dst == %s' "$ip" "$1" "$ip" "$1"
}

# The filter follows the addresses from the start. A container that was made
# again meanwhile can have another one.
warn_about_new_addresses() {
  local kind id name details known entry
  local -A meant=() ended=()
  known=" ${SCOPE_HOSTS[*]} "
  for entry in "${CHOSEN[@]}"; do meant[$(json_string "${entry% *}")]=1; done
  for entry in "${BEHIND[@]}"; do
    read -r _ entry _ name <<< "$entry"
    known+="$entry "
    meant[$(json_string "$name")]=1
  done
  while read -r _ id _; do ended[$id]=1; done < "$WORK/names.ended"
  while IFS=$'\t' read -r _ kind id _ _ _ name details; do
    case $kind in
      container) [[ -z ${meant[$name]-} ]] || warn_about_container "$name" "$details" ;;
      # The name of a pod never comes again, but another one takes its place.
      pod) [[ -z ${ended[$id]-} ]] || warn_about_pod "$name" "$details" ;;
    esac
  done < "$WORK/names.tsv"
}

addresses_in() { grep -oE '"addresses":\[[^]]*\]' <<< "$1" | grep -oE '[0-9a-fA-F.:]*[0-9a-fA-F]"' | tr -d '"'; }

warn_about_container() {
  local address
  for address in $(addresses_in "$2"); do
    [[ $known != *" $address "* ]] || continue
    known+="$address " # Says it only once.
    warn "${1//\"/} started again with the new address $address. Its packets after that are not recorded. Record again."
  done
}

warn_about_pod() {
  local address
  for address in $(addresses_in "$2"); do
    [[ $known == *" $address "* ]] || continue
    unset 'ended[$id]'
    warn "The pod ${1//\"/} ended. If another one took its place, the packets of that one are not recorded. Record again."
    return
  done
}
