# The manifest of the recording. See docs/format.md.

write_manifest() {
  local files=$WORK/files cookie inode
  read -r inode cookie < <("${NAMESPACE_READER[@]}")
  {
    printf '{\n  "format":"pathcap",\n  "version":1,\n'
    printf '  "created_by":{"name":"pathcap","version":%s},\n' "$(json_string "$PATHCAP_VERSION")"
    printf '  "started_at":"%s",\n  "stopped_at":"%s",\n  "stopped_by":"%s",\n' "$STARTED_AT" "$STOPPED_AT" "$STOPPED_BY"
    printf '  "system":{"kernel":%s,"architecture":%s},\n' "$(json_string "$(uname -r)")" "$(json_string "$(uname -m)")"
    printf '  "scope":{"all":%s,"ports":%s,"hosts":%s,"containers":%s,"filters":{"retis":%s,"bpf-ninja":%s}},\n' \
      "$([[ -n $ALL ]] && echo true || echo false)" "$(json_numbers "${PORTS[@]}")" "$(json_strings "${HOSTS[@]}")" \
      "$(json_strings "${CONTAINERS[@]}")" "$(json_string "$(retis_filter)")" "$(json_string "$(ninja_filter)")"
    printf '  "files":[%s],\n' "$(files_json)"
    printf '  "host_namespace":{"inode":%s%s},\n' "$inode" "${cookie:+,\"cookie\":\"$cookie\"}"
    printf '  "names":%s,\n' "$(names_json)"
    printf '  "warnings":%s\n}\n' "$(json_strings "${WARNINGS[@]}")"
  } > "$files/recording.json" && [[ $(tail -n 1 "$files/recording.json") == '}' ]] ||
    fail "I could not write the list of what is in the recording. Is the disk full?"
}

files_json() {
  local files=$WORK/files program id hook name log
  printf '\n    {"path":"retis.data","kind":"retis","tool_version":%s}' "$(json_string "$RETIS_VERSION")"
  for program in "${BPF_PROGRAMS[@]}"; do
    read -r id hook name <<< "$program"
    [[ -e $files/bpf-ninja/$id.pcapng ]] || continue
    printf ',\n    {"path":"bpf-ninja/%s.pcapng","kind":"bpf-ninja","tool_version":%s,"program":{"id":%s,"name":%s,"hook":"%s"}}' \
      "$id" "$(json_string "$NINJA_VERSION")" "$id" "$(json_string "$name")" "$hook"
  done
  [[ -e $files/bpf-ninja/programs.json ]] && printf ',\n    {"path":"bpf-ninja/programs.json","kind":"bpf-ninja-programs"}'
  for log in "$files"/logs/*.log; do
    printf ',\n    {"path":"logs/%s","kind":"log"}' "${log##*/}"
  done
}
