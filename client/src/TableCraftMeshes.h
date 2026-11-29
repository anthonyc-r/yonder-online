#pragma once
#include "TrailCraftMeshes.h"

namespace yonder::tablecraft {
using namespace furnishings;
using trailcraft::organic;
inline const Colour glaze{.43f,.57f,.51f,1}, creamGlaze{.82f,.78f,.65f,1};
inline const Colour pewter{.58f,.61f,.61f,1}, silver{.75f,.77f,.75f,1};

// A section may turn inward to form a real cavity. Elliptical radii leave
// space for handles without stretching the opening across the whole item.
inline void lathe(Builder& b,std::initializer_list<glm::vec2> section,Colour colour,
                  glm::vec3 centre={},glm::vec2 radius={1,1},int sides=12) {
    const std::vector<glm::vec2> profile(section);
    for(size_t row=1;row<profile.size();++row)for(int n=0;n<sides;++n) {
        auto point=[&](glm::vec2 p,int side) {
            const float angle=side*6.28318531f/sides;
            return centre+glm::vec3(p.x*radius.x*std::cos(angle),p.y,p.x*radius.y*std::sin(angle));
        };
        const float tone=.95f+.018f*((n*3+int(row)*2)%6);
        b.face(point(profile[row-1],n),point(profile[row],n),point(profile[row],n+1),
            point(profile[row-1],n+1),shade(colour,tone));
    }
}
inline void handle(Builder& b,Colour colour) {
    // Continuous half-oval tube, with no overlapping caps between segments.
    constexpr int segments=8,sides=6;
    auto point=[segments,sides](int n,int side) {
        const float a=-1.5707963268f+n*3.1415926536f/segments,t=side*6.28318531f/sides;
        const glm::vec3 centre{.265f+.195f*std::cos(a),.53f+.285f*std::sin(a),0};
        const auto out=glm::normalize(glm::vec3(std::cos(a)/.195f,std::sin(a)/.285f,0));
        return centre+.026f*(out*std::cos(t)+glm::vec3(0,0,std::sin(t)));
    };
    for(int n=0;n<segments;++n)for(int side=0;side<sides;++side)
        b.face(point(n,side),point(n+1,side),point(n+1,side+1),point(n,side+1),
            shade(colour,.94f+.035f*(side%4)));
}
inline void herbLeaf(Builder& b,glm::vec3 p,float angle) {
    const glm::vec3 along{std::cos(angle)*.055f,.035f,std::sin(angle)*.055f};
    const glm::vec3 across{-std::sin(angle)*.024f,0,std::cos(angle)*.024f};
    b.triangle(p-along,p+across,p+along,trailcraft::herbGreen);
    b.triangle(p-along,p+along,p-across,shade(trailcraft::herbGreen,1.18f));
}

inline bool build(graphics::Mesh& mesh,std::string_view shape,glm::vec3 size) {
    Builder b{mesh,size};
    if(shape=="wooden_spoon") {
        lathe(b,{{0,0},{.58f,0},{.88f,.23f},{1,.70f},{.95f,.96f},
            {.80f,.82f},{.63f,.34f},{0,.21f}},oakLight,{0,0,-.285f},{.49f,.205f},12);
        const glm::vec3 sections[]={{-.13f,.135f,.64f},{.04f,.10f,.63f},
            {.33f,.12f,.68f},{.465f,.115f,.70f},{.495f,0,.70f}};
        for(int row=1;row<5;++row)for(int n=0;n<8;++n) {
            auto point=[&](int station,int side) {
                const auto p=sections[station];const float t=side*6.28318531f/8;
                return glm::vec3(p.y*std::cos(t),p.z+(p.y>0?.13f:0)*std::sin(t),p.x);
            };
            b.face(point(row-1,n),point(row-1,n+1),point(row,n+1),point(row,n),
                shade(oakLight,.92f+.035f*(n%4)));
        }
        // Shallow carved grain follows the handle, slightly above its crown.
        for(float x:{-.036f,.036f})b.beam({x,.763f,.015f},{x,.82f,.40f},.008f,oak,4);
    } else if(shape=="reed_table_basket") {
        b.vessel({{0,0},{.32f,0},{.38f,.10f},{.465f,.78f},{.49f,.91f},
            {.48f,1},{.437f,.95f},{.407f,.76f},{.31f,.18f},{0,.13f}},reed,12);
        for(int row=0;row<2;++row)b.ring(.403f+row*.034f,.29f+row*.29f,.016f,
            row?straw:shade(reed,.78f),12);
        for(int n=0;n<12;++n) {
            const float a=n*6.28318531f/12;
            b.beam({.378f*std::cos(a),.12f,.378f*std::sin(a)},
                {.478f*std::cos(a),.91f,.478f*std::sin(a)},.009f,cord,4);
        }
        for(int n=-3;n<=3;++n) {
            const float p=n*.079f,l=std::sqrt(.30f*.30f-p*p);
            b.face({-l,.145f,p-.013f},{-l,.145f,p+.013f},{l,.145f,p+.013f},{l,.145f,p-.013f},straw);
            b.face({p-.011f,.155f,-l},{p-.011f,.155f,l},{p+.011f,.155f,l},{p+.011f,.155f,-l},shade(reed,.80f));
        }
    } else if(shape=="clay_salt_cellar") {
        lathe(b,{{0,0},{.28f,0},{.40f,.13f},{.485f,.40f},{.47f,.78f},
            {.44f,.98f},{.355f,1},{.315f,.84f},{.30f,.30f},{0,.22f}},clay,{}, {1,1},14);
        lathe(b,{{.482f,.54f},{.475f,.73f}},creamGlaze,{}, {1,1},14);
        // Contents are authoritative inventory data; the shared model remains
        // visibly empty rather than showing salt after the vessel is emptied.
    } else if(shape=="ceramic_mug" || shape=="metal_tankard") {
        const bool metal=shape=="metal_tankard";
        const glm::vec3 centre{-.105f,0,0};const glm::vec2 radius{.35f,.48f};
        lathe(b,{{0,0},{.82f,0},{.96f,.06f},{.99f,.18f},{1,.91f},{.96f,1},
            {.84f,1},{.80f,.19f},{0,.145f}},metal?pewter:glaze,centre,radius,16);
        handle(b,metal?pewter:glaze);
        lathe(b,{{1.009f,.84f},{1.012f,.90f},{.965f,.99f},{.836f,.99f}},
            metal?silver:creamGlaze,centre,radius,16);
        lathe(b,{{.972f,.07f},{1.008f,.15f},{1.008f,.21f}},
            metal?iron:shade(clay,.92f),centre,radius,16);
        if(metal) {
            for(float y:{.24f,.80f})organic(b,{.25f,y,.045f},{.027f,.024f,.026f},silver,2,6,2);
            mesh.material.metallic=.82f;mesh.material.roughness=.33f;
        } else {
            // A painted leaf sprig follows the front wall, not a floating decal.
            for(int n=0;n<3;++n) {
                const float y=.40f+n*.11f;
                b.face({-.19f,y,.474f},{-.11f,y+.025f,.486f},{-.11f,y+.09f,.486f},{-.19f,y+.055f,.474f},creamGlaze);
            }
            mesh.material.roughness=.42f;
        }
    } else if(shape=="folded_napkin") {
        auto top=[](float x,float z) {
            return glm::vec3(x,.40f+.08f*std::cos(x*5)+.045f*std::sin(z*6)+.06f*(x+.5f)*(z+.5f),z);
        };
        constexpr int cells=4;
        for(int x=0;x<cells;++x)for(int z=0;z<cells;++z) {
            const float a=-.48f+x*.24f,c=a+.24f,u=-.48f+z*.24f,v=u+.24f;
            b.face(top(a,u),top(a,v),top(c,v),top(c,u),shade(linen,1.f+.016f*((x+z)%3)));
        }
        const glm::vec3 outline[]={{-.48f,0,-.48f},{.48f,0,-.48f},{.48f,0,.48f},{-.48f,0,.48f}};
        for(int n=0;n<4;++n) {
            const auto a=outline[n],c=outline[(n+1)%4];
            b.face(a,top(a.x,a.z),top(c.x,c.z),c,shade(linen,.79f));
            b.triangle({0,0,0},a,c,shade(linen,.75f));
        }
        // A raised triangular fold ends in a soft ridge. Both panels have
        // outward normals; there are no coincident double-sided faces.
        const glm::vec3 a{-.465f,.53f,.43f},c{.45f,.55f,.43f},tip{.12f,.965f,-.34f},ridge{.12f,.76f,.10f};
        b.triangle(a,ridge,tip,shade(linen,1.04f));b.triangle(ridge,c,tip,shade(linen,.92f));
        b.triangle(a,c,ridge,shade(linen,1.10f));
        b.triangle(a,tip,glm::vec3(.10f,.69f,-.32f),shade(linen,.76f));
        b.triangle(c,glm::vec3(.10f,.69f,-.32f),tip,shade(linen,.72f));
        for(int n=0;n<11;++n) {
            const float x=-.40f+n*.078f;auto p=top(x,-.437f);p.y+=.025f;
            b.face(p+glm::vec3(-.012f,0,-.011f),p+glm::vec3(-.012f,0,.011f),
                p+glm::vec3(.012f,0,.011f),p+glm::vec3(.012f,0,-.011f),teal);
        }
        mesh.material.roughness=1;
    } else if(shape=="berry_bread" || shape=="mushroom_bread") {
        const bool berries=shape=="berry_bread";
        lathe(b,{{0,0},{.32f,0},{.43f,.10f},{.49f,.28f},{.46f,.45f},{.38f,.54f},{0,.54f}},
            trailcraft::crust,{}, {1,1},14);
        lathe(b,{{0,.50f},{.36f,.50f},{.42f,.535f},{.36f,.565f},{0,.57f}},
            trailcraft::crumb,{}, {1,1},14);
        if(berries) {
            const Colour fruit{.32f,.13f,.23f,1};
            lathe(b,{{0,.567f},{.27f,.567f},{.31f,.588f},{0,.60f}},shade(fruit,.80f),{}, {1,1},12);
            for(int n=0;n<8;++n) {
                const float a=n*2.399963f,r=.12f+.052f*(n%3);
                const glm::vec3 p{r*std::cos(a),.73f+.022f*(n%3),r*std::sin(a)};
                organic(b,p,{.075f,.16f,.082f},n%3?fruit:shade(fruit,1.3f),n,7,3);
                b.triangle(p+glm::vec3(-.025f,.151f,0),p+glm::vec3(0,.165f,.023f),
                    p+glm::vec3(.021f,.155f,0),shade(fruit,1.6f));
            }
            herbLeaf(b,{-.20f,.87f,-.19f},.2f);herbLeaf(b,{-.13f,.87f,-.22f},1.2f);
        } else {
            for(int n=0;n<4;++n) {
                const float a=n*2.399963f;const glm::vec3 p{.22f*std::cos(a),.63f,.22f*std::sin(a)};
                organic(b,p,{.035f,.13f,.046f},linen,n,6,3);
                organic(b,p+glm::vec3(0,.17f,0),{.12f,.18f,.115f},
                    n%2?shade(trailcraft::crust,.85f):shade(linen,.78f),n+2,8,3);
                for(int g=0;g<2;++g)b.beam(p+glm::vec3(-.035f+g*.07f,.14f,.085f),
                    p+glm::vec3(-.030f+g*.06f,.22f,.092f),.006f,trailcraft::crust,4);
            }
            for(int n=0;n<5;++n)herbLeaf(b,{-.28f+n*.13f,.73f,.075f*std::sin(n*2.f)},n*1.8f);
        }
    } else return false;
    mesh.optimizeCache=true;
    return true;
}
} // namespace yonder::tablecraft
