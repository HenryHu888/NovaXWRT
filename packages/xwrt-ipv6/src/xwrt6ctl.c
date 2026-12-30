// SPDX-License-Identifier: GPL-2.0-only
// odhcpd owns multicast ULA and DHCPv6. Only send the delegated /64 to
// confirmed LAN link-local neighbors. The kernel handles NDP and checksum.
#include <arpa/inet.h>
#include <net/if.h>
#include <netinet/icmp6.h>
#include <netinet/in.h>
#include <sys/ioctl.h>
#include <sys/socket.h>
#include <unistd.h>
#include <errno.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <libnetfilter_conntrack/libnetfilter_conntrack.h>

static int advertise(int argc, char **argv)
{
	struct {
		struct nd_router_advert header;
		struct { unsigned char type, len, mac[6]; } slla;
		struct nd_opt_prefix_info pio;
	} ra = {0};
	struct ifreq ifr = {0};
	struct sockaddr_in6 src = { .sin6_family = AF_INET6 };
	struct sockaddr_in6 dst = { .sin6_family = AF_INET6 };
	int hops = 255, fd, failed = 0;
	unsigned lifetime = strtoul(argv[5], NULL, 10);

	src.sin6_scope_id = dst.sin6_scope_id = if_nametoindex(argv[2]);
	if (!src.sin6_scope_id || lifetime > 1800 ||
	    inet_pton(AF_INET6, argv[3], &src.sin6_addr) != 1 || !IN6_IS_ADDR_LINKLOCAL(&src.sin6_addr) ||
	    inet_pton(AF_INET6, argv[4], &ra.pio.nd_opt_pi_prefix) != 1 ||
	    (ra.pio.nd_opt_pi_prefix.s6_addr[0] & 0xe0) != 0x20)
		return 2;

	fd = socket(AF_INET6, SOCK_RAW | SOCK_CLOEXEC, IPPROTO_ICMPV6);
	snprintf(ifr.ifr_name, sizeof(ifr.ifr_name), "%s", argv[2]);
	if (fd < 0 || ioctl(fd, SIOCGIFHWADDR, &ifr) ||
	    setsockopt(fd, IPPROTO_IPV6, IPV6_UNICAST_HOPS, &hops, sizeof(hops)) ||
	    bind(fd, (struct sockaddr *)&src, sizeof(src))) {
		perror("directed RA");
		return 1;
	}

	ra.header.nd_ra_type = ND_ROUTER_ADVERT;
	ra.header.nd_ra_curhoplimit = 64;
	ra.header.nd_ra_router_lifetime = htons(lifetime);
	ra.slla.type = ND_OPT_SOURCE_LINKADDR;
	ra.slla.len = 1;
	memcpy(ra.slla.mac, ifr.ifr_hwaddr.sa_data, 6);
	ra.pio.nd_opt_pi_type = ND_OPT_PREFIX_INFORMATION;
	ra.pio.nd_opt_pi_len = 4;
	ra.pio.nd_opt_pi_prefix_len = 64;
	ra.pio.nd_opt_pi_flags_reserved = ND_OPT_PI_FLAG_ONLINK | ND_OPT_PI_FLAG_AUTO;
	ra.pio.nd_opt_pi_valid_time = ra.pio.nd_opt_pi_preferred_time = htonl(lifetime);
	memset(ra.pio.nd_opt_pi_prefix.s6_addr + 8, 0, 8);
	for (int i = 6; i < argc; ++i) {
		if (inet_pton(AF_INET6, argv[i], &dst.sin6_addr) != 1 ||
		    !IN6_IS_ADDR_LINKLOCAL(&dst.sin6_addr) ||
		    sendto(fd, &ra, sizeof(ra), 0, (struct sockaddr *)&dst, sizeof(dst)) != sizeof(ra))
			failed = 1;
	}
	close(fd);
	return failed;
}

struct revoke {
	struct nfct_handle *delete;
	struct in6_addr *local;
	struct in6_addr remote;
	int count, specific, both, failed, ipv4;
};

static int remove_flow(enum nf_conntrack_msg_type type, struct nf_conntrack *ct, void *data)
{
	struct revoke *r = data;
	const struct in6_addr *src = nfct_get_attr(ct, ATTR_ORIG_IPV6_SRC);
	const struct in6_addr *dst = nfct_get_attr(ct, ATTR_ORIG_IPV6_DST);
	(void)type;
	if (r->ipv4) {
		const void *src4 = nfct_get_attr(ct, ATTR_ORIG_IPV4_SRC);
		const uint8_t *dst4 = nfct_get_attr(ct, ATTR_ORIG_IPV4_DST);
		/* Leave local management, LAN and broadcast traffic alone. */
		if (!dst4 || !dst4[0] || dst4[0] == 10 || dst4[0] == 127 || dst4[0] >= 224 ||
		    (dst4[0] == 100 && (dst4[1] & 192) == 64) ||
		    (dst4[0] == 169 && dst4[1] == 254) ||
		    (dst4[0] == 172 && (dst4[1] & 240) == 16) ||
		    (dst4[0] == 192 && dst4[1] == 168))
			return NFCT_CB_CONTINUE;
		if (src4)
			for (int i = 0; i < r->count; i++) {
				if (memcmp(src4, &r->local[i], sizeof(struct in_addr))) continue;
				if (nfct_query(r->delete, NFCT_Q_DESTROY, ct) < 0 && errno != ENOENT)
					r->failed = 1;
				break;
			}
		return NFCT_CB_CONTINUE;
	}
	if (!src || !dst || (r->specific && !IN6_ARE_ADDR_EQUAL(dst, &r->remote)))
		return NFCT_CB_CONTINUE;
	for (int i = 0; i < r->count; i++) {
		if (IN6_ARE_ADDR_EQUAL(src, &r->local[i]) ||
		    (r->both && IN6_ARE_ADDR_EQUAL(dst, &r->local[i]))) {
			if (nfct_query(r->delete, NFCT_Q_DESTROY, ct) < 0 && errno != ENOENT)
				r->failed = 1;
			break;
		}
	}
	return NFCT_CB_CONTINUE;
}

static int revoke(int argc, char **argv)
{
	struct revoke r = { .count = argc - 3, .both = !strcmp(argv[2], "*") };
	r.specific = !r.both && strcmp(argv[2], "out");
	struct nfct_handle *read;
	r.ipv4 = !strcmp(argv[2], "out4");
	uint8_t family = r.ipv4 ? AF_INET : AF_INET6;
	if (r.ipv4) r.specific = 0;
	if (r.specific && inet_pton(AF_INET6, argv[2], &r.remote) != 1)
		return 2;
	r.local = calloc(r.count, sizeof(*r.local));
	if (!r.local)
		return 1;
	for (int i = 0; i < r.count; i++)
		if (inet_pton(family, argv[i + 3], &r.local[i]) != 1)
			return 2;
	read = nfct_open(CONNTRACK, 0);
	r.delete = nfct_open(CONNTRACK, 0);
	if (!read || !r.delete || nfct_callback_register(read, NFCT_T_ALL, remove_flow, &r) < 0 ||
	    nfct_query(read, NFCT_Q_DUMP, &family) < 0)
		return 1;
	nfct_close(read);
	nfct_close(r.delete);
	free(r.local);
	return r.failed;
}

int main(int argc, char **argv)
{
	if (argc >= 7 && !strcmp(argv[1], "ra"))
		return advertise(argc, argv);
	if (argc >= 4 && !strcmp(argv[1], "revoke"))
		return revoke(argc, argv);
	return 2;
}
