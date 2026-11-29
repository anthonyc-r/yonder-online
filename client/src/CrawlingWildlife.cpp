#include "CrawlingWildlife.h"
#include <algorithm>
#include <cmath>
#include <limits>
namespace yonder::wildlife {
namespace {
constexpr double tau = 6.2831853071795864769;
void tri(graphics::Mesh &m, glm::vec3 a, glm::vec3 b, glm::vec3 c, glm::vec4 color, float gait = 0) {
    const auto cross = glm::cross(b-a,c-a);
    if (glm::length(cross) < 1e-10f) return;
    const uint32_t first = uint32_t(m.vertices.size());
    for (const auto &p : {a,b,c}) {
        graphics::Vertex v; v.position=p; v.normal=glm::normalize(cross); v.color=color;
        v.uv={gait, 0}; m.vertices.push_back(v);
    }
    m.indices.insert(m.indices.end(),{first,first+1,first+2});
}
void ellipsoid(graphics::Mesh &m, glm::vec3 center, glm::vec3 size, glm::vec4 color) {
    auto p=[&](int i,int j) {
        const double a=i*tau/10,b=-tau/4+j*tau/12;
        return center+size*glm::vec3(std::cos(b)*std::cos(a),std::sin(b),std::cos(b)*std::sin(a));
    };
    for(int j=0;j<6;++j)for(int i=0;i<10;++i) {
        tri(m,p(i,j),p(i,j+1),p(i+1,j+1),color);
        tri(m,p(i,j),p(i+1,j+1),p(i+1,j),color);
    }
}
void limb(graphics::Mesh &m, glm::vec3 a, glm::vec3 b, float width, glm::vec4 color, float gait) {
    const auto side = glm::normalize(glm::cross(b-a,glm::vec3(0,1,0)))*width;
    for (float sign : {-1.f,1.f}) {
        const auto c=side*sign;
        tri(m,a-c,b-c,b+c,color,gait);tri(m,a-c,b+c,a+c,color,gait);
    }
}
}
float vegetationPhase(double time) { return float(std::fmod(time * 1.7, tau)); }
CrawlPose sampleCrawl(const graphics::SurfacePath &path, uint32_t seed, bool plant, double time) {
    CrawlPose out;
    if(path.points.size()<2)return out;
    const double period=plant?20:48;
    const double a=std::fmod(time,period)*(tau/period)+(seed&65535)*tau/65536;
    const float u=float(.5-.5*std::cos(a));
    const float at=u*float(path.points.size()-1);
    const auto i=std::min(size_t(at),path.points.size()-2);
    const auto &p=path.points[i], &q=path.points[i+1];
    const auto normal=glm::normalize(glm::mix(p.normal,q.normal,at-float(i)));
    auto forward=q.position-p.position;
    forward-=normal*glm::dot(normal,forward);
    if(glm::length(forward)<1e-6f)return out;
    forward=glm::normalize(forward);
    const float turn=float(tau*.5)*(1-glm::smoothstep(-.18f,.18f,float(std::sin(a))));
    forward=glm::angleAxis(turn,normal)*forward;
    const auto right=glm::normalize(glm::cross(forward,normal));
    const auto point=glm::mix(p.position,q.position,at-float(i))+normal*(plant?.0015f:.004f);
    out.transform=glm::mat4(glm::vec4(right,0),glm::vec4(normal,0),glm::vec4(-forward,0),glm::vec4(point,1));
    const float moving=glm::smoothstep(.04f,.3f,float(std::abs(std::sin(a))));
    out.gait=float(std::sin(std::fmod(time,1.0)*tau*4+(seed&255)))*moving;
    return out;
}
std::vector<graphics::SurfacePath> trunkPaths(const graphics::Mesh &m,float startHeight) {
    std::vector<graphics::SurfacePath> out;
    // Ray sample the real bark triangles once at asset load. Branch cards and
    // foliage never participate. Twelve strips cover all sides of the trunk.
    const float radius=std::max({std::abs(m.minimum.x),std::abs(m.maximum.x),std::abs(m.minimum.z),std::abs(m.maximum.z)})+1;
    const float bottom=m.minimum.y;
    for(int side=0;side<12;++side) {
        graphics::SurfacePath path;
        const auto outward=glm::vec3(std::cos(side*tau/12),0,std::sin(side*tau/12));
        for(int row=0;row<25;++row) {
            const auto origin=outward*radius+glm::vec3(0,bottom+startHeight+row*.045f,0);
            const auto direction=-outward;
            float nearest=std::numeric_limits<float>::max(); graphics::SurfacePoint point;
            for(size_t i=0;i+2<m.indices.size();i+=3) {
                const auto &a=m.vertices[m.indices[i]], &b=m.vertices[m.indices[i+1]], &c=m.vertices[m.indices[i+2]];
                if((a.uv.x+b.uv.x+c.uv.x)/3>=.5f)continue;
                const auto e=b.position-a.position,f=c.position-a.position,h=glm::cross(direction,f);
                const float det=glm::dot(e,h);if(std::abs(det)<1e-8f)continue;
                const auto s=origin-a.position;
                const float u=glm::dot(s,h)/det;if(u<0||u>1)continue;
                const auto q=glm::cross(s,e);
                const float v=glm::dot(direction,q)/det;if(v<0||u+v>1)continue;
                const float t=glm::dot(f,q)/det;if(t<0||t>=nearest)continue;
                auto normal=glm::normalize(glm::cross(e,f));
                if(glm::dot(normal,outward)<0)normal=-normal;
                if(glm::dot(normal,outward)<.5f)continue;
                nearest=t;point={origin+direction*t,normal};
            }
            if(!std::isfinite(nearest)||nearest==std::numeric_limits<float>::max()){path.points.clear();break;}
            if(!path.points.empty()&&glm::length(point.position-path.points.back().position)>.15f){path.points.clear();break;}
            path.points.push_back(point);
        }
        if(path.points.size()==25)out.push_back(std::move(path));
    }
    return out;
}
std::shared_ptr<graphics::Mesh> crawlerMesh(Species species) {
    auto m=std::make_shared<graphics::Mesh>();
    const bool ant=species==Species::Ant,lady=species==Species::Ladybird;
    const glm::vec4 dark{.055f,.035f,.018f,1},shell=lady?glm::vec4(.72f,.035f,.015f,1):glm::vec4(.48f,.24f,.055f,1);
    // Slightly exaggerated bodies remain readable at ordinary playing distance.
    const float scale=.75f*(ant?1.15f:lady?1.35f:1.6f);
    if(ant) {
        ellipsoid(*m,{0,.006f,.009f},{.004f,.004f,.007f},dark);
        ellipsoid(*m,{0,.006f,-.001f},{.003f,.003f,.004f},dark);
        ellipsoid(*m,{0,.006f,-.008f},{.0035f,.0035f,.004f},dark);
    } else {
        ellipsoid(*m,{0,.006f,.001f},{.009f,.006f,.013f},shell);
        ellipsoid(*m,{0,.004f,-.012f},{.005f,.004f,.0045f},dark);
        // Elytra seam and raised black spots remain legible at close range.
        limb(*m,{0,.0121f,-.009f},{0,.0121f,.012f},.0005f,dark,0);
        if(lady)for(float side:{-1.f,1.f})for(float z:{-.004f,.004f})
            ellipsoid(*m,{side*.0045f,.011f,z},{.0016f,.0006f,.0016f},dark);
    }
    for(float side:{-1.f,1.f}) {
        for(int leg=0;leg<3;++leg) {
            const float z=(leg-1)*.007f, gait=side*(leg==1?-1.f:1.f);
            const glm::vec3 root{side*.003f,.006f,z},knee{side*.010f,.003f,z+(leg-1)*.002f},foot{side*.016f,0,z+(leg-1)*.005f};
            limb(*m,root,knee,.0008f,dark,gait);limb(*m,knee,foot,.00065f,dark,gait);
        }
        limb(*m,{side*.002f,.006f,-.011f},{side*.005f,.006f,-.019f},.0004f,dark,0);
    }
    for(auto &v:m->vertices)v.position*=scale;
    m->bounds();m->minimum-=glm::vec3(.004f);m->maximum+=glm::vec3(.004f);
    m->material.roughness=ant?.65f:.35f;
    return m;
}
} // namespace yonder::wildlife
