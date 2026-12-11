// 测试用：对 argv[1] 的 80 端口发一个 HTTP 请求，收到回应就退出 0，否则退出 1。
// 用来模拟「名字里带括号、逗号的程序」（系统自带的 curl 改名后 macOS 不让运行）。
#include <stdio.h>
#include <string.h>
#include <unistd.h>
#include <netdb.h>
#include <sys/socket.h>
#include <sys/time.h>
int main(int argc, char **argv) {
    if (argc < 2) return 2;
    struct addrinfo h = {0}, *r;
    h.ai_family = AF_INET; h.ai_socktype = SOCK_STREAM;
    if (getaddrinfo(argv[1], "80", &h, &r)) return 1;
    int s = socket(r->ai_family, r->ai_socktype, 0);
    struct timeval tv = {6, 0};
    setsockopt(s, SOL_SOCKET, SO_RCVTIMEO, &tv, sizeof tv);
    setsockopt(s, SOL_SOCKET, SO_SNDTIMEO, &tv, sizeof tv);
    if (connect(s, r->ai_addr, r->ai_addrlen)) return 1;
    char req[512]; snprintf(req, sizeof req, "GET / HTTP/1.0\r\nHost: %s\r\n\r\n", argv[1]);
    if (write(s, req, strlen(req)) < 0) return 1;
    char buf[16];
    return read(s, buf, sizeof buf) >= 5 && !strncmp(buf, "HTTP/", 5) ? 0 : 1;
}
