#pragma once

#include "Protocol.h"
#include "LocalMovement.h"
#include <optional>
#include <string>
#include <vector>
#include <deque>
#include <mutex>
#include <thread>

namespace yonder {

class NetClient {
    friend struct NetClientTest;
public:
    NetClient() = default;
    ~NetClient();
    NetClient(const NetClient&) = delete;
    NetClient& operator=(const NetClient&) = delete;
    // Public methods belong to the application thread. Socket servicing runs
    // independently; poll only decodes/applies the normal per-frame budgets.
    bool connectTo(const std::string& host, uint16_t port);
    void close();
    bool sendBytes(const std::vector<uint8_t>& bytes);
    bool poll(std::vector<Incoming>& out);
    bool connected() const;
    void setMoveIntent(float yaw, int8_t forward, int8_t strafe, int8_t vertical = 0);
    void clearMoveIntent();
    std::optional<double> moveSentAt(uint32_t sequence) const;

private:
    void run();
    bool refreshMove(double now);
    MoveIntent heldMove_{};
    bool moveEnabled_ = false, moveDirty_ = false;
    double lastMoveAt_ = 0;
    float sentMoveYaw_ = 0;
    uint32_t moveSequence_ = 0;
    std::deque<std::pair<uint32_t,double>> sentMoves_;
    bool receiveBytes();
    void reset(); // Called with mutex_ held after the worker has joined.
    void fail();
    bool flushWrites();
    bool sendRaw(const std::vector<uint8_t>& bytes);
    bool sendCommand();
    struct PendingCommand {
        std::array<uint8_t,16> id{};
        std::vector<uint8_t> raw, wire;
        bool sent = false, accepted = false, waitsForCompletion = false;
    };
    // Room for a full Mind queue plus a carried inventory's worth of transfers.
    static constexpr size_t commandLimit_ = 512;
    std::deque<PendingCommand> commands_;
    std::string endpoint_, account_, world_;
    uint64_t generation_ = 0, revision_ = 0;
    bool commandReady_ = false;
    mutable std::mutex mutex_;
    std::thread worker_;
    bool stopping_ = false, failed_ = false;
    // Raw bytes keep scenery cheap until the render thread is ready to decode.
    // This finite reserve absorbs loading stalls; sustained overload still fails.
    static constexpr size_t receiveLimit_ = 16 * 1024 * 1024;
    int sock_ = -1;
    bool eof_ = false;
    std::vector<uint8_t> buf_;
    std::vector<uint8_t> writes_;
    size_t writeOffset_ = 0;
};

} // namespace yonder
