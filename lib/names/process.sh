# For namespaces that nothing else knows: a process that is in there. This works
# everywhere, such as with a container runtime that has no file here.

process_available() { return 0; }

process_names() {
  local inode path pid command container end=$((SECONDS + 10))
  local -A known=(["$HOST_INODE"]=1)
  while IFS=$'\t' read -r _ _ _ inode _; do known[$inode]=1; done < "$WORK/names.tsv"
  # The oldest process of each namespace is most likely its main one.
  while read -r inode path; do
    [[ -n ${known[$inode]-} ]] && continue
    # Anybody can make thousands of them.
    ((SECONDS < end)) || {
      warn "There are so many network namespaces that some have no name."
      break
    }
    pid=${path#/proc/} pid=${pid%%/*}
    # A thread of the kernel or a process that is gone has no name to give.
    # A long name can be cut in the middle of a character.
    { LC_ALL=C IFS= read -r command < "/proc/$pid/comm"; } 2> /dev/null || continue
    [[ -n $command ]] || continue
    known[$inode]=1
    container=$(grep -oE '[0-9a-f]{64}' "/proc/$pid/cgroup" 2> /dev/null | tail -n 1)
    add_name process process "$pid" "$path" "$(date -r "/proc/$pid" +%s%N 2> /dev/null || now)" "$command" \
      "{\"pid\":$pid${container:+,\"container_id\":\"$container\"}}" quietly
  done < <(stat -Lc '%i %n' /proc/[0-9]*/ns/net 2> /dev/null | sort -t / -k 3n)
}
