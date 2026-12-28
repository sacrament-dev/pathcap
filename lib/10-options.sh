# The command line.

usage() {
  # The commands can be pasted as they are.
  # shellcheck disable=SC2001
  sed "s|sudo pathcap|sudo $(sed 's/[&|\\]/\\&/g' <<< "$SELF")|" << 'END'
pathcap records the way of network packets through this computer and its
containers, into one file.

  sudo pathcap --port 8080          packets from or to this port
  sudo pathcap --container web      packets from or to this container
  sudo pathcap --host 192.0.2.7     packets from or to this address
  sudo pathcap --all                everything. On a busy computer, that's a lot
  sudo pathcap check                says what is missing, and records nothing

Stop it with Ctrl-C. Then open the file at https://pcaparium.sacrament.dev/paths
The page reads it in your browser. Nothing is uploaded.

What to record. Each can be there more than once, or have a list such as 80,443.
Packets match if one of the ports and one of the hosts or containers does.
  -p, --port N         1 to 65535, TCP and UDP. If Docker or a service of
                       Kubernetes leads it to a container, also the port there
  --host ADDRESS       IPv4 or IPv6
  --container NAME     its addresses, and the ports that lead to it. A name, an ID,
                       or a service of Compose. With Kubernetes a pod or a
                       service, such as shop/web in the namespace shop
  --all

When to stop, besides Ctrl-C
  --for DURATION       such as 30, 30s or 5m
  --max-size SIZE      of what is recorded, such as 50MB (default: 100MB)

How to record
  -o, --output FILE    default: pathcap-DATE-TIME.tar.gz in this folder
  --nft                show the rules of nftables that packets meet. For that,
                       retis adds a table to the firewall while it records. It
                       changes nothing about which packets pass
  --no-stack           don't record which kernel functions called each other
  --no-bpf             don't record BPF programs with bpf-ninja
  --probe FUNCTION     also record at this kernel function
  --names SOURCES      where names come from: auto, none, or a list such as
                       docker,netns (default: auto)
  --retis COMMAND      the program retis, if it is not in the PATH
  --retis-image IMAGE  run retis from a container image instead
  --bpf-ninja COMMAND  the program bpf-ninja, if it is not in the PATH
  --dry-run            only show the commands that would run. It works without
                       sudo, unless only root may ask Docker

  -h, --help
  -V, --version

While it records, all packets of this computer take longer, also those that are
not recorded. On a busy server, use --for 10s.

The file holds the contents of packets, such as passwords that are not encrypted.
Don't pass it on carelessly.
END
}

wrong_usage() {
  printf 'pathcap: %s\nSee: pathcap --help\n' "$*" >&2
  exit 2
}

reset_options() {
  PORTS=() HOSTS=() CONTAINERS=() PROBES=()
  ALL='' COMMAND=record DURATION='' MAX_SIZE=$((100 * 1048576))
  OUTPUT='' NFT='' STACK=1 BPF=1 NAMES=auto DRY_RUN=''
  RETIS=retis RETIS_IMAGE='' BPF_NINJA=bpf-ninja
}

parse_options() {
  reset_options
  local option
  while (($#)); do
    # -p80 and --port=80 are the same as --port 80.
    case $1 in
      -[po]?*) set -- "${1:0:2}" "${1:2}" "${@:2}" ;;
      --*=*)
        option=${1%%=*}
        takes_value "$option" || { set_switch "$option" && wrong_usage "$option takes no value."; }
        set -- "$option" "${1#*=}" "${@:2}"
        ;;
    esac
    option=$1
    shift
    if ! takes_value "$option"; then
      set_switch "$option"
      continue
    fi
    (($#)) || wrong_usage "$option needs a value."
    [[ -n $1 ]] || wrong_usage "The value of $option is empty."
    set_option "$option" "$1"
    shift
  done
  check_scope
}

takes_value() {
  case $1 in
    -p | --port | --host | --container | --for | --max-size | -o | --output | --probe | \
      --names | --retis | --retis-image | --bpf-ninja) return 0 ;;
  esac
  return 1
}

set_option() {
  local value=$2 list
  case $1 in
    -p | --port) add_ports "$value" ;;
    --host) add_hosts "$value" ;;
    --container)
      IFS=', ' read -r -a list <<< "$value"
      CONTAINERS+=("${list[@]}")
      ;;
    --for) set_duration "$value" ;;
    --max-size) set_max_size "$value" ;;
    -o | --output) OUTPUT=$value ;;
    --probe)
      # retis takes more, such as wildcards. Those are easy to get wrong.
      [[ $value =~ ^[A-Za-z_][A-Za-z0-9_.]*$ ]] ||
        wrong_usage "$value is not the name of a kernel function."
      PROBES+=("$value")
      ;;
    --names) NAMES=$value ;;
    --retis) RETIS=$value ;;
    --retis-image) RETIS_IMAGE=$value ;;
    --bpf-ninja) BPF_NINJA=$value ;;
  esac
}

add_hosts() {
  local host hosts
  IFS=', ' read -r -a hosts <<< "$1"
  for host in "${hosts[@]}"; do
    is_address "$host" ||
      wrong_usage "$host is not an IP address, and names don't work here. For a port of this computer, use --port. For a container, --container."
    HOSTS+=("$host")
  done
}

set_duration() {
  [[ $1 =~ ^([0-9]{1,6})(s|m|min|h)?$ ]] && ((10#${BASH_REMATCH[1]} > 0)) ||
    wrong_usage "$1 is not a duration, such as 30s or 5m."
  DURATION=$((10#${BASH_REMATCH[1]}))
  case ${BASH_REMATCH[2]} in
    m*) DURATION=$((DURATION * 60)) ;;
    h) DURATION=$((DURATION * 3600)) ;;
  esac
}

set_max_size() {
  [[ ${1^^} =~ ^([0-9]{1,6})(MB|M|GB|G)$ ]] && ((10#${BASH_REMATCH[1]} > 0)) ||
    wrong_usage "$1 is not a size, such as 50MB or 1GB."
  MAX_SIZE=$((10#${BASH_REMATCH[1]} * 1048576))
  [[ ${BASH_REMATCH[2]} == G* ]] && MAX_SIZE=$((MAX_SIZE * 1024))
  # A tar file can't hold more in one piece.
  ((MAX_SIZE <= 4294967296)) || wrong_usage "The most is 4GB."
}

add_ports() {
  local port ports
  [[ ! $1 =~ ^([0-9]+):[0-9]+$ ]] ||
    wrong_usage "Only the first of the two ports is the one outside. Use --port ${BASH_REMATCH[1]}."
  IFS=', ' read -r -a ports <<< "$1"
  for port in "${ports[@]}"; do
    [[ $port =~ ^[0-9]{1,5}$ ]] && ((10#$port >= 1 && 10#$port <= 65535)) ||
      wrong_usage "${port:-$1} is not a port. It has to be a number from 1 to 65535."
    PORTS+=($((10#$port)))
  done
}

set_switch() {
  case $1 in
    --all) ALL=1 ;;
    --nft) NFT=1 ;;
    --no-stack) STACK='' ;;
    --no-bpf) BPF='' ;;
    --dry-run) DRY_RUN=1 ;;
    -h | --help)
      usage
      exit 0
      ;;
    -V | --version)
      printf 'pathcap %s\n' "$PATHCAP_VERSION"
      exit 0
      ;;
    check) COMMAND=check ;;
    -*) wrong_usage "There is no option $1." ;;
    *[!0-9]*) wrong_usage "I don't know what to do with \"$1\". Do you mean --container $1?" ;;
    *) wrong_usage "I don't know what to do with \"$1\". Do you mean --port $1? For several: --port 80,443" ;;
  esac
}

check_scope() {
  [[ $COMMAND == check ]] && return
  local scope=$((${#PORTS[@]} + ${#HOSTS[@]} + ${#CONTAINERS[@]}))
  if [[ -n $ALL ]]; then
    ((scope == 0)) || wrong_usage "--all is everything. Leave it out to record only a part."
  elif ((scope == 0)); then
    wrong_usage "Say what to record, such as --port 8080 or --container web. --all records everything."
  fi
}

is_address() { is_ipv4 "$1" || is_ipv6 "$1"; }

is_ipv4() {
  local part
  [[ $1 =~ ^[0-9]{1,3}(\.[0-9]{1,3}){3}$ ]] || return 1
  for part in ${1//./ }; do ((10#$part <= 255)) || return 1; done
}

# Good enough to keep anything else out of the filters. The tools check the rest.
is_ipv6() {
  [[ $1 == *:*:* && $1 =~ ^[0-9A-Fa-f:]{2,39}$ && $1 != *:::* ]]
}
