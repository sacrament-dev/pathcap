# The names of network namespaces. Each source of names is a file in lib/names
# with functions that start with its name:
#
#   NAME_available            whether it is on this computer. If it is there but
#                             doesn't work, it says why in NAME_PROBLEMS
#   NAME_names                calls add_name for each that is there now
#
# These can be left out:
#
#   NAME_events, NAME_event   a command, as an array, that prints a line whenever
#                             one comes or goes, and a function that takes this
#                             line and calls add_name or end_name
#   NAME_look                 instead of them, runs every two seconds
#
# And these are for --container and --port:
#
#   NAME_prepare              runs once before the others
#   NAME_container            prints "NAME address ADDRESS" and "NAME port PORT"
#                             for the container $1: its addresses, and the ports
#                             of this computer that lead to it. Returns 1 if
#                             there is none, and 2 if it said what is wrong
#   NAME_published            prints "ADDRESS PORT NAME" for each container behind
#                             the port $1 of this computer
#   NAME_running              prints the names of all containers
#   NAME_ports_known          prints "PORT STATE NAME" for the ports of containers.
#                             STATE is published, inside (only in its network),
#                             or stopped (it would be published)
#
# A new environment is a new file, and its name in ALL_NAME_SOURCES.

ALL_NAME_SOURCES=(docker podman kubernetes netns process)
NAME_SOURCES=()
NAME_PROBLEMS=()
# What people should know, but only if they use --container or --port.
NAME_NOTES=()

choose_name_sources() {
  local source chosen=("${ALL_NAME_SOURCES[@]}")
  NAME_SOURCES=()
  [[ $NAMES != none ]] || return 0
  [[ $NAMES == auto ]] || IFS=, read -r -a chosen <<< "$NAMES"
  for source in "${chosen[@]}"; do
    [[ " ${ALL_NAME_SOURCES[*]} " == *" $source "* ]] ||
      wrong_usage "There is no source of names $source. There are: ${ALL_NAME_SOURCES[*]}"
    if "${source}_available"; then
      NAME_SOURCES+=("$source")
    elif [[ $NAMES != auto ]]; then
      fail "Names can't come from $source. ${NAME_PROBLEMS[0]-It is not on this computer.}"
    fi
  done
}

# Adds a name: SOURCE KIND ID PATH FROM NAME DETAILS [quietly]
# ID is what end_name takes, or "-". PATH is the file of the namespace. FROM is in
# nanoseconds. NAME is plain text, and DETAILS is JSON of less than 3 KB. Returns 1
# if the namespace can't be read. That is noted, unless there is another way.
add_name() {
  local inode='' cookie=''
  read -r inode cookie < <(read_namespace "$4")
  if [[ -n $inode ]]; then
    write_name "$1" "$2" "$3" "$inode" "$cookie" "$5" "$6" "$7"
  else
    [[ -n ${8-} ]] || miss_name "$6"
    return 1
  fi
}

# The same with INODE COOKIE instead of PATH.
write_name() {
  # One write, because several sources write at the same time. Bash writes at most
  # 4 KB at once.
  printf '%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\n' \
    "$1" "$2" "$3" "$4" "${5:--}" "$6" "$(json_string "${7:0:250}")" "$8" >> "$WORK/names.tsv"
}

miss_name() { printf '%s\n' "${1//[[:cntrl:]]/?}" >> "$WORK/names.missed"; }

# Says that a namespace is gone: SOURCE ID TIME
end_name() {
  printf '%s\t%s\t%s\n' "$1" "$2" "$3" >> "$WORK/names.ended"
}

# Prints the inode and the cookie of a network namespace. The shell can't ask for
# the cookie. Perl and Python can, and most computers have one of them.
read_namespace() {
  [[ -f $1 ]] && timeout 5 nsenter --net="$1" "${NAMESPACE_READER[@]}" 2> /dev/null
}

choose_namespace_reader() {
  # getsockopt(SOL_SOCKET, SO_NETNS_COOKIE). Older kernels don't have it, and it
  # wants a buffer of 8 bytes, which only `syscall` of Perl can give.
  if has perl && perl -MSocket -e 1 2> /dev/null; then
    NAMESPACE_READER=(perl -MSocket -e '
      print +(stat "/proc/self/ns/net")[1];
      socket(my $s, AF_INET, SOCK_DGRAM, 0) or exit;
      my ($cookie, $length) = (pack("Q", 0), pack("i", 8));
      my $call = $ARGV[0] eq "x86_64" ? 55 : 209;
      print " ", unpack("Q", $cookie)
        if syscall($call, fileno($s), 1, 71, $cookie, $length) == 0;
      END { print "\n" }' "$(uname -m)")
  elif has python3; then
    NAMESPACE_READER=(python3 -I -S -c '
import os, socket
print(os.stat("/proc/self/ns/net").st_ino, end="", flush=True)
try: print("", int.from_bytes(socket.socket(socket.AF_INET, socket.SOCK_DGRAM).getsockopt(socket.SOL_SOCKET, 71, 8), __import__("sys").byteorder))
except OSError: print()')
  else
    NAMESPACE_READER=(stat -Lc %i /proc/self/ns/net)
  fi
}

start_names() {
  local source file
  for file in tsv ended missed foreign; do : > "$WORK/names.$file"; done
  # Watching starts first, so that no container is missed between the two.
  for source in "${NAME_SOURCES[@]}"; do
    if has "${source}_event"; then watch_names "$source"; fi
  done
  for source in "${NAME_SOURCES[@]}"; do "${source}_names"; done
  for source in "${NAME_SOURCES[@]}"; do
    if has "${source}_look"; then look_for_names "$source"; fi
  done
}

watch_names() {
  local source=$1 fifo=$WORK/$1.events
  local -n command=${1}_events
  mkfifo "$fifo"
  # When the command ends, so does this, after its last names.
  {
    while read -r line; do "${source}_event" "$line"; done < "$fifo"
    wait
  } 2> /dev/null &
  NAME_READERS+=("$!")
  start_child "${command[@]}" > "$fifo" 2> /dev/null
  NAME_WATCHERS[$source]=$CHILD
}
declare -gA NAME_WATCHERS=()
NAME_READERS=()

# For a source that can't tell when there is something new. It ends with pathcap,
# even if that is killed.
look_for_names() {
  while [[ -d $WORK && ! -e $WORK/names.enough ]] && kill -0 $$; do
    sleep 2
    "${1}_look"
  done 2> /dev/null &
  NAME_READERS+=("$!")
}

stop_names() {
  local source pid end
  for source in "${!NAME_WATCHERS[@]}"; do
    is_running "${NAME_WATCHERS[$source]}" ||
      warn "$source stopped telling me about its containers. Some that started later can be without a name."
  done
  : > "$WORK/names.enough"
  ((${#NAME_WATCHERS[@]})) && stop_children 5 "${NAME_WATCHERS[@]}"
  # They have some names left to read, but this should end if something hangs.
  end=$((SECONDS + 20))
  for pid in "${NAME_READERS[@]}"; do
    while is_running "$pid" && ((SECONDS < end)); do sleep 0.1; done
    is_running "$pid" && kill "$pid"
  done
  # Once more, for what came without an event.
  for source in "${NAME_SOURCES[@]}"; do "${source}_names"; done
  while read -r source; do
    warn "The containers of ${source^} run on another computer or in a virtual machine, so they have no names here."
  done < <(sort -u "$WORK/names.foreign")
}

# The names as entries of the manifest, without those that were found twice.
names_json() {
  local source kind id inode cookie from name details until time key separator=''
  local -A ended=() seen=()
  # A container that starts again has the same ID, and ends several times.
  while IFS=$'\t' read -r source id time; do ended[$source $id]+=" $time"; done < <(sort -t $'\t' -k 3n "$WORK/names.ended")
  printf '['
  while IFS=$'\t' read -r source kind id inode cookie from name details; do
    key="$source $id $inode $cookie $name"
    [[ -n ${seen[$key]-} ]] && continue
    seen[$key]=1
    until=''
    for time in ${ended[$source $id]-}; do
      ((time >= from)) && until=$time && break
    done
    printf '%s\n    {"inode":%s,' "$separator" "$inode"
    [[ $cookie == - ]] || printf '"cookie":"%s",' "$cookie"
    printf '"from":"%s",' "$from"
    [[ -z $until ]] || printf '"until":"%s",' "$until"
    printf '"name":%s,"kind":"%s","source":"%s","details":%s}' "$name" "$kind" "$source" "${details:-{\}}"
    separator=,
  done < "$WORK/names.tsv"
  printf ']'
}
