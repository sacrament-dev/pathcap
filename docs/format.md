# The recording file, version 1

A recording is one file, `*.tar.gz`. It holds what the tools wrote, unchanged,
and a manifest that says what each file is and what the network namespaces are
called. Any tar can unpack it. Nothing in it depends on the language that
pathcap is written in, or on the page that opens it.

```
recording.json          the manifest, always the first member
retis.data              what `retis collect --out` wrote
bpf-ninja/42.pcapng     what `bpf-ninja` wrote, one file for each BPF program
bpf-ninja/programs.json what `bpf-ninja --list-progs --json` wrote
logs/retis.log          what the tools said, to find out what went wrong
```

## The archive

- A tar file in the format ustar, compressed with gzip.
- It holds plain files only. Their paths are relative, use `/`, and have no
  `..`. **A reader never unpacks to a disk by these paths without checking
  them**, and ignores links, devices and everything else that is not a file.
- `recording.json` comes first, so that a reader can refuse a file early. A
  reader also takes it from another place, and paths that begin with `./`, so
  that a recording can be unpacked and packed again.
- Each path is there once. A reader refuses a recording with two members of the
  same path, because nobody can say which one is meant.
- A file can be empty, or end in the middle of its last line or packet, if a
  tool was killed. A reader takes what comes before.
- A reader may have limits. pathcap makes at most 4 GB, and 100 MB if nothing
  else was asked for. The page of Pcaparium takes 400 MB, unpacked.

## The manifest

JSON in UTF-8. Numbers that can be larger than 2^53 are strings: times and
cookies.

```json
{
  "format": "pathcap",
  "version": 1,
  "created_by": { "name": "pathcap", "version": "0.1.0" },
  "started_at": "1798453200000000000",
  "stopped_at": "1798453230000000000",
  "stopped_by": "user",
  "system": { "kernel": "6.8.0-163-generic", "architecture": "x86_64" },
  "scope": {
    "all": false,
    "ports": [8080],
    "hosts": [],
    "containers": [],
    "filters": { "retis": "port 8080", "bpf-ninja": "eth/..." }
  },
  "files": [
    { "path": "retis.data", "kind": "retis", "tool_version": "v1.7.2" },
    {
      "path": "bpf-ninja/42.pcapng",
      "kind": "bpf-ninja",
      "tool_version": "0.36.1",
      "program": { "id": 42, "name": "xdp_firewall", "hook": "xdp" }
    },
    { "path": "bpf-ninja/programs.json", "kind": "bpf-ninja-programs" },
    { "path": "logs/retis.log", "kind": "log" }
  ],
  "host_namespace": { "inode": 4026531833, "cookie": "1" },
  "names": [
    {
      "inode": 4026532305,
      "cookie": "12293",
      "from": "1798453100000000000",
      "until": "1798453220000000000",
      "name": "web",
      "kind": "container",
      "source": "docker",
      "details": {
        "id": "d3365a49bad61acd8f7305b74ff2af97bafa5436d4699675e850c9ba6cbb04f2",
        "image": "nginx",
        "compose_project": "shop",
        "compose_service": "web",
        "addresses": ["172.18.0.2"]
      }
    }
  ],
  "warnings": ["Too short to see in which network namespace they were: job-1"]
}
```

| Field            | Meaning                                                                               |
| ---------------- | ------------------------------------------------------------------------------------- |
| `format`         | Always `pathcap`. The name of the tool can change, this can't.                         |
| `version`        | See [Versions](#versions).                                                             |
| `started_at`     | When all tools were recording. Nanoseconds since 1970, like all times here.            |
| `stopped_by`     | `user`, `time`, `size`, or `failure` if a tool ended by itself.                        |
| `scope`          | What was asked for, and the filters that came out of it.                               |
| `files`          | Every other member. `kind` is one of those above. `tool_version` is what the tool says, or the name of its container image. |
| `host_namespace` | The network namespace that pathcap ran in, which is the one of the host.               |
| `names`          | What the network namespaces are called. See below.                                     |
| `warnings`       | What the reader of the recording should know, in English.                              |

Required are `format`, `version` and `files`. Everything else can be missing,
and a reader then does without it.

## Names

An entry says: from `from` until `until`, the network namespace with this inode
and this cookie was the one of `name`.

- `inode` is the number that `stat -L /proc/PID/ns/net` shows. **The kernel uses
  it again** as soon as a namespace is gone, so it is not enough by itself.
- `cookie` is never used again while the kernel runs. It is missing if it could
  not be read. retis writes it as `netns.cookie` on kernels that have it.
- `from` can be before the recording. `until` is missing if it was still there
  at the end, or if nothing said when it ended.
- A container that starts again gets an entry for each time, with the same
  `details.id`.
- `kind` is `container`, `pod`, `netns` (from `ip netns`) or `process`: the
  command of a process in there, if nothing better is known.
- `details` depends on `source`, and is only there to be shown. For containers
  of Compose, `compose_service` is a shorter name, and so is `workload` for the
  pods of a Deployment. Several can have the same one.

Several entries can be about one namespace: the containers of a pod share one,
and so do Docker's `--network container:NAME`. All their names are right. An
entry of `kind` `process` counts only if there is no other.

To find the names for a namespace that a tool recorded at a time:

1. If both have a cookie, the entries with the same cookie.
2. If one of the two has none, the entries with the same inode whose time is the
   nearest: inside `from` to `until`, or else the closest end of it.
3. If there are none, there is no name. Show the inode.

So two entries are about the same namespace if they have the same cookie. If one
of them has none, they are if they have the same inode, and their times overlap.

A container on the network of the host (`--network host`) has an entry with the
inode of `host_namespace`. That namespace is still the host.

## Versions

- `version` goes up only when a reader of the old version would get something
  **wrong**. A reader refuses a version that it doesn't know, and says so.
- Fields, kinds of files, kinds of names and sources can be added without that.
  A reader ignores the ones it doesn't know.

## What is in there

Contents of packets, addresses, the names of containers and images, and
addresses in the memory of the kernel, which help an attacker to break into
that machine. Don't publish a recording, and don't pass
it on carelessly. pathcap writes it so that only its owner can read it.
