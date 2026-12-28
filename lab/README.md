# Lab

Whole recordings with a real kernel, Docker, retis and bpf-ninja. There are two
ways:

- `sudo lab/real FOLDER` and `sudo lab/kind FOLDER` run on this computer, with its
  Docker, or with a cluster of kind. They are for a computer that nobody needs.
  The workflow `lab` runs them on GitHub Actions, by hand or on the branch
  `lab`.
- `lab/vm` runs the cases below in a virtual machine.

## The virtual machine

Its disk is as new for each run. It needs root and about 5 GB, but no
KVM. Without KVM, a case takes two to five minutes. Two cases can run at the
same time, more make each other too slow.

| Case       | What it is about                                                         |
| ---------- | ------------------------------------------------------------------------ |
| `shop`     | three services of Docker Compose, and a client outside of the host        |
| `bpf`      | XDP and tc programs next to containers, and `--nft`                       |
| `setups`   | IPv6, shared networks, the network of the host                            |
| `troubles` | what is missing, Ctrl-C, and pathcap or retis being killed                |

## Making it

On Ubuntu 24.04:

```bash
apt install qemu-system-x86 linux-image-6.8.0-163-generic \
  linux-modules-extra-6.8.0-163-generic debootstrap clang libbpf-dev
export LAB_BUILD=/var/tmp/pathcap-lab
mkdir -p $LAB_BUILD/tools
debootstrap --variant=minbase noble $LAB_BUILD/root
# In there, with the suites noble and noble-updates, main and universe:
#   iproute2 iptables nftables procps kmod busybox-static docker.io
#   docker-compose-v2 python3-minimal jq libelf1t64 libpcap0.8t64
#   linux-tools-6.8.0-163-generic podman
cp lab/lab-init $LAB_BUILD/root/
clang -O2 -g -target bpf -I/usr/include/x86_64-linux-gnu \
  -c lab/programs.bpf.c -o $LAB_BUILD/tools/programs.o
cp /path/to/retis /path/to/bpf-ninja $LAB_BUILD/tools/
lab/vm disk
```

retis needs the same Python library in the disk that it was built with.

```bash
lab/vm run shop /tmp/shop      # the recording is in /tmp/shop
```

Nothing is downloaded in the virtual machine. The only image is the busybox of
Ubuntu.
