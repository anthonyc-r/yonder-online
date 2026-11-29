#pragma once
#include <algorithm>
#include <chrono>
#include <cmath>
#include <cstdint>
#include <deque>

namespace yonder {
inline double movementNow() {
    return std::chrono::duration<double>(std::chrono::steady_clock::now().time_since_epoch()).count();
}
inline bool newerMove(uint32_t sequence, uint32_t previous) {
    const uint32_t delta = sequence - previous;
    return delta && delta < 0x80000000u;
}
struct MovePosition { float x = 0, y = 0, z = 0; };
struct MoveIntent { double at = 0; float yaw = 0, speed = .5f; int8_t forward = 0, strafe = 0, vertical = 0; };

// Presentation only. Replay at most 750 ms of held input beyond an acknowledged
// position. The server remains the source of position, speed and collision truth.
class LocalMovement {
    static constexpr double predictionSeconds_ = .75;
    // World coordinates are tiles (4 metres). Let up to 10 cm of correction
    // remain while walking; settle exactly when the player releases the keys.
    static constexpr float walkingTolerance_ = .025f;
    MovePosition anchor_{}, offset_{};
    double anchorAt_ = 0, startedAt_ = 0;
    std::deque<MoveIntent> inputs_{MoveIntent{}};
    bool acknowledged_ = false, pending_ = false;
    uint32_t sequence_ = 0;
    MovePosition pendingPosition_{};
    double pendingAt_ = 0;
public:
    void reset(float x, float y, double now, float z = 0) {
        anchor_ = {x,y,z}; offset_ = {}; anchorAt_ = startedAt_ = now;
        inputs_.clear(); inputs_.push_back({now});
        acknowledged_ = pending_ = false;
    }
    void input(double now, float yaw, int8_t forward, int8_t strafe, float speed, int8_t vertical = 0) {
        const auto last = inputs_.empty() ? MoveIntent{} : inputs_.back();
        if (last.forward == forward && last.strafe == strafe && last.yaw == yaw && last.speed == speed && last.vertical == vertical) return;
        if (!last.forward && !last.strafe && !last.vertical && (forward || strafe || vertical)) startedAt_ = now;
        inputs_.push_back({now,yaw,speed,forward,strafe,vertical});
        // Covers even rapidly changing mouse input, without unbounded history.
        if (inputs_.size() > 256) inputs_.pop_front();
    }
    bool acknowledge(uint32_t sequence, float x, float y, double sentAt, float z = 0) {
        if (acknowledged_ && !newerMove(sequence,sequence_)) return false;
        acknowledged_ = true; sequence_ = sequence;
        pending_ = true; pendingPosition_ = {x,y,z}; pendingAt_ = sentAt;
        return true;
    }
    // Unsequenced poses still carry grounding/teleport/idle changes. During
    // movement, only sequenced acknowledgements may replace the replay anchor.
    void observe(float x, float y, double now, float z = 0) {
        const auto& intent = inputs_.back();
        if (!pending_ && !intent.forward && !intent.strafe && !intent.vertical && intent.at <= anchorAt_) {
            pending_ = true; pendingPosition_ = {x,y,z}; pendingAt_ = now;
        }
    }
    template<class Collide> MovePosition project(double now, Collide collide) const {
        MovePosition position = anchor_;
        const double end = std::min(now,std::max(anchorAt_,startedAt_) + predictionSeconds_);
        for (size_t i=0;i<inputs_.size();++i) {
            const auto& input = inputs_[i];
            double from = std::max(anchorAt_,input.at);
            const double to = std::min(end,i+1<inputs_.size() ? inputs_[i+1].at : end);
            if (!input.forward && !input.strafe && !input.vertical) continue;
            // A missing/trimmed history never invents earlier input.
            from = std::max(from,end-predictionSeconds_);
            while (from < to) {
                const float dt = float(std::min(.05,to-from));
                const float vertical = input.vertical / 127.f;
                const float norm=std::max(1.f,std::sqrt(float(input.forward*input.forward+input.strafe*input.strafe)+vertical*vertical));
                const float dx = (std::sin(input.yaw)*input.forward + std::cos(input.yaw)*input.strafe)*input.speed*dt/norm;
                const float dy = (std::cos(input.yaw)*input.forward - std::sin(input.yaw)*input.strafe)*input.speed*dt/norm;
                position = collide(position,{position.x+dx,position.y+dy,position.z+vertical*input.speed*4.f*dt/norm});
                from += dt;
            }
        }
        return position;
    }
    template<class Collide> MovePosition sample(double now, float dt, Collide collide) {
        return sample(now,dt,collide,collide);
    }
    template<class Predict,class Collide> MovePosition sample(double now, float dt, Predict predict, Collide collide) {
        if (pending_) {
            const auto before = project(now,predict);
            anchor_ = pendingPosition_; anchorAt_ = std::min(now,pendingAt_); pending_ = false;
            while (inputs_.size()>1 && inputs_[1].at<=anchorAt_) inputs_.pop_front();
            const auto after = project(now,predict);
            offset_.x += before.x-after.x; offset_.y += before.y-after.y; offset_.z += before.z-after.z;
            if (std::hypot(offset_.x,offset_.y)>1.f || std::abs(offset_.z)>4.f) offset_ = {};
        }
        const auto& intent = inputs_.back();
        const float elapsed = std::max(0.f,dt);
        float settle = std::exp(-12.f*elapsed);
        if (intent.forward || intent.strafe || intent.vertical) {
            const float distance = std::hypot(offset_.x,offset_.y);
            // Exponential correction alone can cancel an entire walking step
            // after a delayed reply. Spend at most 25% of walking speed on
            // reconciliation so ordinary corrections cannot halt or reverse us.
            const float correction = std::min(std::max(0.f,distance-walkingTolerance_),
                                              std::max(0.f,intent.speed)*.25f*elapsed);
            settle = distance > 0 ? 1.f-correction/distance : 1.f;
        }
        offset_.x *= settle; offset_.y *= settle; offset_.z *= std::exp(-12.f*elapsed);
        const auto position = project(now,predict);
        // Correction smoothing may not push the camera through known walls.
        // It is a position offset, not another movement step: applying terrain
        // speed here again would leak each acknowledgement into camera jumps.
        return collide(position,{position.x+offset_.x,position.y+offset_.y,position.z+offset_.z});
    }
};
}
