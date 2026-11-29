#pragma once
#include "render/RenderTypes.h"
#include <cmath>

namespace yonder::terrain_relief {
// Position-only counterpart of terrain_relief.slang / near_relief.slang.
// Cache the camera-independent field; the two distance fades are cheap to
// apply when a nearby rope is drawn. Movement still uses the height page.
struct Sample {
    glm::dvec3 ground{0};
    glm::vec3 rock{0};
    float soil = 0;
    glm::vec3 normal{0,1,0};
    glm::dvec3 point(glm::dvec3 camera, bool enabled) const {
        if(!enabled)return ground;
        const float distance=float(glm::length(glm::dvec2(ground.x-camera.x,ground.z-camera.z)));
        return ground+glm::dvec3(rock*(1-glm::smoothstep(32.f,64.f,distance)))+
            glm::dvec3(0,soil*(1-glm::smoothstep(2.f,8.f,distance)),0);
    }
};
inline float hash(glm::ivec2 cell) {
    const auto q=glm::uvec2(cell)&glm::uvec2(63u);
    uint32_t h=q.x*1664525u ^ q.y*1013904223u;
    h=(h^(h>>16))*2246822519u;h=(h^(h>>13))*3266489917u;
    return float(h>>8)/16777216.f;
}
inline float noise(glm::vec2 p) {
    const auto cell=glm::ivec2(glm::floor(p));
    const auto f=glm::fract(p),u=f*f*(3.f-2.f*f);
    return glm::mix(glm::mix(hash(cell),hash(cell+glm::ivec2(1,0)),u.x),
        glm::mix(hash(cell+glm::ivec2(0,1)),hash(cell+glm::ivec2(1)),u.x),u.y)*2-1;
}
inline glm::vec3 fold(glm::vec3 p) {return glm::abs(glm::fract(p)-.5f);}
inline float rockField(glm::vec3 p) {
    const glm::mat3 octave({1,1,-1},{-1,1,1},{1,-1,1});
    p+=glm::vec3(1.7f,.8f,1.1f)*noise(glm::vec2(p.x+p.y,p.z-p.y)*.125f);
    float shape=0,amplitude=.36f;
    for(int i=0;i<3;++i) {
        const auto inner=glm::vec3(p.y,p.z,p.x)*.375f;
        shape+=glm::dot(fold(p*.5f+fold(inner))-.25f,glm::vec3(amplitude));
        amplitude*= -.55f;p=octave*p+glm::vec3(17,31,11);
    }
    return shape;
}
inline Sample sample(const graphics::TerrainPage& page,glm::ivec2 tile,glm::vec2 uv,
                     glm::dvec2 world,float water) {
    auto mask=[&](glm::ivec2 t){return page.words[graphics::terrainTileWord(t.x,t.y)];};
    auto height=[&](int x,int y){return glm::uintBitsToFloat(page.words[y*33+x]);};
    auto frame=[&](glm::ivec2 t){const auto i=graphics::terrainReliefWord(t.x,t.y);
        return glm::uintBitsToFloat(glm::uvec4(page.words[i],page.words[i+1],page.words[i+2],page.words[i+3]));};
    const glm::vec4 h(height(tile.x,tile.y),height(tile.x+1,tile.y),
        height(tile.x,tile.y+1),height(tile.x+1,tile.y+1));
    const float y=glm::mix(glm::mix(h.x,h.y,uv.x),glm::mix(h.z,h.w,uv.x),uv.y);
    const float hu=glm::mix(h.y-h.x,h.w-h.z,uv.y),hv=glm::mix(h.z-h.x,h.w-h.y,uv.x);
    const auto normal=glm::normalize(glm::vec3(-hu*.25f,1,hv*.25f));
    const auto shared=glm::mix(glm::mix(frame(tile),frame(tile+glm::ivec2(1,0)),uv.x),
        glm::mix(frame(tile+glm::ivec2(0,1)),frame(tile+glm::ivec2(1)),uv.x),uv.y);
    const auto direction=glm::length(glm::vec3(shared))>.001f?glm::normalize(glm::vec3(shared)):normal;
    Sample result;result.ground={world.x,y,world.y};result.normal=normal;
    if(mask(tile)&1536u)return result;
    // Both shader fields are periodic over the renderer's 512m X/Z rebases.
    const glm::vec2 w(float(world.x-std::floor(world.x/512)*512),float(world.y-std::floor(world.y/512)*512));
    const float shore=glm::smoothstep(.08f,.4f,y-water);
    float weight=shore*glm::smoothstep(.65f,.95f,direction.y);
    const auto low=glm::smoothstep(glm::vec2(0),glm::vec2(.3f),uv);
    const auto high=glm::smoothstep(glm::vec2(0),glm::vec2(.3f),1.f-uv);
    for(int dy=-1;dy<=1;++dy)for(int dx=-1;dx<=1;++dx)if((dx||dy)&&(mask(tile+glm::ivec2(dx,dy))&1536u)) {
        const float x=dx<0?low.x:high.x,z=dy<0?low.y:high.y;
        weight*=dx==0?z:dy==0?x:1-(1-x)*(1-z);
    }
    auto amplitude=[&](glm::ivec2 t){const auto m=mask(t)&255u;
        return m==0?1.f:m==2?.8f:(m==4||m==12||m==13)?.2f:.7f;};
    const auto corner=tile+glm::ivec2(glm::floor(uv-.5f));
    const auto f=glm::smoothstep(glm::vec2(0),glm::vec2(1),glm::fract(uv-.5f));
    const float strength=glm::mix(glm::mix(amplitude(corner),amplitude(corner+glm::ivec2(1,0)),f.x),
        glm::mix(amplitude(corner+glm::ivec2(0,1)),amplitude(corner+glm::ivec2(1)),f.x),f.y);
    result.soil=(noise(w*.75f)*.10f+noise(w*1.5f)*.035f)*weight*strength;
    const auto material=mask(tile)&255u;
    const float exposure=(material==4||material==12||material==13)?1:1-glm::smoothstep(.35f,.68f,normal.y);
    const auto edge=glm::smoothstep(glm::vec2(0),glm::vec2(.15f),uv)*
        glm::smoothstep(glm::vec2(0),glm::vec2(.15f),1.f-uv);
    const float coverage=shared.w+(1-shared.w)*exposure*edge.x*edge.y;
    result.rock=direction*rockField({w.x,y,w.y})*coverage*shore;
    return result;
}
}
