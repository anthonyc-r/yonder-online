#pragma once
#include "render/RenderTypes.h"
#include <algorithm>
#include <cmath>

namespace yonder::biomevisual {
using namespace graphics;
constexpr float tau=6.28318530718f;
inline void triangle(Mesh& m,glm::vec3 a,glm::vec3 b,glm::vec3 c,glm::vec4 colour) {
    const auto n=glm::cross(b-a,c-a);if(glm::length(n)<1e-8f)return;
    const auto first=uint32_t(m.vertices.size());
    for(auto p:{a,b,c}){Vertex v;v.position=p;v.normal=glm::normalize(n);v.color=colour;m.vertices.push_back(v);}
    m.indices.insert(m.indices.end(),{first,first+1,first+2});
}
inline void branch(Mesh& m,glm::vec3 a,glm::vec3 b,float ra,float rb,glm::vec4 colour,int sides=10) {
    const auto d=glm::normalize(b-a),r=glm::normalize(glm::cross(d,std::abs(d.y)<.9f?glm::vec3(0,1,0):glm::vec3(1,0,0))),s=glm::cross(d,r);
    const auto first=uint32_t(m.vertices.size());
    for(int end=0;end<2;++end)for(int i=0;i<sides;++i) {
        float angle=i*tau/sides;auto n=r*std::cos(angle)+s*std::sin(angle);
        Vertex v;v.position=(end?b:a)+n*(end?rb:ra);v.normal=glm::normalize(n+d*((ra-rb)/glm::length(b-a)));
        v.color=colour*glm::vec4(glm::vec3(.90f+.10f*std::cos(i*2.3f)),1);m.vertices.push_back(v);
    }
    for(int i=0;i<sides;++i){auto a=first+i,b=first+(i+1)%sides;m.indices.insert(m.indices.end(),{a,b,a+uint32_t(sides),b,b+uint32_t(sides),a+uint32_t(sides)});}
}
inline void ellipsoid(Mesh& m,glm::vec3 c,glm::vec3 size,glm::vec4 colour,int sides=16,int rings=10) {
    const auto first=uint32_t(m.vertices.size());
    for(int j=0;j<=rings;++j)for(int i=0;i<=sides;++i) {
        float a=i*tau/sides,b=j*tau*.5f/rings;
        glm::vec3 n{std::sin(b)*std::cos(a),std::cos(b),std::sin(b)*std::sin(a)};
        Vertex v;v.position=c+n*size;v.normal=glm::normalize(n/size);
        v.color=colour*glm::vec4(glm::vec3(.88f+.12f*std::max(0.f,n.y)),1);m.vertices.push_back(v);
    }
    for(int j=0;j<rings;++j)for(int i=0;i<sides;++i) {
        auto a=first+j*(sides+1)+i,b=a+sides+1;
        if(j)m.indices.insert(m.indices.end(),{a,a+1,b});
        if(j+1<rings)m.indices.insert(m.indices.end(),{a+1,b+1,b});
    }
}
// Palette halves preserve the bark/foliage classification used by cutting,
// wind and insect surface sampling. Colour survives the packed cutting mesh.
inline void treePalette(Mesh& mesh) {
    auto palette=std::make_shared<Texture>();palette->width=64;palette->height=1;palette->srgb=false;palette->rgba.clear();
    for(int i=0;i<64;++i) {
        auto colour=(i<32?glm::vec3(.36f,.29f,.21f):glm::vec3(.22f,.40f,.12f))*(.5f+(i%32)/31.f*.9f);
        for(int c=0;c<3;++c)palette->rgba.push_back(uint8_t(std::clamp(colour[c]*255,0.f,255.f)));
        palette->rgba.push_back(255);
    }
    for(auto& v:mesh.vertices) {
        const bool foliage=v.color.g>v.color.r;int best=foliage?32:0;float distance=1e9f;
        for(int i=foliage?32:0;i<(foliage?64:32);++i) {
            glm::vec3 c(palette->rgba[i*4]/255.f,palette->rgba[i*4+1]/255.f,palette->rgba[i*4+2]/255.f);
            auto delta=c-glm::vec3(v.color);float error=glm::dot(delta,delta);if(error<distance){distance=error;best=i;}
        }
        v.uv={(best+.5f)/64,.5f};v.color=glm::vec4(1);
    }
    mesh.material.albedo=std::move(palette);mesh.material.roughness=.92f;mesh.optimizeCache=true;
}
inline void kapok(Mesh& m,int lod) {
    const glm::vec4 bark(.38f,.31f,.23f,1),green(.21f,.40f,.12f,1);
    // Flared buttresses merge into a tapered, subtly leaning emergent trunk.
    for(int root=0;root<7;++root) {
        float a=root*tau/7+.12f;glm::vec3 d(std::cos(a),0,std::sin(a)),side(-d.z,0,d.x);
        const auto foot=d*(1.0f+.22f*std::sin(root*5.f));
        const auto top=d*.31f+glm::vec3(0,1.45f+.28f*std::cos(root*2.f),0);
        triangle(m,foot+side*.09f,top,d*.30f+side*.13f,bark*.91f);
        triangle(m,foot-side*.09f,d*.30f-side*.13f,top,bark);
        triangle(m,foot-side*.09f,top,foot+side*.09f,bark*1.05f);
    }
    const int segments=lod?5:12;
    for(int i=0;i<segments;++i) {
        auto point=[](float f){return glm::vec3(.17f*std::sin(f*2.f),f*9.4f,.11f*f*f);};
        float a=float(i)/segments,b=float(i+1)/segments;
        branch(m,point(a),point(b),.34f*(1-.65f*a),.34f*(1-.65f*b),bark,lod?8:14);
    }
    for(int limb=0;limb<9;++limb) {
        float a=limb*2.399963f,spread=2.6f+.9f*std::sin(limb*4.f);
        glm::vec3 d(std::cos(a),0,std::sin(a));
        const glm::vec3 root(.14f,7.3f+(limb%3)*.58f,.07f),fork=root+d*(spread*.58f)+glm::vec3(0,1.75f,0),tip=root+d*spread+glm::vec3(0,2.3f+(limb%2)*.35f,0);
        branch(m,root,fork,.18f,.10f,bark,lod?6:10);branch(m,fork,tip,.10f,.035f,bark,lod?6:8);
        for(int crown=0;crown<3;++crown) {
            glm::vec3 side(-d.z,0,d.x),centre=tip+side*((crown-1)*.85f)+d*(crown==1?.3f:-.15f)+glm::vec3(0,(crown%2)*.48f,0);
            branch(m,fork,centre,.075f,.018f,bark,6);
            // Open clusters of folded palmate leaves break the crown outline;
            // each leaflet has its own ridge, rather than a solid green ball.
            const int sprays=lod?5:13;
            for(int spray=0;spray<sprays;++spray) {
                float phase=spray*2.399963f+limb,r=std::sqrt((spray+.5f)/sprays);
                glm::vec3 anchor=centre+glm::vec3(std::cos(phase)*1.22f*r,.40f*std::sin(spray*1.6f),std::sin(phase)*.95f*r);
                for(int l=0;l<5;++l) {
                    float angle=phase+l*tau/5;glm::vec3 direction(std::cos(angle),.12f,std::sin(angle)),across(-direction.z,0,direction.x);
                    auto tip=anchor+direction*((lod?.64f:.47f)+.08f*std::sin(float(spray+l)));auto mid=glm::mix(anchor,tip,.50f),ridge=mid+glm::vec3(0,.055f,0);
                    glm::vec4 colour=green*(.77f+.075f*((spray+l+limb)%6));colour.a=1;
                    const float width=lod?.14f:.095f;
                    triangle(m,anchor,mid-across*width,ridge,colour);triangle(m,anchor,ridge,mid+across*width,colour);
                    triangle(m,ridge,mid-across*width,tip,colour);triangle(m,ridge,tip,mid+across*width,colour);
                }
            }
        }
    }
}
inline void tapirSkin(Mesh& mesh,glm::vec4 hide) {
    struct Form {glm::vec3 centre,radius;};
    std::vector<Form> forms={{{0,.70f,-.13f},{.37f,.39f,.68f}},{{0,.76f,.39f},{.28f,.30f,.35f}},
        {{0,.84f,.65f},{.20f,.235f,.30f}},{{0,.73f,.85f},{.14f,.13f,.20f}},
        {{0,.645f,.985f},{.080f,.10f,.09f}},{{0,.575f,1.035f},{.065f,.065f,.055f}}};
    for(int leg=0;leg<4;++leg) {
        const float x=(leg%2?1.f:-1.f)*.25f,z=leg<2?.37f:-.54f;
        forms.push_back({{x,.53f,z},{.13f,.235f,.155f}});
        forms.push_back({{x,.29f,z+.015f},{.078f,.25f,.082f}});
        forms.push_back({{x,.080f,z+.060f},{.095f,.080f,.13f}});
    }
    auto field=[&](glm::vec3 p) {
        float d=100;
        for(const auto& f:forms) {
            const float next=(glm::length((p-f.centre)/f.radius)-1)*std::min({f.radius.x,f.radius.y,f.radius.z});
            const float h=std::max(.052f-std::abs(d-next),0.f)/.052f;
            d=std::min(d,next)-h*h*.013f;
        }
        return d;
    };
    auto normal=[&](glm::vec3 p) {
        constexpr float e=.001f;
        return glm::normalize(glm::vec3(field(p+glm::vec3(e,0,0))-field(p-glm::vec3(e,0,0)),
            field(p+glm::vec3(0,e,0))-field(p-glm::vec3(0,e,0)),field(p+glm::vec3(0,0,e))-field(p-glm::vec3(0,0,e))));
    };
    constexpr int nx=17,ny=23,nz=38;
    const glm::vec3 lower(-.47f,-.055f,-.89f),step(.94f/nx,1.22f/ny,2.04f/nz);
    auto index=[nx,ny](int x,int y,int z){return (z*(ny+1)+y)*(nx+1)+x;};
    std::vector<float> values((nx+1)*(ny+1)*(nz+1));
    for(int z=0;z<=nz;++z)for(int y=0;y<=ny;++y)for(int x=0;x<=nx;++x)
        values[index(x,y,z)]=field(lower+glm::vec3(x,y,z)*step);
    auto emit=[&](glm::vec3 a,glm::vec3 b,glm::vec3 c) {
        const auto cross=glm::cross(b-a,c-a);if(glm::length(cross)<1e-9f)return;
        if(glm::dot(cross,normal((a+b+c)/3.f))<0)std::swap(b,c);
        const uint32_t first=uint32_t(mesh.vertices.size());
        for(auto p:{a,b,c}) {
            Vertex v;v.position=p;v.normal=normal(p);
            const float shade=.92f+.055f*std::sin(p.x*38.f+p.y*27.f)*std::sin(p.z*32.f)+.04f*std::max(0.f,v.normal.y);
            v.color=hide*glm::vec4(glm::vec3(shade),1);mesh.vertices.push_back(v);
        }
        mesh.indices.insert(mesh.indices.end(),{first,first+1,first+2});
    };
    constexpr int tetrahedra[6][4]={{0,1,3,7},{0,3,2,7},{0,2,6,7},{0,6,4,7},{0,4,5,7},{0,5,1,7}};
    for(int z=0;z<nz;++z)for(int y=0;y<ny;++y)for(int x=0;x<nx;++x) {
        glm::vec3 p[8];float d[8];bool inside=false,outside=false;
        for(int i=0;i<8;++i){int px=x+(i&1),py=y+((i>>1)&1),pz=z+((i>>2)&1);p[i]=lower+glm::vec3(px,py,pz)*step;d[i]=values[index(px,py,pz)];inside|=d[i]<0;outside|=d[i]>=0;}
        if(!inside||!outside)continue;
        auto crossing=[&](int a,int b){return glm::mix(p[a],p[b],d[a]/(d[a]-d[b]));};
        for(const auto& tetra:tetrahedra) {
            int in[4],out[4],ni=0,no=0;for(int i:tetra){if(d[i]<0)in[ni++]=i;else out[no++]=i;}
            if(ni==1)emit(crossing(in[0],out[0]),crossing(in[0],out[1]),crossing(in[0],out[2]));
            else if(ni==3)emit(crossing(out[0],in[0]),crossing(out[0],in[1]),crossing(out[0],in[2]));
            else if(ni==2){auto a=crossing(in[0],out[0]),b=crossing(in[0],out[1]),c=crossing(in[1],out[0]),e=crossing(in[1],out[1]);emit(a,b,c);emit(b,e,c);}
        }
    }
}
inline std::shared_ptr<Mesh> tapir(bool carcass) {
    auto m=std::make_shared<Mesh>();const glm::vec4 hide(.25f,.215f,.19f,1),dark(.065f,.052f,.043f,1),rim(.57f,.53f,.44f,1);
    tapirSkin(*m,hide);
    for(float s:{-1.f,1.f}) {
        ellipsoid(*m,{s*.12f,1.032f,.56f},{.070f,.132f,.045f},rim,14,10);
        ellipsoid(*m,{s*.12f,1.036f,.589f},{.051f,.104f,.021f},dark,12,8);
        ellipsoid(*m,{s*.174f,.875f,.772f},{.021f,.019f,.016f},dark,12,8);
        ellipsoid(*m,{s*.183f,.882f,.780f},{.004f,.004f,.003f},rim,8,4);
        ellipsoid(*m,{s*.028f,.600f,1.072f},{.014f,.010f,.006f},dark,10,6);
    }
    branch(*m,{0,.67f,-.73f},{0,.46f,-.81f},.043f,.019f,hide,10);
    // A low neck crest and short tail distinguish the lowland tapir silhouette.
    for(int n=0;n<10;++n)ellipsoid(*m,{0,1.005f+.05f*std::sin(n*.31f),.17f+n*.034f},{.035f,.05f,.044f},dark,8,6);
    Bone body;m->bones.push_back(body);
    for(int leg=0;leg<4;++leg) {
        const float side=leg%2?1.f:-1.f,z=leg<2?.37f:-.54f;
        const glm::vec3 hip(side*.25f,.65f,z);
        for(int toe=-1;toe<=1;++toe)ellipsoid(*m,{side*.25f+toe*.046f,.035f,z+.15f},{.024f,.027f,.035f},dark,8,6);
        Bone bone;bone.position=hip;bone.inverseBind=glm::translate(glm::mat4(1),-hip);m->bones.push_back(bone);
    }
    for(auto& v:m->vertices) {
        const auto p=v.position;const int leg=(p.z<-.12f?2:0)+(p.x>0?1:0);
        const float z=leg<2?.37f:-.54f;
        const float weight=(1-glm::smoothstep(.35f,.66f,p.y))*(1-glm::smoothstep(.16f,.28f,std::abs(p.z-z)));
        v.joints={0,leg+1,0,0};v.weights={1-weight,weight,0,0};
    }
    Animation walk;walk.name="walk";walk.duration=1.2f;
    for(int leg=0;leg<4;++leg){Track track;track.bone=leg+1;
        for(int n=0;n<=24;++n){Keyframe key;key.time=n*walk.duration/24;float phase=n*tau/24+(leg==0||leg==3?0:tau*.5f);
            key.rotation=glm::angleAxis(std::sin(phase)*.30f,glm::vec3(1,0,0));track.keys.push_back(key);}
        walk.tracks.push_back(std::move(track));}
    m->animations.push_back(std::move(walk));
    if(carcass) {
        const auto rotation=glm::angleAxis(tau*.25f,glm::vec3(0,0,1));
        for(auto& v:m->vertices){v.position=rotation*v.position;v.normal=rotation*v.normal;v.weights=glm::vec4(0);}
        m->bones.clear();m->animations.clear();m->bounds();const auto centre=(m->minimum+m->maximum)*.5f;
        for(auto& v:m->vertices)v.position-=glm::vec3(centre.x,m->minimum.y,centre.z);
    }
    m->material.roughness=.86f;m->optimizeCache=true;m->bounds();return m;
}
} // namespace yonder::biomevisual
