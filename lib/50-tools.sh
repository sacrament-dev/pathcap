# Runs retis and bpf-ninja.

CHILDREN=()

# Starts a program that ends when pathcap does, even if that is killed. It is in
# a session of its own, so that Ctrl-C only reaches pathcap, which then stops
# the programs in the right order.
start_child() {
  setsid setpriv --pdeathsig TERM -- "$@" < /dev/null &
  CHILD=$!
  CHILDREN+=("$CHILD")
}

# Only programs that pathcap started, so another one that got the number of a
# program that ended is never meant.
is_running() { [[ $'\n'$(jobs -rp)$'\n' == *$'\n'"$1"$'\n'* ]]; }

# Asks the programs to end, and kills those that don't within $1 seconds.
stop_children() {
  local limit=$1 pid end
  shift
  for pid in "$@"; do is_running "$pid" && kill -TERM "$pid" 2> /dev/null; done
  end=$((SECONDS + limit))
  for pid in "$@"; do
    while is_running "$pid" && ((SECONDS < end)); do sleep 0.1; done
    if is_running "$pid"; then
      kill -KILL "$pid" 2> /dev/null
      KILLED+=("$pid")
    fi
    wait "$pid" 2> /dev/null
  done
}
KILLED=()

# Where retis records. Functions that this kernel doesn't have are left out: a
# module such as the one for bridges may not be loaded.
PROBE_POINTS=(
  tp:net:netif_receive_skb tp:net:net_dev_start_xmit
  ip_rcv ip_local_deliver ip_forward ip_output
  ipv6_rcv ip6_input ip6_forward ip6_output
  nf_nat_manip_pkt
  br_handle_frame_finish br_forward br_pass_frame_up br_dev_xmit
  veth_xmit
  tcp_v4_rcv tcp_v6_rcv udp_queue_rcv_skb udpv6_queue_rcv_skb icmp_rcv icmpv6_rcv
)

choose_probes() {
  local point
  RETIS_PROBES=()
  # The list of the kernel has 200,000 lines, so awk searches it.
  while read -r point; do RETIS_PROBES+=(-p "${point/#__tracepoint_/tp:net:}"); done < <(
    awk -v names="${PROBE_POINTS[*]/#tp:net:/__tracepoint_} ${PROBES[*]}" '
      BEGIN { split(names, list, " "); for (i in list) wanted[list[i]] }
      $3 in wanted && !seen[$3]++ { print $3 }' /proc/kallsyms)
  for point in "${PROBES[@]}"; do
    [[ " ${RETIS_PROBES[*]} " == *" $point "* ]] || fail "This kernel has no function $point."
  done
}

# Sets RETIS_COMMAND.
build_retis_command() {
  local filter
  filter=$(retis_filter)
  RETIS_COMMAND=("$RETIS")
  [[ -n $RETIS_IMAGE ]] && build_retis_container
  RETIS_COMMAND+=(collect -c auto "${RETIS_PROBES[@]}")
  [[ -n $filter ]] && RETIS_COMMAND+=(-f "$filter")
  [[ -n $STACK ]] && RETIS_COMMAND+=(--stack)
  [[ -n $NFT ]] && RETIS_COMMAND+=(--allow-system-changes)
  if [[ -n $RETIS_IMAGE ]]; then RETIS_COMMAND+=(-o retis.data); else RETIS_COMMAND+=(-o "$WORK/files/retis.data"); fi
}

container_engine() { if has docker; then echo docker; else echo podman; fi; }

# Before the start, because a download can take longer than retis may.
get_retis_image() {
  local engine
  engine=$(container_engine)
  "$engine" image inspect "$RETIS_IMAGE" > /dev/null 2>&1 && return
  say "Getting the image $RETIS_IMAGE..."
  "$engine" pull --quiet "$RETIS_IMAGE" > /dev/null || fail "I could not get the image $RETIS_IMAGE."
}

# As https://github.com/retis-org/retis/blob/main/tools/retis_in_container.sh
build_retis_container() {
  local engine path net=none
  engine=$(container_engine)
  # The rules of nftables are those of the network namespace of the host. The
  # profile of AppArmor for Docker doesn't allow to change them.
  [[ -n $NFT ]] && net=host
  RETIS_CONTAINER=pathcap-${WORK##*-}
  RETIS_COMMAND=("$engine" run --rm --name "$RETIS_CONTAINER" --label pathcap.helper=1 --pid=host --net "$net" --read-only
    --cap-drop all --security-opt no-new-privileges --security-opt label=disable
    --cap-add SYS_ADMIN --cap-add BPF --cap-add PERFMON --cap-add SYSLOG
    --cap-add DAC_OVERRIDE --cap-add NET_ADMIN --cap-add SYS_PTRACE
    -e NOPAGER=1 -e LC_ALL=C.UTF-8 -v "$WORK/files:/data:rw")
  for path in /sys/kernel/btf /sys/kernel/tracing /sys/kernel/debug \
    "/boot/config-$(uname -r)" "/lib/modules/$(uname -r)/config"; do
    [[ -e $path ]] && RETIS_COMMAND+=(-v "$path:$path:ro")
  done
  [[ -n $NFT ]] && RETIS_COMMAND+=(--security-opt apparmor=unconfined)
  RETIS_COMMAND+=("$RETIS_IMAGE")
}

# Without `docker run`, the container goes on.
remove_retis_container() {
  [[ -n $RETIS_CONTAINER ]] || return 0
  ask "$(container_engine)" rm -f "$RETIS_CONTAINER" > /dev/null 2>&1
}
RETIS_CONTAINER=''

start_retis() {
  local log=$WORK/files/logs/retis.log
  RETIS_VERSION=$("$RETIS" --version 2> /dev/null | awk '{ print $2 }')
  [[ -z $RETIS_IMAGE ]] || RETIS_VERSION=$RETIS_IMAGE
  start_child "${RETIS_COMMAND[@]}" > "$log" 2>&1
  RETIS_PID=$CHILD
  wait_for_line "$RETIS_PID" "$log" 'probe(s) loaded' 120 && return
  say "retis did not start. It says:"
  tail -n 15 "$log" | sed 's/^/  /' >&2
  exit 1
}

# Waits until a program has written a text to its log.
wait_for_line() {
  local pid=$1 log=$2 text=$3 end=$((SECONDS + $4))
  until grep -qF -- "$text" "$log" 2> /dev/null; do
    is_running "$pid" && ((SECONDS < end)) || return 1
    sleep 0.1
  done
}

# Finds the BPF programs that see the packets of network devices, here and in the
# namespaces with a name. Sets BPF_PROGRAMS to lines of "ID HOOK NAME".
find_bpf_programs() {
  local id description hook
  BPF_PROGRAMS=()
  [[ -n $BPF && -z $BPF_MISSING ]] || return 0
  while read -r id; do
    # Such as "42: xdp  name xdp_firewall  tag 0123456789abcdef  gpl".
    description=$(bpftool prog show id "$id" 2> /dev/null | head -n 1)
    case $description in
      "$id: xdp "*) hook=xdp ;;
      "$id: sched_cls "* | "$id: sched_act "*) hook=tc ;;
      *) continue ;;
    esac
    [[ $description =~ \ name\ ([A-Za-z0-9_.]+) ]] && description=${BASH_REMATCH[1]} || description=program_$id
    BPF_PROGRAMS+=("$id $hook $description")
  done < <(attached_programs)
}

# The IDs of the programs that `bpftool net` lists, such as
# "eth0(2) driver id 42" or "eth0(2) tcx/ingress my_prog prog_id 42 link_id 7".
attached_programs() {
  local path
  {
    bpftool net show
    while read -r path; do
      nsenter --net="$path" bpftool net show < /dev/null
    done < <(namespace_paths)
  } 2> /dev/null | sed -nE 's/^.*\([0-9]+\) .* (prog_)?id ([0-9]+)( .*)?$/\2/p' | sort -un
}

# A process or a file for each namespace that has a name, but not the host.
namespace_paths() {
  [[ -s $WORK/names.tsv ]] || return 0
  local inode path
  local -A wanted=()
  while IFS=$'\t' read -r _ _ _ inode _; do wanted[$inode]=1; done < "$WORK/names.tsv"
  while read -r inode path; do
    [[ -n ${wanted[$inode]-} && $inode != "$HOST_INODE" ]] || continue
    unset "wanted[$inode]"
    printf '%s\n' "$path"
  done < <(stat -Lc '%i %n' /run/netns/* /proc/[0-9]*/ns/net 2> /dev/null)
}

# Each program has a bpf-ninja of its own, and each of those takes some of the
# computer. With more programs than this, only the first are recorded.
MAX_BPF_PROGRAMS=16

# Sets NINJA_COMMAND for the program $1.
build_ninja_command() {
  NINJA_COMMAND=("$BPF_NINJA" -p "$1" --record-ident
    --mode entry "$(ninja_filter)" --mode exit eth)
}

start_ninjas() {
  local program id hook name log
  ((${#BPF_PROGRAMS[@]})) || return 0
  NINJA_VERSION=$("$BPF_NINJA" --version 2> /dev/null | head -n 1)
  NINJA_VERSION=${NINJA_VERSION#bpf-ninja version }
  if ((${#BPF_PROGRAMS[@]} > MAX_BPF_PROGRAMS)); then
    warn "There are ${#BPF_PROGRAMS[@]} BPF programs. Only the first $MAX_BPF_PROGRAMS are recorded."
    BPF_PROGRAMS=("${BPF_PROGRAMS[@]:0:MAX_BPF_PROGRAMS}")
  fi
  mkdir "$WORK/files/bpf-ninja"
  list_program_links
  for program in "${BPF_PROGRAMS[@]}"; do
    read -r id hook name <<< "$program"
    build_ninja_command "$id"
    # retis loses records if they take all of the computer.
    start_child nice -n 10 "${NINJA_COMMAND[@]}" \
      > "$WORK/files/bpf-ninja/$id.pcapng" 2> "$WORK/files/logs/bpf-ninja-$id.log"
    NINJA_PIDS[$id]=$CHILD
  done
  for program in "${BPF_PROGRAMS[@]}"; do
    read -r id hook name <<< "$program"
    log=$WORK/files/logs/bpf-ninja-$id.log
    wait_for_line "${NINJA_PIDS[$id]}" "$log" 'capturing (' 60 || {
      warn "bpf-ninja could not record the program $name ($id): $(grep -v '^$' "$log" | tail -n 1)"
      stop_children 2 "${NINJA_PIDS[$id]}"
      unset "NINJA_PIDS[$id]"
      rm -f "$WORK/files/bpf-ninja/$id.pcapng"
    }
  done
}
declare -gA NINJA_PIDS=()

# Which programs lead to which others, by tail calls for example.
list_program_links() {
  local program arguments=()
  for program in "${BPF_PROGRAMS[@]}"; do arguments+=(-p "${program%% *}"); done
  timeout 30 "$BPF_NINJA" "${arguments[@]}" --list-progs --json \
    > "$WORK/files/bpf-ninja/programs.json" 2> "$WORK/files/logs/programs.log" &&
    [[ -s $WORK/files/bpf-ninja/programs.json ]] ||
    rm -f "$WORK/files/bpf-ninja/programs.json"
}
