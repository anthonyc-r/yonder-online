#pragma once
#include "FurnishingMeshes.h"

namespace yonder::trailcraft {
using furnishings::Builder;
using furnishings::Colour;
using furnishings::shade;
using namespace furnishings;
inline const Colour leafGreen{.31f,.40f,.19f,1}, herbGreen{.26f,.39f,.17f,1};
inline const Colour crust{.64f,.38f,.16f,1}, crumb{.86f,.70f,.41f,1};
inline const Colour berry{.24f,.12f,.24f,1}, date{.42f,.22f,.11f,1};
inline const Colour hide{.43f,.26f,.14f,1}, steel{.58f,.61f,.60f,1};

// Low-sided, irregular facets give food and small carvings an organic surface.
// All variation is baked at load time; every item remains one cached mesh.
inline void organic(Builder& b,glm::vec3 centre,glm::vec3 radius,Colour colour,int seed=0,int sides=8,int rings=4) {
    auto point=[&](int row,int n) {
        const float latitude=row*3.14159265f/rings,longitude=n*6.28318531f/sides;
        const float variation=(row==0||row==rings)?1.f:.95f+.05f*float((n*7+row*3+seed*11)%9)/8;
        return centre+radius*glm::vec3(std::sin(latitude)*std::cos(longitude),
            std::cos(latitude),std::sin(latitude)*std::sin(longitude))*variation;
    };
    for(int row=0;row<rings;++row)for(int n=0;n<sides;++n) {
        const Colour c=shade(colour,.92f+.035f*((n+row+seed)%5));
        b.face(point(row,n),point(row,(n+1)%sides),point(row+1,(n+1)%sides),point(row+1,n),c);
    }
}
inline void leafBed(Builder& b) {
    const glm::vec3 centre{0,.06f,0},bottom{0,0,0};
    for(int n=0;n<12;++n) {
        const float a=n*6.28318531f/12,c=(n+1)*6.28318531f/12;
        const glm::vec3 p{.49f*std::cos(a),.07f+.04f*(n%3),.47f*std::sin(a)};
        const glm::vec3 q{.49f*std::cos(c),.07f+.04f*((n+1)%3),.47f*std::sin(c)};
        b.triangle(centre,q,p,shade(leafGreen,1.f+.08f*(n%3)));
        b.triangle(bottom,p,q,shade(leafGreen,.72f));
    }
    b.beam({-.45f,.075f,0},{.45f,.075f,0},.010f,shade(straw,.7f),4);
}
inline void herb(Builder& b,glm::vec3 p,float radius=.065f) {
    b.cloth(p+glm::vec3(-radius,0,0),p+glm::vec3(0,.05f,radius*.5f),
        p+glm::vec3(radius,0,0),p+glm::vec3(0,.02f,-radius*.5f),herbGreen);
}
inline void softBag(Builder& b,Colour colour,float height=.73f) {
    b.vessel({{0,0},{.30f,0},{.41f,.055f},{.46f,.24f},{.45f,height*.74f},
        {.36f,height},{.22f,height+.025f},{0,height+.025f}},colour,12);
}
inline void strapLoop(Builder& b,float z,Colour colour) {
    const glm::vec3 path[]={{-.32f,.53f,z},{-.38f,.78f,z},{-.26f,.97f,z},
        {.24f,.97f,z},{.38f,.80f,z},{.32f,.53f,z}};
    for(int n=1;n<6;++n)b.beam(path[n-1],path[n],.022f,colour,4,{1,.6f,1});
}
inline void spearBlade(Builder& b,float bottom,float top) {
    const float shoulder=bottom+(top-bottom)*.40f;
    const glm::vec3 base{0,bottom,0},tip{0,top,0},left{-.48f,shoulder,0},right{.48f,shoulder,0};
    for(float sign:{-1.f,1.f}) {
        const glm::vec3 ridge{0,shoulder,sign*.38f};
        b.triangle(base,ridge,left,shade(steel,.86f));b.triangle(base,right,ridge,steel);
        b.triangle(left,ridge,tip,steel);b.triangle(ridge,right,tip,shade(steel,1.18f));
        // Both sides use outward normals even when authored from the same outline.
        if(sign<0) {
            auto& m=b.mesh;
            for(size_t n=m.vertices.size()-12;n<m.vertices.size();++n)m.vertices[n].normal=-m.vertices[n].normal;
            for(size_t n=m.indices.size()-12;n<m.indices.size();n+=3)std::swap(m.indices[n+1],m.indices[n+2]);
        }
    }
}

inline bool build(graphics::Mesh& mesh,std::string_view shape,glm::vec3 size) {
    Builder b{mesh,size};
    if(shape=="berry_nut_ration" || shape=="date_nut_ration") {
        const bool dates=shape=="date_nut_ration";
        leafBed(b);
        for(int n=0;n<7;++n) {
            const float a=n*2.399963f,r=.18f+.02f*(n%3);
            const glm::vec3 p{std::cos(a)*r,.30f+(n%3)*.15f,std::sin(a)*r};
            organic(b,p,dates?glm::vec3(.115f,.23f,.08f):glm::vec3(.11f,.21f,.13f),dates?date:berry,n);
            if(dates)b.beam(p+glm::vec3(-.007f,.10f,.071f),p+glm::vec3(.012f,-.11f,.071f),.008f,darkWood,4);
            else organic(b,p+glm::vec3(-.025f,.17f,.025f),{.018f,.022f,.021f},shade(berry,1.4f),n,5,2);
        }
        for(int n=0;n<6;++n) {
            const float a=n*1.04719755f;
            organic(b,{std::cos(a)*.31f,.20f+(n%2)*.09f,std::sin(a)*.29f},
                {.052f,.12f,.073f},n%2?crumb:crust,n+7,6,3);
        }
    } else if(shape=="mushroom_salad") {
        leafBed(b);
        for(int n=0;n<6;++n) {
            const float a=n*2.399963f;
            const glm::vec3 p{std::cos(a)*.23f,.24f+(n%2)*.19f,std::sin(a)*.22f};
            organic(b,p,{.105f,.13f,.10f},crumb,n,8,3);
            organic(b,p+glm::vec3(0,.17f,0),{.16f,.17f,.13f},n%2?crust:shade(linen,.75f),n+3,8,3);
            for(int g=0;g<3;++g)b.beam(p+glm::vec3(-.085f+g*.075f,.15f,.10f),
                p+glm::vec3(-.07f+g*.067f,.25f,.105f),.007f,shade(crust,.74f),4);
        }
        for(int n=0;n<5;++n)herb(b,{(n-2)*.13f,.72f,.11f*std::sin(n*2.f)});
    } else if(shape=="vegetable_salad") {
        leafBed(b);
        const Colour carrot{.76f,.36f,.12f,1},onion{.85f,.80f,.59f,1};
        for(int n=0;n<10;++n) {
            const float a=n*2.399963f,r=.10f+.075f*(n%3);
            const glm::vec3 p{std::cos(a)*r,.22f+(n%3)*.16f,std::sin(a)*r};
            organic(b,p,n%2?glm::vec3(.13f,.14f,.095f):glm::vec3(.09f,.12f,.13f),n%2?onion:carrot,n,7,3);
            if(n%2==0)organic(b,p+glm::vec3(0,.095f,0),{.040f,.025f,.045f},crumb,n,6,2);
        }
        for(int n=0;n<6;++n)herb(b,{std::cos(n*2.f)*.27f,.77f,std::sin(n*2.f)*.21f},.065f);
    } else if(shape=="herbed_fish") {
        leafBed(b);
        const Colour fishSkin{.37f,.33f,.23f,1},fishFlesh{.84f,.73f,.51f,1};
        organic(b,{-.015f,.40f,0},{.36f,.31f,.25f},fishSkin,2,12,4);
        organic(b,{.02f,.61f,.015f},{.31f,.16f,.21f},fishFlesh,5,12,3);
        b.cloth({-.29f,.38f,-.05f},{-.46f,.27f,-.20f},{-.43f,.41f,0},{-.46f,.27f,.20f},fishSkin);
        b.triangle({-.29f,.38f,-.05f},{-.43f,.41f,0},{-.29f,.38f,.05f},fishSkin);
        for(int n=0;n<6;++n) {
            const float x=(n-2.5f)*.075f;
            b.beam({x-.025f,.73f,-.125f},{x+.016f,.765f,.13f},.009f,crust,4);
        }
        for(int n=0;n<5;++n)herb(b,{(n-2)*.10f,.81f,.07f*std::sin(n*3.f)},.047f);
    } else if(shape=="travel_ration") {
        leafBed(b);
        organic(b,{-.14f,.41f,-.08f},{.28f,.32f,.27f},crust,3,10,4);
        organic(b,{-.13f,.63f,-.08f},{.24f,.13f,.22f},crumb,4,10,3);
        for(int n=0;n<4;++n) {
            const glm::vec3 p{.19f,.22f+n*.12f,-.15f+n*.095f};
            organic(b,p,{.18f,.062f,.19f},n%2?shade(rust,.8f):rust,n+5,8,3);
            b.beam(p+glm::vec3(-.11f,.047f,-.07f),p+glm::vec3(.10f,.047f,.06f),.009f,shade(crumb,.86f),4);
        }
        for(int n=0;n<4;++n)organic(b,{-.24f+n*.13f,.19f,.30f},{.042f,.08f,.071f},crumb,n+4,6,3);
    } else if(shape=="woven_satchel") {
        softBag(b,reed,.65f);
        strapLoop(b,0,cord);
        for(int row=0;row<9;++row) {
            const float y=.14f+row*.049f;
            const float radius=y>.45f?.435f:.454f;
            b.ring(radius,y,.014f,row%2?straw:shade(reed,.80f),12);
        }
        for(int n=0;n<12;++n) {
            const float a=n*6.28318531f/12;
            b.beam({.41f*std::cos(a),.09f,.41f*std::sin(a)},
                {.405f*std::cos(a),.61f,.405f*std::sin(a)},.012f,reed,4);
        }
        b.board({.54f,.028f,.58f},{0,.665f,.03f},straw,.06f);
        b.box({.07f,.18f,.027f},{0,.49f,.446f},darkWood);
        organic(b,{0,.53f,.468f},{.09f,.025f,.022f},oak,2,8,3);
    } else if(shape=="leather_satchel") {
        softBag(b,hide,.72f);
        strapLoop(b,-.09f,darkWood);
        // One outward-facing flap follows the faceted leather hull. Opposing
        // coincident cloth faces self-shadow, and a flat flap cuts into this bag.
        auto flapPoint=[](float y,float angle) {
            const float radius=y>.5328f?.45f-(y-.5328f)*(.09f/.1872f):.46f-(y-.24f)*(.01f/.2928f);
            return glm::vec3((radius+.012f)*std::cos(angle),y,(radius+.012f)*std::sin(angle));
        };
        auto flapBottom=[](float angle) {return .40f+.12f*std::abs(std::cos(angle))/.8660254f;};
        for(int row=0;row<3;++row)for(int n=0;n<4;++n) {
            const float a=(n+1)*.523598776f,c=(n+2)*.523598776f;
            const float top=row==0?.70f:row==1?.62f:.5328f;
            const float ay=row==0?.62f:row==1?.5328f:flapBottom(a);
            const float cy=row==0?.62f:row==1?.5328f:flapBottom(c);
            b.face(flapPoint(top,a),flapPoint(top,c),flapPoint(cy,c),flapPoint(ay,a),shade(hide,1.14f+row*.035f));
        }
        for(int n=0;n<9;++n) {
            const float a=.523598776f+n*.261799388f;
            const auto p=flapPoint(flapBottom(a)+.016f,a);
            b.box({.023f,.012f,.010f},p+glm::vec3(0,0,.007f),cord);
        }
        b.box({.065f,.15f,.024f},{0,.37f,.473f},darkWood);
        b.board({.10f,.055f,.026f},{0,.43f,.476f},brass,.013f);
    } else if(shape=="tool_roll") {
        b.beam({-.465f,.43f,0},{.465f,.43f,0},.39f,linen,12,{1,1,1});
        b.box({.87f,.024f,.15f},{0,.20f,.33f},shade(linen,.84f));
        for(float x:{-.28f,.28f}) {
            for(int n=0;n<12;++n) {
                const float a=n*6.28318531f/12,c=(n+1)*6.28318531f/12;
                const glm::vec3 p{x-.028f,.43f+.414f*std::sin(a),.414f*std::cos(a)};
                const glm::vec3 q{x-.028f,.43f+.414f*std::sin(c),.414f*std::cos(c)};
                b.face(p,p+glm::vec3(.056f,0,0),q+glm::vec3(.056f,0,0),q,hide);
            }
            b.board({.085f,.035f,.10f},{x,.856f,0},brass,.015f);
            b.box({.037f,.12f,.02f},{x,.67f,.37f},hide);
        }
        for(int n=0;n<14;++n)b.box({.012f,.014f,.025f},{(n-6.5f)*.055f,.232f,.40f},cord);
        // Two flat strap feet keep the rolled bundle resting at its pivot.
        for(float x:{-.28f,.28f})b.box({.056f,.026f,.14f},{x,0,0},hide);
    } else if(shape=="waterskin") {
        b.vessel({{0,0},{.24f,0},{.41f,.10f},{.48f,.32f},{.43f,.56f},{.26f,.71f},
            {.12f,.80f},{.12f,.9f},{0,.9f}},hide,12);
        b.vessel({{0,.88f},{.12f,.88f},{.14f,.91f},{.12f,.98f},{0,.98f}},oakLight,8);
        b.ring(.14f,.81f,.025f,darkWood,12);
        for(int n=0;n<10;++n)b.box({.024f,.013f,.018f},{.31f,.14f+n*.045f,.326f},cord);
        const glm::vec3 tie[]={{-.13f,.82f,0},{-.38f,.70f,0},{-.49f,.42f,0},{-.45f,.12f,0},{-.29f,.02f,0}};
        for(int n=1;n<5;++n)b.beam(tie[n-1],tie[n],.009f,darkWood,4);
        // A single outward surface sits just above the hull; no coincident
        // back face or buried lower tip to produce dark shadow triangles.
        auto emblemPoint=[](float x,float y) {
            const float radius=y<.32f?.41f+(y-.10f)*(.07f/.22f):.48f-(y-.32f)*(.05f/.24f);
            return glm::vec3(x,y,radius-std::abs(x)*.267949192f+.009f);
        };
        const auto centre=emblemPoint(0,.39f);
        const glm::vec3 rim[]={emblemPoint(-.12f,.39f),emblemPoint(0,.305f),
            emblemPoint(.12f,.39f),emblemPoint(0,.475f)};
        for(int n=0;n<4;++n)b.triangle(centre,rim[n],rim[(n+1)%4],shade(hide,1.35f));
    } else if(shape=="wooden_bucket") {
        b.vessel({{0,0},{.32f,0},{.37f,.05f},{.44f,.64f},{.46f,.69f},
            {.45f,.73f},{.39f,.73f},{.36f,.15f},{0,.10f}},oakLight,12);
        b.ring(.387f,.16f,.019f,iron,12);b.ring(.44f,.60f,.021f,iron,12);
        for(int n=0;n<12;++n) {
            const float a=n*6.28318531f/12;
            b.beam({.366f*std::cos(a),.075f,.366f*std::sin(a)},
                {.435f*std::cos(a),.67f,.435f*std::sin(a)},.006f,darkWood,4);
        }
        const glm::vec3 path[]={{-.43f,.58f,0},{-.47f,.77f,0},{-.31f,.965f,0},
            {.31f,.965f,0},{.47f,.77f,0},{.43f,.58f,0}};
        for(int n=1;n<6;++n)b.beam(path[n-1],path[n],.017f,iron,6);
        b.beam({-.19f,.965f,0},{.19f,.965f,0},.028f,oak,8,{1,.65f,1});
    } else if(shape=="quarterstaff") {
        b.vessel({{0,0},{.38f,0},{.46f,.025f},{.38f,.22f},{.40f,.55f},
            {.36f,.78f},{.44f,.97f},{.35f,1},{0,1}},oak,10);
        for(int n=0;n<12;++n)b.ring(.445f,.40f+n*.012f,.0045f,n%2?cord:reed,10);
        for(float y:{.045f,.93f})b.ring(.45f,y,.010f,darkWood,10);
    } else if(shape=="metal_spearhead") {
        b.vessel({{0,0},{.23f,0},{.25f,.06f},{.16f,.31f},{0,.34f}},steel,10);
        spearBlade(b,.24f,1);
        mesh.material.metallic=.7f;mesh.material.roughness=.38f;
    } else if(shape=="metal_spear") {
        b.beam({0,0,0},{0,.91f,0},.255f,oak,8,{.60f,1,1});
        b.vessel({{0,.85f},{.20f,.85f},{.22f,.875f},{.15f,.91f},{0,.925f}},steel,10);
        spearBlade(b,.88f,1);
        for(int n=0;n<9;++n)b.ring(.23f,.815f+n*.003f,.0012f,n%2?cord:hide,8);
        for(int n=0;n<9;++n)b.ring(.19f,.40f+n*.004f,.0016f,hide,8);
        mesh.material.roughness=.55f;
    } else if(shape=="metal_buckler") {
        b.vessel({{0,.12f},{.24f,.12f},{.44f,.04f},{.49f,.11f},{.49f,.30f},
            {.44f,.37f},{.25f,.37f},{.15f,.61f},{.09f,.88f},{0,.93f}},steel,20);
        b.ring(.49f,.22f,.019f,iron,20);
        b.ring(.23f,.36f,.014f,iron,20);
        for(int n=0;n<8;++n) {
            const float a=n*6.28318531f/8;
            organic(b,{std::cos(a)*.31f,.388f,std::sin(a)*.31f},{.023f,.053f,.023f},shade(steel,1.15f),n,6,2);
        }
        b.beam({-.17f,.04f,0},{.17f,.04f,0},.035f,hide,6);
        for(float x:{-.17f,.17f})b.box({.065f,.13f,.09f},{x,0,0},iron);
        mesh.material.metallic=.75f;mesh.material.roughness=.36f;
    } else if(shape=="carved_hare") {
        b.vessel({{0,0},{.43f,0},{.46f,.035f},{.41f,.065f},{0,.065f}},darkWood,12);
        organic(b,{-.07f,.32f,0},{.30f,.27f,.32f},oakLight,3,10,4);
        organic(b,{-.28f,.26f,.02f},{.13f,.13f,.14f},endgrain,2,8,3);
        for(float z:{-.18f,.18f}) {
            organic(b,{.23f,.13f,z},{.24f,.07f,.105f},oakLight,4,8,3);
            organic(b,{-.16f,.22f,z},{.20f,.17f,.17f},oak,2,8,3);
        }
        organic(b,{.21f,.59f,0},{.21f,.19f,.22f},oakLight,6,10,4);
        for(float z:{-.11f,.11f}) {
            organic(b,{.13f,.855f,z},{.074f,.144f,.070f},oakLight,4,8,3);
            organic(b,{.17f,.87f,z},{.027f,.10f,.038f},endgrain,6,6,3);
            organic(b,{.335f,.65f,z*1.60f},{.026f,.028f,.026f},darkWood,1,6,2);
        }
        organic(b,{.413f,.55f,0},{.045f,.037f,.08f},darkWood,4,6,3);
    } else if(shape=="carved_deer") {
        b.vessel({{0,0},{.46f,0},{.49f,.025f},{.45f,.048f},{0,.048f}},darkWood,12);
        for(float x:{-.23f,.20f})for(float z:{-.17f,.17f}) {
            b.beam({x,.07f,z},{x+.025f,.48f,z*.8f},.035f,oak,6);
            organic(b,{x+.025f,.07f,z},{.07f,.031f,.048f},darkWood,3,6,3);
        }
        organic(b,{-.045f,.48f,0},{.30f,.145f,.245f},oakLight,7,10,4);
        b.beam({.18f,.49f,0},{.275f,.70f,0},.084f,oakLight,8);
        organic(b,{.30f,.745f,0},{.15f,.09f,.13f},oakLight,2,8,3);
        organic(b,{.435f,.705f,0},{.055f,.043f,.073f},oak,1,6,3);
        for(float sign:{-1.f,1.f}) {
            organic(b,{.245f,.79f,sign*.145f},{.078f,.038f,.105f},oak,4,6,3);
            organic(b,{.35f,.765f,sign*.108f},{.018f,.022f,.018f},darkWood,2,6,2);
            b.beam({.25f,.81f,sign*.07f},{.20f,.97f,sign*.16f},.013f,endgrain,5);
            b.beam({.23f,.87f,sign*.11f},{.37f,.955f,sign*.18f},.009f,endgrain,5);
            b.beam({.22f,.91f,sign*.135f},{.09f,.98f,sign*.19f},.009f,endgrain,5);
        }
        b.beam({-.31f,.53f,0},{-.40f,.62f,0},.037f,oak,6);
    } else if(shape=="model_rowboat") {
        // Nested hull rings make the miniature genuinely hollow, including
        // its tapered bow/stern. Benches and a loose oar are separate joinery.
        const glm::vec3 profile[]={{0,0,0},{.31f,.04f,.10f},{.43f,.30f,.30f},{.49f,.82f,.47f},
            {.485f,.91f,.46f},{.445f,.84f,.40f},{.38f,.33f,.25f},{.25f,.20f,.07f},{0,.18f,0}};
        for(int row=1;row<9;++row)for(int n=0;n<16;++n) {
            const float a=n*6.28318531f/16,c=(n+1)*6.28318531f/16;
            auto point=[&](glm::vec3 p,float t) {return glm::vec3(p.x*std::cos(t),p.y,p.z*std::sin(t)*(1-.25f*std::abs(std::cos(t))));};
            b.face(point(profile[row-1],a),point(profile[row],a),point(profile[row],c),point(profile[row-1],c),
                row==4?endgrain:(row+n)%3?oakLight:oak);
        }
        for(float x:{-.16f,.17f})b.board({.09f,.065f,.65f},{x,.59f,0},endgrain,.012f);
        b.beam({-.40f,.70f,-.16f},{.31f,.70f,.13f},.014f,darkWood,6);
        organic(b,{.355f,.70f,.15f},{.09f,.025f,.06f},oak,4,8,3);
        for(float x:{-.26f,0.f,.26f})b.box({.018f,.016f,.31f},{x,.30f,0},darkWood);
    } else return false;
    mesh.optimizeCache=true;
    return true;
}
} // namespace yonder::trailcraft
