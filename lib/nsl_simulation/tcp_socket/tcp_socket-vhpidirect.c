#include <sys/ioctl.h>
#include <unistd.h>
#include <fcntl.h>
#include <errno.h>
#include <stdio.h>
#include <netinet/in.h>
#include <sys/socket.h>
#include <sys/time.h>
#include <string.h>
#include <stdlib.h>
#include <time.h>
#include <sys/socket.h>
#include <arpa/inet.h>
#include <vhpidirect_user.h>

#if 0
#define dprintf printf
#define dperror perror
#else
#define dprintf(...) do{}while(0)
#define dperror(...) do{}while(0)
#endif

static
void hexdump(const void *data, size_t size)
{
    const uint8_t *d = data;
    size_t point;

    for (point = 0; point < size; ++point) {
        if ((point % 16) == 0)
            printf("%04zu |", point);
        if ((point % 16) == 8)
            printf(" ");

        printf(" %02x", d[point]);

        if ((point % 16) == 15)
            printf("\n");
    }

    if (point % 16)
        printf("\n");
}

static void sockaddr_in_from_vhdl(
    struct sockaddr_in *dst,
    const int32_t ip[4],
    int32_t port)
{
    uint32_t tmp = 0;
    for (int i = 0; i < 4; ++i) {
        tmp <<= 8;
        tmp |= ip[i];
    }
    memset(dst, 0, sizeof(*dst));
    dst->sin_addr.s_addr = htonl(tmp);
    dst->sin_port = htons(port);
    dst->sin_family = AF_INET;
}

#ifdef MSG_NOSIGNAL
#define SEND_FLAGS MSG_NOSIGNAL
#else
#define SEND_FLAGS 0
#endif

/* A peer closing its end must not kill the simulator with SIGPIPE. */
static void no_sigpipe(int fd)
{
#ifdef SO_NOSIGPIPE
    const int on = 1;
    setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &on, sizeof(on));
#else
    (void)fd;
#endif
}

struct vhdl_tcp_socket_t
{
    int listen_fd;
    int sock_fd;
};

void tcp_socket_create_listener(
    const int32_t ip[4],
    int32_t port,
    struct vhdl_tcp_socket_t *handle)
{
    struct sockaddr_in addr;
    handle->listen_fd = handle->sock_fd = -1;
  
    sockaddr_in_from_vhdl(&addr, ip, port);

    dprintf("Binding to %08x:%d\n", addr.sin_addr.s_addr, htons(addr.sin_port));

    int fd = socket(AF_INET, SOCK_STREAM, IPPROTO_TCP);
    if (fd < 0) {
        dperror("socket");
        return;
    }

    const int enable = 1;
    setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &enable, sizeof(int));

    int ret = bind(fd, (const struct sockaddr*)&addr, sizeof(addr));
    if (ret < 0) {
        dperror("bind");
        close(fd);
        return;
    }

    ret = listen(fd, 1);
    if (ret < 0) {
        dperror("listen");
        close(fd);
        return;
    }

    handle->listen_fd = fd;
}

void tcp_socket_create_connect(
    const int32_t ip[4],
    int32_t port,
    struct vhdl_tcp_socket_t *handle)
{
    struct sockaddr_in addr;
    handle->listen_fd = handle->sock_fd = -1;
  
    sockaddr_in_from_vhdl(&addr, ip, port);

    dprintf("Connecting to %08x:%d\n", addr.sin_addr.s_addr, htons(addr.sin_port));

    int fd = socket(AF_INET, SOCK_STREAM, IPPROTO_TCP);
    if (fd < 0) {
        dperror("socket");
        return;
    }

    int ret = connect(fd, (const struct sockaddr*)&addr, sizeof(addr));
    if (ret < 0) {
        dperror("connect");
        close(fd);
        return;
    }

    handle->sock_fd = fd;
    no_sigpipe(fd);

    int on = 1;
    ioctl(handle->sock_fd, FIONBIO, &on);
}

static void maybe_accept(
    struct vhdl_tcp_socket_t *handle)
{
    struct sockaddr_in addr;
    socklen_t slen = sizeof(addr);

    if (handle->listen_fd < 0)
        return;

    if (handle->sock_fd >= 0)
        return;

    fd_set read_set;
    int n_ready;
    struct timeval tv = {};

    FD_ZERO(&read_set);
    FD_SET(handle->listen_fd, &read_set);
    n_ready = select(handle->listen_fd + 1, &read_set, NULL, NULL, &tv);

    if (n_ready <= 0)
        return;
    
    handle->sock_fd = accept(handle->listen_fd, (struct sockaddr *)&addr, &slen);
    if (handle->sock_fd < 0)
        return;
    no_sigpipe(handle->sock_fd);

    int on = 1;
    ioctl(handle->sock_fd, FIONBIO, &on);
    
    dprintf("Connection accepted from %08x:%d\n", addr.sin_addr.s_addr, htons(addr.sin_port));
}

void tcp_socket_is_connected(
    struct vhdl_tcp_socket_t *handle,
    uint8_t *status)
{
    maybe_accept(handle);

    *status = handle->sock_fd != -1;
}

void tcp_socket_send_some(
    struct vhdl_tcp_socket_t *handle,
    const struct vhpidirect_array *data,
    int32_t *sent)
{
    maybe_accept(handle);

    *sent = 0;

    if (handle->sock_fd == -1)
        return;

    ssize_t ret = send(handle->sock_fd, data->data, data->range->len,
                       SEND_FLAGS);
    if (ret >= 0) {
        dprintf("Sent %zd of %d bytes\n", ret, (int)data->range->len);
        *sent = ret;
        return;
    }

    if (errno == EAGAIN || errno == EWOULDBLOCK || errno == EINTR)
        return;

    dprintf("Send failed %d, socket is closed\n", errno);
    close(handle->sock_fd);
    handle->sock_fd = -1;
}

void tcp_socket_recv_len(
    struct vhdl_tcp_socket_t *handle,
    int *rlen)
{
    maybe_accept(handle);

    *rlen = 0;

    if (handle->sock_fd == -1)
        return;

    char c;
    ssize_t s = recv(handle->sock_fd, &c, 1, MSG_PEEK);
    if (s == 0) {
        dprintf("Peek returned 0, socket is closed\n");
        close(handle->sock_fd);
        handle->sock_fd = -1;
        return;
    } else if (s < 0 && errno != EAGAIN) {
        dprintf("Peek returned -1, socket is error\n");
        close(handle->sock_fd);
        handle->sock_fd = -1;
        return;
    }
    int nbytes;
    int ret = ioctl(handle->sock_fd, FIONREAD, &nbytes);
    if(ret < 0) {
        dprintf("FIONREAD failed %d\n", errno);
        return;
    }

    if (nbytes)
        dprintf("%d bytes waiting\n", nbytes);

    *rlen = nbytes;
    return;
}

void tcp_socket_recv_data(
    struct vhdl_tcp_socket_t *handle,
    struct vhpidirect_array *rdata,
    int *rlen)
{
    maybe_accept(handle);

    if (handle->sock_fd == -1) {
        *rlen = 0;
        return;
    }

    struct sockaddr_in addr;
    socklen_t addr_size = sizeof(addr);
    ssize_t readlen = recv(handle->sock_fd, rdata->data, rdata->range->len, 0);

    if (readlen == 0) {
        dprintf("Connection closed\n");

        close(handle->sock_fd);
        handle->sock_fd = -1;
    }
    
    dprintf("Received %zu bytes\n", (size_t)readlen);

    *rlen = readlen;
}
