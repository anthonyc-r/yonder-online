#pragma once
#include "render/RenderTypes.h"
#include <algorithm>
#include <cmath>
#include <limits>
namespace yonder {
// Bake once on the asset worker. All distance levels share the exact source
// bounds and species silhouette; the distant forest still submits two triangles.
inline std::shared_ptr<graphics::Mesh> treeImpostor(const graphics::Mesh& source) {
    using namespace graphics;
    constexpr int width=256,height=384;
    auto texture=std::make_shared<Texture>();texture->width=width;texture->height=height;texture->srgb=false;
    texture->rgba.assign(width*height*4,0);
    std::vector<float> depth(width*height,-std::numeric_limits<float>::max());
    const float radius=std::max({std::abs(source.minimum.x),std::abs(source.maximum.x),std::abs(source.minimum.z),std::abs(source.maximum.z)})+.02f;
    const float bottom=source.minimum.y,extent=source.maximum.y-bottom;
    auto project=[&](glm::vec3 p){return glm::vec2((p.x/radius*.5f+.5f)*(width-1),(1-(p.y-bottom)/extent)*(height-1));};
    auto edge=[](glm::vec2 a,glm::vec2 b,glm::vec2 p){return (b.x-a.x)*(p.y-a.y)-(b.y-a.y)*(p.x-a.x);};
    for(size_t triangle=0;triangle<source.indices.size();triangle+=3) {
        const auto &a=source.vertices[source.indices[triangle]],&b=source.vertices[source.indices[triangle+1]],&c=source.vertices[source.indices[triangle+2]];
        const auto pa=project(a.position),pb=project(b.position),pc=project(c.position);
        const float area=edge(pa,pb,pc);if(std::abs(area)<1e-6f)continue;
        int x0=std::max(0,int(std::floor(std::min({pa.x,pb.x,pc.x})))),x1=std::min(width-1,int(std::ceil(std::max({pa.x,pb.x,pc.x}))));
        int y0=std::max(0,int(std::floor(std::min({pa.y,pb.y,pc.y})))),y1=std::min(height-1,int(std::ceil(std::max({pa.y,pb.y,pc.y}))));
        for(int y=y0;y<=y1;++y)for(int x=x0;x<=x1;++x) {
            glm::vec2 p(x+.5f,y+.5f);float wa=edge(pb,pc,p)/area,wb=edge(pc,pa,p)/area,wc=1-wa-wb;
            if(std::min({wa,wb,wc})<0)continue;
            const float z=a.position.z*wa+b.position.z*wb+c.position.z*wc;const int at=y*width+x;if(z<depth[at])continue;
            auto colour=a.color*wa+b.color*wb+c.color*wc;
            if(auto image=source.material.albedo) {
                const auto uv=a.uv*wa+b.uv*wb+c.uv*wc;
                const int tx=std::clamp(int(uv.x*image->width),0,image->width-1),ty=std::clamp(int(uv.y*image->height),0,image->height-1);
                for(int channel=0;channel<4;++channel)colour[channel]*=image->rgba[(ty*image->width+tx)*4+channel]/255.f;
            }
            auto normal=glm::normalize(a.normal*wa+b.normal*wb+c.normal*wc);
            const float shade=.70f+.30f*std::abs(glm::dot(normal,glm::normalize(glm::vec3(-.3f,.8f,.5f))));
            for(int channel=0;channel<3;++channel)texture->rgba[at*4+channel]=uint8_t(std::clamp(colour[channel]*shade*255,0.f,255.f));
            texture->rgba[at*4+3]=uint8_t(std::clamp(colour.a*255,0.f,255.f));depth[at]=z;
        }
    }
    auto card=std::make_shared<Mesh>();
    for(int i=0;i<4;++i){Vertex v;v.position={i&1?radius:-radius,i&2?source.maximum.y:bottom,0};v.uv={i&1?1.f:0.f,i&2?0.f:1.f};v.normal={0,0,1};card->vertices.push_back(v);}
    card->indices={0,1,2,1,3,2};card->material.albedo=std::move(texture);card->material.roughness=1;cutoutMipmaps(*card->material.albedo);card->bounds();return card;
}
} // namespace yonder
