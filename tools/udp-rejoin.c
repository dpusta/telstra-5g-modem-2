/* One client-to-wired-host UDP run. See KERNEL_PORT.md for the topology. */
#define _POSIX_C_SOURCE 200809L
#include <arpa/inet.h>
#include <errno.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>
#include <sys/time.h>
#include <unistd.h>

enum { PORT = 48765, COUNT = 10000, SIZE = 1200 };

static void check(int ok, const char *what)
{
	if (!ok) {
		perror(what);
		exit(2);
	}
}

static double now(void)
{
	struct timespec t;
	check(clock_gettime(CLOCK_MONOTONIC, &t) == 0, "clock_gettime");
	return t.tv_sec + t.tv_nsec * 1e-9;
}

static void packet(unsigned char *buf, unsigned i)
{
	uint32_t seq = htonl(i);
	memcpy(buf, &seq, sizeof(seq));
	for (unsigned j = sizeof(seq); j < SIZE; j++)
		buf[j] = (unsigned char)(i + j);
}

static int upload(int fd)
{
	unsigned char buf[SIZE];
	double start = now();
	check(send(fd, "start", 5, 0) == 5, "start");
	if (recv(fd, buf, sizeof(buf), 0) != 2 || memcmp(buf, "OK", 2)) {
		fprintf(stderr, "Missing or invalid reply\n");
		return 2;
	}

	/* Neither association/setup time nor scheduler stalls are send credit. */
	double first = now(), deadline = first;
	int resets = 0;
	for (unsigned i = 0; i < COUNT; i++) {
		packet(buf, i);
		check(send(fd, buf, SIZE, 0) == SIZE, "data");
		double t = now();
		deadline += .001;
		if (deadline < t) {
			deadline = t + .001;
			resets++;
		}
		struct timespec wait = { .tv_nsec = (long)((deadline - t) * 1e9) };
		while (nanosleep(&wait, &wait))
			check(errno == EINTR, "nanosleep");
	}
	printf("setup %.2f ms, sent %d in %.3f s, pacing resets %d\n",
	       (first - start) * 1000, COUNT, now() - first, resets);
	return 0;
}

static int receive_run(int fd, struct in_addr expected)
{
	unsigned char buf[SIZE + 1], ref[SIZE], seen[COUNT] = {0};
	struct sockaddr_in peer;
	socklen_t len = sizeof(peer);
	do {
		ssize_t n = recvfrom(fd, buf, sizeof(buf), 0, (void *)&peer, &len);
		check(n >= 0, "start");
		if (peer.sin_addr.s_addr == expected.s_addr && n == 5 &&
		    !memcmp(buf, "start", 5))
			break;
	} while (1);
	check(connect(fd, (void *)&peer, len) == 0, "connect");
	check(send(fd, "OK", 2, 0) == 2, "reply");
	struct timeval idle = { .tv_sec = 2 };
	check(setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &idle, sizeof(idle)) == 0, "idle timeout");

	int got = 0, dup = 0, bad = 0, reordered = 0, high = -1;
	/* Drain until idle so a late or duplicate packet is counted too. */
	for (;;) {
		ssize_t n = recv(fd, buf, sizeof(buf), 0);
		if (n < 0 && (errno == EAGAIN || errno == EWOULDBLOCK))
			break;
		check(n >= 0, "data");
		uint32_t seq;
		if (n != SIZE) {
			bad++;
			continue;
		}
		memcpy(&seq, buf, sizeof(seq));
		seq = ntohl(seq);
		packet(ref, seq);
		if (seq >= COUNT || memcmp(ref, buf, SIZE))
			bad++;
		else if (seen[seq])
			dup++;
		else {
			seen[seq] = 1;
			got++;
			if ((int)seq < high)
				reordered++;
			else
				high = (int)seq;
		}
	}
	printf("received %d/%d, lost %d, duplicates %d, invalid %d, reordered %d\n",
	       got, COUNT, COUNT - got, dup, bad, reordered);
	return got != COUNT || dup || bad;
}

int main(int argc, char **argv)
{
	struct sockaddr_in local = { .sin_family = AF_INET };
	struct sockaddr_in peer = { .sin_family = AF_INET, .sin_port = htons(PORT) };
	if (argc != 4 || (strcmp(argv[1], "listen") && strcmp(argv[1], "send")) ||
	    inet_pton(AF_INET, argv[2], &local.sin_addr) != 1 ||
	    inet_pton(AF_INET, argv[3], &peer.sin_addr) != 1) {
		fprintf(stderr, "usage: %s listen|send LOCAL_IPV4 PEER_IPV4\n", argv[0]);
		return 2;
	}
	alarm(60);
	int listener = !strcmp(argv[1], "listen");
	if (listener)
		local.sin_port = htons(PORT);
	int fd = socket(AF_INET, SOCK_DGRAM, 0);
	check(fd >= 0, "socket");
	check(bind(fd, (void *)&local, sizeof(local)) == 0, "bind");
	struct timeval tv = { .tv_sec = listener ? 30 : 3 };
	check(setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &tv, sizeof(tv)) == 0, "timeout");
	if (listener)
		return receive_run(fd, peer.sin_addr);
	check(connect(fd, (void *)&peer, sizeof(peer)) == 0, "connect");
	return upload(fd);
}
