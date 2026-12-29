// SPDX-License-Identifier: GPL-2.0-only
/* Read-only walk of xwrt's MAC + IP grant sets. Process one
 * netlink datagram at a time. A failed/interrupted dump is never a result.
 */
#include <arpa/inet.h>
#include <linux/netfilter.h>
#include <linux/netfilter/nf_tables.h>
#include <linux/netfilter/nfnetlink.h>
#include <libmnl/libmnl.h>
#include <stdbool.h>
#include <stdint.h>
#include <stdio.h>
#include <string.h>
#include <sys/time.h>

enum { PREVIEW = 100 };
struct grant {
	unsigned char mac[6], ip[16];
};

struct summary {
	unsigned count;
	bool all, fake;
	struct grant first[PREVIEW];
};

static int emit(const struct grant *g, bool fake)
{
	char ip[INET6_ADDRSTRLEN];
	if (!inet_ntop(fake ? AF_INET : AF_INET6, g->ip, ip, sizeof(ip)))
		return -1;
	const unsigned char *m = g->mac;
	return printf("%02x:%02x:%02x:%02x:%02x:%02x %s\n",
		      m[0], m[1], m[2], m[3], m[4], m[5], ip) < 0 ? -1 : 0;
}

// libnftables orders concatenations as a host-endian integer after
// removing the alignment padding. Retain only the smallest PREVIEW keys.
static bool before(const struct grant *a, const struct grant *b)
{
	const unsigned char *x = (const unsigned char *)a, *y = (const unsigned char *)b;
#if __BYTE_ORDER__ == __ORDER_LITTLE_ENDIAN__
	for (int i = sizeof(*a) - 1; i >= 0; i--)
		if (x[i] != y[i])
			return x[i] < y[i];
	return false;
#else
	return memcmp(x, y, sizeof(*a)) < 0;
#endif
}

static void retain(struct summary *s, const struct grant *g)
{
	unsigned i = s->count < PREVIEW ? s->count : PREVIEW;
	while (i && before(g, &s->first[i - 1])) {
		if (i < PREVIEW)
			s->first[i] = s->first[i - 1];
		i--;
	}
	if (i < PREVIEW)
		s->first[i] = *g;
}

static int pair(const struct nlattr *elem, struct summary *s)
{
	const struct nlattr *a, *d;
	const unsigned char *key = NULL;
	size_t width = s->fake ? sizeof(struct in_addr) : sizeof(struct in6_addr);
	mnl_attr_for_each_nested(a, elem) {
		unsigned type = mnl_attr_get_type(a);
		if (type == NFTA_SET_ELEM_FLAGS || type == NFTA_SET_ELEM_KEY_END ||
		    (!s->fake && (type == NFTA_SET_ELEM_EXPIRATION || type == NFTA_SET_ELEM_TIMEOUT)))
			return -1;
		if (type != NFTA_SET_ELEM_KEY)
			continue;
		mnl_attr_for_each_nested(d, a) {
			if (mnl_attr_get_type(d) != NFTA_DATA_VALUE)
				continue;
			/* nft concatenations pad the MAC to a word boundary. */
			if (key || mnl_attr_get_payload_len(d) != 8 + width)
				return -1;
			key = mnl_attr_get_payload(d);
		}
	}
	if (!key)
		return -1;
	struct grant g = {0};
	memcpy(g.mac, key, sizeof(g.mac));
	memcpy(g.ip, key + 8, width);
	if (s->all) {
		if (emit(&g, s->fake))
			return -1;
	} else {
		retain(s, &g);
	}
	s->count++;
	return 0;
}

static int collect(const struct nlmsghdr *h, void *data)
{
	struct summary *s = data;
	const struct nlattr *a, *elem;
	if (h->nlmsg_type != ((NFNL_SUBSYS_NFTABLES << 8) | NFT_MSG_NEWSETELEM) ||
	    (h->nlmsg_flags & NLM_F_DUMP_INTR))
		return MNL_CB_ERROR;
	mnl_attr_for_each(a, h, sizeof(struct nfgenmsg)) {
		if (mnl_attr_get_type(a) != NFTA_SET_ELEM_LIST_ELEMENTS)
			continue;
		mnl_attr_for_each_nested(elem, a) {
			if (pair(elem, s))
				return MNL_CB_ERROR;
		}
	}
	return MNL_CB_OK;
}

static bool dump(struct mnl_socket *nl, struct summary *s)
{
	static char buf[65536] __attribute__((aligned(8)));
	const struct timeval timeout = { .tv_sec = 2 };
	if (setsockopt(mnl_socket_get_fd(nl), SOL_SOCKET, SO_RCVTIMEO, &timeout, sizeof(timeout)) ||
	    mnl_socket_bind(nl, 0, MNL_SOCKET_AUTOPID))
		return false;

	struct nlmsghdr *h = mnl_nlmsg_put_header(buf);
	h->nlmsg_type = (NFNL_SUBSYS_NFTABLES << 8) | NFT_MSG_GETSETELEM;
	h->nlmsg_flags = NLM_F_REQUEST | NLM_F_DUMP;
	h->nlmsg_seq = 1;
	struct nfgenmsg *g = mnl_nlmsg_put_extra_header(h, sizeof(*g));
	g->nfgen_family = NFPROTO_INET;
	g->version = NFNETLINK_V0;
	mnl_attr_put_strz(h, NFTA_SET_ELEM_LIST_TABLE, "xwrt");
	mnl_attr_put_strz(h, NFTA_SET_ELEM_LIST_SET, s->fake ? "fake_allow" : "ipv6_allow_dyn");
	if (mnl_socket_sendto(nl, h, h->nlmsg_len) < 0)
		return false;
	int rc;
	do {
		ssize_t n = mnl_socket_recvfrom(nl, buf, sizeof(buf));
		if (n <= 0)
			return false;
		rc = mnl_cb_run(buf, n, 1, mnl_socket_get_portid(nl), collect, s);
	} while (rc == MNL_CB_OK);
	return rc == MNL_CB_STOP;
}

int main(int argc, char **argv)
{
	struct summary s = { .fake = argc == 2 && !strcmp(argv[1], "fake") };
	s.all = s.fake || (argc == 2 && !strcmp(argv[1], "all"));
	if (argc != 1 && !s.all)
		return 2;
	struct mnl_socket *nl = mnl_socket_open(NETLINK_NETFILTER);
	if (!nl)
		return 1;
	bool ok = dump(nl, &s);
	mnl_socket_close(nl);
	if (!ok)
		return 1;
	if (!s.all) {
		for (unsigned i = 0; i < s.count && i < PREVIEW; i++)
			if (emit(&s.first[i], false))
				return 1;
	}
	printf("#%u\n", s.count);
	return fflush(stdout) != 0;
}
