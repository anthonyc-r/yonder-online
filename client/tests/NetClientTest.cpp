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
};
}
static void require(bool value) { if (!value) std::abort(); }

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
    alarm(0);
    std::cout << "PASS client socket backpressure, bounded retention, reconnect and malformed input\n";
}
