// SPDX-License-Identifier: GPL-2.0-only
/* Private socketpair supplied on stdin by a userspace VMM. Both directions have
 * a 32-bit little-endian byte count followed by a complete xnudrm message.
 * A successful MAP sends its blob fd with the count. Only the VMM assigns a PA. */
#include <errno.h>
#include <stdint.h>
#include <stdlib.h>
#include <string.h>
#include <sys/socket.h>
#include <unistd.h>
#include "xnudrmd.h"

static int transfer(int fd, void *buffer, size_t len, int writing)
{
	unsigned char *p = buffer;
	while (len) {
		ssize_t n = writing ? send(fd, p, len, MSG_NOSIGNAL) : read(fd, p, len);
		if (n < 0 && errno == EINTR) continue;
		if (n <= 0) return -1;
		p += n;
		len -= (size_t)n;
	}
	return 0;
}

static int reply_size(int sock, uint32_t size, int blob)
{
	struct iovec vec = { &size, sizeof(size) };
	union { struct cmsghdr align; unsigned char data[CMSG_SPACE(sizeof(int))]; } control = {0};
	struct msghdr msg = { .msg_iov = &vec, .msg_iovlen = 1 };
	if (blob >= 0) {
		msg.msg_control = control.data;
		msg.msg_controllen = sizeof(control.data);
		struct cmsghdr *c = CMSG_FIRSTHDR(&msg);
		c->cmsg_level = SOL_SOCKET;
		c->cmsg_type = SCM_RIGHTS;
		c->cmsg_len = CMSG_LEN(sizeof(blob));
		memcpy(CMSG_DATA(c), &blob, sizeof(blob));
	}
	ssize_t n;
	do { n = sendmsg(sock, &msg, MSG_NOSIGNAL); } while (n < 0 && errno == EINTR);
	if (n <= 0) return -1;
	return transfer(sock, (char *)&size + n, sizeof(size) - n, 1);
}

int vg_vmm_loop(int sock)
{
	const size_t limit = sizeof(struct xnudrm_hdr) + XNUDRM_MAX_MSG;
	struct xnudrm_hdr *in = malloc(limit), *out = malloc(limit);
	int ret = 1;
	if (!in || !out || vg_init()) goto done;
	uint32_t ready = XNUDRM_MAGIC;
	if (transfer(sock, &ready, sizeof(ready), 1)) goto done;
	for (;;) {
		uint32_t size, plen = 0;
		int blob = -1;
		if (transfer(sock, &size, sizeof(size), 0)) break;
		if (size < sizeof(*in) || size > limit || transfer(sock, in, size, 0)) goto done;
		if (in->magic != XNUDRM_MAGIC || in->payload_len != size - sizeof(*in)) goto done;
		*out = *in;
		if (in->op == XNUDRM_MAP) {
			struct xnudrm_range range = {0};
			out->status = vg_export_map(in, &range.len, &blob);
			if (!out->status) { memcpy(out + 1, &range, sizeof(range)); plen = sizeof(range); }
		} else {
			vg_serve(in, (uint8_t *)(in + 1), out, (uint8_t *)(out + 1), &plen);
		}
		out->payload_len = plen;
		size = sizeof(*out) + plen;
		int r = reply_size(sock, size, blob);
		if (blob >= 0) close(blob);
		if (r || transfer(sock, out, size, 1)) goto done;
	}
	ret = 0;
done:
	free(in);
	free(out);
	return ret;
}
