#include "Protocol.h"
#include <cassert>
#include <cstring>
#include <iostream>

int main() {
    static_assert(yonder::kProtocolVersion == 18);
    const auto move = yonder::encodeMove(0x12345678, 1.0f, 1, -1);
    const std::vector<uint8_t> expected{
        12,0,0,0,3,0,0x78,0x56,0x34,0x12,0,0,0x80,0x3f,1,255};
    assert(move == expected);
    // A server input acknowledgement, split across two socket reads.
    std::vector<uint8_t> payload{0x78,0x56,0x34,0x12};
    for (float f : {1.0f,2.0f,3.0f,0.0f}) {
        uint32_t value;
        std::memcpy(&value,&f,4);
        for (unsigned shift = 0; shift < 32; shift += 8)
            payload.push_back(uint8_t(value >> shift));
    }
    auto ack = yonder::frame(130,payload.data(),uint32_t(payload.size()));
    std::vector<uint8_t> buffer(ack.begin(),ack.begin()+8);
    std::vector<yonder::Incoming> messages;
    assert(yonder::decodeFrames(buffer,messages));
    assert(messages.empty());
    buffer.insert(buffer.end(),ack.begin()+8,ack.end());
    assert(yonder::decodeFrames(buffer,messages));
    assert(buffer.empty() && messages.size() == 1);
    const auto& m = messages.front();
    assert(m.kind == yonder::Incoming::Kind::InputAck);
    assert(m.sequence == 0x12345678 && m.x == 1.0f && m.y == 2.0f && m.z == 3.0f);
    std::cout << "Protocol 18 client fixtures passed\n";
}
