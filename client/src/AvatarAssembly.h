#pragma once
#include "Equipment.h"
#include "render/RenderTypes.h"
#include <map>
#include <stdexcept>

namespace yonder {
// Fitting supplies surface coverage per garment. A hood must not erase the
// avatar's face, and changing styles must not reuse another style's body mask.
class AvatarAssembly {
    struct Garment {std::shared_ptr<const graphics::Mesh> mesh;std::vector<uint8_t> coverage;};
    using Outfit=std::array<uint16_t,10>;
    std::shared_ptr<const graphics::Mesh> body_;
    std::map<uint16_t,Garment> garments_;
    mutable std::map<Outfit,std::shared_ptr<const graphics::Mesh>> bodies_;
public:
    void reset(std::shared_ptr<const graphics::Mesh> body) {body_=std::move(body);garments_.clear();bodies_.clear();}
    void garment(uint16_t type,std::shared_ptr<const graphics::Mesh> mesh,std::vector<uint8_t> coverage) {
        if(!body_ || mesh->bones.size()!=body_->bones.size() || coverage.size()!=body_->indices.size()/3)
            throw std::runtime_error("Wearable skeleton or coverage size mismatch");
        for(size_t i=0;i<mesh->bones.size();++i) {
            const auto& a=mesh->bones[i];const auto& b=body_->bones[i];
            if(a.parent!=b.parent || glm::length(a.position-b.position)>1e-5f || glm::length(a.scale-b.scale)>1e-5f || std::abs(glm::dot(a.rotation,b.rotation))<.99999f)
                throw std::runtime_error("Wearable does not use the canonical player bind pose");
        }
        garments_[type]={std::move(mesh),std::move(coverage)};bodies_.clear();
    }
    std::vector<graphics::Draw> assemble(graphics::Draw base,const EquipmentState* equipment) const {
        if(!body_)return {base};
        Outfit outfit{};bool dressed=false;
        if(equipment) for(size_t i=0;i<10;++i) {
            const auto& item=equipment->worn[i];
            if(item.id && item.damage<100 && wearableSlot(item.type)==int(i) && garments_.count(uint16_t(item.type))) {
                outfit[i]=uint16_t(item.type);dressed=true;
            }
        }
        if(dressed) {
            auto it=bodies_.find(outfit);
            if(it==bodies_.end()) {
                auto mesh=std::make_shared<graphics::Mesh>(*body_);mesh->id=graphics::resourceId();mesh->picking.reset();mesh->indices.clear();
                for(size_t i=0;i<body_->indices.size();i+=3) {
                    bool covered=false;
                    for(auto type:outfit)if(type && garments_.at(type).coverage[i/3]) {covered=true;break;}
                    if(!covered)mesh->indices.insert(mesh->indices.end(),body_->indices.begin()+i,body_->indices.begin()+i+3);
                }
                if(bodies_.size()>=64)bodies_.erase(bodies_.begin());
                it=bodies_.emplace(outfit,std::move(mesh)).first;
            }
            base.mesh=it->second;
        } else base.mesh=body_;
        base.pose=std::make_shared<const std::vector<glm::mat4>>(std::move(base.bones));
        std::vector<graphics::Draw> draws;
        if(!base.mesh->indices.empty())draws.push_back(base);
        for(size_t i=0;i<10;++i)if(outfit[i]) {
            auto draw=base;draw.mesh=garments_.at(outfit[i]).mesh;draw.objectPart=uint32_t(i);
            switch(equipment->worn[i].dye) {
                case 1:draw.color*=glm::vec4(.22f,.38f,.85f,1.f);break;
                case 2:draw.color*=glm::vec4(.95f,.78f,.15f,1.f);break;
                case 3:draw.color*=glm::vec4(.8f,.18f,.14f,1.f);break;
                default:break;
            }
            draws.push_back(std::move(draw));
        }
        return draws;
    }
};
}
