# The recording, from the start to the file.

run_record() {
  # First of all, so that nothing is left behind at any moment.
  trap 'clean_up' EXIT
  trap 'interrupt' INT TERM HUP
  check_all
  [[ -n $DRY_RUN ]] || report_problems || exit 1
  HOST_INODE=$(stat -Lc %i /proc/self/ns/net)
  choose_namespace_reader
  choose_name_sources
  warn_about_name_sources
  resolve_scope
  choose_probes
  choose_output

  if [[ -n $DRY_RUN ]]; then
    show_commands
    return
  fi

  make_workspace
  explain_scope
  start_names
  [[ -z $RETIS_IMAGE ]] || get_retis_image
  build_retis_command
  find_bpf_programs
  [[ -z $BPF_MISSING ]] || say "Note: $BPF_MISSING"
  say "Starting. This can take some seconds..."
  start_retis
  start_ninjas
  STARTED_AT=$(now)
  say_ready
  wait_for_end
  stop_all
  write_manifest
  pack
  say_done
  [[ $STOPPED_BY != failure ]] || exit 1
}

warn_about_name_sources() {
  local text
  # With --container it is an error, which says it.
  ((${#CONTAINERS[@]})) && return
  for text in "${NAME_PROBLEMS[@]}"; do warn "Some containers will have no names, and --port can't find them. $text"; done
}

choose_output() {
  local folder
  [[ -n $OUTPUT ]] || OUTPUT=pathcap-$(date +%Y%m%d-%H%M%S).tar.gz
  [[ $OUTPUT == /* ]] || OUTPUT=$PWD/$OUTPUT
  [[ $OUTPUT == *.tar.gz || $OUTPUT == *.tgz || $OUTPUT == */ ]] || OUTPUT+=.tar.gz
  [[ $OUTPUT != */ ]] || fail "$OUTPUT is a folder. Add the name of a file."
  [[ ! -e $OUTPUT && ! -L $OUTPUT ]] || fail "$OUTPUT is there already. Nothing was recorded."
  folder=$(dirname "$OUTPUT")
  [[ -d $folder ]] || fail "There is no folder $folder."
  choose_owner "$folder"
  "${AS_OWNER[@]}" test -w "$folder" || fail "I can't write to the folder $folder."
}

# The file belongs to the person who used sudo, so that person writes it. Root
# could be led to somewhere else by a link. Some folders are only for root.
choose_owner() {
  AS_OWNER=()
  ((EUID == 0)) && [[ ${SUDO_UID-} =~ ^[1-9][0-9]*$ && ${SUDO_GID-} =~ ^[0-9]+$ ]] || return
  AS_OWNER=(setpriv --reuid "$SUDO_UID" --regid "$SUDO_GID" --init-groups --)
  "${AS_OWNER[@]}" true 2> /dev/null || AS_OWNER[5]=--clear-groups
  "${AS_OWNER[@]}" test -w "$1" -a -x "$1" || AS_OWNER=()
}

# Only root can read or change what is in there, or put another folder in its
# place. The lock tells whether a pathcap still uses it.
make_workspace() {
  local old
  for old in "$WORKSPACES"/.pathcap-????????; do
    [[ -d $old && -O $old && ! -L $old ]] && flock -n "$old/lock" true 2> /dev/null &&
      say "Note: a pathcap that was killed, or could not save, left contents of packets. To delete them: sudo rm -r $old"
  done
  WORK=$(mktemp -d "$WORKSPACES/.pathcap-XXXXXXXX") || fail "I can't make a folder in $WORKSPACES."
  exec {WORK_LOCK}> "$WORK/lock" && flock -n "$WORK_LOCK" || fail "I can't write to $WORK."
  mkdir -p "$WORK/files/logs"
}
WORKSPACES=/var/tmp
WORK=''

# Prints a command so that it can be pasted.
print_command() {
  local word line=' '
  for word in "$@"; do line+=" $(quote "$word")"; done
  printf '%s\n' "$line"
}

show_commands() {
  local program text
  explain_scope
  for text in "${PROBLEMS[@]}"; do say "To record here: $text"; done
  WORK=$WORKSPACES/.pathcap-XXXXXXXX
  build_retis_command
  WORK='' # It was only for the text. Anybody can make this folder.
  say "Would run:"
  print_command "${RETIS_COMMAND[@]}"
  # No names are collected here, so programs in containers are not in the list.
  if ((EUID == 0)); then
    find_bpf_programs
  else
    BPF_PROGRAMS=()
    [[ -z $BPF ]] || say "  (and bpf-ninja for each XDP or tc program, which only root can list)"
  fi
  for program in "${BPF_PROGRAMS[@]}"; do
    build_ninja_command "${program%% *}"
    print_command "${NINJA_COMMAND[@]}"
  done
  say "Names would come from: ${NAME_SOURCES[*]:-nowhere}. The result would be $OUTPUT"
}

say_ready() {
  local what
  if [[ -n $ALL ]]; then what=everything; else what=$(retis_filter); fi
  say "Recording: $what"
  ((${#NINJA_PIDS[@]})) && say "  with ${#NINJA_PIDS[@]} BPF program(s)"
  if [[ -n $DURATION ]]; then
    say "Now make the traffic. This stops by itself after $DURATION seconds, or with Ctrl-C."
  else
    say "Now make the traffic. Then press Ctrl-C. (It also stops at $(human_size "$MAX_SIZE").)"
  fi
}

# Ctrl-C, or the terminal was closed.
interrupt() {
  if [[ -z ${STARTED_AT-} ]]; then
    trap '' INT TERM HUP PIPE
    say ''
    say "Stopped before the recording began."
    exit 130
  fi
  STOPPED_BY=user
}
STOPPED_BY=''

wait_for_end() {
  while [[ -z $STOPPED_BY ]]; do
    sleep 0.3
    [[ -n $STOPPED_BY ]] && break
    if [[ -n $DURATION ]] && (($(now) - STARTED_AT >= DURATION * 1000000000)); then STOPPED_BY="time"; fi
    if (($(du -sb "$WORK/files" | cut -f 1) > MAX_SIZE)); then STOPPED_BY=size; fi
    if ! is_running "$RETIS_PID"; then
      STOPPED_BY=failure
      warn "retis $(tell_end "$RETIS_PID" "$WORK/files/logs/retis.log")"
    fi
    check_ninjas
  done
}

check_ninjas() {
  local id
  for id in "${!NINJA_PIDS[@]}"; do
    is_running "${NINJA_PIDS[$id]}" && continue
    warn "For the BPF program $id, bpf-ninja $(tell_end "${NINJA_PIDS[$id]}" "$WORK/files/logs/bpf-ninja-$id.log")"
    unset "NINJA_PIDS[$id]"
  done
}

# Why the program $1 ended, with the log $2.
tell_end() {
  local status
  wait "$1" 2> /dev/null
  status=$?
  if ((status > 128)); then
    printf 'was stopped by the signal %s.' "$(kill -l "$status")"
    ((status != 137)) || printf ' Was there too little memory?'
  else
    printf 'ended by itself: %s' "$(grep -v '^ *$' "$2" | tail -n 1)"
  fi
}

stop_all() {
  # From here on, another Ctrl-C would only lose the recording. So would a
  # `| tee` that ended with the first one.
  trap '' INT TERM HUP PIPE
  STOPPED_AT=$(now)
  UNSAVED=1
  [[ $STOPPED_BY == size ]] &&
    warn "The recording reached $(human_size "$MAX_SIZE") and stopped. Record less with --port or --host, or allow more with --max-size."
  say ''
  say "Saving..."
  stop_children 20 "$RETIS_PID" "${NINJA_PIDS[@]}"
  remove_retis_container
  ((${#KILLED[@]})) && warn "Some tools did not end by themselves, so the last records can be missing."
  stop_names
  CHILDREN=()
  warn_about_missed_names
  warn_about_new_addresses
  local lost
  lost=$(sed -n 's/.*total events lost: \([0-9]*\).*/\1/p' "$WORK/files/logs/retis.log")
  [[ -n $lost ]] && warn "There was too much traffic: retis lost $lost records. Record less with --port or --host."
}

# Containers that never had a namespace that could be read. One that restarts
# can be missed at first, and found later.
warn_about_missed_names() {
  local name missed=()
  while read -r name; do
    cut -f 7 "$WORK/names.tsv" | grep -xF -- "$(json_string "$name")" > /dev/null || missed+=("$name")
  done < <(sort -u "$WORK/names.missed")
  ((${#missed[@]})) || return 0
  warn "Too short to see in which network namespace they were: $(join ', ' "${missed[@]:0:8}")$( ((${#missed[@]} > 8)) && printf ' and %d more' $((${#missed[@]} - 8)))"
}

clean_up() {
  local status=$? reader
  trap '' INT TERM HUP PIPE
  if ((${#CHILDREN[@]})); then
    stop_children 10 "${CHILDREN[@]}" 2> /dev/null
    remove_retis_container
  fi
  for reader in "${NAME_READERS[@]}"; do is_running "$reader" && kill "$reader"; done
  if [[ -n $UNSAVED ]]; then
    say "What was recorded is still in $WORK/files, for root."
  elif [[ $WORK == */.pathcap-???????? && -d $WORK && ! -L $WORK ]]; then
    # Only a folder that make_workspace made.
    rm -rf -- "$WORK"
  fi
  exit "$status"
}
UNSAVED=''

pack() {
  local files=$WORK/files
  # Only what pathcap made is in there, so the names are safe.
  (cd "$files" && find . -type f ! -name recording.json -printf '%P\n' | sort |
    tar --format=ustar --owner=0 --group=0 --numeric-owner -cf - recording.json --files-from=-) |
    gzip > "$WORK/result" || fail "I could not write the result. Is the disk full?"
  # It never replaces a file that came to be there in the meantime, never opens
  # one that somebody else made, and leaves no half of a file.
  "${AS_OWNER[@]}" sh -c '
    umask 077
    new=$(mktemp -u "$1.XXXXXXXX") || exit 1
    (set -C; cat > "$new") && { ln -T -- "$new" "$1" 2> /dev/null || mv -nT -- "$new" "$1"; }
    [ ! "$new" -ef "$1" ] || { rm -f -- "$new"; exit 0; }
    [ ! -e "$new" ] && exit 0
    rm -f -- "$new"
    exit 1' sh "$OUTPUT" < "$WORK/result" 2> /dev/null &&
    [[ $(stat -c %s "$OUTPUT" 2> /dev/null) == "$(stat -c %s "$WORK/result")" ]] ||
    fail "I could not write $OUTPUT. Is the disk full, or was there a file with this name?"
  UNSAVED=''
}

say_done() {
  local seen
  say "Saved $OUTPUT ($(human_size "$(stat -c %s "$OUTPUT")"))"
  seen=$(count_places)
  if [[ -z $seen ]]; then
    if [[ $STOPPED_BY == failure ]]; then
      say "There are no packets in it, because retis ended too early. What it said is in the file, in logs/retis.log."
    else
      say "But no packet matched, so there is nothing to see in it. Make the traffic while pathcap says"
      say "\"Now make the traffic\", and look up the port with: docker ps"
      say "To see whether anything arrives at all: --all --for 10s"
    fi
    return
  fi
  say "How often packets were recorded, and where. Each packet counts several times:"
  say "$seen"
  say "Open it at https://pcaparium.sacrament.dev/paths"
  say "The page reads it in your browser, and nothing is uploaded. But the file holds the"
  say "contents of packets, so don't pass it on carelessly."
}

# A line for each network namespace in the recording: how many records there are,
# and its names. The most first.
count_places() {
  grep -o '"netns":{[^}]*}' "$WORK/files/retis.data" 2> /dev/null |
    awk -F '\t' -v host="$HOST_INODE" '
      # Processes only have a say where nothing better is known.
      function add(key, name, kind) {
        if (seen[key, name, $5]++ || (kind == "process" && names[key] != "")) return
        names[key] = names[key] (names[key] == "" ? "" : ", ") name
      }
      # The names first: SOURCE KIND ID INODE COOKIE FROM NAME DETAILS
      part == 1 {
        if ($4 == host) next
        name = substr($7, 2, length($7) - 2)
        # If the recording has no cookie, or the names have none, the number
        # counts, and of several names with cookies the last.
        if ($5 != "-" && $5 != cookies[$4]) { cookies[$4] = $5; delete names["inode " $4] }
        add("inode " $4, name, $2)
        if ($5 != "-") add("cookie " $5, name, $2)
        next
      }
      {
        cookie = inode = "-"
        if (match($0, /"cookie":[0-9]+/)) cookie = substr($0, RSTART + 9, RLENGTH - 9)
        if (match($0, /"inum":[0-9]+/)) inode = substr($0, RSTART + 7, RLENGTH - 7)
        if (inode == host) name = "this computer"
        else if (names["cookie " cookie] != "") name = names["cookie " cookie]
        else if ((cookie == "-" || !(inode in cookies)) && names["inode " inode] != "") name = names["inode " inode]
        else name = "a namespace without a name (" inode ")"
        count[name]++
      }
      END { for (name in count) printf "%8d  %s\n", count[name], name }' part=1 "$WORK/names.tsv" part=2 - |
    sort -k 1,1nr | awk 'NR <= 12'
}
