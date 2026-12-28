# Names of containers from Docker. See lib/45-containers.sh.

docker_available() {
  # `podman-docker` makes a command "docker" of Podman, but its events differ.
  if is_podman; then
    NAME_PROBLEMS+=("The command docker is Podman here, which has its own source of names: podman.")
    [[ $NAMES != auto ]] || unset 'NAME_PROBLEMS[-1]'
    return 1
  fi
  see_namespaces
  container_engine_available docker
}
is_podman() { has docker && docker --version 2> /dev/null | grep -i podman > /dev/null; }
docker_names() { container_engine_names docker; }
docker_event() { container_engine_event docker "$1"; }
docker_container() { container_engine_container docker "$1"; }
docker_published() { container_engine_published docker "$1"; }
docker_running() { container_engine_running docker; }
docker_ports_known() { container_engine_ports_known docker; }

# ACTION ID TIME NAME. The time comes before the name, which can be anything. For
# a network that a container gets, NAME is the one of the network.
docker_events=(docker events --filter type=container --filter type=network
  --filter event=connect --filter event=start --filter event=die
  --format '{{.Action}} {{if eq .Type "network"}}{{.Actor.Attributes.container}}{{else}}{{.Actor.ID}}{{end}} {{.TimeNano}} {{.Actor.Attributes.name}}')
