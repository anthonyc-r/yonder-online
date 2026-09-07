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
#include <algorithm>

namespace yonder {

#ifdef _WIN32
static void setNonBlock(int s) {
    u_long n = 1;
    ioctlsocket(s, FIONBIO, &n);
}
static int lastErr() { return WSAGetLastError(); }
static bool wouldBlock(int e) { return e == WSAEWOULDBLOCK; }
static bool interrupted(int e) { return e == WSAEINTR; }
static void sockClose(int s) { closesocket(s); }
#else
static void setNonBlock(int s) {
    int f = fcntl(s, F_GETFL, 0);
    fcntl(s, F_SETFL, f | O_NONBLOCK);
}
static int lastErr() { return errno; }
static bool wouldBlock(int e) { return e == EWOULDBLOCK || e == EAGAIN || e == EINPROGRESS; }
static bool interrupted(int e) { return e == EINTR; }
static void sockClose(int s) { ::close(s); }
#endif

static void setNoDelay(int s) {
    int one = 1;
    setsockopt(s, IPPROTO_TCP, TCP_NODELAY, reinterpret_cast<const char*>(&one), sizeof(one));
}

bool NetClient::connectTo(const std::string& host, uint16_t port) {
    close();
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
#ifdef SO_NOSIGPIPE
    int noSigPipe = 1;
    setsockopt(sock_, SOL_SOCKET, SO_NOSIGPIPE, &noSigPipe, sizeof(noSigPipe));
#endif
    setNonBlock(sock_);
    return true;
}

void NetClient::close() {
    if (sock_ >= 0) {
        sockClose(sock_);
        sock_ = -1;
    }
    buf_.clear(); writes_.clear(); writeOffset_ = 0; eof_ = false;
}

bool NetClient::sendBytes(const std::vector<uint8_t>& bytes) {
    if (sock_ < 0 || eof_) return false;
    constexpr size_t limit = 64 * 1024;
    if (bytes.size() > limit - (writes_.size() - writeOffset_)) {
        if (!flushWrites()) return false;
        if (bytes.size() > limit - (writes_.size() - writeOffset_)) { close(); return false; }
    }
    if (writeOffset_) {
        writes_.erase(writes_.begin(), writes_.begin() + writeOffset_);
        writeOffset_ = 0;
    }
    writes_.insert(writes_.end(), bytes.begin(), bytes.end());
    return flushWrites();
}

bool NetClient::flushWrites() {
    if (eof_) return true;
    // Bound syscalls too: signal interruption or short writes cannot spin.
    for (unsigned attempt = 0; attempt < 16 && writeOffset_ < writes_.size(); ++attempt) {
        int flags = 0;
#ifdef MSG_NOSIGNAL
        flags = MSG_NOSIGNAL;
#endif
        int n = int(::send(sock_, reinterpret_cast<const char*>(writes_.data() + writeOffset_),
                           int(writes_.size() - writeOffset_), flags));
        if (n < 0) {
            const int error = lastErr();
            if (wouldBlock(error)) return true;
            if (interrupted(error)) continue;
        }
        if (n <= 0) { close(); return false; }
        writeOffset_ += size_t(n);
    }
    if (writeOffset_ == writes_.size()) { writes_.clear(); writeOffset_ = 0; }
    return true;
}

bool NetClient::poll(std::vector<Incoming>& out) {
    if (sock_ < 0 || !flushWrites()) return false;
    constexpr size_t intake = 64 * 1024, retained = 2 * 1024 * 1024;
    uint8_t tmp[4096];
    size_t received = 0;
    unsigned reads = 0;
    while (!eof_ && received < intake && reads++ < 32) {
        int n = int(::recv(sock_, reinterpret_cast<char*>(tmp), int(std::min(sizeof(tmp), intake - received)), 0));
        if (n > 0) {
            if (buf_.size() + size_t(n) > retained) { close(); return false; }
            buf_.insert(buf_.end(), tmp, tmp + n);
            received += size_t(n);
            continue;
        }
        if (n == 0) { eof_ = true; break; }
        if (n < 0) {
            const int error = lastErr();
            if (wouldBlock(error)) break;
            if (interrupted(error)) continue;
        }
        close();
        return false;
    }
    const size_t previous = out.size();
    if (!decodeFrames(buf_, out)) { close(); return false; }
    // Drain complete final frames over the normal budgets before reporting EOF.
    // An incomplete tail cannot make further progress after the peer closes.
    if (eof_ && out.size() == previous) { close(); return false; }
    return true;
}

} // namespace yonder
