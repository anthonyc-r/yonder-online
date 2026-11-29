#pragma once
// Local, bounded presentation of deterministic server-owned seabed resources.
// No wildlife creates network entities; gathering always targets its seabed tile.
#include "BiomeWildlifeMeshes.h"
#include <array>
#include <limits>

namespace yonder::underwater {
using namespace graphics;
inline constexpr unsigned resourceLimit=192, wildlifeLimit=48;
inline constexpr float distance=44.f;
inline constexpr float tau=6.28318530718f;
inline uint32_t hash(int x,int y) {
    uint32_t a=uint32_t(x)*73856093u^uint32_t(y)*19349663u^0x59f13a21u;
    a=(a^(a>>16))*0x7feb352du;return a^(a>>15);
}
inline uint16_t node(int x,int y,float depth) {
    if(x<0||y<0||depth<1.5f||!std::isfinite(depth))return 0;
    const auto h=hash(x,y);if(h%3)return 0;const auto r=(h/3)%1000;
    if(r<640)return 513+(h>>12)%10;
    if(r<850)return 523+(h>>12)%4;
    if(r<940&&depth>=5)return 527;
    if(r<975&&depth>=12)return 528;
    if(r<995&&depth>=7)return 529;
    if(depth>=18)return 530;
    return 513+(h>>12)%10;
}
inline const char* speciesName(unsigned i) {
    constexpr const char* names[]{"blue tang","striped wrasse","butterflyfish","lionfish","moon jellyfish",
        "seahorse","manta ray","sea turtle","reef shark","octopus"};
    return names[i%10];
}
inline void oval(Mesh& m,glm::vec3 p,glm::vec3 s,glm::vec4 c,int sides=10,int rings=6) {
    biomevisual::ellipsoid(m,p,s,c,sides,rings);
}
inline void stem(Mesh& m,glm::vec3 a,glm::vec3 b,float r,glm::vec4 c) {
    if(glm::length(b-a)>.0001f)biomevisual::branch(m,a,b,r,r*.65f,c,5);
}
inline void tri(Mesh& m,glm::vec3 a,glm::vec3 b,glm::vec3 c,glm::vec4 colour) {
    biomevisual::triangle(m,a,b,c,colour);biomevisual::triangle(m,c,b,a,colour);
}
inline void ribbon(Mesh& m,float angle,float height,float width,glm::vec4 colour,int seed) {
    glm::vec3 side(std::cos(angle),0,std::sin(angle));
    glm::vec3 lastLeft(0),lastRight(0);
    for(int n=0;n<=7;++n) {
        const float t=n/7.f,w=width*std::sin(t*3.14159f)*(.65f+.35f*std::sin(t*12+seed));
        const glm::vec3 centre=side*(std::sin(t*3+seed)*height*.22f)+glm::vec3(0,t*height,0);
        const auto left=centre-side*w,right=centre+side*w;
        if(n){tri(m,lastLeft,left,right,colour);tri(m,lastLeft,right,lastRight,colour*.92f);}
        lastLeft=left;lastRight=right;
    }
}
inline void shell(Mesh& m,glm::vec3 centre,float size,glm::vec4 colour,bool open=false) {
    // Two rounded valves with raised radial ribs keep small shells legible from
    // an inventory camera and avoid paper-thin silhouettes on the seabed.
    const auto valve=[&](bool lid) {
        const size_t start=m.vertices.size();
        oval(m,centre+glm::vec3(0,.027f,0),{size,.040f,size*.82f},colour,14,7);
        const glm::vec3 hinge=centre+glm::vec3(0,.025f,-size*.70f);
        for(int rib=0;rib<11;++rib) {
            const float angle=(rib+.5f)*3.14159f/11;
            const glm::vec3 edge=centre+glm::vec3(std::cos(angle)*size,.025f,std::sin(angle)*size*.82f);
            glm::vec3 last=hinge;
            for(int j=1;j<=4;++j) {
                const float t=j/4.f;auto point=glm::mix(hinge,edge,t)+glm::vec3(0,.047f*std::sin(t*3.14159f),0);
                stem(m,last,point,.0045f,colour*(rib%2?.80f:1.04f));last=point;
            }
        }
        if(lid)for(size_t i=start;i<m.vertices.size();++i) {
            auto& v=m.vertices[i];const auto rotation=glm::angleAxis(-1.05f,glm::vec3(1,0,0));
            v.position=hinge+rotation*(v.position-hinge);v.normal=rotation*v.normal;
        }
    };
    valve(false);if(open)valve(true);
}
inline std::shared_ptr<Mesh> makeResource(uint16_t type,bool growing=false) {
    auto m=std::make_shared<Mesh>();m->material.roughness=.68f;m->optimizeCache=true;
    const glm::vec4 green(.17f,.49f,.27f,1),red(.82f,.19f,.24f,1),shellColour(.81f,.65f,.52f,1);
    if(type>=513&&type<=515) {
        const auto colour=type==515?glm::vec4(.62f,.12f,.29f,1):type==514?glm::vec4(.29f,.66f,.31f,1):green;
        const float height=growing?(type==513?2.6f:type==514?.55f:1.1f):.32f;
        for(int n=0;n<7;++n)ribbon(*m,n*2.39996f,height*(.65f+.05f*n),type==514?.24f:.11f,colour,n);
        oval(*m,{0,.02f,0},{.10f,.03f,.1f},glm::vec4(.24f,.29f,.19f,1),8,4);
    } else if(type==516) {
        for(int n=0;n<6;++n) {
            const glm::vec3 p(std::cos(n*2.4f)*.14f,.12f,std::sin(n*2.4f)*.14f);
            oval(*m,p,{.09f,.14f,.085f},glm::vec4(.86f,.62f,.17f,1),8,6);
            oval(*m,p+glm::vec3(0,.12f,0),{.052f,.008f,.05f},glm::vec4(.21f,.14f,.05f,1),8,4);
        }
    } else if(type>=517&&type<=521) {
        auto c=type==518?glm::vec4(.12f,.18f,.33f,1):type==521?glm::vec4(.25f,.68f,.60f,1):shellColour;
        if(type==519)oval(*m,{0,.04f,0},{.045f,.035f,.19f},c,8,6);
        else shell(*m,{0,.01f,0},type==518?.13f:.2f,c,type==517);
        if(type==517)oval(*m,{0,.10f,.065f},{.039f,.039f,.039f},glm::vec4(.96f,.92f,.81f,1),10,6);
        if(growing)for(int n=0;n<(type==517?1:3);++n)shell(*m,{std::cos(n*2.4f)*.23f,.015f,std::sin(n*2.4f)*.23f},.12f,c*.88f);
    } else if(type==522) {
        const glm::vec4 c(.30f,.12f,.39f,1);oval(*m,{0,.085f,0},{.12f,.09f,.12f},c,10,6);
        for(int n=0;n<26;++n) {
            float a=n*2.39996f,y=.05f+(n%5)*.025f;glm::vec3 p(std::cos(a)*.10f,y,std::sin(a)*.10f);
            stem(*m,p,p*1.9f,.007f,c*.73f);
        }
    } else if(type==523||type==524||type==532) {
        const bool fan=type==524;const float h=growing?.9f:.30f;const auto c=fan?glm::vec4(.74f,.32f,.59f,1):red;
        for(int i=0;i<(fan?13:5);++i) {
            float a=(i/(fan?12.f:4.f)-.5f)*2.4f;glm::vec3 p(std::sin(a)*h*.55f,h*(.45f+.3f*std::cos(a)),fan?0:std::sin(i*2.4f)*h*.22f);
            stem(*m,{0,0,0},p,h*.026f,c);
            for(int j=0;j<3;++j)stem(*m,p*.55f,p+glm::vec3((j-1)*h*.15f,h*.13f,j%2*h*.06f),h*.012f,c);
        }
    } else if(type==525) {
        shell(*m,{0,0,0},.17f,glm::vec4(.65f,.88f,.89f,1));m->material.roughness=.21f;
    } else if(type==526||type==527) {
        const auto c=type==526?glm::vec4(.17f,.72f,.64f,1):glm::vec4(.94f,.51f,.08f,1);
        oval(*m,{0,.055f,0},{.105f,.065f,.075f},c,7,4);m->material.roughness=.16f;
    } else if(type==528||type==529) {
        if(growing)shell(*m,{0,.01f,0},.26f,shellColour,true);
        oval(*m,{0,growing?.1f:.037f,0},glm::vec3(growing?.067f:.037f),type==528?glm::vec4(.13f,.18f,.25f,1):glm::vec4(.95f,.91f,.78f,1),14,9);
        m->material.roughness=.1f;m->material.metallic=.28f;
    } else if(type==530) {
        oval(*m,{0,.008f,0},{.075f,.009f,.075f},glm::vec4(.70f,.48f,.12f,1),16,4);
        for(int n=0;n<5;++n)stem(*m,{0,.018f,0},{std::cos(n*tau/5)*.043f,.018f,std::sin(n*tau/5)*.043f},.006f,glm::vec4(.31f,.23f,.08f,1));
        m->material.metallic=.7f;
    } else if(type==531) {
        for(int n=0;n<19;++n) {
            const float a=n*tau/19;oval(*m,{std::cos(a)*.1f,.025f,std::sin(a)*.14f},{.02f,.014f,.022f},glm::vec4(.90f,.81f,.65f,1),8,4);
        }
    }
    if(growing) {
        if(type==513) {
            // A rooted kelp stand occupies a patch rather than a single ribbon.
            for(int clump=0;clump<2;++clump) {
                const size_t first=m->vertices.size();
                for(int leaf=0;leaf<5;++leaf)ribbon(*m,leaf*2.39996f+clump,1.2f+leaf*.20f,.13f,green*(clump?.92f:1.08f),leaf+clump);
                const glm::vec3 offset(clump?.65f:-.70f,0,clump?-.42f:.30f);
                for(size_t n=first;n<m->vertices.size();++n)m->vertices[n].position+=offset;
            }
        } else if(type==523||type==524) {
            // Coral thickets and sea-fan colonies frame the recognisable find.
            const glm::vec4 c=type==523?red:glm::vec4(.74f,.32f,.59f,1);
            for(int shrub=0;shrub<5;++shrub) {
                float a=shrub*2.39996f;glm::vec3 root(std::cos(a)*.57f,0,std::sin(a)*.57f);
                for(int arm=0;arm<6;++arm) {
                    const glm::vec3 tip=root+glm::vec3(std::sin(arm*2.3f)*.23f,.43f+arm*.055f,std::cos(arm*2.3f)*.17f);
                    stem(*m,root,tip,.015f,c*(.73f+shrub*.06f));
                    stem(*m,glm::mix(root,tip,.65f),tip+glm::vec3(.08f,.12f,0),.009f,c);
                }
            }
        }
        // Meandering seagrass tufts shelter shell beds; the sand remains open
        // around loose treasures. Small blades are 4 triangles, not billboards.
        if(type<=525) {
            const int blades=std::min(40,int((2500-m->vertices.size())/12));
            for(int n=0;n<blades;++n) {
                const float a=n*2.39996f,r=.25f+.78f*std::sqrt((n+.5f)/blades);
                const glm::vec3 root(std::cos(a)*r,.012f,std::sin(a)*r);
                const glm::vec3 side(std::cos(a+1.3f)*.018f,0,std::sin(a+1.3f)*.018f);
                const float h=.16f+.21f*((n*7)%11)/10.f;
                const glm::vec3 bend=root+glm::vec3(std::cos(a)*.06f,h*.65f,std::sin(a)*.06f);
                const glm::vec3 tip=root+glm::vec3(std::cos(a)*.13f,h,std::sin(a)*.13f);
                glm::vec4 c(.15f+.025f*(n%3),.34f+.026f*(n%4),.24f,1);
                tri(*m,root-side,bend-side*.55f,tip,c);tri(*m,root-side,tip,root+side,c);
            }
        }
    }
    m->bounds();return m;
}
inline std::shared_ptr<Mesh> resourceMesh(uint16_t type,bool growing=false) {
    if(type<513||type>532)return {};
    static std::array<std::shared_ptr<Mesh>,40> cache;
    auto& m=cache[type-513+(growing?20:0)];if(!m)m=makeResource(type,growing);return m;
}
inline void joint(Mesh& m,size_t start,unsigned bone) {
    for(size_t n=start;n<m.vertices.size();++n){m.vertices[n].joints={bone,0,0,0};m.vertices[n].weights={1,0,0,0};}
}
inline std::shared_ptr<Mesh> makeWildlife(unsigned species) {
    auto m=std::make_shared<Mesh>();m->optimizeCache=true;m->material.roughness=.48f;
    const glm::vec4 black(.025f,.035f,.055f,1),white(.88f,.91f,.83f,1),gold(.99f,.72f,.11f,1);
    if(species<=3||species==8) {
        const bool shark=species==8;const float k=shark?2.7f:1.f;
        const glm::vec4 c=shark?glm::vec4(.38f,.48f,.53f,1):species==0?glm::vec4(.06f,.32f,.82f,1):species==1?glm::vec4(.22f,.68f,.62f,1):species==2?gold:glm::vec4(.73f,.27f,.19f,1);
        oval(*m,{0,0,0},{.105f*k,(species==2?.21f:.14f)*k,.31f*k},c,12,7);
        oval(*m,{0,-.055f*k,.03f*k},{.09f*k,.075f*k,.26f*k},white,10,5);
        for(float side:{-1.f,1.f}) {
            oval(*m,{side*.083f*k,.055f*k,.22f*k},{.019f*k,.022f*k,.021f*k},black,8,4);
            tri(*m,{side*.065f*k,-.03f*k,.10f*k},{side*.27f*k,-.1f*k,-.08f*k},{side*.1f*k,-.02f*k,-.15f*k},c);
        }
        if(species==1||species==3)for(int n=0;n<5;++n)for(float side:{-1.f,1.f})stem(*m,{side*.102f,.105f,n*.08f-.17f},{side*.103f,-.10f,n*.08f-.17f},.012f,white);
        tri(*m,{0,.10f*k,.08f*k},{0,.32f*k,-.09f*k},{0,.10f*k,-.21f*k},c);
        if(species==3)for(int n=0;n<8;++n) {
            stem(*m,{0,.11f,n*.045f-.19f},{0,.37f+.05f*std::sin(n),n*.07f-.27f},.007f,white);
            for(float side:{-1.f,1.f})stem(*m,{side*.07f,0,.04f},{side*(.28f+.05f*std::sin(n)),.04f,(n-4)*.065f},.005f,gold);
        }
        const size_t tail=m->vertices.size();
        tri(*m,{0,0,-.26f*k},{0,.19f*k,-.49f*k},{0,-.16f*k,-.48f*k},species==0?gold:c);
        joint(*m,tail,1);
    } else if(species==4) {
        oval(*m,{0,.13f,0},{.27f,.16f,.27f},glm::vec4(.74f,.72f,.96f,1),14,7);
        oval(*m,{0,.03f,0},{.20f,.045f,.20f},glm::vec4(.47f,.51f,.82f,1),12,5);
        for(int i=0;i<12;++i) {
            glm::vec3 a(std::cos(i*tau/12)*.20f,.02f,std::sin(i*tau/12)*.20f);
            for(int j=0;j<5;++j){auto b=a+glm::vec3(std::sin(i+j)*.025f,-.13f,std::cos(i+j)*.025f);stem(*m,a,b,.007f,glm::vec4(.72f,.60f,.95f,1));a=b;}
        }
    } else if(species==5) {
        const glm::vec4 c(.94f,.55f,.17f,1);oval(*m,{0,0,0},{.065f,.14f,.08f},c,9,6);
        stem(*m,{0,.1f,0},{0,.21f,.065f},.038f,c);oval(*m,{0,.23f,.07f},{.055f,.05f,.06f},c,9,6);
        stem(*m,{0,.23f,.09f},{0,.22f,.17f},.02f,c);
        glm::vec3 last(0,-.12f,0);for(int i=0;i<16;++i){float a=i*.28f;glm::vec3 p(0,-.19f-std::sin(a)*.10f,-.04f-std::cos(a)*(.10f-i*.003f));stem(*m,last,p,.017f,c);last=p;}
        for(float s:{-1.f,1.f})oval(*m,{s*.045f,.247f,.09f},glm::vec3(.009f),black,8,4);
    } else if(species==6) {
        const glm::vec4 c(.21f,.30f,.38f,1);oval(*m,{0,0,0},{.36f,.12f,.63f},c,12,7);
        stem(*m,{0,0,-.5f},{0,-.12f,-1.55f},.03f,c);
        for(float s:{-1.f,1.f}) {
            size_t first=m->vertices.size();tri(*m,{s*.2f,.03f,.46f},{s*1.22f,.02f,-.09f},{s*.18f,0,-.53f},c);joint(*m,first,s<0?1:2);
            stem(*m,{s*.18f,0,.46f},{s*.26f,.055f,.70f},.045f,c);
            oval(*m,{s*.23f,.075f,.4f},glm::vec3(.025f),black,8,4);
        }
    } else if(species==7) {
        const glm::vec4 c(.26f,.42f,.24f,1),carapace(.31f,.38f,.16f,1);
        oval(*m,{0,0,0},{.34f,.19f,.48f},carapace,12,7);
        oval(*m,{0,.0f,.55f},{.12f,.10f,.16f},c,10,6);
        for(int i=0;i<7;++i)stem(*m,{std::sin(i*tau/7)*.12f,.18f,std::cos(i*tau/7)*.19f},{std::sin(i*tau/7)*.28f,.09f,std::cos(i*tau/7)*.42f},.009f,glm::vec4(.64f,.61f,.31f,1));
        for(float s:{-1.f,1.f}) {
            size_t first=m->vertices.size();tri(*m,{s*.24f,0,.24f},{s*.72f,-.06f,.02f},{s*.31f,-.05f,-.17f},c);joint(*m,first,s<0?1:2);
            tri(*m,{s*.22f,-.02f,-.3f},{s*.45f,-.07f,-.57f},{s*.12f,-.04f,-.49f},c);
            oval(*m,{s*.091f,.04f,.63f},glm::vec3(.018f),black,8,4);
        }
    } else {
        const glm::vec4 c(.68f,.25f,.37f,1);oval(*m,{0,.19f,0},{.20f,.25f,.19f},c,12,7);
        for(int arm=0;arm<8;++arm) {
            float a=arm*tau/8;glm::vec3 last(0,.06f,0);
            for(int j=1;j<=7;++j){float t=j/7.f;glm::vec3 p(std::cos(a+t)*t*.67f,-.03f+std::sin(t*5)*.045f,std::sin(a+t)*t*.67f);stem(*m,last,p,.043f*(1-t*.85f),c);last=p;}
        }
        for(float s:{-1.f,1.f})oval(*m,{s*.15f,.17f,.125f},glm::vec3(.033f),gold,8,4);
    }
    for(auto& v:m->vertices)if(v.weights.x==0){v.joints={0,0,0,0};v.weights={1,0,0,0};}
    m->bones.resize(3);m->bounds();return m;
}
inline std::shared_ptr<Mesh> wildlifeMesh(unsigned species) {
    static std::array<std::shared_ptr<Mesh>,10> cache;auto& m=cache[species%10];if(!m)m=makeWildlife(species%10);return m;
}
// HeightFn receives world tile coordinates and must return NaN for unloaded
// terrain. Keeping its four corner samples above the trajectory protects banks.
template<class HeightFn>
inline void append(Scene& scene,glm::vec3 player,float water,float seconds,int width,int height,HeightFn heightAt) {
    const int px=int(std::floor(player.x/4)),py=int(std::floor(-player.z/4));
    if(px<0||py<0||px>=width||py>=height)return;
    unsigned props=0,animals=0;
    // Near-first ring traversal prevents a population cap from filling only the
    // north edge and avoids any world-sized scan or retained per-tile state.
    for(int ring=0;ring<=11;++ring)for(int oy=-ring;oy<=ring;++oy)for(int ox=-ring;ox<=ring;++ox) {
        if(std::max(std::abs(ox),std::abs(oy))!=ring)continue;
        const int x=px+ox,y=py+oy;if(x<0||y<0||x>=width||y>=height)continue;
        const float wx=(x+.5f)*4,wz=-(y+.5f)*4,dx=wx-player.x,dz=wz-player.z;
        if(dx*dx+dz*dz>distance*distance)continue;
        const float floor=heightAt(x+.5f,y+.5f);if(!std::isfinite(floor))continue;
        const float depth=water-floor;const uint32_t h=hash(x,y);const uint16_t type=node(x,y,depth);
        if(type&&props<resourceLimit&&std::abs(player.y-floor)<28.f) {
            Draw d;d.mesh=resourceMesh(type,true);d.position={wx,floor+.025f,wz};
            const float angle=(h%6283)/1000.f;
            d.rotation=glm::angleAxis(angle,glm::vec3(0,1,0));
            if(type<=515)d.rotation*=glm::angleAxis(.045f*std::sin(seconds*.8f+angle),glm::vec3(1,0,0));
            const float s=(type>=517&&type<=522)?1.45f:1.f;d.scale=glm::vec3(s);
            if(type==513)d.scale.y=std::min(1.f,(depth-.3f)/2.6f);
            d.flags=NoShadowCast;d.ambientKey=(uint64_t(h)<<8)|type;
            scene.draws.push_back(std::move(d));++props;
        }
        if(animals>=wildlifeLimit||depth<2.4f||h%9)continue;
        const std::array<float,4> corners{{heightAt(x,y),heightAt(x+1,y),heightAt(x,y+1),heightAt(x+1,y+1)}};
        if(!std::all_of(corners.begin(),corners.end(),[](float h){return std::isfinite(h);}))continue;
        const float ceiling=*std::max_element(corners.begin(),corners.end());
        if(ceiling>water-2.4f)continue;
        unsigned species=(h>>10)%10;
        if((species==6||species==8)&&depth<6)species=(h>>10)%6;
        const unsigned school=species<=2?3:1;
        const float phase=(h%6283)/1000.f,speed=species==5?.13f:species==4?.17f:.35f;
        for(unsigned n=0;n<school&&animals<wildlifeLimit;++n) {
            const float a=seconds*speed+phase+n*.5f;
            // Large wildlife stays in the same safely submerged 4m cell, with
            // smaller orbit radius to leave room for fins and tails.
            const float radius=species>=6?.26f:.55f;
            const float z=std::clamp(ceiling+(water-ceiling)*(.35f+((h>>16)%30)/100.f),ceiling+.85f,water-1.0f);
            if(std::abs(player.y-z)>24.f)continue;
            Draw d;d.mesh=wildlifeMesh(species);d.position={wx+std::cos(a)*radius,z+std::sin(a*.7f)*.10f,wz+std::sin(a)*radius};
            d.rotation=glm::angleAxis(-a,glm::vec3(0,1,0));
            float scale=.8f+((h>>20)%35)/100.f;if(species==8)scale=.62f;
            d.scale=glm::vec3(scale);if(species==4)d.scale*=1.f+.09f*std::sin(seconds*2+phase);
            // AmbientWildlife packs wing angle/opacity/crawler kind in colour.
            // z=0 keeps the normal skinning path; x=0 disables insect UV flaps.
            d.color={0,1,0,1};d.flags=NoShadowCast|AmbientWildlife;d.ambientKey=(uint64_t(h)<<8)|n|0x80;
            d.bones={glm::mat4(1),glm::mat4(1),glm::mat4(1)};
            const float beat=std::sin(seconds*(species>=6?1.8f:4.5f)+phase+n)*.24f;
            if(species==6||species==7) {
                d.bones[1]=glm::rotate(glm::mat4(1),beat,glm::vec3(0,0,1));
                d.bones[2]=glm::rotate(glm::mat4(1),-beat,glm::vec3(0,0,1));
            } else d.bones[1]=glm::rotate(glm::mat4(1),beat,glm::vec3(0,1,0));
            scene.draws.push_back(std::move(d));++animals;
        }
    }
}
}
