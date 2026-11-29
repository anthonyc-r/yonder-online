#pragma once
#include "Diving.h"
#include "render/RenderTypes.h"

namespace yonder {
// Imported swim clips use different root origins (treading water starts at a
// standing height; forward swimming includes metres of authored root motion).
// Anchor the head to the replicated swimmer instead of relocating the entity.
// The same corrected pose is shared by the body, clothes and held equipment.
inline void anchorSwimmingPose(const graphics::Mesh& mesh,std::vector<glm::mat4>& pose) {
    if(mesh.bones.size()<=21 || pose.size()!=mesh.bones.size()) return;
    const auto headBind=glm::inverse(mesh.bones[21].inverseBind)[3];
    const auto head=glm::vec3(pose[21]*headBind);
    const auto offset=glm::translate(glm::mat4(1),glm::vec3(-head.x,swimEyeHeight-.08f-head.y,-head.z));
    for(auto& bone:pose)bone=offset*bone;
}
}
