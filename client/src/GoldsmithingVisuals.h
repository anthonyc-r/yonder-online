#pragma once
#include "Protocol.h"
#include "render/RenderTypes.h"
#include <algorithm>
#include <cmath>
#include "GoldsmithingFittings.h"
namespace yonder {
inline bool luxuryType(uint16_t t) {return t>=330 && t<=337;}
inline bool mirrorType(uint16_t t) {return t==304 || t==335;}
inline glm::vec4 gemColor(uint8_t s) {
    const glm::vec4 colors[]={{1,1,1,1},{.85f,.95f,1,1},{.85f,.04f,.12f,1},{.06f,.18f,.9f,1},{.03f,.7f,.25f,1},{.6f,.13f,.8f,1},{1,.65f,.08f,1}};
    return colors[std::min<unsigned>(s,6)];
}
inline glm::vec3 gemAnchor(uint16_t t,unsigned n) {return goldSocket(t,n).position;}
inline float gemScale(const GemDetail& g) {return std::clamp(std::cbrt(g.microkilograms/200.f)/1.71f,.35f,1.f);}
inline glm::vec4 luxuryColor(ItemMaterial m) {return m==ItemMaterial::Gold?glm::vec4(1,.72f,.22f,1):glm::vec4(.85f,.88f,.95f,1);}
template<class Model> void appendLuxury(std::vector<graphics::Draw>& out,graphics::Draw body,const InvItem& item,Model model) {
    body.mesh=model(uint16_t(item.type));body.color=luxuryColor(item.material);out.push_back(body);
    for(const auto& g:item.gems)if(g.socket<5) {
        auto draw=body;draw.mesh=model(327);draw.color=gemColor(g.species);
        // Avatar gemstones are below shadow-map resolution in crowd views.
        if(body.objectPart>=10 && body.objectPart<=17)draw.flags|=graphics::NoShadowCast;
        const auto socket=goldSocket(uint16_t(item.type),g.socket);const float scale=gemScale(g)*socket.size;
        draw.position+=glm::dvec3(body.rotation*((socket.position+glm::vec3(0,-.007f*scale,0))*body.scale));
        draw.rotation*=glm::angleAxis(socket.yaw,glm::vec3(0,1,0));draw.scale*=scale;out.push_back(std::move(draw));
    }
}
// Accessories use rigid attachments to the canonical avatar skin transforms.
// Bind-space offsets keep the existing garment coverage masks unchanged.
template<class Model> void appendAccessories(std::vector<graphics::Draw>& out,const graphics::Draw& base,const EquipmentState& equipment,Model model) {
    if(base.bones.size()<24 || base.mesh->bones.size()<24)return;
    std::array<unsigned,8> counts{};
    const unsigned bones[]={20,14,18,15,19,21,19,15};
    const unsigned limits[]={3,4,4,5,5,1,1,1};
    for(const auto& [zone,item]:equipment.accessories) {
        if(zone>7 || counts[zone]>=limits[zone] || item.damage>=100)continue;
        const unsigned index=counts[zone]++,bone=bones[zone];
        auto bindPosition=[&](unsigned b){return glm::vec3(glm::inverse(base.mesh->bones[b].inverseBind)[3]);};
        glm::vec3 anchor=bindPosition(bone);
        // The canonical avatar faces +Z; item fronts face -Z.
        glm::quat rotation=glm::angleAxis(3.14159265f,glm::vec3(0,1,0));glm::vec3 scale{1};
        switch(zone) {
        case 0:anchor+=glm::vec3(0,-.18f-index*.025f,.14f+index*.008f);scale={1+index*.08f,1+index*.08f,1};break;
        case 1:case 2: {
            const auto wrist=bindPosition(zone==1?15:19);
            const auto axis=glm::normalize(anchor-wrist);
            anchor=wrist+axis*(.008f+index*.027f);
            rotation=glm::normalize(glm::quat(1+axis.y,axis.z,0,-axis.x))*rotation;
            break;
        }
        case 3:case 4:anchor+=glm::vec3((float(index)-2)*.014f,-.09f,.055f);break;
        case 5:anchor+=glm::vec3(0,.075f,0);scale=glm::vec3(equipment.worn[0].id?1.18f:1.f);break;
        default:anchor+=glm::vec3(0,-.15f,.055f);break;
        }
        graphics::Draw draw;draw.object=base.object;draw.flags=base.flags;draw.objectPart=10+zone;
        // Small adornments still receive lighting and clothing occlusion.
        // Keep the crown and held sceptre silhouettes in the shadow maps.
        if(zone<5)draw.flags|=graphics::NoShadowCast;
        const auto& skin=base.bones[bone];draw.position=base.position+glm::dvec3(base.rotation*glm::vec3(skin*glm::vec4(anchor,1)));
        draw.rotation=base.rotation*glm::normalize(glm::quat_cast(glm::mat3(skin)))*rotation;draw.scale=scale;
        appendLuxury(out,draw,item,model);
    }
}
}
