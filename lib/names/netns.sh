# Names from "ip netns".

netns_available() { [[ -d /run/netns ]]; }

netns_names() {
  local path name
  for path in /run/netns/*; do
    [[ -e $path ]] || continue
    name=${path##*/}
    # Container runtimes make these up. The name of the pod says more.
    [[ $name =~ ^(cni-|netns-)?[0-9a-f]{8}(-[0-9a-f]{4}){3}-[0-9a-f]{12}$ ]] && continue
    add_name netns netns - "$path" "$(date -r "$path" +%s%N)" "$name" '{}'
  done
}
