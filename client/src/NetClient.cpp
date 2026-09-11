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
#include <random>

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
    const auto endpoint = host + ":" + std::to_string(port);
    if (endpoint_ != endpoint) { commands_.clear(); account_.clear(); world_.clear(); }
    endpoint_ = endpoint;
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
    commandReady_ = false;
    for (auto& command : commands_) { command.sent = false; command.accepted = false; }
}

bool NetClient::sendBytes(const std::vector<uint8_t>& bytes) {
    if (sock_ < 0 || eof_) return false;
    const unsigned type = bytes.size() >= 6 ? unsigned(bytes[4]) | (unsigned(bytes[5]) << 8) : 0;
    if (type == 2 && bytes.size() >= 8) {
        const size_t n = size_t(bytes[6]) | (size_t(bytes[7]) << 8);
        if (n > bytes.size() - 8) return false;
        const std::string account(bytes.begin() + 8, bytes.begin() + 8 + n);
        if (account != account_) { commands_.clear(); world_.clear(); }
        account_ = account; commandReady_ = false;
        for (auto& command : commands_) { command.sent = false; command.accepted = false; }
    }
    // Stop must also discard work that has not reached server admission.
    // Retain sent identities until their terminal result for safe reconnects.
    if (type == 12 && bytes.size() > 7 && bytes[6] == 0 && bytes[7] == 0) {
        commands_.erase(std::remove_if(commands_.begin(), commands_.end(),
            [](const PendingCommand& command) { return command.wire.empty(); }), commands_.end());
    }
    if ((type == 16 && bytes.size()>6 && bytes[6]>=7) || type == 15 || (type >= 4 && type <= 9) || (type == 12 && bytes.size() > 7 && (uint16_t(bytes[6]) | (uint16_t(bytes[7]) << 8)) > 1)) {
        if (!commandReady_ || commands_.size() >= 32 || bytes.size() > 1028) return false;
        PendingCommand command;
        std::random_device random;
        for (auto& byte : command.id) byte = uint8_t(random());
        command.raw = bytes;
        commands_.push_back(std::move(command));
        return sendCommand();
    }
    return sendRaw(bytes);
}

bool NetClient::sendCommand() {
    if (!commandReady_) return true;
    // Serialize admission acknowledgements, not action completion. Accepted
    // actions remain here only to reconcile their durable identities.
    auto next = std::find_if(commands_.begin(), commands_.end(),
        [](const PendingCommand& command) { return !command.accepted; });
    if (next == commands_.end() || next->sent) return true;
    auto& command = *next;
    if (command.wire.empty()) command.wire = encodeCommand(command.id, revision_, command.raw);
    command.sent = true;
    return sendRaw(command.wire);
}

bool NetClient::sendRaw(const std::vector<uint8_t>& bytes) {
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
    // Rendering one scenery page per frame must not hold authoritative poses
    // behind hundreds of already-received object pages. Keep the raw scenery
    // queue bounded and ordered, but deliver movement independently of uploads.
    if (!decodeMovementFrames(buf_, out)) { close(); return false; }
    for (size_t i = previous; i < out.size(); ++i) {
        const auto& message = out[i];
        if (message.kind == Incoming::Kind::CommandScope) {
            if (world_ != message.text || generation_ != message.revision) {
                commands_.clear(); commandReady_ = false;
            }
            world_ = message.text; generation_ = message.revision;
        } else if (message.kind == Incoming::Kind::CommandRevision) {
            // Replies and queued pushes can arrive in different batches. An old
            // update must not undo a newer acknowledgement within this life.
            revision_ = commandReady_ ? std::max(revision_, message.revision) : message.revision;
            commandReady_ = true;
        } else if (message.kind == Incoming::Kind::CommandResult) {
            revision_ = std::max(revision_, message.revision);
            auto command = std::find_if(commands_.begin(), commands_.end(),
                [&](const PendingCommand& pending) { return pending.id == message.commandId; });
            if (command != commands_.end()) {
                if (message.commandStatus == 0) command->accepted = true;
                else commands_.erase(command);
            }
        }
    }
    if (!eof_ && !sendCommand()) return false;
    // Drain complete final frames over the normal budgets before reporting EOF.
    // An incomplete tail cannot make further progress after the peer closes.
    if (eof_ && out.size() == previous) { close(); return false; }
    return true;
}

} // namespace yonder
