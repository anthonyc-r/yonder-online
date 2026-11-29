#include "NetClient.h"
#include <algorithm>
#include <cstdlib>
#include <cstring>
#include <iostream>
#include <sys/socket.h>
#include <unistd.h>
#include <fcntl.h>
#include <signal.h>
#include <chrono>
#include <thread>
#include <netinet/in.h>

namespace yonder {
struct NetClientTest {
    static void attach(NetClient& client, int fd, bool background = true) {
        client.close(); client.sock_ = fd;
        fcntl(fd, F_SETFL, fcntl(fd,F_GETFL,0) | O_NONBLOCK);
#ifdef SO_NOSIGPIPE
        int enabled = 1;
        setsockopt(fd,SOL_SOCKET,SO_NOSIGPIPE,&enabled,sizeof(enabled));
#endif
        if (background) client.worker_ = std::thread(&NetClient::run, &client);
    }
    static bool refreshMove(NetClient& client, double now) { return client.refreshMove(now) && client.flushWrites(); }
    static size_t pending(NetClient& client) { std::lock_guard<std::mutex> lock(client.mutex_); return client.writes_.size() - client.writeOffset_; }
    static size_t buffered(NetClient& client) { std::lock_guard<std::mutex> lock(client.mutex_); return client.buf_.size(); }
    static bool eof(NetClient& client) { std::lock_guard<std::mutex> lock(client.mutex_); return client.eof_; }
    static bool failed(NetClient& client) { std::lock_guard<std::mutex> lock(client.mutex_); return client.failed_; }
    static size_t limit() { return NetClient::receiveLimit_; }
    static size_t commandLimit() { return NetClient::commandLimit_; }
    static size_t commands(NetClient& client) { return client.commands_.size(); }
};
}
static void requireAt(bool value, int line) {
    if (!value) { std::cerr << "NetClientTest failure at line " << line << '\n'; std::abort(); }
}
#define require(value) requireAt((value), __LINE__)

template<class Predicate> static void waitUntil(Predicate ready) {
    const auto deadline = std::chrono::steady_clock::now() + std::chrono::seconds(3);
    while (!ready()) {
        require(std::chrono::steady_clock::now() < deadline);
        std::this_thread::sleep_for(std::chrono::milliseconds(1));
    }
}
static void waitBuffered(yonder::NetClient& client, size_t bytes) {
    waitUntil([&] { return yonder::NetClientTest::buffered(client) >= bytes; });
}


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
    waitBuffered(client, scope.size() + 6 + 8 + 6);
    std::vector<yonder::Incoming> messages; require(client.poll(messages));
}
static void acknowledge(yonder::NetClient& client, int peer, const std::vector<uint8_t>& command, uint8_t status, uint8_t revision) {
    std::vector<uint8_t> payload(command.begin()+6,command.begin()+22);
    payload.push_back(status); payload.push_back(revision); payload.resize(25,0);
    const size_t buffered = yonder::NetClientTest::buffered(client);
    pushFrame(peer,134,payload); waitBuffered(client, buffered + payload.size() + 6);
    std::vector<yonder::Incoming> messages; require(client.poll(messages));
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
    waitBuffered(client,14);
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
    require(yonder::NetClientTest::commandLimit()>=356); // 100 queued actions + active action + 255 carried items.
    for (size_t i=0;i<yonder::NetClientTest::commandLimit();++i) require(client.sendBytes(yonder::encodeEmpty(6)));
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

static void transientEmotes() {
    int pair[2]; require(socketpair(AF_UNIX,SOCK_STREAM,0,pair) == 0);
    yonder::NetClient client; yonder::NetClientTest::attach(client,pair[0]);
    commandReady(client,pair[1],1);
    require(client.sendBytes(yonder::encodeEmpty(5)));
    const auto pending = readFrame(pair[1]);
    yonder::ContextTarget player; player.kind = 5; player.id = (1ULL << 56) | 27;
    for (uint16_t action = 1960; action <= 1975; ++action) {
        const auto emote = yonder::encodeContextAct(action, player);
        require(client.sendBytes(emote));
        require(readFrame(pair[1]) == emote); // Raw action, even with an unacknowledged durable command.
        require(yonder::NetClientTest::commands(client) == 1);
    }
    acknowledge(client,pair[1],pending,1,2);
    require(yonder::NetClientTest::commands(client) == 0);
    client.close(); close(pair[1]);
    require(socketpair(AF_UNIX,SOCK_STREAM,0,pair) == 0);
    yonder::NetClientTest::attach(client,pair[0]);
    commandReady(client,pair[1],2);
    uint8_t byte; require(recv(pair[1],&byte,1,MSG_DONTWAIT) < 0); // No social action survives a reconnect.
    client.close(); close(pair[1]);
}

static void contextualCivicCommands() {
    int pair[2]; require(socketpair(AF_UNIX,SOCK_STREAM,0,pair)==0);
    yonder::NetClient client; yonder::NetClientTest::attach(client,pair[0]);
    commandReady(client,pair[1],1);
    const yonder::ContextTarget target{12,2,1,0,0x0400000000000042ULL,0x0400000100000042ULL};
    const auto mutation=yonder::encodeCivicContext(2220,target,1);
    require(client.sendBytes(mutation));
    const auto pending=readFrame(pair[1]);
    require(pending[4]==14 && pending.size()==mutation.size()+26);
    for(uint16_t action:{2200,2235,2236,2237}) {
        const auto read=yonder::encodeCivicContext(action,target);
        require(client.sendBytes(read)); require(readFrame(pair[1])==read);
        require(yonder::NetClientTest::commands(client)==1);
    }
    std::vector<uint8_t> result(pending.begin()+6,pending.begin()+22);
    result.push_back(1);result.push_back(2);result.resize(25,0);
    pushFrame(pair[1],134,result);waitBuffered(client,result.size()+6);
    std::vector<yonder::Incoming> messages; require(client.poll(messages));
    require(messages.size()==1 && messages[0].civicAction==2220 && messages[0].commandStatus==1);
    require(yonder::sameContextTarget(messages[0].civicTarget,target));
    require(yonder::NetClientTest::commands(client)==0);
    client.close();close(pair[1]);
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

static void fullMindQueue() {
    int pair[2]; require(socketpair(AF_UNIX,SOCK_STREAM,0,pair)==0);
    yonder::NetClient client; yonder::NetClientTest::attach(client,pair[0]);
    commandReady(client,pair[1],1);
    // Mind 100 permits one running action and 100 waiting actions. Admission
    // must release every one without waiting for any terminal completion.
    for (int i=0;i<101;++i) require(client.sendBytes(yonder::encodeEmpty(6)));
    std::vector<std::vector<uint8_t>> actions;
    for (int i=0;i<101;++i) {
        actions.push_back(readFrame(pair[1]));
        acknowledge(client,pair[1],actions.back(),0,1);
    }
    require(yonder::NetClientTest::commands(client)==101);
    require(yonder::NetClientTest::pending(client)==0);
    uint8_t byte; require(recv(pair[1],&byte,1,MSG_DONTWAIT)<0);
    for (const auto& action:actions) acknowledge(client,pair[1],action,1,2);
    require(yonder::NetClientTest::commands(client)==0);
    client.close(); close(pair[1]);
}

static void atomicInventoryBatch(uint16_t type) {
    int pair[2]; require(socketpair(AF_UNIX,SOCK_STREAM,0,pair)==0);
    yonder::NetClient client; yonder::NetClientTest::attach(client,pair[0]);
    require(client.sendBytes(yonder::encodeLogin("alice","fixture"))); readFrame(pair[1]);
    commandReady(client,pair[1],4);
    std::vector<yonder::EntityId> ids;
    for (int i=0;i<10;++i) ids.push_back(100+i);
    const auto raw=type==26 ? yonder::encodeContainerTransfer(900,901,ids) :
        type==28 ? yonder::encodeDropPileItems(ids) : yonder::encodeDropItems(ids);
    require(client.sendBytes(raw));
    require(client.sendBytes(yonder::encodeEmpty(5)));
    const auto batch=readFrame(pair[1]);
    require(batch.size()==raw.size()+26 && std::equal(raw.begin()+4,raw.end(),batch.begin()+30));
    require(yonder::NetClientTest::commands(client)==2);
    acknowledge(client,pair[1],batch,0,4);
    uint8_t byte; require(recv(pair[1],&byte,1,MSG_DONTWAIT)<0);
    client.close(); close(pair[1]);
    require(socketpair(AF_UNIX,SOCK_STREAM,0,pair)==0);
    yonder::NetClientTest::attach(client,pair[0]);
    require(client.sendBytes(yonder::encodeLogin("alice","fixture"))); readFrame(pair[1]);
    commandReady(client,pair[1],5);
    require(readFrame(pair[1])==batch);
    acknowledge(client,pair[1],batch,1,5);
    const auto next=readFrame(pair[1]); require(next[30]==5);
    acknowledge(client,pair[1],next,1,6);
    require(yonder::NetClientTest::commands(client)==0);
    client.close(); close(pair[1]);
}

static void groupedContainerTransfers(uint16_t dropAction = 0) {
    int pair[2]; require(socketpair(AF_UNIX,SOCK_STREAM,0,pair)==0);
    yonder::NetClient client; yonder::NetClientTest::attach(client,pair[0]);
    require(client.sendBytes(yonder::encodeLogin("alice","fixture"))); readFrame(pair[1]);
    commandReady(client,pair[1],4);
    const auto noFrame=[&]() {
        require(yonder::NetClientTest::pending(client)==0);
        uint8_t byte; require(recv(pair[1],&byte,1,MSG_DONTWAIT)<0);
    };
    std::vector<std::vector<uint8_t>> items;
    // This selection exceeds both the former transport cap and maximum Mind.
    for (int i=0;i<120;++i) {
        items.push_back(dropAction ? yonder::encodeContextAct(dropAction,{6,0,0,0,yonder::EntityId(100+i)}) : yonder::encodeContainerCommand(1,900,100+i));
        require(client.sendBytes(items.back()));
    }
    require(client.sendBytes(yonder::encodeEmpty(6)));
    require(client.sendBytes(yonder::encodeEmpty(5)));
    auto first=readFrame(pair[1]);
    acknowledge(client,pair[1],first,0,4);
    noFrame(); // Admission may only mean this transfer is queued behind a craft.
    require(yonder::NetClientTest::commands(client)==122);
    acknowledge(client,pair[1],first,1,5);
    auto second=readFrame(pair[1]);
    require(second[22]==5 && std::equal(items[1].begin()+4,items[1].end(),second.begin()+30));
    acknowledge(client,pair[1],second,0,5); noFrame();
    // Reconnect replays the in-flight transfer with its original identity and
    // revision, then waits for its durable terminal result before advancing.
    client.close(); close(pair[1]);
    require(socketpair(AF_UNIX,SOCK_STREAM,0,pair)==0);
    yonder::NetClientTest::attach(client,pair[0]);
    require(client.sendBytes(yonder::encodeLogin("alice","fixture"))); readFrame(pair[1]);
    commandReady(client,pair[1],9);
    require(readFrame(pair[1])==second);
    acknowledge(client,pair[1],second,0,9); noFrame();
    acknowledge(client,pair[1],second,1,10);
    for (size_t i=2;i<items.size();++i) {
        const auto transfer=readFrame(pair[1]);
        require(transfer.size()==items[i].size()+26 &&
                std::equal(items[i].begin()+4,items[i].end(),transfer.begin()+30));
        acknowledge(client,pair[1],transfer,0,10); noFrame();
        // Rejected or cancelled items must also release the next selected item.
        acknowledge(client,pair[1],transfer,i==2 ? 2 : i==3 ? 3 : 1,11);
    }
    auto action=readFrame(pair[1]); require(action[30]==6);
    acknowledge(client,pair[1],action,0,11);
    auto nextAction=readFrame(pair[1]); require(nextAction[30]==5);
    acknowledge(client,pair[1],nextAction,0,11); noFrame();
    acknowledge(client,pair[1],action,1,12);
    acknowledge(client,pair[1],nextAction,1,12);
    require(yonder::NetClientTest::commands(client)==0);

    // Stop bypasses the transfer barrier and discards all unsent group members.
    for (const auto& item:items) require(client.sendBytes(item));
    const auto active=readFrame(pair[1]);
    acknowledge(client,pair[1],active,0,12); noFrame();
    const auto stop=yonder::encodeContextAct(0,{});
    require(client.sendBytes(stop)); require(readFrame(pair[1])==stop);
    require(yonder::NetClientTest::commands(client)==1);
    client.close(); close(pair[1]);
    require(socketpair(AF_UNIX,SOCK_STREAM,0,pair)==0);
    yonder::NetClientTest::attach(client,pair[0]);
    require(client.sendBytes(yonder::encodeLogin("alice","fixture"))); readFrame(pair[1]);
    commandReady(client,pair[1],12);
    require(readFrame(pair[1])==active);
    acknowledge(client,pair[1],active,3,12); noFrame();
    require(yonder::NetClientTest::commands(client)==0);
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
    waitBuffered(client,130 * (page.size()+6) + pose.size()+6 + ack.size()+6);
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

// Exercise connectTo itself, not just the socketpair fixture, with no render
// polls for longer than the server's one-second send timeout.
static void stalledRendering() {
    int listener = socket(AF_INET,SOCK_STREAM,0); require(listener >= 0);
    sockaddr_in address{};
    address.sin_family = AF_INET;
    address.sin_addr.s_addr = htonl(INADDR_LOOPBACK);
    require(bind(listener,reinterpret_cast<sockaddr*>(&address),sizeof(address)) == 0);
    require(listen(listener,1) == 0);
    socklen_t length = sizeof(address);
    require(getsockname(listener,reinterpret_cast<sockaddr*>(&address),&length) == 0);
    yonder::NetClient client;
    require(client.connectTo("127.0.0.1",ntohs(address.sin_port)));
    int peer = accept(listener,nullptr,nullptr); require(peer >= 0);
    int size = 8192;
    require(setsockopt(peer,SOL_SOCKET,SO_SNDBUF,&size,sizeof(size)) == 0);
    timeval timeout{0,250000};
    require(setsockopt(peer,SOL_SOCKET,SO_SNDTIMEO,&timeout,sizeof(timeout)) == 0);
    constexpr size_t count = 768, textSize = 4096;
    std::vector<uint8_t> payload(4 + textSize,'x');
    payload[0] = payload[1] = 0; // Empty sender, followed by a 4096-byte chat string.
    payload[2] = 0; payload[3] = 16;
    const auto started = std::chrono::steady_clock::now();
    for (size_t i=0;i<count;++i) {
        const auto prefix = std::to_string(i) + ":";
        std::fill(payload.begin()+4,payload.end(),'x');
        std::copy(prefix.begin(),prefix.end(),payload.begin()+4);
        const auto wire = yonder::frame(115,payload.data(),uint32_t(payload.size()));
        size_t sent = 0;
        while (sent < wire.size()) {
            const auto n = send(peer,wire.data()+sent,wire.size()-sent,0);
            require(n > 0); // A render-bound reader fills the socket and times out.
            sent += size_t(n);
        }
        std::this_thread::sleep_for(std::chrono::milliseconds(2));
    }
    require(std::chrono::steady_clock::now()-started > std::chrono::seconds(1));
    std::vector<uint8_t> pose(24,0); pose[0] = 7;
    pushFrame(peer,106,pose);
    waitBuffered(client,count * (payload.size()+6) + pose.size()+6);
    require(client.connected());
    size_t delivered = 0;
    bool gotPose = false;
    while (delivered < count) {
        std::vector<yonder::Incoming> messages; require(client.poll(messages));
        require(!messages.empty() && messages.size() <= 256);
        for (const auto& message : messages) {
            if (message.kind == yonder::Incoming::Kind::Moved) {
                require(!gotPose && message.playerId == 7);
                gotPose = true;
                continue;
            }
            const auto prefix = std::to_string(delivered++) + ":";
            require(message.kind == yonder::Incoming::Kind::Chat);
            require(message.text.size() == textSize && message.text.compare(0,prefix.size(),prefix) == 0);
        }
        require(gotPose); // Even the first poll finds movement behind >2 MiB.
    }
    require(yonder::NetClientTest::buffered(client) == 0);
    // Close an active worker with unread old data, then reuse this client.
    pushFrame(peer,100,{uint8_t(yonder::kProtocolVersion),0});
    waitBuffered(client,8);
    client.close(); close(peer);
    require(client.connectTo("127.0.0.1",ntohs(address.sin_port)));
    peer = accept(listener,nullptr,nullptr); require(peer >= 0);
    std::vector<yonder::Incoming> messages;
    require(client.poll(messages) && messages.empty());
    pushFrame(peer,100,{uint8_t(yonder::kProtocolVersion),0});
    waitBuffered(client,8);
    require(client.poll(messages) && messages.size() == 1);
    client.close(); close(peer); close(listener);
}

static void stalledRenderingWrites() {
    int pair[2]; require(socketpair(AF_UNIX,SOCK_STREAM,0,pair) == 0);
    int size = 4096;
    require(setsockopt(pair[0],SOL_SOCKET,SO_SNDBUF,&size,sizeof(size)) == 0);
    timeval timeout{1,0};
    require(setsockopt(pair[1],SOL_SOCKET,SO_RCVTIMEO,&timeout,sizeof(timeout)) == 0);
    {
        yonder::NetClient client; yonder::NetClientTest::attach(client,pair[0]);
        std::vector<uint8_t> bytes(60000,42);
        require(client.sendBytes(bytes));
        waitUntil([&] { return yonder::NetClientTest::pending(client) < bytes.size(); });
        require(yonder::NetClientTest::pending(client) > 0);
        // Resume the peer after backpressure, without a single client poll.
        std::vector<uint8_t> received(bytes.size());
        size_t read = 0;
        while (read < received.size()) {
            const auto n = recv(pair[1],received.data()+read,received.size()-read,0);
            require(n > 0); read += size_t(n);
        }
        require(received == bytes);
        waitUntil([&] { return yonder::NetClientTest::pending(client) == 0; });
    } // Destructor stops and joins a worker waiting on a live socket.
    uint8_t byte; require(recv(pair[1],&byte,1,0) == 0);
    close(pair[1]);
}

static void boundedBackgroundIntake() {
    int pair[2]; require(socketpair(AF_UNIX,SOCK_STREAM,0,pair) == 0);
    yonder::NetClient client; yonder::NetClientTest::attach(client,pair[0]);
    timeval timeout{1,0};
    require(setsockopt(pair[1],SOL_SOCKET,SO_SNDTIMEO,&timeout,sizeof(timeout)) == 0);
    std::vector<uint8_t> bytes(4096,0);
    size_t sent = 0;
    while (sent <= yonder::NetClientTest::limit()) {
        const auto n = send(pair[1],bytes.data(),bytes.size(),0);
        if (n <= 0) break;
        sent += size_t(n);
    }
    waitUntil([&] { return yonder::NetClientTest::failed(client); });
    require(yonder::NetClientTest::buffered(client) <= yonder::NetClientTest::limit());
    std::vector<yonder::Incoming> messages;
    require(!client.poll(messages) && !client.connected());
    require(yonder::NetClientTest::buffered(client) == 0);
    close(pair[1]);
}

static uint32_t moveSequence(const std::vector<uint8_t>& wire) {
    require(wire.size()==17 && wire[4]==3);
    return uint32_t(wire[6]) | uint32_t(wire[7])<<8 | uint32_t(wire[8])<<16 | uint32_t(wire[9])<<24;
}
static void movementPacing() {
    int pair[2]; require(socketpair(AF_UNIX,SOCK_STREAM,0,pair)==0);
    timeval timeout{1,0};
    require(setsockopt(pair[1],SOL_SOCKET,SO_RCVTIMEO,&timeout,sizeof(timeout))==0);
    yonder::NetClient client; yonder::NetClientTest::attach(client,pair[0],false);
    client.setMoveIntent(0,1,0);
    require(yonder::NetClientTest::refreshMove(client,10));
    require(moveSequence(readFrame(pair[1]))==1);
    client.setMoveIntent(.5f,1,0); // Turning stays inside the normal packet budget.
    require(yonder::NetClientTest::refreshMove(client,10.09));
    uint8_t byte;require(recv(pair[1],&byte,1,MSG_DONTWAIT)<0);
    require(yonder::NetClientTest::refreshMove(client,10.101));
    require(moveSequence(readFrame(pair[1]))==2);
    client.setMoveIntent(.5f,-1,0); // Reverse five milliseconds later: do not wait.
    require(yonder::NetClientTest::refreshMove(client,10.106));
    auto wire=readFrame(pair[1]);require(moveSequence(wire)==3 && wire[14]==255);
    client.clearMoveIntent();
    require(yonder::NetClientTest::refreshMove(client,10.111));
    wire=readFrame(pair[1]);require(moveSequence(wire)==4 && wire[14]==0);
    require(yonder::NetClientTest::refreshMove(client,10.3));
    require(recv(pair[1],&byte,1,MSG_DONTWAIT)<0); // Idle sends no keepalive movement.
    client.setMoveIntent(.5f,0,0,-127);
    require(yonder::NetClientTest::refreshMove(client,10.31));
    wire=readFrame(pair[1]);require(wire[16]==129 && wire[14]==0 && wire[15]==0);
    for(int step=1;step<=9;++step) {
        client.setMoveIntent(.5f,0,0,int8_t(-127+step*6));
        require(yonder::NetClientTest::refreshMove(client,10.31+step*.01));
        require(recv(pair[1],&byte,1,MSG_DONTWAIT)<0); // Mouse pitch cannot flood MOVE.
    }
    require(yonder::NetClientTest::refreshMove(client,10.411));
    wire=readFrame(pair[1]);require(wire[16]==uint8_t(-73));
    client.setMoveIntent(.5f,0,0,70);
    require(yonder::NetClientTest::refreshMove(client,10.412));
    wire=readFrame(pair[1]);require(wire[16]==70); // Reversing depth is immediate.
    client.clearMoveIntent();
    require(yonder::NetClientTest::refreshMove(client,10.413));
    wire=readFrame(pair[1]);require(wire[16]==0);
    client.close();close(pair[1]);
}
static void heldMovementWithoutRendering() {
    int pair[2]; require(socketpair(AF_UNIX,SOCK_STREAM,0,pair)==0);
    timeval timeout{2,0};
    require(setsockopt(pair[1],SOL_SOCKET,SO_RCVTIMEO,&timeout,sizeof(timeout))==0);
    yonder::NetClient client; yonder::NetClientTest::attach(client,pair[0]);
    client.setMoveIntent(.25f,1,0);
    double previousAt=0;
    uint32_t previousSequence=0;
    for(int i=0;i<9;++i) {
        const auto wire=readFrame(pair[1]);
        const auto sequence=moveSequence(wire);
        require(wire[14]==1 && wire[15]==0 && sequence==previousSequence+1);
        const auto sent=client.moveSentAt(sequence); require(sent.has_value());
        if(i) require(*sent-previousAt>=.095 && *sent-previousAt<.2);
        previousAt=*sent; previousSequence=sequence;
    } // More than 250 ms, without calling poll or renewing the intent.
    client.setMoveIntent(.25f,-1,0); // Direction change while still moving.
    auto wire=readFrame(pair[1]);
    while(wire[14]==1) wire=readFrame(pair[1]);
    require(wire[14]==255 && moveSequence(wire)>previousSequence);
    client.clearMoveIntent(); // Release/chat/focus loss sends an explicit stop.
    do {wire=readFrame(pair[1]);} while(wire[14]!=0 || wire[15]!=0);
    const auto stop=moveSequence(wire);
    std::this_thread::sleep_for(std::chrono::milliseconds(100));
    uint8_t byte; require(recv(pair[1],&byte,1,MSG_DONTWAIT)<0);
    client.setMoveIntent(.25f,1,0);
    const auto started=yonder::movementNow();
    do {wire=readFrame(pair[1]);} while(wire[14]!=0);
    require(yonder::movementNow()-started>=.9 && yonder::movementNow()-started<1.5);
    require(moveSequence(wire)>stop); // A frozen application expires the held key.
    client.close(); close(pair[1]);
    require(!client.moveSentAt(stop));
    require(socketpair(AF_UNIX,SOCK_STREAM,0,pair)==0);
    yonder::NetClientTest::attach(client,pair[0]);
    std::this_thread::sleep_for(std::chrono::milliseconds(75));
    require(recv(pair[1],&byte,1,MSG_DONTWAIT)<0); // No stale input on reconnect.
    client.setMoveIntent(0,0,1);
    wire=readFrame(pair[1]); require(moveSequence(wire)==1 && wire[14]==0 && wire[15]==1);
    client.close(); close(pair[1]);
}

int main() {
    signal(SIGPIPE,SIG_IGN);
    alarm(30); // A would-block spin must fail the fixture, not hang CI.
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
    std::vector<yonder::Incoming> failedMessages;
    require(saturated && !client.poll(failedMessages) && !client.connected()); close(pair[1]);

    require(socketpair(AF_UNIX,SOCK_STREAM,0,pair) == 0);
    yonder::NetClientTest::attach(client,pair[0]);
    // Retain an incomplete frame, then ensure close/rejoin discards it.
    const uint8_t partial[]{20,0,0,0,130,0};
    require(send(pair[1],partial,sizeof(partial),0) == sizeof(partial));
    std::vector<yonder::Incoming> messages;
    waitBuffered(client,sizeof(partial));
    require(client.poll(messages) && messages.empty());
    require(yonder::NetClientTest::buffered(client) == sizeof(partial));
    client.close(); close(pair[1]);
    require(yonder::NetClientTest::buffered(client) == 0);
    require(socketpair(AF_UNIX,SOCK_STREAM,0,pair) == 0);
    yonder::NetClientTest::attach(client,pair[0]);
    const uint8_t version[]{uint8_t(yonder::kProtocolVersion),0};
    auto hello = yonder::frame(100,version,2);
    require(send(pair[1],hello.data(),hello.size(),0) == ssize_t(hello.size()));
    waitBuffered(client,hello.size());
    require(client.poll(messages) && messages.size() == 1 && messages[0].proto == yonder::kProtocolVersion);
    // Protocol failure closes the socket rather than repeating forever.
    const uint8_t bad[]{1,0,16,0};
    require(send(pair[1],bad,sizeof(bad),0) == sizeof(bad));
    waitBuffered(client,sizeof(bad));
    require(!client.poll(messages) && !client.connected()); close(pair[1]);
    require(socketpair(AF_UNIX,SOCK_STREAM,0,pair) == 0);
    yonder::NetClientTest::attach(client,pair[0]);
    require(send(pair[1],hello.data(),hello.size(),0) == ssize_t(hello.size()));
    close(pair[1]); messages.clear();
    waitUntil([&] { return yonder::NetClientTest::eof(client); });
    require(client.poll(messages) && messages.size() == 1);
    require(!client.sendBytes(hello));
    require(!client.poll(messages) && !client.connected());
    commandReplay();
    transientEmotes();
    contextualCivicCommands();
    atomicInventoryBatch(6);
    atomicInventoryBatch(26);
    atomicInventoryBatch(28);
    forageAdmissionAndStop();
    fullMindQueue();
    groupedContainerTransfers();
    groupedContainerTransfers(2);
    groupedContainerTransfers(31);
    movementBehindScenery();
    stalledRendering();
    stalledRenderingWrites();
    boundedBackgroundIntake();
    movementPacing();
    heldMovementWithoutRendering();
    alarm(0);
    std::cout << "PASS render-independent held movement/TCP reads/writes, bounded retention, worker shutdown/reconnect, command replay/ordering/admission/account fencing and malformed input\n";
}
