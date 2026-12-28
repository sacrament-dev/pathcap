# Changelog

The versions follow [Semantic Versioning](https://semver.org/).
Before 1.0.0, options can change in a minor version.
The format of the recording has a [version of its own](docs/format.md#versions).

## 0.1.0

The first release.

- Records the way of packets through a Linux host and its containers with retis, and through XDP and tc programs with bpf-ninja.
- Finds the names of containers and pods from Docker, Docker Compose, Podman, Kubernetes on the same node, `ip netns` and processes.
- Follows a published port to the container behind it.
- Writes one file, which Pcaparium opens.
