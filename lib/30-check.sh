# Whether this computer can record. Everything that is missing is said at once.

PROBLEMS=()
problem() { PROBLEMS+=("$*"); }

check_system() {
  if [[ $(uname -s) != Linux ]]; then
    problem "This is not Linux. With Docker Desktop, the containers run in a virtual machine that pathcap can't reach."
    return
  fi
  ((EUID == 0)) || problem "pathcap has to run as root: put sudo in front."
  [[ -r /sys/kernel/btf/vmlinux ]] ||
    problem "The kernel $(uname -r) has no BTF (/sys/kernel/btf/vmlinux). Both tools need it."
  if ((EUID == 0)); then
    ((CAPABILITIES & 1 << 21)) ||
      problem "Root is limited here (no CAP_SYS_ADMIN), as in a container. Run pathcap on the host itself."
    grep -q ' [tT] kprobe_register\|register_kprobe$' /proc/kallsyms 2> /dev/null ||
      problem "The kernel has no kprobes (CONFIG_KPROBES), which retis needs."
    [[ -e /sys/kernel/tracing/available_events || -e /sys/kernel/debug/tracing/available_events ]] ||
      problem "tracefs is not mounted. Try: mount -t tracefs tracefs /sys/kernel/tracing"
  fi
  if grep -qs '\[confidentiality\]' /sys/kernel/security/lockdown; then
    problem "The kernel is locked down (confidentiality), so nothing may read its memory."
  fi
}

# The capabilities of this process, as a number.
read_capabilities() {
  local name value
  CAPABILITIES=0
  while read -r name value; do
    [[ $name == CapEff: ]] && CAPABILITIES=$((16#$value))
  done < /proc/self/status 2> /dev/null
}

check_tools() {
  local tool
  for tool in awk tar gzip stat date mktemp nsenter setpriv setsid flock timeout; do
    has "$tool" || problem "The command $tool is missing."
  done
  # Small systems have commands with these names that can do less.
  if { has setpriv && ! setpriv --pdeathsig TERM -- true 2> /dev/null; } || ! find / -maxdepth 0 -printf '' 2> /dev/null ||
    [[ $(date +%N) != [0-9]* ]]; then
    problem "The commands of this system can do too little, as those of BusyBox. pathcap needs those of
    util-linux 2.33 or later, GNU coreutils, GNU findutils and GNU tar."
  fi
}

check_retis() {
  local error hint=''
  if [[ -n $RETIS_IMAGE ]]; then
    has docker || has podman || problem "--retis-image needs Docker or Podman."
  elif ! has "$RETIS"; then
    [[ -z ${SUDO_USER-} ]] || hint="
    If you have it: sudo doesn't look in your own folders. Use --retis /path/to/retis"
    problem "retis is missing. How to get it: https://retis.readthedocs.io/en/stable/install/
    With Docker, you can use its image instead:
    sudo $SELF --retis-image quay.io/retis/retis$(for word in "${ARGUMENTS[@]}"; do printf ' %s' "$(quote "$word")"; done)$hint"
  elif ! error=$("$RETIS" --version 2>&1 > /dev/null); then
    problem "retis is there, but doesn't start: ${error##*$'\n'}"
  fi
}

# bpf-ninja is only needed if there are BPF programs that see packets.
check_bpf_tools() {
  [[ -n $BPF ]] || return
  if ! has bpftool || ! bpftool version > /dev/null 2>&1; then
    BPF_MISSING="bpftool is missing. You can ignore this, unless this computer has XDP or tc programs, as with Cilium."
  elif ! has "$BPF_NINJA"; then
    BPF_MISSING="bpf-ninja is missing. You can ignore this, unless this computer has XDP or tc programs, as with Cilium. How to get it: https://github.com/takehaya/bpf-ninja"
  fi
}
BPF_MISSING=''

check_all() {
  read_capabilities
  check_system
  check_tools
  check_retis
  check_bpf_tools
}

report_problems() {
  ((${#PROBLEMS[@]})) || return 0
  local text
  say "pathcap can't record here:"
  for text in "${PROBLEMS[@]}"; do say "  - $text"; done
  return 1
}

run_check() {
  check_all
  local note
  choose_name_sources
  prepare_names
  has perl || has python3 ||
    NAME_NOTES+=("Perl and Python are both missing. If containers come and go, a name can be wrong.")
  report_problems || exit 1
  say "Ready to record."
  if [[ -n $RETIS_IMAGE ]]; then say "  retis:     image $RETIS_IMAGE"; else say "  retis:     $("$RETIS" --version 2> /dev/null)"; fi
  if [[ -n $BPF_MISSING ]]; then
    say "  bpf-ninja: $BPF_MISSING"
  elif [[ -n $BPF ]]; then
    say "  bpf-ninja: $("$BPF_NINJA" --version 2> /dev/null | head -n 1)"
  fi
  say "  names:     from ${NAME_SOURCES[*]:-nowhere}"
  for note in "${NAME_PROBLEMS[@]}" "${NAME_NOTES[@]}"; do say "  Note: $note"; done
}
