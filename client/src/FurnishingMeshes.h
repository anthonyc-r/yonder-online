#pragma once
#include "render/RenderTypes.h"
#include "ProceduralWood.h"
#include <algorithm>
#include <cmath>
#include <initializer_list>
#include <string_view>

namespace yonder::furnishings {
// Furniture is baked once into the existing item mesh cache. Timber shares
// one grain atlas; cloth folds and joinery remain geometry, with no extra draws.
using graphics::Mesh;
using graphics::Vertex;
using Colour = glm::vec4;
inline const Colour oak{.47f,.29f,.14f,1}, oakLight{.64f,.43f,.23f,1}, endgrain{.72f,.53f,.30f,1};
inline const Colour darkWood{.29f,.18f,.10f,1}, reed{.66f,.53f,.30f,1}, straw{.79f,.67f,.43f,1};
inline const Colour cord{.84f,.74f,.51f,1}, iron{.25f,.29f,.29f,1}, brass{.66f,.48f,.22f,1};
inline const Colour linen{.81f,.76f,.61f,1}, teal{.19f,.39f,.37f,1}, rust{.61f,.28f,.17f,1};
inline const Colour clay{.66f,.36f,.23f,1}, stone{.52f,.55f,.51f,1}, stoneLight{.66f,.68f,.62f,1};
inline Colour shade(Colour c,float factor) { return c*glm::vec4(factor,factor,factor,1); }

struct Builder {
    Mesh& mesh;
    glm::vec3 scale;
    bool texturedWood=false;
    woodgrain::Frame grain;
    bool wooden(Colour c) const {
        // Only explicitly opted-in wooden objects use this palette. The same
        // ochres on leather bedrolls and woven items remain their plain colour.
        if(!texturedWood || c.r<=0)return false;
        for(const auto wood:{oak,oakLight,darkWood,endgrain})
            if(glm::length(glm::vec3(c)/c.r-glm::vec3(wood)/wood.r)<.0001f)return true;
        return false;
    }
    void triangle(glm::vec3 a,glm::vec3 b,glm::vec3 c,Colour colour) {
        a*=scale;b*=scale;c*=scale;
        const auto cross=glm::cross(b-a,c-a);
        if(glm::dot(cross,cross)<1e-18f)return;
        const auto normal=glm::normalize(cross);
        const auto first=uint32_t(mesh.vertices.size());
        const bool timber=wooden(colour);
        if(timber)woodgrain::attach(mesh);
        for(auto p:{a,b,c}) {Vertex v;v.position=p;v.normal=normal;v.color=colour;
            v.uv=timber?grain.uv(p,normal):woodgrain::neutralUV;mesh.vertices.push_back(v);}
        mesh.indices.insert(mesh.indices.end(),{first,first+1,first+2});
    }
    void face(glm::vec3 a,glm::vec3 b,glm::vec3 c,glm::vec3 d,Colour colour) {
        triangle(a,b,c,colour);triangle(a,c,d,colour);
    }
    void cloth(glm::vec3 a,glm::vec3 b,glm::vec3 c,glm::vec3 d,Colour colour) {
        face(a,b,c,d,colour);face(d,c,b,a,colour);
    }
    void box(glm::vec3 size,glm::vec3 p,Colour colour) {
        const auto previous=grain;grain=woodgrain::Frame::board(size*scale,p*scale);
        const float x=size.x*.5f,z=size.z*.5f,h=size.y;
        const glm::vec3 a=p+glm::vec3(-x,0,-z),b=p+glm::vec3(x,0,-z),
            c=p+glm::vec3(x,h,-z),d=p+glm::vec3(-x,h,-z),
            e=p+glm::vec3(-x,0,z),f=p+glm::vec3(x,0,z),
            g=p+glm::vec3(x,h,z),i=p+glm::vec3(-x,h,z);
        face(a,d,c,b,colour);face(f,g,i,e,colour);face(e,i,d,a,colour);face(b,c,g,f,colour);
        face(d,i,g,c,shade(colour,1.06f));face(e,a,b,f,shade(colour,.85f));
        grain=previous;
    }
    // Eight-sided board gives corners a bevel; grain follows its longest axis.
    void board(glm::vec3 size,glm::vec3 p,Colour colour,float bevel=.018f) {
        const auto previous=grain;grain=woodgrain::Frame::board(size*scale,p*scale);
        const float x=size.x*.5f,z=size.z*.5f,h=size.y;
        const float q=std::min(bevel,std::min(x,z)*.35f);
        const glm::vec3 ring[]={{-x+q,0,-z},{x-q,0,-z},{x,0,-z+q},{x,0,z-q},
            {x-q,0,z},{-x+q,0,z},{-x,0,z-q},{-x,0,-z+q}};
        for(int n=0;n<8;++n) {
            const auto a=p+ring[n],b=p+ring[(n+1)%8],up=glm::vec3(0,h,0);
            face(a,a+up,b+up,b,n%2?shade(colour,.88f):colour);
            triangle(p+up,b+up,a+up,shade(colour,1.07f));triangle(p,a,b,shade(colour,.85f));
        }
        grain=previous;
    }
    void beam(glm::vec3 a,glm::vec3 b,float radius,Colour colour,int sides=6,glm::vec3 radialScale={1,1,1}) {
        const auto previous=grain;grain.origin=(a+b)*.5f*scale;grain.axis=glm::normalize((b-a)*scale);
        grain.length=std::max(3.2f,glm::length((b-a)*scale)*1.1f);
        const auto axis=glm::normalize(b-a);
        const auto right=glm::normalize(glm::cross(axis,std::abs(axis.y)<.9f?glm::vec3(0,1,0):glm::vec3(1,0,0)));
        const auto up=glm::cross(axis,right);
        for(int n=0;n<sides;++n) {
            const float t=n*6.28318531f/sides,u=(n+1)*6.28318531f/sides;
            const auto r=(right*std::cos(t)+up*std::sin(t))*radius*radialScale;
            const auto s=(right*std::cos(u)+up*std::sin(u))*radius*radialScale;
            face(a+r,a+s,b+s,b+r,shade(colour,1.f+.04f*(n%3)));
            const auto cap=texturedWood && !wooden(colour)?colour:endgrain;
            triangle(a,a+s,a+r,cap);triangle(b,b+r,b+s,cap);
        }
        grain=previous;
    }
    // Closed radial cross-section can turn inward to model a real open vessel.
    void vessel(std::initializer_list<glm::vec2> profile,Colour colour,int sides=16,glm::vec3 centre={}) {
        const auto points=std::vector<glm::vec2>(profile);
        for(size_t row=1;row<points.size();++row)for(int n=0;n<sides;++n) {
            const float a=n*6.28318531f/sides,b=(n+1)*6.28318531f/sides;
            auto p=[&](glm::vec2 ry,float angle) {return centre+glm::vec3(ry.x*std::cos(angle),ry.y,ry.x*std::sin(angle));};
            face(p(points[row-1],a),p(points[row],a),p(points[row],b),p(points[row-1],b),
                 shade(colour,1.f+.018f*((n+int(row))%3-1)));
        }
    }
    void ring(float radius,float y,float thickness,Colour colour,int sides=16,glm::vec3 centre={}) {
        vessel({{radius-thickness,y},{radius,y},{radius,y+thickness},{radius-thickness,y+thickness},{radius-thickness,y}},colour,sides,centre);
    }
    // Diamond on a vertical face; paired copies read from either side.
    void diamond(float x,float y,float z,float width,float height,Colour colour) {
        cloth({x-width,y,z},{x,y-height,z},{x+width,y,z},{x,y+height,z},colour);
    }
    void binding(glm::vec3 p,glm::vec3 size) {
        for(int n=0;n<3;++n)box({size.x,size.y*.2f,size.z},p+glm::vec3(0,n*size.y*.32f,0),cord);
    }
};

inline bool build(Mesh& mesh,std::string_view shape,glm::vec3 size) {
    Builder b{mesh,size};
    b.texturedWood=shape=="wooden_bowl" || shape=="wooden_cup" || shape=="camp_rack" ||
        shape=="woven_screen" || shape=="trail_marker" || shape=="storage_crate" ||
        shape=="serving_tray" || shape=="trestle_table" || shape=="log_rack" ||
        shape=="town_bench" || shape=="carved_chest" || shape=="carved_waypost" ||
        shape=="market_canopy" || shape=="guild_standard";
    b.grain=woodgrain::Frame::board(size,{});
    if(shape=="sleeping_mat") {
        b.board({.92f,.42f,.94f},{0,0,0},reed,.035f);
        for(int n=0;n<30;++n) {
            const float z=(n-14.5f)*.0305f;
            b.box({.94f,.2f,.018f},{0,.42f+(n%2)*.06f,z},n%3?straw:reed);
        }
        for(float x:{-.35f,.35f})b.box({.022f,.12f,.96f},{x,.68f,0},cord);
        for(float z:{-.47f,.47f}) {
            b.box({.94f,.16f,.032f},{0,.77f,z},darkWood);
            for(int n=0;n<12;++n)b.box({.018f,.15f,.052f},{(n-5.5f)*.076f,.3f,z},straw);
        }
    } else if(shape=="foraging_tray") {
        b.vessel({{0,0},{.36f,0},{.43f,.08f},{.49f,.84f},{.47f,1},{.435f,.93f},
            {.405f,.22f},{.34f,.12f},{0,.12f}},reed,16);
        for(int row=0;row<5;++row)b.ring(.435f+row*.011f,.24f+row*.14f,.012f,row%2?straw:shade(reed,.82f));
        b.ring(.485f,.9f,.023f,straw);
        for(int n=-5;n<=5;++n) {
            const float p=n*.055f,l=std::sqrt(.33f*.33f-p*p)*2;
            b.box({l,.024f,.023f},{0,.15f,p},straw);b.box({.018f,.026f,l},{p,.18f,0},shade(reed,.72f));
        }
        for(int n=0;n<12;++n) {
            const float a=n*6.28318531f/12;
            b.beam({.423f*std::cos(a),.22f,.423f*std::sin(a)},
                {.473f*std::cos(a),.89f,.473f*std::sin(a)},.009f,cord,4);
        }
    } else if(shape=="hide_bedroll") {
        b.board({.96f,.19f,.96f},{0,0,0},darkWood,.055f);
        for(int n=0;n<8;++n) {
            const float z=-.40f+n*.093f;
            b.board({.91f-(n%3)*.025f,.13f,.091f},{.008f*(n%2),.19f,z},n%3?shade(oakLight,.9f):oakLight,.025f);
        }
        // The mat is long and thin, so compensate its normalized Y/Z axes
        // to keep the rolled head round in world space (about 11 cm across).
        b.beam({-.41f,.62f,.39f},{.41f,.62f,.39f},.14f,oakLight,12,{1,2.1f,.22f});
        for(float x:{-.27f,.27f}) {
            for(int n=0;n<12;++n) {
                const float a=n*6.28318531f/12,c=(n+1)*6.28318531f/12;
                const glm::vec3 start{x-.019f,.62f+std::sin(a)*.311f,.39f+std::cos(a)*.0326f};
                const glm::vec3 end{x-.019f,.62f+std::sin(c)*.311f,.39f+std::cos(c)*.0326f};
                const glm::vec3 width{.038f,0,0};
                b.face(start,start+width,end+width,end,darkWood);
            }
            b.box({.025f,.018f,.014f},{x,.933f,.39f},cord);
        }
        for(int n=0;n<15;++n)b.box({.025f,.035f,.01f},{.43f,.335f,-.40f+n*.048f},cord);
    } else if(shape=="wooden_bowl") {
        b.vessel({{0,0},{.24f,0},{.36f,.15f},{.46f,.55f},{.5f,.91f},{.48f,1},
            {.425f,.92f},{.40f,.57f},{.29f,.25f},{0,.19f}},oakLight,16);
        b.ring(.485f,.84f,.018f,darkWood);
        b.ring(.32f,.20f,.012f,oak);
    } else if(shape=="wooden_cup") {
        b.vessel({{0,0},{.37f,0},{.44f,.12f},{.49f,.92f},{.47f,1},
            {.39f,1},{.37f,.22f},{0,.15f}},oakLight,12);
        b.ring(.455f,.23f,.018f,darkWood,12);b.ring(.478f,.78f,.017f,darkWood,12);
        for(int n=0;n<12;++n) {
            const float a=n*6.28318531f/12;
            b.beam({.43f*std::cos(a),.16f,.43f*std::sin(a)},
                {.475f*std::cos(a),.90f,.475f*std::sin(a)},.007f,darkWood,4);
        }
    } else if(shape=="camp_rack") {
        for(float x:{-.43f,.43f})for(float z:{-.45f,.45f})b.box({.06f,.03f,.065f},{x,0,z},darkWood);
        for(float x:{-.43f,.43f}) {
            b.beam({x,.02f,-.45f},{x,.95f,.03f},.028f,darkWood);
            b.beam({x,.02f,.45f},{x,.95f,-.03f},.028f,oak);
            b.binding({x,.80f,0},{.085f,.09f,.14f});
        }
        b.beam({-.49f,.93f,0},{.49f,.93f,0},.026f,oakLight);
        for(float z:{-.22f,.22f})b.beam({-.43f,.46f,z},{.43f,.46f,z},.024f,oak);
        for(int n=0;n<9;++n)b.box({.055f,.025f,.47f},{(n-4)*.103f,.48f,0},n%2?oakLight:oak);
        for(float x:{-.27f,.0f,.27f}) {
            b.beam({x,.92f,0},{x,.71f,0},.009f,cord,4);
            b.beam({x,.72f,0},{x+.045f,.68f,0},.012f,darkWood,4);
        }
    } else if(shape=="woven_screen") {
        for(float x:{-.46f,.46f})b.board({.065f,.98f,.22f},{x,0,0},oak);
        for(float y:{.12f,.90f})b.board({.94f,.055f,.23f},{0,y,0},oakLight);
        b.box({.86f,.72f,.045f},{0,.18f,0},reed);
        for(int n=0;n<18;++n)b.box({.875f,.018f,.066f},{0,.19f+n*.039f,0},n%3?straw:reed);
        for(int n=0;n<12;++n)b.box({.016f,.71f,.08f},{(n-5.5f)*.070f,.18f,0},reed);
        for(float x:{-.46f,.46f}) {
            b.board({.17f,.07f,.96f},{x*.87f,0,0},darkWood);
            b.binding({x,.84f,0},{.078f,.06f,.27f});
        }
    } else if(shape=="trail_marker") {
        b.beam({0,0,0},{0,.98f,0},.135f,oak,6);
        for(float y:{.52f,.69f,.85f})b.box({.62f,.046f,.055f},{.012f,y,.131f},linen);
        b.board({.78f,.10f,.76f},{0,0,0},stone,.12f);
        b.box({.95f,.09f,.16f},{0,.68f,0},darkWood);
    } else if(shape=="storage_crate") {
        b.board({.94f,.10f,.94f},{0,0,0},darkWood);
        for(int n=0;n<4;++n)for(float z:{-.445f,.445f})b.box({.88f,.18f,.075f},{0,.10f+n*.21f,z},n%2?oak:oakLight);
        for(int n=0;n<4;++n)for(float x:{-.43f,.43f})b.box({.075f,.18f,.82f},{x,.10f+n*.21f,0},n%2?oakLight:oak);
        for(float x:{-.34f,.34f})for(float z:{-.455f,.455f})b.board({.10f,.94f,.075f},{x,0,z},darkWood);
        for(int n=0;n<5;++n)b.board({.18f,.09f,.93f},{(n-2)*.185f,.90f,0},n%2?oak:oakLight);
        for(float x:{-.34f,.34f})for(float z:{-.497f,.497f})for(float y:{.13f,.83f})
            b.box({.032f,.038f,.006f},{x,y,z},iron);
    } else if(shape=="grain_sack") {
        b.vessel({{0,0},{.28f,0},{.44f,.12f},{.49f,.43f},{.43f,.70f},{.18f,.85f},
            {.23f,.94f},{.16f,1},{0,.91f}},linen,12);
        b.ring(.196f,.83f,.025f,darkWood,12);
        b.diamond(0,.44f,.487f,.13f,.15f,rust);
        for(int n=0;n<7;++n)b.box({.03f,.018f,.02f},{.29f,.22f+n*.061f,.386f},cord);
    } else if(shape=="clay_jar" || shape=="clay_pitcher" || shape=="ceramic_vase") {
        const bool pitcher=shape=="clay_pitcher",vase=shape=="ceramic_vase";
        if(vase) {
            // Match the shipped vase's mouth so the same bouquet descriptor
            // seats inside both imported and procedural bodies.
            b.scale.y*=.678433f/.8f;
            b.vessel({{0,0},{.24f,0},{.29f,.07f},{.44f,.29f},{.48f,.48f},{.34f,.70f},
                {.27f,.87f},{.30f,.95f},{.30f,1},{.215f,1},{.225f,.88f},{.29f,.68f},
                {.40f,.46f},{.35f,.23f},{.20f,.12f},{0,.12f}},teal,16);
            for(float y:{.33f,.57f})b.ring(y<.5f?.45f:.435f,y,.014f,linen);
            b.ring(.297f,.94f,.018f,brass);
        } else if(pitcher) {
            b.vessel({{0,0},{.25f,0},{.34f,.13f},{.35f,.49f},{.27f,.72f},
                {.265f,.90f},{.315f,.97f},{.31f,1},{.255f,1},{.21f,.86f},{.22f,.69f},
                {.29f,.48f},{.29f,.17f},{0,.10f}},clay,16, {-.09f,0,0});
            // Solid curved handle, with a generous open hole.
            const glm::vec3 handle[]={{.13f,.82f,0},{.37f,.86f,0},{.45f,.74f,0},{.46f,.55f,0},{.36f,.39f,0},{.20f,.37f,0}};
            for(int n=1;n<6;++n)b.beam(handle[n-1],handle[n],.033f,shade(clay,.92f));
            b.ring(.285f,.64f,.013f,linen,16,{-.09f,0,0});
            b.face({-.405f,.975f,-.10f},{-.49f,.985f,-.055f},{-.49f,.985f,.055f},{-.405f,.975f,.10f},clay);
            b.face({-.49f,.985f,-.055f},{-.405f,.975f,-.10f},{-.365f,.85f,-.09f},{-.46f,.96f,-.035f},clay);
            b.face({-.405f,.975f,.10f},{-.49f,.985f,.055f},{-.46f,.96f,.035f},{-.365f,.85f,.09f},clay);
        } else {
            b.vessel({{0,0},{.30f,0},{.42f,.08f},{.49f,.31f},{.47f,.60f},{.35f,.81f},
                {.29f,.85f},{.31f,.94f},{.30f,1},{.245f,1},{.24f,.87f},{.30f,.77f},
                {.40f,.57f},{.42f,.29f},{.33f,.13f},{0,.10f}},clay,16);
            b.ring(.48f,.36f,.012f,linen);b.ring(.43f,.65f,.012f,rust);b.ring(.303f,.93f,.013f,linen);
        }
        mesh.material.roughness=vase?.38f:.77f;
    } else if(shape=="serving_tray") {
        b.board({.96f,.25f,.96f},{0,0,0},oakLight,.06f);
        for(float z:{-.445f,.445f})b.board({.90f,.44f,.065f},{0,.25f,z},oak);
        for(float x:{-.445f,.445f}) {
            b.board({.07f,.30f,.83f},{x,.25f,0},oak);
            for(float z:{-.25f,.25f})b.box({.06f,.43f,.08f},{x,.48f,z},darkWood);
            b.board({.06f,.12f,.57f},{x,.86f,0},darkWood);
        }
        for(int n=-2;n<=2;++n)b.box({.003f,.012f,.76f},{n*.15f,.26f,0},oak);
    } else if(shape=="trestle_table") {
        for(float x:{-.33f,.33f}) {
            b.board({.10f,.11f,.90f},{x,0,0},darkWood);
            for(float sign:{-1.f,1.f})b.beam({x,.09f,sign*.35f},{x,.87f,sign*.20f},.043f,oak,4);
            b.board({.15f,.09f,.90f},{x,.82f,0},oakLight);
        }
        b.board({.83f,.09f,.08f},{0,.31f,0},oak);
        for(int n=0;n<5;++n)b.board({.99f,.09f,.185f},{0,.9f,(n-2)*.20f},n%2?oak:oakLight);
        for(float x:{-.33f,.33f})for(float z:{-.40f,0.f,.40f})b.box({.013f,.004f,.023f},{x,.99f,z},darkWood);
    } else if(shape=="woven_rug") {
        b.board({.96f,.48f,.94f},{0,0,0},teal,.03f);
        b.box({.86f,.12f,.84f},{0,.49f,0},linen);
        b.box({.78f,.12f,.76f},{0,.62f,0},rust);
        b.box({.68f,.10f,.66f},{0,.75f,0},teal);
        // Raised weave-scale motifs stay legible from the game's camera height.
        for(float z:{-.22f,0.f,.22f}) {
            b.face({-.17f,.88f,z},{0,.88f,z+.095f},{.17f,.88f,z},{0,.88f,z-.095f},cord);
            b.face({-.075f,.89f,z},{0,.89f,z+.042f},{.075f,.89f,z},{0,.89f,z-.042f},rust);
        }
        for(int n=0;n<18;++n)for(float sign:{-1.f,1.f})
            b.box({.021f,.12f,.048f},{(n-8.5f)*.052f,.15f,sign*.476f},cord);
        for(int n=0;n<18;++n)b.box({.89f,.018f,.003f},{0,.90f,(n-8.5f)*.044f},shade(teal,1.14f));
    } else if(shape=="log_rack") {
        for(float x:{-.43f,.43f})for(float z:{-.40f,.40f}) {
            b.board({.064f,.99f,.07f},{x,0,z},oak);
            b.board({.11f,.10f,.12f},{x,0,z},darkWood);
        }
        for(float z:{-.40f,.40f})b.board({.94f,.10f,.065f},{0,.10f,z},oakLight);
        for(float x:{-.43f,.43f})for(float y:{.25f,.73f})b.board({.07f,.075f,.85f},{x,y,0},oak);
        for(int n=0;n<6;++n)b.board({.12f,.06f,.84f},{(n-2.5f)*.15f,.13f,0},oakLight);
        // Empty storage remains visibly a rack; no decorative fake inventory.
        b.beam({-.40f,.22f,-.41f},{.40f,.88f,-.41f},.019f,darkWood,4);
    } else if(shape=="town_bench") {
        for(float x:{-.36f,.36f})for(float z:{-.35f,.35f})b.board({.07f,.43f,.09f},{x,0,z},darkWood);
        for(float x:{-.36f,.36f}) {
            b.board({.095f,.95f,.085f},{x,0,-.37f},oak);
            b.board({.10f,.09f,.86f},{x,.34f,0},oakLight);
        }
        for(int n=0;n<4;++n)b.board({.99f,.065f,.18f},{0,.43f,(n-1.5f)*.205f},n%2?oak:oakLight);
        for(float y:{.63f,.82f})b.board({.98f,.14f,.085f},{0,y,-.39f},oakLight);
        b.board({.79f,.08f,.08f},{0,.14f,0},oak);
        for(float x:{-.36f,.36f})for(float y:{.70f,.89f})b.box({.018f,.023f,.01f},{x,y,-.34f},brass);
    } else if(shape=="carved_chest") {
        for(float x:{-.40f,.40f})for(float z:{-.38f,.38f})b.board({.12f,.17f,.16f},{x,0,z},darkWood);
        b.board({.95f,.55f,.91f},{0,.12f,0},oak);
        for(int n=0;n<5;++n)b.board({.176f,.46f,.025f},{(n-2)*.187f,.19f,.47f},n%2?oakLight:oak);
        // Faceted arched lid, with visible plank seams and iron straps.
        for(int n=0;n<6;++n) {
            const float z0=-.48f+n*.16f,z1=z0+.157f;
            const float y0=.71f+.26f*std::sqrt(std::max(0.f,1-z0*z0/.25f));
            const float y1=.71f+.26f*std::sqrt(std::max(0.f,1-z1*z1/.25f));
            b.face({-.485f,y0,z0},{-.485f,y1,z1},{.485f,y1,z1},{.485f,y0,z0},n%2?oak:oakLight);
            for(float x:{-.32f,.32f})b.face({x-.027f,y0+.006f,z0},{x-.027f,y1+.006f,z1},
                {x+.027f,y1+.006f,z1},{x+.027f,y0+.006f,z0},iron);
            for(float x:{-.485f,.485f}) {
                b.face({x,.66f,z0},{x,.66f,z1},{x,y1,z1},{x,y0,z0},oak);
                b.face({x,y0,z0},{x,y1,z1},{x,.66f,z1},{x,.66f,z0},oak);
            }
        }
        for(float x:{-.32f,.32f})b.box({.055f,.58f,.018f},{x,.13f,.478f},iron);
        for(float x:{-.18f,.18f})b.diamond(x,.41f,.485f,.095f,.145f,endgrain);
        b.board({.105f,.13f,.035f},{0,.58f,.479f},brass);
        b.box({.012f,.035f,.01f},{0,.63f,.493f},darkWood);
    } else if(shape=="well") {
        // A hollow masonry ring: the dark interior stays open from above.
        // Individual staggered blocks make the small structure recognisable.
        constexpr int blocks=10;
        for(int row=0;row<4;++row) for(int n=0;n<blocks;++n) {
            const float a=(n+(row%2)*.5f)*6.28318531f/blocks+.012f;
            const float c=a+6.28318531f/blocks-.024f;
            const float low=row*.245f,high=low+.23f;
            const glm::vec3 ao{.49f*std::cos(a),low,.49f*std::sin(a)},
                co{.49f*std::cos(c),low,.49f*std::sin(c)},
                ai{.34f*std::cos(a),low,.34f*std::sin(a)},
                ci{.34f*std::cos(c),low,.34f*std::sin(c)},up{0,high-low,0};
            const auto colour=shade(stone,.91f+.035f*((row+n)%4));
            b.face(co,co+up,ao+up,ao,colour);
            b.face(ai,ai+up,ci+up,ci,shade(colour,.68f));
            b.face(ao+up,co+up,ci+up,ai+up,stoneLight);
            b.face(ao,ao+up,ai+up,ai,colour);
            b.face(ci,ci+up,co+up,co,colour);
        }
        b.vessel({{0,.025f},{.345f,.025f},{.345f,.035f},{0,.035f}},shade(stone,.22f),20);
    } else if(shape=="stone_basin") {
        b.vessel({{0,0},{.31f,0},{.34f,.10f},{.28f,.17f},{.26f,.37f},{.41f,.50f},
            {.49f,.80f},{.50f,.94f},{.48f,1},{.40f,1},{.38f,.83f},{.29f,.66f},
            {0,.61f}},stone,16);
        b.ring(.495f,.87f,.016f,stoneLight);b.ring(.32f,.065f,.017f,stoneLight);
    } else if(shape=="stone_plinth") {
        b.board({.98f,.13f,.98f},{0,0,0},stone,.05f);
        b.board({.86f,.09f,.86f},{0,.13f,0},stoneLight,.04f);
        b.board({.65f,.61f,.65f},{0,.22f,0},stone,.07f);
        b.board({.82f,.08f,.82f},{0,.83f,0},stoneLight,.04f);
        b.board({.98f,.09f,.98f},{0,.91f,0},stone,.04f);
        for(float x:{-.23f,.23f})for(float z:{-.328f,.328f})b.box({.024f,.48f,.009f},{x,.28f,z},shade(stone,.79f));
        for(float x:{-.328f,.328f})for(float z:{-.23f,.23f})b.box({.009f,.48f,.024f},{x,.28f,z},shade(stone,.79f));
    } else if(shape=="carved_waypost") {
        b.board({.14f,.98f,.40f},{0,0,0},oak,.028f);
        b.board({.31f,.10f,.85f},{0,0,0},stone,.04f);
        b.board({.97f,.12f,.20f},{0,.73f,0},oakLight,.045f);
        b.board({.78f,.12f,.20f},{-.09f,.53f,0},oak,.035f);
        b.triangle({.32f,.73f,.105f},{.48f,.79f,.105f},{.32f,.85f,.105f},linen);
        b.triangle({-.39f,.59f,.105f},{-.23f,.53f,.105f},{-.23f,.65f,.105f},cord);
        b.diamond(0,.94f,.215f,.075f,.04f,brass);
        for(float y:{.22f,.31f,.40f})b.box({.105f,.014f,.012f},{0,y,.21f},endgrain);
    } else if(shape=="market_canopy") {
        for(float x:{-.43f,.43f})for(float z:{-.42f,.42f}) {
            b.board({.033f,.77f,.039f},{x,0,z},oak);
            b.board({.065f,.025f,.075f},{x,0,z},darkWood);
            b.binding({x,.67f,z},{.042f,.034f,.050f});
        }
        for(float z:{-.43f,.43f})b.board({.94f,.025f,.038f},{0,.75f,z},oakLight);
        for(float x:{-.43f,.43f}) {
            b.beam({x,.74f,-.44f},{x,.985f,0},.012f,oak,4);
            b.beam({x,.985f,0},{x,.74f,.44f},.012f,oak,4);
        }
        b.beam({-.48f,.978f,0},{.48f,.978f,0},.014f,oak,4);
        for(int n=0;n<10;++n) {
            const float x0=-.49f+n*.098f,x1=x0+.098f;
            const Colour c=n%2?linen:teal;
            b.cloth({x0,.765f,-.49f},{x0,.999f,0},{x1,.999f,0},{x1,.765f,-.49f},c);
            b.cloth({x0,.999f,0},{x0,.765f,.49f},{x1,.765f,.49f},{x1,.999f,0},c);
            for(float z:{-.49f,.49f}) {
                b.cloth({x0,.765f,z},{x0,.706f,z},{x1,.706f,z},{x1,.765f,z},c);
                b.cloth({x0,.706f,z},{(x0+x1)*.5f,.676f,z},{x1,.706f,z},{x1,.706f,z},c);
            }
        }
    } else if(shape=="guild_standard") {
        b.board({.44f,.035f,.94f},{0,0,0},stone,.04f);
        b.board({.31f,.024f,.65f},{0,.035f,0},stoneLight,.03f);
        b.beam({0,.055f,0},{0,.985f,0},.021f,oak,8);
        b.beam({-.47f,.91f,0},{.47f,.91f,0},.016f,brass,8);
        b.diamond(0,.974f,.01f,.050f,.026f,brass);
        // Short fixed folds give cloth volume while remaining a static mesh.
        for(int n=0;n<8;++n) {
            const float x0=-.40f+n*.10f,x1=x0+.10f;
            const float z0=.055f+.018f*std::cos(n*1.5707963f),z1=.055f+.018f*std::cos((n+1)*1.5707963f);
            const float y0=.32f+.11f*std::abs(x0)/.4f,y1=.32f+.11f*std::abs(x1)/.4f;
            b.cloth({x0,.89f,z0},{x0,y0,z0},{x1,y1,z1},{x1,.89f,z1},n==0||n==7?cord:teal);
            b.cloth({x0,y0,z0+.001f},{x0,y0+.013f,z0+.001f},{x1,y1+.013f,z1+.001f},{x1,y1,z1+.001f},cord);
        }
        for(float z:{.081f,.03f}) {
            b.diamond(0,.65f,z,.18f,.10f,cord);
            b.diamond(0,.65f,z,.105f,.06f,rust);
            b.diamond(0,.65f,z,.040f,.023f,linen);
        }
        for(float x:{-.34f,-.12f,.12f,.34f})b.binding({x,.88f,.04f},{.027f,.041f,.06f});
    } else return false;
    mesh.optimizeCache=true;
    return true;
}
} // namespace yonder::furnishings
