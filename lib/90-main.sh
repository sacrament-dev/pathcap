main() {
  ARGUMENTS=("$@")
  # What people have to type to run this again.
  SELF=${0##*/}
  [[ $(type -P "$SELF") == "$0" ]] || SELF=$(quote "$0")
  parse_options "$@"
  # What the tools say is read here, so it has to be in English.
  export LC_ALL=C.UTF-8
  umask 077
  case $COMMAND in
    check) run_check ;;
    record) run_record ;;
  esac
}
