// SPDX-License-Identifier: GPL-2.0
/* Only request transitions via the stock CCCI monitor. */
#include <fcntl.h>
#include <stdio.h>
#include <string.h>
#include <sys/ioctl.h>
#include <unistd.h>

int main(int argc, char **argv)
{
	unsigned long request;
	unsigned int state;
	int fd;

	if (argc != 2)
		return 2;
	if (!strcmp(argv[1], "on"))
		request = _IO('C', 11);
	else if (!strcmp(argv[1], "off"))
		request = _IO('C', 10);
	else if (!strcmp(argv[1], "restart"))
		request = _IO('C', 0);
	else
		return 2;
	fd = open("/dev/ccci_it", O_RDONLY | O_CLOEXEC | O_NONBLOCK);
	if (fd < 0 || ioctl(fd, _IOR('C', 1, unsigned int), &state) < 0) {
		perror("CCCI state");
		return 1;
	}
	/* CCCI user ABI: 2 = ready. The wrapper also checks the raw
	 * FSM because gated and stopping both have user state zero. */
	if (state != (request == _IO('C', 11) ? 0u : 2u))
		return 1;
	if (ioctl(fd, request, 0) < 0) {
		perror("CCCI power request");
		return 1;
	}
	close(fd);
	return 0;
}
