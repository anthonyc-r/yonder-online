#pragma once
#include "render/RenderTypes.h"
#include <algorithm>
#include <cmath>
#include <stdexcept>

namespace yonder {
enum class RoofMaterial { Cedar, Slate, Clay };
// Metres; origin is the centre of the footprint at the wall top. The closed
// shell supplies the ceiling, gable ends and soffits beneath overlapping tiles.
inline std::shared_ptr<graphics::Mesh> pitchedRoof(float width, float length, float pitchDegrees,
                                                  float overhang, RoofMaterial material) {
    if(!std::isfinite(width) || !std::isfinite(length) || !std::isfinite(pitchDegrees) ||
       !std::isfinite(overhang) || width<1 || width>64 || length<1 || length>64 ||
       pitchDegrees<10 || pitchDegrees>65 || overhang<0 || overhang>1)
        throw std::invalid_argument("Invalid roof dimensions");
    auto mesh=std::make_shared<graphics::Mesh>();
    // A small grayscale wood atlas gives the gable and trim real grain. The
    // right half stays white so the existing shingle colours remain unchanged.
    auto grain=std::make_shared<graphics::Texture>();
    grain->width=grain->height=256;
    grain->rgba.assign(256*256*4,255);
    for(int y=0;y<256;++y) for(int x=0;x<128;++x) {
        const float u=float(x)/128, v=float(y)/256;
        const float warp=.018f*std::sin(v*18)+.008f*std::sin(v*47);
        const float rings=std::sin((u+warp)*230)+.4f*std::sin((u+warp)*579);
        const float streak=.5f+.5f*std::sin(u*67+std::sin(v*9));
        const float speck=float((unsigned(x)*73856093u^unsigned(y)*19349663u)%101)/100;
        const uint8_t value=uint8_t(std::clamp(177.f+rings*23+streak*30+speck*18,80.f,255.f));
        const int at=(y*256+x)*4;
        grain->rgba[at]=grain->rgba[at+1]=grain->rgba[at+2]=value;
    }
    mesh->material.albedo=grain;
    mesh->material.roughness=material==RoofMaterial::Slate?.72f:.92f;
    const float half=width*.5f+overhang, depth=length*.5f+overhang;
    const float slope=std::tan(pitchDegrees*3.14159265f/180), rise=half*slope;
    const glm::vec4 base=material==RoofMaterial::Cedar ? glm::vec4(.35f,.22f,.12f,1) :
                         material==RoofMaterial::Slate ? glm::vec4(.19f,.24f,.28f,1) : glm::vec4(.55f,.21f,.11f,1);
    auto tri=[&](glm::vec3 a,glm::vec3 b,glm::vec3 c,glm::vec4 color) {
        const auto cross=glm::cross(b-a,c-a);
        if(glm::dot(cross,cross)<1e-12f) return;
        auto n=glm::normalize(cross);
        const auto first=uint32_t(mesh->vertices.size());
        for(auto p:{a,b,c}) { graphics::Vertex v; v.position=p; v.normal=n; v.color=color; v.uv={.875f,.5f}; mesh->vertices.push_back(v); }
        mesh->indices.insert(mesh->indices.end(),{first,first+1,first+2});
    };
    auto quad=[&](glm::vec3 a,glm::vec3 b,glm::vec3 c,glm::vec3 d,glm::vec4 color) {
        tri(a,b,c,color); tri(a,c,d,color);
    };
    // Outward winding, including the underside: shadows and interior lighting
    // use real geometry instead of a single-sided roof plane.
    quad({-half,0,-depth},{half,0,-depth},{half,0,depth},{-half,0,depth},{.24f,.16f,.09f,1});
    quad({-half,0,depth},{0,rise,depth},{0,rise,-depth},{-half,0,-depth},base);
    quad({0,rise,depth},{half,0,depth},{half,0,-depth},{0,rise,-depth},base);
    auto woodQuad=[&](glm::vec3 a,glm::vec3 b,glm::vec3 c,glm::vec3 d,glm::vec4 color) {
        const auto start=mesh->vertices.size();
        quad(a,b,c,d,color);
        // Grain runs along a-d / b-c (the length of each board or beam).
        const glm::vec2 uv[]={{.02f,.03f},{.47f,.03f},{.47f,.97f},{.02f,.97f}};
        const int corners[]={0,1,2,0,2,3};
        for(int i=0;i<6;++i) mesh->vertices[start+i].uv=uv[corners[i]];
    };
    auto beam=[&](glm::vec3 a,glm::vec3 b,float breadth,float thickness,glm::vec4 color) {
        if(glm::length(b-a)<.001f) return;
        const auto along=glm::normalize(b-a);
        const glm::vec3 across=glm::normalize(glm::cross(along,glm::vec3(0,0,1)))*breadth*.5f;
        const glm::vec3 out(0,0,thickness*.5f);
        woodQuad(a-across+out,a+across+out,b+across+out,b-across+out,color);
        woodQuad(a+across-out,a-across-out,b-across-out,b+across-out,color);
        woodQuad(a-across-out,a-across+out,b-across+out,b-across-out,color*.8f);
        woodQuad(a+across+out,a+across-out,b+across-out,b+across+out,color*.8f);
        quad(a-across-out,a+across-out,a+across+out,a-across+out,color);
        quad(b-across+out,b+across+out,b+across-out,b-across-out,color);
    };
    const glm::vec4 trim(.23f,.18f,.12f,1), timber(.43f,.35f,.25f,1);
    // Recess the boarded gable to the wall line. The tiled overhang and solid
    // bargeboards now project in front of it and cast a proper edge shadow.
    const float wallHalf=width*.5f, wallDepth=length*.5f;
    for(int end:{-1,1}) {
        const float z=end*wallDepth;
        // Closed backing continues under the seams between the individual boards.
        quad({-wallHalf,0,z},{wallHalf,0,z},{wallHalf,overhang*slope,z},
             {-wallHalf,overhang*slope,z},{.16f,.12f,.08f,1});
        tri({-wallHalf,overhang*slope,z},{wallHalf,overhang*slope,z},{0,rise,z},timber);
        const int boards=int(std::ceil(wallHalf/.22f));
        for(int side:{-1,1}) for(int i=0;i<boards;++i) {
            const float lo=i*wallHalf/boards+.003f, hi=(i+1)*wallHalf/boards-.003f;
            const float x0=side<0?-hi:lo, x1=side<0?-lo:hi;
            const float top0=(half-std::abs(x0))*slope, top1=(half-std::abs(x1))*slope;
            const float face=z+end*(.025f+.004f*(i%3));
            const float shade=.87f+.18f*float((i*17+side+41)%11)/10;
            auto color=timber*shade; color.a=1;
            if(end>0) woodQuad({x0,0,face},{x1,0,face},{x1,top1,face},{x0,top0,face},color);
            else woodQuad({x1,0,face},{x0,0,face},{x0,top0,face},{x1,top1,face},color);
            quad({x0,0,z},{x0,0,face},{x0,top0,face},{x0,top0,z},trim);
            quad({x1,0,face},{x1,0,z},{x1,top1,z},{x1,top1,face},trim);
        }
        // Tie beam, king post and diagonal braces connect the gable visually
        // to the heavy timber framing on the wall below.
        const float front=z+end*.065f;
        beam({-wallHalf,.04f,front},{wallHalf,.04f,front},.18f,.12f,trim);
        beam({0,.08f,front},{0,rise-.10f,front},.16f,.12f,trim);
        for(int side:{-1,1})
            beam({side*.12f,.12f,front},{side*wallHalf*.67f,(half-wallHalf*.67f)*slope-.10f,front},.12f,.10f,trim);
        const float edge=end*depth;
        beam({-half,-.08f,edge},{0,rise-.08f,edge},.16f,.16f,trim);
        beam({0,rise-.08f,edge},{half,-.08f,edge},.16f,.16f,trim);
    }
    const int rows=int(std::ceil(half/.32f)), columns=int(std::ceil(length/.3f));
    const float course=half/rows, tileWidth=2*depth/columns;
    for(int side:{-1,1}) for(int row=0;row<rows;++row) for(int col=-1;col<columns;++col) {
        const float z0=std::max(-depth,-depth+(col+(row%2)*.5f)*tileWidth+.005f);
        const float z1=std::min(depth,-depth+(col+1+(row%2)*.5f)*tileWidth-.005f);
        if(z1<=z0) continue;
        const float x0=half-row*course, x1=std::max(0.f,x0-course-.06f);
        const unsigned hash=unsigned((row+1)*73856093u)^unsigned((col+2)*19349663u)^unsigned(side+2)*83492791u;
        auto color=base*(.8f+float(hash%101)*.0035f); color.a=1;
        const float lip=.026f+float(hash%7)*.001f;
        auto point=[&](float x,float z,float offset) { return glm::vec3(side*x,(half-x)*slope+offset,z); };
        auto a=point(x0,z0,lip), b=point(x0,z1,lip), c=point(x1,z1,.018f), d=point(x1,z0,.018f);
        if(side<0) quad(a,b,c,d,color); else quad(d,c,b,a,color);
        // Visible lower lip and side edges make each staggered course tangible.
        auto lower=color*.65f; lower.a=1;
        quad(point(x0,z1,0),point(x0,z0,0),a,b,lower);
        quad(point(x0,z0,0),point(x1,z0,0),d,a,lower);
        quad(point(x1,z1,0),point(x0,z1,0),b,c,lower);
    }
    // Short overlapping ridge caps cover the join between the two slopes.
    for(float z=-depth;z<depth;z+=.4f) {
        const float end=std::min(depth,z+.43f), edge=.13f;
        quad({-edge,rise-edge*slope+.055f,end},{0,rise+.075f,end},
             {0,rise+.075f,z},{-edge,rise-edge*slope+.055f,z},base);
        quad({0,rise+.075f,end},{edge,rise-edge*slope+.055f,end},
             {edge,rise-edge*slope+.055f,z},{0,rise+.075f,z},base);
    }
    mesh->bounds();
    return mesh;
}
}
