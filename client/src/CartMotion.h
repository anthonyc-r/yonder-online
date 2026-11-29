#pragma once
#include "LocalMovement.h"
namespace yonder {
inline MovePosition cartCentre(MovePosition p,float yaw) {
    return {p.x-std::sin(yaw)*.425f,p.y-std::cos(yaw)*.425f,p.z};
}
}
