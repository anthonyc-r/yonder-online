#include "NetClient.h"

#ifdef _WIN32
#ifndef WIN32_LEAN_AND_MEAN
#define WIN32_LEAN_AND_MEAN
#endif
#include <winsock2.h>
#include <ws2tcpip.h>
#else
#include <sys/socket.h>
#include <netinet/in.h>
#include <netinet/tcp.h>
#include <arpa/inet.h>
#include <netdb.h>
#include <unistd.h>
#include <fcntl.h>
#include <errno.h>
#endif

#include <cstring>

namespace yonder {

#ifdef _WIN32
static void setNonBlock(int s) {
    u_long n = 1;
    ioctlsocket(s, FIONBIO, &n);
}
static int lastErr() { return WSAGetLastError(); }
static bool wouldBlock(int e) { return e == WSAEWOULDBLOCK; }
static void sockClose(int s) { closesocket(s); }
#else
static void setNonBlock(int s) {
    int f = fcntl(s, F_GETFL, 0);
    fcntl(s, F_SETFL, f | O_NONBLOCK);
}
static int lastErr() { return errno; }
static bool wouldBlock(int e) { return e == EWOULDBLOCK || e == EAGAIN || e == EINPROGRESS; }
static void sockClose(int s) { ::close(s); }
#endif

static void setNoDelay(int s) {
    int one = 1;
    setsockopt(s, IPPROTO_TCP, TCP_NODELAY, reinterpret_cast<const char*>(&one), sizeof(one));
}

bool NetClient::connectTo(const std::string& host, uint16_t port) {
#ifdef _WIN32
    WSADATA wsa;
    WSAStartup(MAKEWORD(2, 2), &wsa);
#endif
    addrinfo hints{};
    hints.ai_family = AF_INET;
    hints.ai_socktype = SOCK_STREAM;
    addrinfo* res = nullptr;
    if (getaddrinfo(host.c_str(), std::to_string(port).c_str(), &hints, &res) != 0 || !res)
        return false;
    sock_ = int(socket(res->ai_family, res->ai_socktype, res->ai_protocol));
    if (sock_ < 0) {
        freeaddrinfo(res);
        return false;
    }
    if (connect(sock_, res->ai_addr, int(res->ai_addrlen)) < 0) {
        sockClose(sock_);
        sock_ = -1;
        freeaddrinfo(res);
        return false;
    }
    freeaddrinfo(res);
    setNoDelay(sock_);
    setNonBlock(sock_);
    return true;
}

void NetClient::close() {
    if (sock_ >= 0) {
        sockClose(sock_);
        sock_ = -1;
    }
}

bool NetClient::sendBytes(const std::vector<uint8_t>& bytes) {
    if (sock_ < 0) return false;
    size_t sent = 0;
    while (sent < bytes.size()) {
        int n = int(::send(sock_, reinterpret_cast<const char*>(bytes.data() + sent),
                           int(bytes.size() - sent), 0));
        if (n < 0) {
            if (wouldBlock(lastErr())) continue;
            return false;
        }
        sent += size_t(n);
    }
    return true;
}

bool NetClient::poll(std::vector<Incoming>& out) {
    if (sock_ < 0) return false;
    uint8_t tmp[4096];
    for (;;) {
        int n = int(::recv(sock_, reinterpret_cast<char*>(tmp), sizeof(tmp), 0));
        if (n > 0) {
            buf_.insert(buf_.end(), tmp, tmp + n);
            continue;
        }
        if (n == 0) {
            close();
            return false;
        }
        if (wouldBlock(lastErr())) break;
        close();
        return false;
    }
    return decodeFrames(buf_, out);
}

} // namespace yonder
