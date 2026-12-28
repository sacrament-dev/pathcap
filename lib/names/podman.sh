# Names of containers from Podman, those of root. See lib/45-containers.sh.

podman_available() { container_engine_available podman; }
podman_names() { container_engine_names podman; }
podman_event() { container_engine_event podman "$1"; }
podman_container() { container_engine_container podman "$1"; }
podman_published() { container_engine_published podman "$1"; }
podman_running() { container_engine_running podman; }
podman_ports_known() { container_engine_ports_known podman; }

# The versions of Podman write the time in different ways, so it is left out.
podman_events=(podman events --filter type=container --filter event=start --filter event=died
  --format '{{.Status}} {{.ID}} - {{.Name}}')
