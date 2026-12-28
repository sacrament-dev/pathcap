# pathcap

[日本語](README.ja.md)

pathcap records how packets travel through a Linux host and its containers, and saves the recording as one file.
[Pcaparium](https://pcaparium.sacrament.dev/paths) opens that file in your browser and draws the path of each packet.
If a container can't be reached, you see how far the packets got.

![Pcaparium shows a host with the containers client, web, api and db. A line follows one packet from client through the host to web.](docs/pcaparium.png)

It works with Docker, Docker Compose, Podman, and Kubernetes pods that run on the same node.
To record, it starts [retis](https://github.com/retis-org/retis) and, if BPF programs handle your packets, [bpf-ninja](https://github.com/takehaya/bpf-ninja).
It then adds the names of the containers.

> [!WARNING]
> - pathcap needs root.
> - All network traffic of the host gets slower while it records. See [what it costs](#what-it-costs), and [what else it does to the host](#what-it-does-to-the-host).
> - The file holds the contents of packets, such as passwords that are not encrypted, the names of containers, and addresses in the memory of the kernel. Don't publish it.

## Install

pathcap is one Bash script.
Download it, compare its checksum, and look at it before you run it as root.

```bash
curl -fLO https://github.com/sacrament-dev/pathcap/releases/latest/download/pathcap
curl -fLO https://github.com/sacrament-dev/pathcap/releases/latest/download/pathcap.sha256
sha256sum -c pathcap.sha256
less pathcap
sudo install -m 755 pathcap /usr/local/bin/pathcap
```

If `sudo` then does not find `pathcap`, as on RHEL, write `sudo /usr/local/bin/pathcap`.
To remove it, delete that file, and the image of retis with `docker rmi quay.io/retis/retis`.

It uses these things on the host where the containers run. Only the first two are always needed:

- Linux with the kernel of a current distribution. The kernel needs BTF (`/sys/kernel/btf/vmlinux`) and kprobes. Docker Desktop does not work, because its containers run in a virtual machine.
- retis. With Docker or Podman you don't have to install it: add `--retis-image quay.io/retis/retis` to every command, and pathcap runs its container image. There are also [packages for Fedora, RHEL and CentOS Stream](https://retis.readthedocs.io/en/stable/install/).
- bpf-ninja 0.36 or later and `bpftool`, but only if XDP or tc programs handle your packets, as with Cilium.
- Perl or Python 3, which most hosts have. Without either, a name can be wrong if containers come and go during the recording.

This command records nothing and lists what is missing:

```bash
sudo pathcap check --retis-image quay.io/retis/retis
```

If it says `Ready to record`, you can record.
You can ignore a missing bpf-ninja or bpftool, unless you use XDP or tc programs.

## Your first recording

Start a container to try it with:

```bash
docker run -d --name web -p 8080:80 nginx:alpine
```

Then record the port 8080. The first time, this downloads the image of retis, which can take a while:

```console
$ sudo pathcap --port 8080 --retis-image quay.io/retis/retis
  Behind port 8080 is web, 172.17.0.2 port 80
Starting. This can take some seconds...
Recording: port 8080 or (host 172.17.0.2 and port 80)
Now make the traffic. Then press Ctrl-C. (It also stops at 100.0 MB.)
```

Wait for `Now make the traffic`.
Then run this in a second terminal:

```bash
curl http://172.17.0.1:8080/
```

This is the usual address of the host in the network of Docker.
With `localhost`, a helper of Docker would take the connection and open a second one to the container.

Go back to the first terminal and press Ctrl-C:

```console
Saving...
Saved /home/you/pathcap-20261228-193000.tar.gz (8 KB)
How often packets were recorded, and where. Each packet counts several times:
      90  this computer
      43  web
Open it at https://pcaparium.sacrament.dev/paths
The page reads it in your browser, and nothing is uploaded. But the file holds the
contents of packets, so don't pass it on carelessly.
```

The file is in the folder where you ran pathcap.
If your browser is on another computer, copy the file there, for example with `scp`.
Open [the page](https://pcaparium.sacrament.dev/paths), press the button Open a recording, and choose the file.
Select a packet in the list to see its path.

`docker rm -f web` removes the container again.

## What to record

If you did not install retis, add `--retis-image quay.io/retis/retis` to each of these.

| To record                                     | Use                                    |
| --------------------------------------------- | -------------------------------------- |
| a port, and the container that it leads to    | `--port 8080`                          |
| several ports                                 | `--port 8080,5000`                     |
| a container, or all of a Compose service      | `--container web`                      |
| several containers                            | `--container web,api`                  |
| a Kubernetes pod or service, on its node      | `--container shop/web`                 |
| a Kubernetes service by its NodePort          | `--port 30456`                         |
| an address                                    | `--host 192.0.2.7`                     |
| everything                                    | `--all`                                |

With ports and also containers or hosts, pathcap records only the packets that match one of each.
Add `--for 30s` to stop after 30 seconds.
`shop/web` is the pod or the service `web` in the namespace `shop`.
`pathcap --help` lists all options.

`--dry-run` only shows the commands that pathcap would run.
It works without root if you may use Docker without root, but only root sees the commands for bpf-ninja.

## What it does to the host

- It asks Docker, Podman, `ip netns` and, on a Kubernetes node, `crictl` for names. In the nodes of kind, it runs `crictl` with `docker exec`. It also reads the names of processes. It never starts, stops or changes your containers.
- On a Kubernetes node, `--port`, `--container` and `check` also read the services and endpoints of the cluster with `kubectl get`. For that it uses your kubeconfig or `/etc/kubernetes/admin.conf`. `--names docker` leaves Kubernetes out.
- retis and bpf-ninja load BPF programs into the kernel that only watch. They are gone when pathcap ends, even if it is killed.
- The firewall stays as it is. Only with `--nft`, retis adds a table to nftables during the recording, to see which rules packets meet.
- With `--retis-image`, Docker or Podman downloads the image and runs it with almost the rights of root on the host. `--dry-run` shows them. On servers that matter, name the image by its digest: `--retis-image quay.io/retis/retis@sha256:...`.
- While it records, the data is in a folder in `/var/tmp` that only root can read. The finished file belongs to you, and only you can read it. In a folder where only root can write, it belongs to root. pathcap never overwrites a file.
- If pathcap is killed with `kill -9`, or can't save the file, the folder in `/var/tmp` stays with the contents of packets. The next run tells you how to delete it.
- pathcap sends nothing anywhere. Pcaparium does not upload the file either.
- `--retis` and `--bpf-ninja` run any program as root. So a rule for sudo that allows only pathcap allows everything.

## What it costs

Every packet of the host takes longer during a recording, including those that are not recorded.
On a small server with 2 CPUs, copying 300 MB from one container to another took 0.09 seconds without pathcap, and between 0.7 and 1.4 seconds with it.
That is 8 to 15 times as long, and still more than 1.5 Gbit per second.
On a busy server, record only for a moment, such as with `--for 10s`.

A recording takes 3 to 10 seconds to start, and stops at 100 MB unless you change `--max-size`.
Pcaparium opens recordings of up to 400 MB.
If there is more traffic than retis can record, pathcap says how many records are missing.

## Limits

- pathcap sees only the host that it runs on, not the other nodes of a cluster.
- It does not record BPF programs that are only reached by a tail call, and at most 16 BPF programs at once.
- For a container that ends within a moment, it sometimes can't tell which packets were its own, for example if several start at once. It then says which container.
- If a container starts again with another address, pathcap does not follow it. It says so.
- It does not find the containers of rootless Docker and rootless Podman.

It was tested with:

- Ubuntu 22.04 and 24.04 on x86-64, with Linux 6.8 and 7.0
- Docker 28 and 29, and Podman 3.4 and 4.9
- Kubernetes in a kind cluster with 3 nodes

The script itself also ran with the commands of Debian 12 and 13, Ubuntu 20.04, AlmaLinux 8 and 9, Fedora 43, openSUSE Leap 15.6, Amazon Linux 2023 and Arch Linux, in containers on the kernel of Ubuntu.

It was not tested with the kernels of other distributions, on Arm, or with other container runtimes and network plugins of Kubernetes.

## Report a problem

[Open an issue](https://github.com/sacrament-dev/pathcap/issues/new/choose), in English or Japanese.
The output of `sudo pathcap check` helps to find the cause. Use the same `--retis-image` as for the recording.
Please don't attach a recording from a real network.

For a security problem, see [SECURITY.md](SECURITY.md).

## Development

```
pathcap        starts here
lib            the parts, in the order in which they are read
lib/names      where names come from. A new environment is a new file here
docs           the format of the recording
tests          bats tests, with a stand-in for retis
lab            whole recordings with a real kernel, Docker, retis and bpf-ninja
scripts        make the single file, and the files of a release
```

```bash
./pathcap --help        # works without making the single file
shellcheck pathcap lib/*.sh lib/names/*.sh scripts/*
scripts/install-cccc    # installs cccc, which finds functions that are hard to read
cccc .
sudo bats tests
```

[docs/format.md](docs/format.md) describes the file, for programs that read or write it.
[lab/README.md](lab/README.md) describes the lab.

## License

pathcap is licensed under the [Apache License 2.0](LICENSE).
retis and bpf-ninja are separate programs with licenses of their own. pathcap starts them, and contains no part of them.
