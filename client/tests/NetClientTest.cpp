#include "NetClient.h"
#include <cstdlib>
#include <cstring>
#include <iostream>
#include <sys/socket.h>
#include <unistd.h>
#include <fcntl.h>
#include <signal.h>

namespace yonder {
struct NetClientTest {
    static void attach(NetClient& client, int fd) {
        client.close(); client.sock_ = fd;
        fcntl(fd, F_SETFL, fcntl(fd,F_GETFL,0) | O_NONBLOCK);
#ifdef SO_NOSIGPIPE
        int enabled = 1;
        setsockopt(fd,SOL_SOCKET,SO_NOSIGPIPE,&enabled,sizeof(enabled));
#endif
    }
    static size_t pending(NetClient& client) { return client.writes_.size() - client.writeOffset_; }
    static size_t buffered(NetClient& client) { return client.buf_.size(); }
    static size_t commands(NetClient& client) { return client.commands_.size(); }
};
}
static void requireAt(bool value, int line) {
    if (!value) { std::cerr << "NetClientTest failure at line " << line << '\n'; std::abort(); }
}
#define require(value) requireAt((value), __LINE__)

static std::vector<uint8_t> readFrame(int fd) {
    uint8_t head[4]; require(recv(fd,head,4,MSG_WAITALL) == 4);
    size_t n = size_t(head[0]) | size_t(head[1]) << 8 | size_t(head[2]) << 16 | size_t(head[3]) << 24;
    require(n <= 2048);
    std::vector<uint8_t> result(head,head+4); result.resize(4+n);
    require(recv(fd,result.data()+4,n,MSG_WAITALL) == ssize_t(n)); return result;
}
static void pushFrame(int fd, uint16_t kind, const std::vector<uint8_t>& payload) {
    auto wire = yonder::frame(kind,payload.data(),uint32_t(payload.size()));
    require(send(fd,wire.data(),wire.size(),0) == ssize_t(wire.size()));
}
static void commandReady(yonder::NetClient& client, int peer, uint8_t revision) {
    std::vector<uint8_t> scope{5,0,'w','o','r','l','d',1,0,0,0,0,0,0,0};
    pushFrame(peer,135,scope); pushFrame(peer,133,{revision,0,0,0,0,0,0,0});
    std::vector<yonder::Incoming> messages; require(client.poll(messages));
}
static void acknowledge(yonder::NetClient& client, int peer, const std::vector<uint8_t>& command, uint8_t status, uint8_t revision) {
    std::vector<uint8_t> payload(command.begin()+6,command.begin()+22);
    payload.push_back(status); payload.push_back(revision); payload.resize(25,0);
    pushFrame(peer,134,payload); std::vector<yonder::Incoming> messages; require(client.poll(messages));
}
static void commandReplay() {
    int pair[2]; require(socketpair(AF_UNIX,SOCK_STREAM,0,pair) == 0);
    yonder::NetClient client; yonder::NetClientTest::attach(client,pair[0]);
    require(client.sendBytes(yonder::encodeLogin("alice","fixture"))); readFrame(pair[1]);
    commandReady(client,pair[1],7);
    require(client.sendBytes(yonder::encodeEmpty(6)));
    auto first = readFrame(pair[1]);
    require(first.size() == 32 && first[4] == 14 && first[22] == 7 && first[30] == 6);
    require(client.sendBytes(yonder::encodeEmpty(5)));
    uint8_t byte; require(recv(pair[1],&byte,1,MSG_DONTWAIT) < 0);
    acknowledge(client,pair[1],first,0,8);
    auto second = readFrame(pair[1]); // Admission releases the next request immediately.
    require(second[22] == 8 && second[30] == 5 && second != first);
    acknowledge(client,pair[1],second,0,8);
    // A delayed background push or older result must not rewind admission.
    pushFrame(pair[1],133,{7,0,0,0,0,0,0,0});
    acknowledge(client,pair[1],first,0,6);
    require(client.sendBytes(yonder::encodeEmpty(6)));
    auto third = readFrame(pair[1]); require(third[22] == 8);
    acknowledge(client,pair[1],third,1,9);
    client.close(); close(pair[1]);
    require(socketpair(AF_UNIX,SOCK_STREAM,0,pair) == 0);
    yonder::NetClientTest::attach(client,pair[0]);
    require(client.sendBytes(yonder::encodeLogin("alice","fixture"))); readFrame(pair[1]);
    commandReady(client,pair[1],12);
    require(readFrame(pair[1]) == first); // Preserve identity, payload AND original revision.
    acknowledge(client,pair[1],first,0,12);
    require(readFrame(pair[1]) == second); // Replay all pending identities, preserving revisions.
    acknowledge(client,pair[1],first,1,12);
    acknowledge(client,pair[1],second,3,12);
    require(recv(pair[1],&byte,1,MSG_DONTWAIT) < 0);
    for (int i=0;i<32;++i) require(client.sendBytes(yonder::encodeEmpty(6)));
    require(!client.sendBytes(yonder::encodeEmpty(6)) && client.connected());
    readFrame(pair[1]);
    client.close(); close(pair[1]);
    require(socketpair(AF_UNIX,SOCK_STREAM,0,pair) == 0);
    yonder::NetClientTest::attach(client,pair[0]);
    require(client.sendBytes(yonder::encodeLogin("bob","fixture"))); readFrame(pair[1]);
    commandReady(client,pair[1],2);
    require(recv(pair[1],&byte,1,MSG_DONTWAIT) < 0); // Never replay another account's commands.
    client.close(); close(pair[1]);
}

static void forageAdmissionAndStop() {
    int pair[2]; require(socketpair(AF_UNIX,SOCK_STREAM,0,pair) == 0);
    yonder::NetClient client; yonder::NetClientTest::attach(client,pair[0]);
    commandReady(client,pair[1],1);
    for (uint16_t x : {10,11,12}) {
        yonder::ContextTarget tile; tile.kind = 1; tile.x = x; tile.y = 10;
        require(client.sendBytes(yonder::encodeContextAct(4,tile)));
    }
    auto first = readFrame(pair[1]);
    acknowledge(client,pair[1],first,0,1); // First forage is still running.
    auto second = readFrame(pair[1]);
    acknowledge(client,pair[1],second,0,1); // One server waiting slot is now full.
    auto third = readFrame(pair[1]);
    require(first != second && second != third);
    acknowledge(client,pair[1],third,2,1); // Server rejects third BEFORE first finishes.
    require(yonder::NetClientTest::commands(client) == 2);
    uint8_t byte; require(recv(pair[1],&byte,1,MSG_DONTWAIT) < 0);
    acknowledge(client,pair[1],first,1,2);
    acknowledge(client,pair[1],second,1,3);
    require(yonder::NetClientTest::commands(client) == 0);
    require(recv(pair[1],&byte,1,MSG_DONTWAIT) < 0); // Rejected work never runs later.

    // Stop while admission itself is pending must discard locally buffered work.
    for (int i=0;i<3;++i) require(client.sendBytes(yonder::encodeEmpty(4)));
    auto active = readFrame(pair[1]);
    const auto stop = yonder::encodeContextAct(0,{});
    require(client.sendBytes(stop)); require(readFrame(pair[1]) == stop);
    require(yonder::NetClientTest::commands(client) == 1);
    acknowledge(client,pair[1],active,0,3);
    acknowledge(client,pair[1],active,3,3);
    require(yonder::NetClientTest::commands(client) == 0);
    require(recv(pair[1],&byte,1,MSG_DONTWAIT) < 0);
    client.close(); close(pair[1]);
}

static void movementBehindScenery() {
    int pair[2]; require(socketpair(AF_UNIX,SOCK_STREAM,0,pair) == 0);
    yonder::NetClient client; yonder::NetClientTest::attach(client,pair[0]);
    // A boundary stripe is roughly 130 object pages. At 12 fps, the old FIFO
    // decoder withheld the acknowledgement for more than ten seconds.
    std::vector<uint8_t> page(23,0); // epoch, offset, last, chunk, wall/item/tree counts
    page[0] = 1;
    page[12] = 1;
    for (int i=0;i<130;++i) pushFrame(pair[1],138,page);
    std::vector<uint8_t> pose(24,0); pose[0] = 7;
    pushFrame(pair[1],106,pose);
    std::vector<uint8_t> ack(20,0); ack[0] = 42;
    pushFrame(pair[1],130,ack);
    std::vector<yonder::Incoming> messages; require(client.poll(messages));
    require(messages.size() == 3);
    require(messages[0].kind == yonder::Incoming::Kind::ObjectPage);
    require(messages[1].kind == yonder::Incoming::Kind::Moved && messages[1].playerId == 7);
    require(messages[2].kind == yonder::Incoming::Kind::InputAck && messages[2].sequence == 42);
    require(yonder::NetClientTest::buffered(client) == 129 * (page.size()+6));
    // Scenery still drains at one page per poll, with no stale pose replay.
    for (int i=0;i<129;++i) {
        messages.clear(); require(client.poll(messages));
        require(messages.size() == 1 && messages[0].kind == yonder::Incoming::Kind::ObjectPage);
    }
    require(yonder::NetClientTest::buffered(client) == 0);
    client.close(); close(pair[1]);
}

int main() {
    alarm(10); // A would-block spin must fail the fixture, not hang CI.
    int pair[2]; require(socketpair(AF_UNIX,SOCK_STREAM,0,pair) == 0);
    int size = 4096; setsockopt(pair[0],SOL_SOCKET,SO_SNDBUF,&size,sizeof(size));
    yonder::NetClient client;
    yonder::NetClientTest::attach(client,pair[0]);
    std::vector<uint8_t> payload(4096,42);
    bool saturated = false;
    for (int i = 0; i < 128; ++i) {
        if (!client.sendBytes(payload)) { saturated = true; break; }
        require(yonder::NetClientTest::pending(client) <= 65536);
    }
    require(saturated && !client.connected()); close(pair[1]);

    require(socketpair(AF_UNIX,SOCK_STREAM,0,pair) == 0);
    yonder::NetClientTest::attach(client,pair[0]);
    // Retain an incomplete frame, then ensure close/rejoin discards it.
    const uint8_t partial[]{20,0,0,0,130,0};
    require(send(pair[1],partial,sizeof(partial),0) == sizeof(partial));
    std::vector<yonder::Incoming> messages;
    require(client.poll(messages) && messages.empty());
    require(yonder::NetClientTest::buffered(client) == sizeof(partial));
    client.close(); close(pair[1]);
    require(yonder::NetClientTest::buffered(client) == 0);
    require(socketpair(AF_UNIX,SOCK_STREAM,0,pair) == 0);
    yonder::NetClientTest::attach(client,pair[0]);
    const uint8_t version[]{uint8_t(yonder::kProtocolVersion),0};
    auto hello = yonder::frame(100,version,2);
    require(send(pair[1],hello.data(),hello.size(),0) == ssize_t(hello.size()));
    require(client.poll(messages) && messages.size() == 1 && messages[0].proto == yonder::kProtocolVersion);
    // Protocol failure closes the socket rather than repeating forever.
    const uint8_t bad[]{1,0,16,0};
    require(send(pair[1],bad,sizeof(bad),0) == sizeof(bad));
    require(!client.poll(messages) && !client.connected()); close(pair[1]);
    require(socketpair(AF_UNIX,SOCK_STREAM,0,pair) == 0);
    yonder::NetClientTest::attach(client,pair[0]);
    require(send(pair[1],hello.data(),hello.size(),0) == ssize_t(hello.size()));
    close(pair[1]); messages.clear();
    require(client.poll(messages) && messages.size() == 1);
    require(!client.sendBytes(hello));
    require(!client.poll(messages) && !client.connected());
    commandReplay();
    forageAdmissionAndStop();
    movementBehindScenery();
    alarm(0);
    std::cout << "PASS client socket backpressure, bounded retention, reconnect, command replay/ordering/admission/account fencing and malformed input\n";
}
