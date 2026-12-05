/*
 * pktdump: bring-up helper for the 6.12 test system (read only). Prints the frames an interface receives (and, with
 * ETH_P_ALL, also the ones it sends), as hex, so the frame bytes themselves can be checked: length, the MTK switch
 * tag, truncation. Usage: pktdump <ifname> <max frames> <seconds> [bytes per frame]
 */
#include <arpa/inet.h>
#include <linux/if_packet.h>
#include <net/ethernet.h>
#include <net/if.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/socket.h>
#include <sys/time.h>
#include <time.h>
#include <unistd.h>

int main(int argc, char **argv)
{
	unsigned char buf[2048];
	struct sockaddr_ll sll;
	struct timeval tv = { 1, 0 };
	int fd, max, secs, show, n = 0;
	time_t end;

	if (argc < 4) {
		fprintf(stderr, "usage: %s <ifname> <max frames> <seconds> [bytes]\n", argv[0]);
		return 2;
	}
	max = atoi(argv[2]);
	secs = atoi(argv[3]);
	show = argc > 4 ? atoi(argv[4]) : 96;
	fd = socket(AF_PACKET, SOCK_RAW, htons(ETH_P_ALL));
	if (fd < 0) {
		perror("socket");
		return 1;
	}
	memset(&sll, 0, sizeof(sll));
	sll.sll_family = AF_PACKET;
	sll.sll_protocol = htons(ETH_P_ALL);
	sll.sll_ifindex = if_nametoindex(argv[1]);
	if (!sll.sll_ifindex || bind(fd, (struct sockaddr *)&sll, sizeof(sll)) < 0) {
		perror("bind");
		return 1;
	}
	setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &tv, sizeof(tv));
	end = time(NULL) + secs;
	while (n < max && time(NULL) < end) {
		struct sockaddr_ll from;
		socklen_t fl = sizeof(from);
		ssize_t len = recvfrom(fd, buf, sizeof(buf), 0, (struct sockaddr *)&from, &fl);
		int i, k;

		if (len <= 0)
			continue;
		n++;
		printf("#%d %s len %zd:", n, from.sll_pkttype == PACKET_OUTGOING ? "TX" : "RX", len);
		k = len < show ? len : show;
		for (i = 0; i < k; i++)
			printf("%s%02x", i % 16 ? " " : "\n  ", buf[i]);
		printf("\n");
		fflush(stdout);
	}
	return 0;
}
