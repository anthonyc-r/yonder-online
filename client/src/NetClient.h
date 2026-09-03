#pragma once

#include "Protocol.h"
#include <string>
#include <vector>

namespace yonder {

class NetClient {
public:
    bool connectTo(const std::string& host, uint16_t port);
    void close();
    bool sendBytes(const std::vector<uint8_t>& bytes);
    bool poll(std::vector<Incoming>& out);
    bool connected() const { return sock_ >= 0; }

private:
    int sock_ = -1;
    std::vector<uint8_t> buf_;
};

} // namespace yonder
