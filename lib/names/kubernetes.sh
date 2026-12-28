# Names of the pods on this node, from its container runtime (CRI). That works
# without an account for the cluster. If kubectl works too, --container and
# --port also find the ways that lead through services.
#
# The nodes of kind are containers of Docker. All of them share this kernel, so
# each is asked. A node is "ROOT COMMAND...": its files, and what asks it.

KUBERNETES_NODES=()
KUBERNETES_SOCKETS=(run/containerd/containerd.sock run/k3s/containerd/containerd.sock run/crio/crio.sock run/cri-dockerd.sock)

kubernetes_available() {
  KUBERNETES_NODES=()
  find_this_node
  find_kind_nodes
  ((${#KUBERNETES_NODES[@]}))
}

find_this_node() {
  local socket says='is missing.' answer
  if has crictl; then
    for socket in "${KUBERNETES_SOCKETS[@]}"; do
      # A containerd without the part for Kubernetes is only there for Docker.
      [[ -S /$socket ]] && add_kubernetes_node / crictl --runtime-endpoint "unix:///$socket" && return
    done
    answer=$(ask crictl pods -q 2>&1 > /dev/null | tail -n 1)
    answer=${answer:-It took too long.}
    says="doesn't answer: ${answer:0:300}"
  fi
  [[ ! -d /var/lib/kubelet/pods ]] ||
    NAME_PROBLEMS+=("This looks like a node of Kubernetes. crictl knows the names of its pods, but it $says")
}

find_kind_nodes() {
  local ids id pid is_privileged
  has docker || return
  # Any image can have this label. But who may start a privileged container is
  # root here already. Its programs run inside of it, never here.
  mapfile -t ids < <(ask docker ps -q --no-trunc --filter label=io.x-k8s.kind.cluster 2> /dev/null)
  while read -r id pid is_privileged; do
    [[ $is_privileged == true ]] && ((pid)) && add_kubernetes_node "/proc/$pid/root" docker exec "$id" crictl
  done < <(inspect docker '{{.Id}} {{.State.Pid}} {{.HostConfig.Privileged}}' "${ids[@]}")
}

add_kubernetes_node() {
  KUBERNETES_NODES+=("$*")
  ask_node "$*" pods -q > /dev/null && return
  unset 'KUBERNETES_NODES[-1]'
  return 1
}

# Asks a node with crictl: NODE ARGUMENTS...
ask_node() {
  local command
  read -r -a command <<< "$1"
  shift
  ask "${command[@]:1}" "$@" 2> /dev/null
}

kubernetes_template() {
  local text
  text='{{.status.id}}{{"\x1f"}}{{.status.createdAt}}{{"\x1f"}}'
  # Pods on the network of the node have no path. crictl takes a key that is not
  # there as an error, but `index` does not.
  text+='{{range .info.runtimeSpec.linux.namespaces}}{{if eq .type "network"}}{{with index . "path"}}{{.}}{{end}}{{end}}{{end}}{{"\x1f"}}'
  text+='{{.status.metadata.namespace}}/{{.status.metadata.name}}{{"\x1f"}}'
  text+='{{.status.network.ip}}{{range index .status.network "additionalIps"}} {{.ip}}{{end}}{{"\x1f"}}'
  text+='{{with index .info.config "port_mappings"}}{{range .}}{{with index . "host_port"}}{{.}} {{end}}{{end}}{{end}}-{{"\x1f"}}'
  # In the name of a pod of a Deployment, such as "web-794bbf6bb5-fv2bd".
  text+='{{with index .status "labels"}}{{with index . "pod-template-hash"}}{{.}}{{end}}{{end}}'
  printf '%s' "$text"
}

# Prints a line for each pod of a node, with the parts of the template. If the
# node hangs, that is not tried again for each pod.
list_pods() {
  local node=$1 id end=$((SECONDS + 15))
  for id in $(ask_node "$node" pods -q --no-trunc --state Ready); do
    [[ -n ${2-} && -n ${KNOWN_PODS[$id]-} ]] && continue
    [[ $id =~ ^[0-9a-f]+$ ]] && ((SECONDS < end)) || continue
    ask_node "$node" inspectp -o go-template --template "$(kubernetes_template)" "$id"
    echo
  done | grep .
}

declare -gA KNOWN_PODS=()

kubernetes_names() {
  local node root id created path name addresses hash list workload
  for node in "${KUBERNETES_NODES[@]}"; do
    root=${node%% *}
    while IFS=$SEPARATOR read -r id created path name addresses _ hash; do
      [[ $id =~ ^[0-9a-f]+$ ]] || continue
      KNOWN_PODS[$id]=$node
      # In a node of kind, this link would lead to a folder of this computer.
      path=${path/#\/var\/run\//\/run\/}
      # Pods on the network of the node have none.
      [[ $path =~ ^(/run/netns/[A-Za-z0-9_.-]+|/proc/[0-9]+/ns/net)$ ]] || continue
      read -r -a list <<< "$addresses"
      workload=''
      [[ -n $hash && $name == */*-$hash-* ]] && workload=${name#*/} && workload=${workload%-"$hash"-*}
      add_name kubernetes pod "$id" "${root%/}$path" "$(date -d "$created" +%s%N 2> /dev/null || now)" "${name#*/}" \
        "{\"id\":\"$id\",\"namespace\":$(json_string "${name%%/*}")${workload:+,\"workload\":$(json_string "$workload")},\"addresses\":$(json_strings "${list[@]}")}"
    done < <(list_pods "$node" new)
  done
}

# The runtime has no events that all versions know, so this looks again and again.
kubernetes_look() {
  local id node ready=' ' answer all=1
  for node in "${KUBERNETES_NODES[@]}"; do
    # Without an answer, nobody knows which pods are gone.
    answer=$(ask_node "$node" pods -q --no-trunc --state Ready) || all=''
    ready+="$(tr '\n' ' ' <<< "$answer")"
  done
  for id in "${!KNOWN_PODS[@]}"; do
    [[ -z $all || $ready == *" $id "* ]] && continue
    end_name kubernetes "$id" "$(now)"
    unset 'KNOWN_PODS[$id]'
  done
  kubernetes_names
}

kubernetes_running() { cut -d "$SEPARATOR" -f 4 <<< "$KUBERNETES_PODS"; }

# kubectl, as the person who used sudo, because that is whose account it is.
ask_kubectl() {
  local home command=(kubectl)
  if [[ -z ${KUBECONFIG-} && ${SUDO_USER-} && $EUID == 0 ]]; then
    home=$(getent passwd "$SUDO_USER" | cut -d : -f 6)
    [[ -r $home/.kube/config ]] && command=(setpriv --reuid "$SUDO_UID" --regid "$SUDO_GID" --init-groups env "HOME=$home" kubectl)
  fi
  [[ ${#command[@]} == 1 && -z ${KUBECONFIG-} && ! -r ~/.kube/config && -r /etc/kubernetes/admin.conf ]] &&
    command+=(--kubeconfig /etc/kubernetes/admin.conf)
  ask "${command[@]}" --request-timeout 8s "$@"
}

# Reads the services once, because --port and --container ask for them again and
# again. Each line is "NAMESPACE/SERVICE CLUSTER-ADDRESS PORT NODE-PORT ADDRESS
# TARGET", for each pod behind each port of a service. NODE-PORT can be 0.
KUBERNETES_SERVICES='' KUBERNETES_PODS=''
kubernetes_prepare() {
  local node answer
  KUBERNETES_PODS=$(for node in "${KUBERNETES_NODES[@]}"; do list_pods "$node"; done)
  if ! has kubectl; then
    answer='kubectl is missing.'
  elif answer=$(list_services); then
    KUBERNETES_SERVICES=$answer
    is_this_cluster && return
    KUBERNETES_SERVICES=''
    NAME_NOTES+=("kubectl asks another cluster than the one here ($(ask_kubectl config current-context 2> /dev/null)). So --port doesn't
    know the pods behind a service, and --container only takes names of pods.")
    return
  fi
  answer=$(tail -n 1 <<< "${answer:-It took too long.}")
  NAME_NOTES+=("I can't ask the cluster for its services. So --port doesn't know the pods behind a service, and
    --container only takes names of pods. It says: ${answer:0:300}")
  [[ -z ${SUDO_USER-} || -n ${KUBECONFIG-} ]] || NAME_NOTES[-1]+="
    If your kubeconfig is elsewhere: sudo --preserve-env=KUBECONFIG"
}

# Or what went wrong, and 1.
list_services() {
  local services pods
  services=$(ask_kubectl get services -A -o go-template='{{range .items}}{{$service := .}}{{range .spec.ports}}service {{$service.metadata.namespace}}/{{$service.metadata.name}} {{with .name}}{{.}}{{else}}-{{end}} {{with $service.spec.clusterIP}}{{.}}{{else}}None{{end}} {{.port}} {{with .nodePort}}{{.}}{{else}}0{{end}}{{"\n"}}{{end}}{{end}}' 2>&1) ||
    { printf '%s' "$services" && return 1; }
  pods=$(ask_kubectl get endpointslices -A -o go-template='{{range .items}}{{$slice := .}}{{range .endpoints}}{{range $address := .addresses}}{{range $slice.ports}}pod {{$slice.metadata.namespace}}/{{index $slice.metadata.labels "kubernetes.io/service-name"}} {{with .name}}{{.}}{{else}}-{{end}} {{$address}} {{.port}}{{"\n"}}{{end}}{{end}}{{end}}{{end}}' 2>&1) ||
    { printf '%s' "$pods" && return 1; }
  awk '
    $1 == "service" && NF == 6 { service[$2, $3] = $2 " " $4 " " $5 " " $6 }
    $1 == "pod" && NF == 5 && ($2, $3) in service { print service[$2, $3], $4, $5 }' <<< "$services"$'\n'"$pods"
}

# kubectl can be set to another cluster than the one of this node.
is_this_cluster() {
  local here address
  [[ -n $KUBERNETES_SERVICES ]] || return 0
  here=" $(cut -d "$SEPARATOR" -f 5 <<< "$KUBERNETES_PODS" | tr '\n' ' ')"
  while read -r _ _ _ _ address _; do
    [[ $here == *" $address "* ]] && return
  done <<< "$KUBERNETES_SERVICES"
  return 1
}

# A pod, or the pods of a service: "NAME", or "NAMESPACE/NAME".
kubernetes_container() {
  local wanted=$1 pods=$KUBERNETES_PODS services=$KUBERNETES_SERVICES names found
  names=$({
    cut -d "$SEPARATOR" -f 4 <<< "$pods"
    cut -d ' ' -f 1 <<< "$services"
  } | awk -v wanted="$wanted" '$0 == wanted || (index(wanted, "/") == 0 && substr($0, index($0, "/") + 1) == wanted)' | sort -u)
  [[ -n $names ]] || return 1
  if [[ $names == *$'\n'* ]]; then
    say "pathcap: There are several $wanted. Say which one: --container $(paste -sd ' ' <<< "$names" | sed 's/ / or --container /g')"
    return 2
  fi
  # The addresses of the pod or, if it is a service, of the pods behind it.
  found=" $({
    awk -F "$SEPARATOR" -v name="$names" '$4 == name { print $5 == "" ? "-" : $5 }' <<< "$pods"
    awk -v name="$names" '$1 == name { print $5 }' <<< "$services"
  } | sort -u | tr '\n' ' ')"
  if [[ $found == " - " ]]; then
    say "pathcap: The pod $names is on the network of its node, so it has no address of its own. Use --port instead."
    return 2
  fi
  awk -F "$SEPARATOR" -v found="$found" '
    { count = split($5, list, " ")
      for (i = 1; i <= count; i++) if (index(found, " " list[i] " ")) {
        print $4, "address", list[i]
        sub(" " list[i] " ", " ", found)
        ports = split($6, host, " ")
        for (j = 1; j < ports; j++) print $4, "port", host[j]
      } }
    # Pods on other nodes.
    END { count = split(found, list, " ")
      for (i = 1; i <= count; i++) if (list[i] != "-") print "pod-elsewhere", "address", list[i] }' <<< "$pods"
  # Who asks for a service sends to its address, and the node changes that.
  awk -v found="$found" 'index(found, " " $5 " ") {
      if ($2 != "None") print "service/" $1, "address", $2
      if ($4 != 0) print "service/" $1, "port", $4
    }' <<< "$services" | sort -u
}

# The pods behind the port of a node (NodePort), or behind the port of a service,
# if only one service has it. Many have ports such as 80.
kubernetes_published() {
  awk -v wanted="$1" '
    $4 == wanted { node[$5 " " $6 " " $1] }
    $3 == wanted { if (!($1 in names)) { names[$1]; count++ } inside[$5 " " $6 " " $1] }
    END {
      for (line in node) print line
      if (count == 1) for (line in inside) if (!(line in node)) print line
    }' <<< "$KUBERNETES_SERVICES" | sort
}

kubernetes_ports_known() {
  awk 'NF {
    print $3, "inside", "service/" $1
    print $6, "inside", $1 }' <<< "$KUBERNETES_SERVICES" | sort -u
}
