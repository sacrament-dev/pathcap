// Programs that let everything pass, for the case "bpf".
#include <linux/bpf.h>
#include <linux/pkt_cls.h>
#include <bpf/bpf_helpers.h>

SEC("xdp") int xdp_host(struct xdp_md *ctx) { return XDP_PASS; }
SEC("tc/from") int from_container(struct __sk_buff *skb) { return TC_ACT_OK; }
SEC("tc/to") int to_container(struct __sk_buff *skb) { return TC_ACT_OK; }

char _license[] SEC("license") = "GPL";
