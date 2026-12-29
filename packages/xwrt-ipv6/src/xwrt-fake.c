// SPDX-License-Identifier: GPL-2.0-only
/*
 * Direct-only FakeIP TPROXY. nft checks the LAN identity and TTL before
 * delivery. Pin a numeric AAAA at flow creation, never resolve a hostname
 * or fall through to IPv4. The PassWall path remains in sing-box.
 */
#define _GNU_SOURCE
#include <arpa/inet.h>
#include <errno.h>
#include <fcntl.h>
#include <netinet/tcp.h>
#include <signal.h>
#include <stdbool.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/epoll.h>
#include <sys/file.h>
#include <time.h>
#include <unistd.h>

enum { PORT = 15064, MARK = 255, BUCKETS = 2048, BURST = 32, CHUNK = 32768 };
enum kind { ACCEPT, DATAGRAM, LAN, WAN, REPLY };
struct flow;
struct watch {
	struct flow *flow;
	int fd;
	enum kind kind;
	uint32_t events;
};
struct queue {
	struct flow *head, *tail;
	unsigned seconds;
};
struct stream {
	struct watch w;
	bool eof;
	unsigned char *pending;
	size_t start, end;
};
/* The alias/port is the source of a UDP reply. It is independent of the
 * LAN client, which sendto supplies for every datagram. One bound socket per
 * mapping makes a heavily used alias very expensive to look up in the kernel.
 * Only the send side is shared. Each mapping still owns its remote socket. */
struct source {
	struct sockaddr_in alias;
	int fd;
	unsigned refs;
	struct source *next;
};
struct mapping {
	struct watch remote;
	struct sockaddr_in client, alias;
	struct sockaddr_in6 target;
	struct flow *next;
	struct source *reply;
};
struct flow {
	union {
		struct stream tcp[2];
		struct mapping udp;
	};
	struct queue *timer;
	struct flow *older, *newer;
	uint64_t until;
	bool datagram, connecting, dead;
};

static int pollfd;
static struct flow *table[BUCKETS], *retired;
static struct source *sources[BUCKETS];
static struct queue timers[] = {
	{ .seconds = 5 }, { .seconds = 10 }, { .seconds = 30 }, { .seconds = 300 }
};
/* One scratch area for the event loop. Only a short TCP write needs storage. */
static unsigned char scratch[65536];
static uint64_t now;

static uint64_t millis(void)
{
	struct timespec ts;
	clock_gettime(CLOCK_BOOTTIME, &ts);
	return (uint64_t)ts.tv_sec * 1000 + ts.tv_nsec / 1000000;
}

static bool interest(struct watch *w, uint32_t mask)
{
	if (mask == w->events)
		return true;
	struct epoll_event e = { .events = mask, .data.ptr = w };
	int op = !mask ? EPOLL_CTL_DEL : w->events ? EPOLL_CTL_MOD : EPOLL_CTL_ADD;
	if (epoll_ctl(pollfd, op, w->fd, &e))
		return false;
	w->events = mask;
	return true;
}

static void unschedule(struct flow *f)
{
	struct queue *q = f->timer;
	if (!q)
		return;
	if (f->older)
		f->older->newer = f->newer;
	else
		q->head = f->newer;
	if (f->newer)
		f->newer->older = f->older;
	else
		q->tail = f->older;
	f->timer = NULL;
}

/* A fixed timeout per queue keeps the deadlines ordered without a tick. */
static void touch(struct flow *f, struct queue *q)
{
	unschedule(f);
	f->timer = q;
	f->until = now + q->seconds * 1000;
	f->older = q->tail;
	f->newer = NULL;
	if (q->tail)
		q->tail->newer = f;
	else
		q->head = f;
	q->tail = f;
}

static struct flow **bucket(const struct sockaddr_in *from, const struct sockaddr_in *to)
{
	uint32_t x = ntohl(from->sin_addr.s_addr) ^ ntohs(from->sin_port);
	x = x * 2654435761u + ntohl(to->sin_addr.s_addr);
	return &table[(x ^ (x >> 16)) % BUCKETS];
}

static struct source **source_slot(const struct sockaddr_in *alias)
{
	uint32_t index = ntohl(alias->sin_addr.s_addr) * 2654435761u ^ ntohs(alias->sin_port);
	return &sources[(index ^ (index >> 16)) % BUCKETS];
}

static void release_source(struct source *s)
{
	if (!s || --s->refs)
		return;
	struct source **p = source_slot(&s->alias);
	while (*p != s)
		p = &(*p)->next;
	*p = s->next;
	close(s->fd);
	free(s);
}

static void finish(struct flow *f)
{
	unschedule(f);
	if (f->datagram) {
		struct mapping *m = &f->udp;
		struct flow **p = bucket(&m->client, &m->alias);
		while (*p != f)
			p = &(*p)->udp.next;
		*p = m->next;
		close(m->remote.fd);
		release_source(m->reply);
	} else {
		for (int i = 0; i < 2; i++) {
			close(f->tcp[i].w.fd);
			free(f->tcp[i].pending);
		}
	}
	/* epoll may also have returned the other end in this same batch. */
	f->dead = true;
	f->newer = retired;
	retired = f;
}

static int expire(void)
{
	uint64_t next = UINT64_MAX;
	for (size_t i = 0; i < sizeof(timers) / sizeof(*timers); i++) {
		struct queue *q = &timers[i];
		while (q->head && q->head->until <= now)
			finish(q->head);
		if (q->head && q->head->until < next)
			next = q->head->until;
	}
	return next == UINT64_MAX ? -1 : (int)(next - now);
}

static bool lookup(const struct sockaddr_in *alias, struct sockaddr_in6 *target)
{
	char path[64], text[INET6_ADDRSTRLEN + 2];
	uint32_t addr = ntohl(alias->sin_addr.s_addr);
	if (alias->sin_family != AF_INET || (addr >> 16) != 0xc612 || !alias->sin_port)
		return false;
	*target = (struct sockaddr_in6){ .sin6_family = AF_INET6, .sin6_port = alias->sin_port };
	struct in6_addr *ip = &target->sin6_addr;
	const int flags = O_RDONLY | O_CLOEXEC | O_NOFOLLOW | O_NONBLOCK;
	int fd = open("/var/run/xwrt-fake/targets", flags);
	if (fd < 0) {
		/* A previous resolver may still use one text file per alias. */
		if (errno != ENOENT)
			return false;
		snprintf(path, sizeof(path), "/var/run/xwrt-fake/198.18.%u.%u",
			 (addr >> 8) & 255, addr & 255);
		fd = open(path, flags);
		if (fd < 0)
			return false;
		ssize_t n = read(fd, text, sizeof(text));
		close(fd);
		if (n < 1 || n >= (ssize_t)sizeof(text) || memchr(text, '\0', n))
			return false;
		if (text[n - 1] == '\n')
			n--;
		text[n] = 0;
		if (inet_pton(AF_INET6, text, ip) != 1)
			return false;
	} else {
		/* Coordinate with the resolver's single-slot pwrite. */
		off_t offset = (addr & 0xffff) * 16;
		bool ok = flock(fd, LOCK_SH) == 0 && pread(fd, ip, 16, offset) == 16;
		close(fd);
		if (!ok)
			return false;
	}
	return !IN6_IS_ADDR_UNSPECIFIED(ip) && !IN6_IS_ADDR_LOOPBACK(ip) &&
		!IN6_IS_ADDR_V4MAPPED(ip) && !IN6_IS_ADDR_LINKLOCAL(ip) &&
		!IN6_IS_ADDR_MULTICAST(ip);
}

static int option(int fd, int level, int key, int value)
{
	return setsockopt(fd, level, key, &value, sizeof(value));
}

static int local_socket(int type, const struct sockaddr_in *addr)
{
	int fd = socket(AF_INET, type | SOCK_CLOEXEC | SOCK_NONBLOCK, 0);
	if (fd >= 0 && (option(fd, IPPROTO_IP, IP_TRANSPARENT, 1) ||
			option(fd, SOL_SOCKET, SO_REUSEADDR, 1) ||
			bind(fd, (const struct sockaddr *)addr, sizeof(*addr)))) {
		close(fd);
		return -1;
	}
	return fd;
}

static int outbound(int type)
{
	int fd = socket(AF_INET6, type | SOCK_CLOEXEC | SOCK_NONBLOCK, 0);
	if (fd >= 0 && (option(fd, SOL_SOCKET, SO_MARK, MARK) ||
			option(fd, IPPROTO_IPV6, IPV6_V6ONLY, 1))) {
		close(fd);
		return -1;
	}
	return fd;
}

static bool retry(void)
{
	return errno == EAGAIN || errno == EINTR;
}

static void tune(int fd)
{
	option(fd, IPPROTO_TCP, TCP_NODELAY, 1);
	option(fd, SOL_SOCKET, SO_KEEPALIVE, 1);
	option(fd, IPPROTO_TCP, TCP_KEEPIDLE, 300);
	option(fd, IPPROTO_TCP, TCP_KEEPINTVL, 75);
}

static bool arm(struct flow *f)
{
	if (f->connecting)
		return interest(&f->tcp[1].w, EPOLLOUT);
	if (f->tcp[0].eof && f->tcp[1].eof)
		return false;
	for (int i = 0; i < 2; i++) {
		struct stream *s = &f->tcp[i];
		uint32_t mask = s->pending ? EPOLLOUT : 0;
		if (!s->eof && !f->tcp[1-i].pending)
			mask |= EPOLLIN;
		if (!interest(&s->w, mask))
			return false;
	}
	return true;
}

static void connect_tcp(int client)
{
	struct sockaddr_in alias;
	struct sockaddr_in6 target;
	socklen_t len = sizeof(alias);
	if (getsockname(client, (struct sockaddr *)&alias, &len) ||
	    !lookup(&alias, &target))
		goto fail;
	int upstream = outbound(SOCK_STREAM);
	if (upstream < 0)
		goto fail;
	tune(client);
	tune(upstream);
	bool pending = connect(upstream, (struct sockaddr *)&target, sizeof(target)) != 0;
	if (pending && errno != EINPROGRESS)
		goto fail_remote;
	struct flow *f = calloc(1, sizeof(*f));
	if (!f)
		goto fail_remote;
	f->tcp[0].w = (struct watch){ f, client, LAN, 0 };
	f->tcp[1].w = (struct watch){ f, upstream, WAN, 0 };
	f->connecting = pending;
	if (pending)
		touch(f, &timers[0]);
	if (!arm(f))
		finish(f);
	return;
fail_remote:
	close(upstream);
fail:
	close(client);
}

/* Keep reading the other half after a FIN. A pending write suspends only
 * its producer, so simultaneous backpressure is safe in both directions. */
static bool transfer(struct watch *w, uint32_t events)
{
	struct flow *f = w->flow;
	struct stream *in = &f->tcp[w->kind == WAN];
	struct stream *out = &f->tcp[w->kind == LAN];
	if (events & EPOLLERR)
		return false;
	if (f->connecting) {
		int error;
		socklen_t len = sizeof(error);
		if (getsockopt(w->fd, SOL_SOCKET, SO_ERROR, &error, &len) || error)
			return false;
		f->connecting = false;
		unschedule(f);
	}
	if (in->pending && (events & (EPOLLOUT | EPOLLHUP))) {
		ssize_t n = send(w->fd, in->pending + in->start, in->end - in->start, 0);
		if (n < 0 && !retry())
			return false;
		if (n > 0 && (in->start += n) == in->end) {
			free(in->pending);
			in->pending = NULL;
		}
	}
	if (!in->eof && !out->pending && (events & (EPOLLIN | EPOLLHUP))) {
		ssize_t n = recv(w->fd, scratch, CHUNK, 0);
		if (n < 0 && !retry())
			return false;
		if (!n) {
			in->eof = true;
			shutdown(out->w.fd, SHUT_WR);
		} else if (n > 0) {
			ssize_t sent = send(out->w.fd, scratch, n, 0);
			if (sent < 0) {
				if (!retry())
					return false;
				sent = 0;
			}
			if (sent < n) {
				out->start = 0;
				out->end = n - sent;
				out->pending = malloc(out->end);
				if (!out->pending)
					return false;
				memcpy(out->pending, scratch + sent, out->end);
			}
		}
	}
	return arm(f);
}

static struct queue *udp_timer(uint16_t port)
{
	switch (ntohs(port)) {
	case 53: case 123: case 3478:
		return &timers[1];
	case 443:
		return &timers[2];
	default:
		return &timers[3];
	}
}

/* Address-dependent mapping. The same client socket can reach multiple
 * ports on the pinned address without changing its external source port. */
static struct flow *mapping(const struct sockaddr_in *client, const struct sockaddr_in *alias)
{
	struct flow **head = bucket(client, alias);
	for (struct flow *f = *head; f; f = f->udp.next) {
		struct mapping *m = &f->udp;
		if (m->client.sin_addr.s_addr == client->sin_addr.s_addr &&
		    m->client.sin_port == client->sin_port &&
		    m->alias.sin_addr.s_addr == alias->sin_addr.s_addr)
			return f;
	}
	struct sockaddr_in6 target;
	if (!lookup(alias, &target))
		return NULL;
	struct flow *f = calloc(1, sizeof(*f));
	if (!f)
		return NULL;
	f->datagram = true;
	int remote = outbound(SOCK_DGRAM);
	f->udp = (struct mapping){
		.remote = { f, remote, REPLY, 0 },
		.client = *client, .alias = *alias, .target = target,
		.next = *head
	};
	if (remote < 0 || !interest(&f->udp.remote, EPOLLIN)) {
		if (remote >= 0)
			close(remote);
		free(f);
		return NULL;
	}
	*head = f;
	touch(f, udp_timer(alias->sin_port));
	return f;
}

static bool receive_udp(int fd)
{
	struct sockaddr_in client, alias = { 0 };
	union {
		struct cmsghdr align;
		unsigned char data[CMSG_SPACE(sizeof(alias))];
	} control;
	struct iovec vec = { scratch, sizeof(scratch) };
	struct msghdr msg = {
		.msg_name = &client, .msg_namelen = sizeof(client),
		.msg_iov = &vec, .msg_iovlen = 1,
		.msg_control = control.data, .msg_controllen = sizeof(control.data)
	};
	ssize_t n = recvmsg(fd, &msg, 0);
	if (n < 0)
		return false;
	if (msg.msg_flags & (MSG_TRUNC | MSG_CTRUNC))
		return true;
	for (struct cmsghdr *c = CMSG_FIRSTHDR(&msg); c; c = CMSG_NXTHDR(&msg, c)) {
		if (c->cmsg_level == IPPROTO_IP && c->cmsg_type == IP_ORIGDSTADDR &&
		    c->cmsg_len >= CMSG_LEN(sizeof(alias))) {
			memcpy(&alias, CMSG_DATA(c), sizeof(alias));
			break;
		}
	}
	if (alias.sin_family != AF_INET || !alias.sin_port)
		return true;
	struct flow *f = mapping(&client, &alias);
	if (!f)
		return true;
	struct mapping *m = &f->udp;
	m->target.sin6_port = alias.sin_port;
	if (sendto(m->remote.fd, scratch, n, 0, (struct sockaddr *)&m->target,
		   sizeof(m->target)) >= 0)
		touch(f, f->timer);
	return true;
}

static struct source *get_source(const struct sockaddr_in *alias)
{
	struct source **head = source_slot(alias);
	for (struct source *s = *head; s; s = s->next) {
		if (s->alias.sin_addr.s_addr == alias->sin_addr.s_addr &&
		    s->alias.sin_port == alias->sin_port) {
			s->refs++;
			return s;
		}
	}
	struct source *s = malloc(sizeof(*s));
	if (!s)
		return NULL;
	int fd = local_socket(SOCK_DGRAM, alias);
	if (fd < 0) {
		free(s);
		return NULL;
	}
	*s = (struct source){ *alias, fd, 1, *head };
	*head = s;
	return s;
}

static bool reply_udp(struct flow *f)
{
	struct mapping *m = &f->udp;
	struct sockaddr_in6 from;
	socklen_t len = sizeof(from);
	ssize_t n = recvfrom(m->remote.fd, scratch, sizeof(scratch), 0,
			     (struct sockaddr *)&from, &len);
	if (n < 0)
		return false;
	if (!IN6_ARE_ADDR_EQUAL(&from.sin6_addr, &m->target.sin6_addr))
		return true;
	if (!m->reply || from.sin6_port != m->alias.sin_port) {
		release_source(m->reply);
		m->alias.sin_port = from.sin6_port;
		m->reply = get_source(&m->alias);
	}
	if (m->reply && sendto(m->reply->fd, scratch, n, 0,
			(struct sockaddr *)&m->client, sizeof(m->client)) >= 0)
		touch(f, f->timer);
	return true;
}

int main(void)
{
	struct sockaddr_in bind_addr = {
		.sin_family = AF_INET, .sin_port = htons(PORT),
		.sin_addr.s_addr = htonl(INADDR_LOOPBACK)
	};
	signal(SIGPIPE, SIG_IGN);
	pollfd = epoll_create1(EPOLL_CLOEXEC);
	struct watch tcp = { .kind = ACCEPT, .fd = local_socket(SOCK_STREAM, &bind_addr) };
	struct watch udp = { .kind = DATAGRAM, .fd = local_socket(SOCK_DGRAM, &bind_addr) };
	if (pollfd < 0 || tcp.fd < 0 || udp.fd < 0 || listen(tcp.fd, SOMAXCONN) ||
	    option(udp.fd, IPPROTO_IP, IP_RECVORIGDSTADDR, 1) ||
	    !interest(&tcp, EPOLLIN) || !interest(&udp, EPOLLIN)) {
		perror("xwrt-fake: tproxy listener");
		return 1;
	}
	uint64_t resume = 0;
	for (;;) {
		struct epoll_event events[64];
		now = millis();
		int wait = expire();
		while (retired) {
			struct flow *f = retired;
			retired = f->newer;
			free(f);
		}
		if (resume && resume <= now) {
			if (!interest(&tcp, EPOLLIN))
				return 1;
			resume = 0;
		}
		if (resume && (wait < 0 || (int)(resume - now) < wait))
			wait = (int)(resume - now);
		int count = epoll_wait(pollfd, events, 64, wait);
		if (count < 0) {
			if (errno == EINTR)
				continue;
			perror("xwrt-fake: epoll");
			return 1;
		}
		now = millis();
		expire();
		for (int i = 0; i < count; i++) {
			struct watch *w = events[i].data.ptr;
			if (w->flow && w->flow->dead)
				continue;
			switch (w->kind) {
			case ACCEPT:
				for (int j = 0; j < BURST; j++) {
					int fd = accept4(w->fd, NULL, NULL, SOCK_NONBLOCK | SOCK_CLOEXEC);
					if (fd < 0) {
						if (errno == EMFILE || errno == ENFILE) {
							if (!interest(w, 0))
								return 1;
							resume = now + 250;
						}
						break;
					}
					connect_tcp(fd);
				}
				break;
			case DATAGRAM:
				for (int j = 0; j < BURST && receive_udp(w->fd); j++)
					;
				break;
			case REPLY:
				for (int j = 0; j < BURST && reply_udp(w->flow); j++)
					;
				break;
			case LAN:
			case WAN:
				if (!transfer(w, events[i].events))
					finish(w->flow);
				break;
			}
		}
	}
}
