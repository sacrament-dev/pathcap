#!/usr/bin/env bats
# Names of pods, with stand-ins for crictl and kubectl.

setup() {
  source "$BATS_TEST_DIRNAME/../lib/00-say.sh"
  source "$BATS_TEST_DIRNAME/../lib/40-names.sh"
  source "$BATS_TEST_DIRNAME/../lib/45-containers.sh"
  source "$BATS_TEST_DIRNAME/../lib/names/kubernetes.sh"
  WORK=$BATS_TEST_TMPDIR
  : > "$WORK/names.tsv"
  : > "$WORK/names.ended"
  mkdir "$WORK/bin"
  PATH="$WORK/bin:$PATH"
  unset SUDO_USER KUBECONFIG
  # What crictl prints for the template: ID CREATED PATH NAME ADDRESSES HOST-PORTS HASH
  cat > "$WORK/bin/crictl" << 'END'
#!/usr/bin/env bash
[[ ! -e $WORK/broken ]] || exit 1
case "$*" in
  *"pods "*) cat "$WORK/pods" ;;
  *ab1) printf '%s\x1f' ab1 2026-12-28T11:36:38.185603394Z "/proc/$TEST_PID/ns/net" shop/web-5c9d8b594f-sq4b8 '10.244.1.4 fd00::4' '8080 -'; printf 5c9d8b594f ;;
  *db0) printf '%s\x1f' db0 2026-12-28T11:36:38Z "/proc/$TEST_PID/ns/net" shop/db-0 10.244.1.5 -; ;;
  *fe2) printf '%s\x1f' fe2 2026-12-28T11:36:38Z '' kube-system/kube-proxy-2jjqk '' -; ;;
esac
END
  cat > "$WORK/bin/kubectl" << 'END'
#!/usr/bin/env bash
case "$*" in
  *services*)
    echo 'service shop/web - 10.96.1.1 80 31000'
    echo 'service shop/db - 10.96.1.2 80 0'
    echo 'service shop/db sql 10.96.1.2 5432 0'
    ;;
  *)
    echo 'pod shop/web - 10.244.1.4 8000'
    echo 'pod shop/db sql 10.244.1.5 5433'
    echo 'pod shop/db - 10.244.1.5 8080'
    ;;
esac
END
  chmod +x "$WORK/bin/"*
  export WORK TEST_PID=$$
  KUBERNETES_NODES=("/ $WORK/bin/crictl")
  printf 'ab1\ndb0\nfe2\n$(touch hacked)\n' > "$WORK/pods"
  NAME_NOTES=()
  kubernetes_prepare
}

@test "pods have their names, and a shorter one if they come from a Deployment" {
  choose_namespace_reader
  kubernetes_names
  [ "$(names_json | jq -c 'map([.kind, .name, .details.namespace, .details.workload, .details.addresses])')" = \
    '[["pod","web-5c9d8b594f-sq4b8","shop","web",["10.244.1.4","fd00::4"]],["pod","db-0","shop",null,["10.244.1.5"]]]' ]
  [ "$(names_json | jq -r '.[0].from')" = 1798457798185603394 ]
  # A pod on the network of its node is not one that is missing.
  [ ! -s "$WORK/names.missed" ]

  printf 'db0\n' > "$WORK/pods"
  # Without an answer, nothing has ended.
  touch "$WORK/broken"
  kubernetes_look || true
  [ ! -s "$WORK/names.ended" ]
  rm "$WORK/broken"
  kubernetes_look
  [ "$(names_json | jq -c 'map(.until != null)')" = '[true,false]' ]
}

@test "a pod by its name, or a service with its ways in" {
  local ways
  ways='shop/web-5c9d8b594f-sq4b8 address 10.244.1.4
shop/web-5c9d8b594f-sq4b8 port 8080
shop/web-5c9d8b594f-sq4b8 address fd00::4
shop/web-5c9d8b594f-sq4b8 port 8080
service/shop/web address 10.96.1.1
service/shop/web port 31000'
  [ "$(kubernetes_container shop/web-5c9d8b594f-sq4b8)" = "$ways" ]
  # The service knows only one of the two addresses.
  [ "$(kubernetes_container web | grep -c 'address 10.')" -eq 2 ]
  KUBERNETES_SERVICES+=$'\n''test/web 10.96.1.9 80 0 10.244.1.9 80'
  run kubernetes_container web
  [ "$status" -eq 2 ]
  [[ "$output" == *"--container shop/web or --container test/web"* ]]
  # On another node.
  [[ "$(kubernetes_container test/web)" == *"address 10.244.1.9"* ]]
  run kubernetes_container nobody
  [ "$status" -eq 1 ]
  run kubernetes_container kube-proxy-2jjqk
  [ "$status" -eq 2 ]
  [[ "$output" == *"on the network of its node"* ]]
}

@test "a port leads to the pods if it is clear which ones" {
  [ "$(kubernetes_published 31000)" = "10.244.1.4 8000 shop/web" ]
  [ "$(kubernetes_published 5432)" = "10.244.1.5 5433 shop/db" ]
  # Two services have it.
  [ -z "$(kubernetes_published 80)" ]
}

@test "kubectl can be set to another cluster" {
  printf 'ab1\n' > "$WORK/pods"
  sed -i 's/10\.244\.1/10.9.9/' "$WORK/bin/kubectl"
  KUBERNETES_SERVICES='' NAME_NOTES=()
  kubernetes_prepare
  [[ "${NAME_NOTES[0]}" == *"another cluster"* ]]
  [ -z "$(kubernetes_published 31000)" ]
}

@test "it says when the cluster does not answer" {
  printf '#!/bin/sh\necho "error: You must be logged in (Unauthorized)" >&2; exit 1\n' > "$WORK/bin/kubectl"
  KUBERNETES_SERVICES='' NAME_NOTES=()
  kubernetes_prepare
  [[ "${NAME_NOTES[0]}" == *"can't ask the cluster"*"Unauthorized"* ]]
  [ -z "$(kubernetes_published 31000)" ]
  # Pods still have their names.
  [[ "$(kubernetes_container web-5c9d8b594f-sq4b8)" == *"address 10.244.1.4"* ]]
}
