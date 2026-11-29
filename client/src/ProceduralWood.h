#pragma once
#include "render/RenderTypes.h"
#include <algorithm>
#include <cmath>

namespace yonder::woodgrain {
// Shared by every procedural wooden furnishing. The atlas contains long grain,
// cut end grain and a neutral patch for the same mesh's cloth, stone and metal.
inline constexpr glm::vec2 neutralUV{.75f,.75f};
inline const graphics::SurfaceMaterial& material() {
    static const auto value=[] {
        graphics::SurfaceMaterial result;
        constexpr int width=1024,height=1024;
        constexpr float tau=6.283185307f;
        auto texture=[width,height] {
            auto t=std::make_shared<graphics::Texture>();
            t->width=width;t->height=height;t->srgb=false;
            t->rgba.resize(width*height*4);return t;
        };
        result.albedo=texture();result.normal=texture();result.orm=texture();
        // A gently wandering grain with uneven growth rings, fine fibres and
        // occasional knots. Coordinates are in metres, not model UV units.
        auto grain=[tau](float x,float y) {
            const float bend=.021f*std::sin(y*3.1f)+.007f*std::sin(y*9.f+x*8.f);
            const float dx=x-.29f,dy=(y-1.25f)*.19f;
            const float knot=std::exp(-(dx*dx+dy*dy)*310.f);
            const float rings=(x+bend+.025f*knot*std::sin(std::atan2(dy,dx)))*92.f+
                .32f*std::sin(x*57.f+y*.7f)+.12f*std::sin(x*179.f+y*1.3f);
            const float late=std::pow(.5f+.5f*std::sin(tau*rings),10.f);
            const float fibres=std::sin(tau*(rings*3.7f+.06f*std::sin(y*27.f)));
            const float pores=std::pow(.5f+.5f*std::sin(x*1981.f+y*81.f),12.f)*
                std::pow(.5f+.5f*std::sin(y*174.f-x*49.f),4.f);
            const float broad=.035f*std::sin(tau*(x*9.f+.18f*std::sin(y*2.f)));
            return glm::vec2(.94f+broad-.24f*late+.035f*fibres-.10f*pores-.24f*knot,
                -.00032f*late+.000045f*fibres-.00008f*pores);
        };
        auto endgrain=[tau](float x,float y) {
            const float r=std::sqrt(x*x+y*y),a=std::atan2(y,x);
            const float ring=std::pow(.5f+.5f*std::sin(tau*(r*93.f+.15f*std::sin(a*3.f))),6.f);
            const float pores=std::sin(x*2011.f)*std::sin(y*1943.f);
            return glm::vec2(.95f-.27f*ring+.035f*pores,-.00020f*ring+.000025f*pores);
        };
        auto byte=[](float v){return uint8_t(std::round(std::clamp(v,0.f,1.f)*255));};
        for(int y=0;y<height;++y)for(int x=0;x<width;++x) {
            const size_t pixel=size_t(y*width+x)*4;
            glm::vec2 sample{1,0};glm::vec3 normal{0,0,1};float rough=1;
            if(x<width/2) {
                const float px=(x+.5f)/512*.8f,py=(y+.5f)/1024*3.2f;
                sample=grain(px,py);
                const float du=(grain(px+.001f,py).y-grain(px-.001f,py).y)/.002f;
                const float dv=(grain(px,py+.001f).y-grain(px,py-.001f).y)/.002f;
                normal=glm::normalize(glm::vec3(-du,-dv,1));rough=.87f+.10f*(1-sample.x);
            } else if(y<height/2) {
                const float px=(x-512+.5f)/512*.5f-.25f,py=(y+.5f)/512*.5f-.25f;
                sample=endgrain(px,py);
                const float du=(endgrain(px+.001f,py).y-endgrain(px-.001f,py).y)/.002f;
                const float dv=(endgrain(px,py+.001f).y-endgrain(px,py-.001f).y)/.002f;
                normal=glm::normalize(glm::vec3(-du,-dv,1));rough=.96f;
            }
            for(int c=0;c<3;++c) {
                result.albedo->rgba[pixel+c]=byte(sample.x);
                result.normal->rgba[pixel+c]=byte(normal[c]*.5f+.5f);
            }
            result.albedo->rgba[pixel+3]=result.normal->rgba[pixel+3]=255;
            result.orm->rgba[pixel]=255;result.orm->rgba[pixel+1]=byte(rough);
            // Preserve the mesh's material factors, including metal fittings.
            result.orm->rgba[pixel+2]=255;result.orm->rgba[pixel+3]=255;
        }
        return result;
    }();
    return value;
}
inline void attach(graphics::Mesh& mesh) {
    const auto& shared=material();
    mesh.material.albedo=shared.albedo;mesh.material.normal=shared.normal;mesh.material.orm=shared.orm;
}
struct Frame {
    glm::vec3 origin{0},axis{0,1,0};
    float width=.8f,length=3.2f;
    static Frame board(glm::vec3 size,glm::vec3 base) {
        const int along=size.x>=size.y && size.x>=size.z?0:size.y>=size.z?1:2;
        glm::vec3 direction{0};direction[along]=1;
        auto crossSection=size;crossSection[along]=0;
        return {base+glm::vec3(0,size.y*.5f,0),direction,
            std::max(.8f,glm::length(crossSection)*1.1f),std::max(3.2f,size[along]*1.1f)};
    }
    glm::vec2 uv(glm::vec3 position,glm::vec3 normal) const {
        const auto p=position-origin;
        if(std::abs(glm::dot(normal,axis))>.92f) {
            const auto u=glm::normalize(glm::cross(axis,std::abs(axis.y)<.9f?glm::vec3(0,1,0):glm::vec3(1,0,0)));
            const auto v=glm::cross(axis,u);
            return {.75f+std::clamp(glm::dot(p,u)/width,-.46f,.46f)*.48f,
                .25f+std::clamp(glm::dot(p,v)/width,-.46f,.46f)*.48f};
        }
        const auto across=glm::normalize(glm::cross(normal,axis));
        const float seed=std::sin(glm::dot(origin,glm::vec3(17.17f,31.73f,11.37f)))*.10f;
        return {.25f+std::clamp(glm::dot(p,across)/width+seed,-.47f,.47f)*.48f,
            .5f+std::clamp(glm::dot(p,axis)/length+seed,-.47f,.47f)*.96f};
    }
};
}
