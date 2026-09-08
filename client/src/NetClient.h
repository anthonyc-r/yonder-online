#pragma once

#include "Protocol.h"
#include <string>
#include <vector>
#include <deque>

namespace yonder {

class NetClient {
    friend struct NetClientTest;
public:
    bool connectTo(const std::string& host, uint16_t port);
    void close();
    bool sendBytes(const std::vector<uint8_t>& bytes);
    bool poll(std::vector<Incoming>& out);
    bool connected() const { return sock_ >= 0; }

private:
    bool flushWrites();
    bool sendRaw(const std::vector<uint8_t>& bytes);
    bool sendCommand();
    struct PendingCommand { std::array<uint8_t,16> id{}; std::vector<uint8_t> raw, wire; bool sent = false, accepted = false; };
    std::deque<PendingCommand> commands_;
    std::string endpoint_, account_, world_;
    uint64_t generation_ = 0, revision_ = 0;
    bool commandReady_ = false;
    int sock_ = -1;
    bool eof_ = false;
    std::vector<uint8_t> buf_;
    std::vector<uint8_t> writes_;
    size_t writeOffset_ = 0;
};

} // namespace yonder
