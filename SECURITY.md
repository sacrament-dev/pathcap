# Security

Please don't open a public issue for a security problem.
Report it with [Report a vulnerability](https://github.com/sacrament-dev/pathcap/security/advisories/new) instead, in English or Japanese.
Only the maintainers can read it there.

Please don't attach a recording from a real network, because it holds the contents of packets.

pathcap runs as root, so these are examples of what to report:

- a container, or a user without root, can make pathcap run a command, or write or read a file that it should not
- a recording can be read by other users of the host
- something is left in the kernel or in the firewall after pathcap ended

Only the latest release gets fixes.
