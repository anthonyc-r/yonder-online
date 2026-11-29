#include "NetClient.h"
#include "Emotes.h"

#ifdef _WIN32
#ifndef NOMINMAX
#define NOMINMAX
#endif
#ifndef WIN32_LEAN_AND_MEAN
#define WIN32_LEAN_AND_MEAN
#endif
#include <winsock2.h>
#include <ws2tcpip.h>
#else
#include <sys/socket.h>
#include <sys/select.h>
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

NetClient::~NetClient() { close(); }

bool NetClient::connected() const {
    std::lock_guard<std::mutex> lock(mutex_);
    // Let poll report a background failure once, including the UI notification.
    return sock_ >= 0;
}

void NetClient::setMoveIntent(float yaw, int8_t forward, int8_t strafe, int8_t vertical) {
    std::lock_guard<std::mutex> lock(mutex_);
    if (sock_ < 0 || failed_ || eof_) return;
    const auto direction = [](int8_t value) { return (value > 0) - (value < 0); };
    moveDirty_ = moveDirty_ || !moveEnabled_ || heldMove_.forward != forward || heldMove_.strafe != strafe ||
                 direction(heldMove_.vertical) != direction(vertical);
    // Turns and same-direction depth changes are paced at 10 Hz; starts, stops and reversals flush
    // on the next worker wakeup (at most 10 ms), independently of render FPS.
    heldMove_ = {movementNow(),yaw,.5f,forward,strafe,vertical};
    moveEnabled_ = true;
}

void NetClient::clearMoveIntent() {
    std::lock_guard<std::mutex> lock(mutex_);
    if (moveEnabled_ && (heldMove_.forward || heldMove_.strafe || heldMove_.vertical)) {
        heldMove_.forward = heldMove_.strafe = heldMove_.vertical = 0;
        heldMove_.at = movementNow(); moveDirty_ = true;
    }
}

std::optional<double> NetClient::moveSentAt(uint32_t sequence) const {
    std::lock_guard<std::mutex> lock(mutex_);
    for (const auto& sent : sentMoves_) if (sent.first == sequence) return sent.second;
    return std::nullopt;
}

bool NetClient::refreshMove(double now) {
    if (!moveEnabled_) return true;
    // A renderer frozen for a full second cannot keep a stale key held forever.
    if (now-heldMove_.at>1.0 && (heldMove_.forward || heldMove_.strafe || heldMove_.vertical)) {
        heldMove_.forward = heldMove_.strafe = heldMove_.vertical = 0; moveDirty_ = true;
    }
    const bool moving = heldMove_.forward || heldMove_.strafe || heldMove_.vertical;
    const bool turned=std::abs(std::remainder(heldMove_.yaw-sentMoveYaw_,6.28318531f))>.001f;
    // A 100 ms refresh stays comfortably inside the server's 250 ms held-input
    // expiry while halving repeated movement packets during steady walking.
    if (!moveDirty_ && ((!moving && !turned) || now-lastMoveAt_<.1)) return true;
    // Keep only the latest intent while the transport is backpressured.
    if (writeOffset_ < writes_.size()) return true;
    if (!sendRaw(encodeMove(++moveSequence_,heldMove_.yaw,heldMove_.forward,heldMove_.strafe,heldMove_.vertical))) return false;
    sentMoves_.emplace_back(moveSequence_,now);
    if (sentMoves_.size()>128) sentMoves_.pop_front();
    lastMoveAt_ = now; sentMoveYaw_ = heldMove_.yaw; moveDirty_ = false;
    return true;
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
    try { worker_ = std::thread(&NetClient::run, this); }
    catch (...) { close(); return false; }
    return true;
}

void NetClient::close() {
    {
        std::lock_guard<std::mutex> lock(mutex_);
        stopping_ = true;
    }
    // select has a short timeout, so joining never waits for a peer or a frame.
    // Join before releasing/reusing the descriptor on reconnect or destruction.
    if (worker_.joinable()) worker_.join();
    std::lock_guard<std::mutex> lock(mutex_);
    reset();
    stopping_ = false;
}

void NetClient::reset() {
    if (sock_ >= 0) {
        sockClose(sock_);
        sock_ = -1;
    }
    buf_.clear(); writes_.clear(); writeOffset_ = 0; eof_ = false;
    commandReady_ = false; failed_ = false;
    moveEnabled_ = moveDirty_ = false; heldMove_ = {};
    moveSequence_ = 0; lastMoveAt_ = 0; sentMoveYaw_ = 0; sentMoves_.clear();
    for (auto& command : commands_) { command.sent = false; command.accepted = false; }
}

bool NetClient::sendBytes(const std::vector<uint8_t>& bytes) {
    std::lock_guard<std::mutex> lock(mutex_);
    if (sock_ < 0 || eof_ || failed_ || bytes.empty()) return false;
    const unsigned type = bytes.size() >= 6 ? unsigned(bytes[4]) | (unsigned(bytes[5]) << 8) : 0;
    // Cosmetic social actions are transient and must never enter reconnect replay.
    if (type == 12 && bytes.size() > 7 && isEmoteAction(uint16_t(bytes[6]) | (uint16_t(bytes[7]) << 8)))
        return sendRaw(bytes);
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
    const uint16_t civicAction=type==27 && bytes.size()>7 ? uint16_t(bytes[6]) | (uint16_t(bytes[7])<<8) : 0;
    if (type == 28 || (type == 27 && !civicReadAction(civicAction)) || type == 26 || type == 23 || (type == 22 && bytes.size()>6 && bytes[6]>0) || type == 21 || (type == 20 && bytes.size()>6 && bytes[6]==4) || (type == 19 && bytes.size()>6 && ((bytes[6]>0 && bytes[6]<11) || bytes[6]==13 || bytes[6]==14 || (bytes[6]>=16 && bytes[6]<=18))) || (type == 17 && bytes.size()>6 && bytes[6]>0 && bytes[6]!=24) || (type == 16 && bytes.size()>6 && bytes[6]>=7) || type == 15 || (type >= 4 && type <= 9) || (type == 12 && bytes.size() > 7 && (uint16_t(bytes[6]) | (uint16_t(bytes[7]) << 8)) > 1)) {
        if (!commandReady_ || commands_.size() >= commandLimit_ || bytes.size() > (type==19 ? 8254u : 1028u)) return false;
        PendingCommand command;
        std::random_device random;
        for (auto& byte : command.id) byte = uint8_t(random());
        command.raw = bytes;
        command.waitsForCompletion = (type == 6 && bytes.size() > 6) || type == 28 || type == 26 || type == 22 || (type == 12 && bytes.size() > 8 && (bytes[6] == 2 || bytes[6] == 31) && bytes[7] == 0 && bytes[8] == 6);
        commands_.push_back(std::move(command));
        return sendCommand();
    }
    return sendRaw(bytes);
}

bool NetClient::sendCommand() {
    if (!commandReady_) return true;
    // Timed actions pipeline at admission so they can fill the Mind queue.
    // Inventory groups advance one completed transfer at a time: admission
    // alone can mean waiting behind crafting or an asynchronous storage commit.
    // Keep later requests in order until that transfer's terminal result.
    auto next = std::find_if(commands_.begin(), commands_.end(),
        [](const PendingCommand& command) { return !command.accepted || command.waitsForCompletion; });
    if (next == commands_.end() || next->sent) return true;
    auto& command = *next;
    if (command.wire.empty()) command.wire = encodeCommand(command.id, revision_, command.raw);
    command.sent = true;
    return sendRaw(command.wire);
}

bool NetClient::sendRaw(const std::vector<uint8_t>& bytes) {
    if (sock_ < 0 || eof_ || failed_) return false;
    constexpr size_t limit = 64 * 1024;
    if (bytes.size() > limit - (writes_.size() - writeOffset_)) {
        fail();
        return false;
    }
    if (writeOffset_) {
        writes_.erase(writes_.begin(), writes_.begin() + writeOffset_);
        writeOffset_ = 0;
    }
    writes_.insert(writes_.end(), bytes.begin(), bytes.end());
    return true;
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
        if (n <= 0) { fail(); return false; }
        writeOffset_ += size_t(n);
    }
    if (writeOffset_ == writes_.size()) { writes_.clear(); writeOffset_ = 0; }
    return true;
}

void NetClient::fail() {
    failed_ = true;
    // Stop the peer immediately, but retain the descriptor until poll/close
    // acknowledges failure. Never close a descriptor while select uses it.
#ifdef _WIN32
    ::shutdown(sock_, SD_BOTH);
#else
    ::shutdown(sock_, SHUT_RDWR);
#endif
}

void NetClient::run() {
    for (;;) {
        int socket;
        bool writing;
        {
            std::lock_guard<std::mutex> lock(mutex_);
            if (stopping_ || sock_ < 0 || failed_ || eof_) return;
            socket = sock_;
            writing = writeOffset_ < writes_.size();
        }
#ifndef _WIN32
        if (socket >= FD_SETSIZE) {
            std::lock_guard<std::mutex> lock(mutex_);
            fail();
            return;
        }
#endif
        fd_set readable, writable;
        FD_ZERO(&readable); FD_ZERO(&writable);
        FD_SET(socket, &readable);
        if (writing) FD_SET(socket, &writable);
        // Also bounds wakeup latency for newly queued sends and shutdown.
        timeval timeout{0, 10000};
        const int ready = ::select(socket + 1, &readable, &writable, nullptr, &timeout);
        const int error = ready < 0 ? lastErr() : 0;
        std::lock_guard<std::mutex> lock(mutex_);
        if (stopping_ || sock_ < 0 || failed_) return;
        if (ready < 0 && !interrupted(error)) { fail(); return; }
        if (!refreshMove(movementNow()) || !flushWrites()) return;
        if (ready > 0 && FD_ISSET(socket, &readable) && !receiveBytes()) return;
    }
}

bool NetClient::receiveBytes() {
    // Bound each lock hold, but immediately service the next readable batch.
    // Throughput is independent of render FPS.
    constexpr size_t intake = 64 * 1024;
    uint8_t tmp[4096];
    size_t received = 0;
    unsigned reads = 0;
    while (!eof_ && received < intake && reads++ < 32) {
        int n = int(::recv(sock_, reinterpret_cast<char*>(tmp), int(std::min(sizeof(tmp), intake - received)), 0));
        if (n > 0) {
            if (buf_.size() + size_t(n) > receiveLimit_) { fail(); return false; }
            buf_.insert(buf_.end(), tmp, tmp + n);
            received += size_t(n);
            continue;
        }
        if (n == 0) { eof_ = true; break; }
        const int error = lastErr();
        if (wouldBlock(error)) break;
        if (interrupted(error)) continue;
        fail();
        return false;
    }
    return true;
}

bool NetClient::poll(std::vector<Incoming>& out) {
    std::unique_lock<std::mutex> lock(mutex_);
    if (sock_ < 0) return false;
    if (failed_) { lock.unlock(); close(); return false; }
    const size_t previous = out.size();
    if (!decodeFrames(buf_, out)) { lock.unlock(); close(); return false; }
    // Rendering one scenery page per frame must not hold authoritative poses
    // behind hundreds of already-received object pages. Keep the raw scenery
    // queue bounded and ordered, but deliver movement independently of uploads.
    if (!decodeMovementFrames(buf_, out, 128, receiveLimit_)) { lock.unlock(); close(); return false; }
    for (size_t i = previous; i < out.size(); ++i) {
        auto& message = out[i];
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
                // Recover the physical origin of a civic form before removing its
                // durable command, so unrelated completions cannot close it.
                const auto& raw=command->raw;
                if(raw.size()>=22 && raw[4]==27 && raw[5]==0) {
                    const auto read=[&](size_t at,unsigned width) {
                        uint64_t value=0;
                        for(unsigned j=0;j<width;++j) value|=uint64_t(raw[at+j])<<(8*j);
                        return value;
                    };
                    message.civicAction=uint16_t(read(6,2));
                    auto& target=message.civicTarget;
                    target.kind=raw[8]; target.x=uint16_t(read(9,2)); target.y=uint16_t(read(11,2));
                    target.edge=raw[13]; target.id=read(14,8);
                    if((target.kind==12 || target.kind==13) && raw.size()>=30) target.expectedChild=read(22,8);
                }
                if (message.commandStatus == 0) command->accepted = true;
                else commands_.erase(command);
            }
        }
    }
    if (!eof_ && !sendCommand()) { lock.unlock(); close(); return false; }
    // Drain complete final frames over the normal budgets before reporting EOF.
    // An incomplete tail cannot make further progress after the peer closes.
    if (eof_ && out.size() == previous) { lock.unlock(); close(); return false; }
    return true;
}

} // namespace yonder
