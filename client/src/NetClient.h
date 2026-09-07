#pragma once

#include "Protocol.h"
#include <string>
#include <vector>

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
    int sock_ = -1;
    bool eof_ = false;
    std::vector<uint8_t> buf_;
    std::vector<uint8_t> writes_;
    size_t writeOffset_ = 0;
};

} // namespace yonder
