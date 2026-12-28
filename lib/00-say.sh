# What pathcap tells people, and small tools for text.

say() { printf '%s\n' "$*" >&2; }
warn() {
  say "Warning: $*"
  WARNINGS+=("$*")
}
fail() {
  say "pathcap: $*"
  exit 1
}
WARNINGS=()

has() { command -v "$1" > /dev/null 2>&1; }

# Nanoseconds since 1970.
now() { date +%s%N; }

# Any text as a string of JSON, with the quotes. Names of processes can hold any
# bytes, and JSON has to be UTF-8.
json_string() {
  local LC_ALL=C text=$1
  if [[ $text == *[$'\x80'-$'\xff']* ]]; then
    if has iconv; then text=$(iconv -f UTF-8 -t UTF-8 -c <<< "$text"); else text=${text//[$'\x80'-$'\xff']/?}; fi
  fi
  # Control characters, which would reach the terminal.
  text=${text//$'\xc2'[$'\x80'-$'\x9f']/?}
  text=${text//\\/\\\\}
  text=${text//\"/\\\"}
  text=${text//$'\n'/\\n}
  text=${text//$'\t'/\\t}
  text=${text//[$'\001'-$'\037\177']/?}
  printf '"%s"' "$text"
}

# Words as a list of JSON strings.
json_strings() {
  local separator='' word
  printf '['
  for word in "$@"; do
    printf '%s%s' "$separator" "$(json_string "$word")"
    separator=,
  done
  printf ']'
}

json_numbers() {
  local IFS=,
  printf '[%s]' "$*"
}

# Joins its arguments after the first with the first.
join() {
  local separator=$1 result=${2-}
  shift 2 || return 0
  while (($#)); do
    result+=$separator$1
    shift
  done
  printf '%s' "$result"
}

# A word for the command line, as a person would write it.
quote() {
  if [[ $1 =~ ^[A-Za-z0-9_./:,=@%+-]+$ ]]; then
    printf '%s' "$1"
  else
    printf '%s' "${1@Q}"
  fi
}

human_size() {
  local bytes=$1
  if ((bytes >= 1048576)); then
    printf '%d.%d MB' $((bytes / 1048576)) $((bytes % 1048576 * 10 / 1048576))
  else
    printf '%d KB' $(((bytes + 1023) / 1024))
  fi
}
