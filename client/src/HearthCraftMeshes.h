#pragma once
#include "TrailCraftMeshes.h"

namespace yonder::hearthcraft {
using furnishings::Builder;
using furnishings::Colour;
using furnishings::shade;
using namespace furnishings;
using trailcraft::organic;
using trailcraft::hide;

inline bool build(graphics::Mesh& mesh,std::string_view shape,glm::vec3 size) {
    Builder b{mesh,size};
    if(shape=="rushlight") {
        b.vessel({{0,0},{.40f,0},{.47f,.045f},{.38f,.10f},{.20f,.14f},{0,.14f}},darkWood,10);
        b.vessel({{0,.09f},{.19f,.09f},{.21f,.31f},{.17f,.55f},{.18f,.82f},
            {.14f,.94f},{0,.94f}},cord,8);
        b.vessel({{0,.92f},{.065f,.92f},{.057f,1},{0,1}},darkWood,6);
        for(float y:{.18f,.43f,.70f})b.ring(.215f,y,.020f,reed,8);
        mesh.material.roughness=.96f;
    } else if(shape=="clay_lamp") {
        b.vessel({{0,0},{.25f,0},{.38f,.12f},{.44f,.35f},{.45f,.54f},{.42f,.61f},
            {.34f,.59f},{.31f,.23f},{0,.18f}},clay,16);
        b.ring(.435f,.52f,.020f,shade(clay,1.17f));
        b.face({.30f,.32f,-.15f},{.49f,.54f,-.08f},{.49f,.54f,.08f},{.30f,.32f,.15f},shade(clay,.87f));
        b.face({.30f,.32f,-.15f},{.30f,.60f,-.15f},{.49f,.70f,-.08f},{.49f,.54f,-.08f},clay);
        b.face({.49f,.54f,.08f},{.49f,.70f,.08f},{.30f,.60f,.15f},{.30f,.32f,.15f},clay);
        b.face({.49f,.54f,-.08f},{.49f,.70f,-.08f},{.49f,.70f,.08f},{.49f,.54f,.08f},shade(clay,1.06f));
        b.beam({.37f,.53f,0},{.43f,.96f,0},.025f,cord,6);
        b.beam({.43f,.93f,0},{.43f,1,0},.022f,darkWood,6);
        for(int n=0;n<7;++n) {
            const float a=n*3.14159265f/7,c=(n+1)*3.14159265f/7;
            b.beam({-.33f-.13f*std::sin(a),.45f+.28f*std::cos(a),0},
                {-.33f-.13f*std::sin(c),.45f+.28f*std::cos(c),0},.026f,clay,6);
        }
    } else if(shape=="seed_pouch") {
        b.vessel({{0,0},{.28f,0},{.43f,.10f},{.49f,.38f},{.40f,.67f},
            {.18f,.82f},{.25f,.91f},{.18f,.95f},{0,.88f}},linen,10);
        b.ring(.202f,.78f,.025f,hide,10);
        b.beam({-.10f,.81f,.10f},{-.34f,.61f,.25f},.018f,hide,4);
        b.beam({.10f,.81f,.10f},{.29f,.54f,.29f},.018f,hide,4);
        for(int n=0;n<6;++n)b.box({.025f,.016f,.014f},{.23f,.20f+n*.073f,.394f},cord);
        for(int n=0;n<3;++n)organic(b,{(n-1)*.09f,.36f+std::abs(n-1)*.07f,.475f},
            {.036f,.055f,.015f},reed,n,6,3);
    } else if(shape=="reed_creel") {
        b.vessel({{0,0},{.32f,0},{.43f,.08f},{.47f,.47f},{.42f,.69f},{.35f,.74f},{0,.74f}},reed,12);
        for(int n=0;n<5;++n)b.ring(.445f+n*.004f,.12f+n*.10f,.017f,n%2?straw:shade(reed,.79f),12);
        for(int n=0;n<12;++n) {
            const float a=n*6.28318531f/12;
            b.beam({.40f*std::cos(a),.08f,.40f*std::sin(a)},
                {.41f*std::cos(a),.69f,.41f*std::sin(a)},.012f,cord,4);
        }
        b.vessel({{0,.72f},{.39f,.72f},{.44f,.76f},{.40f,.81f},{0,.81f}},straw,12);
        for(int n=-4;n<=4;++n) {
            const float x=n*.085f,length=std::sqrt(.38f*.38f-x*x)*2;
            b.box({.035f,.018f,length},{x,.816f,0},n%2?reed:cord);
        }
        const glm::vec3 strap[]={{-.33f,.56f,-.13f},{-.38f,.82f,-.13f},{-.20f,.975f,-.13f},
            {.20f,.975f,-.13f},{.38f,.82f,-.13f},{.33f,.56f,-.13f}};
        for(int n=1;n<6;++n)b.beam(strap[n-1],strap[n],.019f,hide,4);
        b.box({.06f,.14f,.016f},{0,.62f,.444f},hide);
        organic(b,{0,.65f,.458f},{.07f,.026f,.022f},oak,2,6,3);
    } else if(shape=="wooden_plate") {
        b.vessel({{0,0},{.30f,0},{.41f,.12f},{.49f,.75f},{.48f,1},
            {.43f,.91f},{.36f,.34f},{0,.28f}},oakLight,20);
        b.ring(.47f,.77f,.014f,oak,20);b.ring(.383f,.40f,.012f,oak,20);
        b.ring(.33f,.295f,.009f,shade(oakLight,.88f),20);
    } else if(shape=="heather_bundle") {
        const Colour foliage{.35f,.40f,.19f,1},flowers{.53f,.32f,.43f,1},pale{.65f,.43f,.53f,1};
        b.vessel({{0,0},{.08f,0},{.08f,.045f},{0,.045f}},oak,8);
        for(int n=0;n<8;++n) {
            const float a=n*2.399963f;
            const glm::vec3 tip{std::cos(a)*.38f,.84f+.03f*(n%4),std::sin(a)*.37f};
            const glm::vec3 root{std::cos(a)*.045f,.03f,std::sin(a)*.045f};
            b.beam(root,tip,.012f,oak,5);
            for(int row=0;row<4;++row) {
                const auto p=glm::mix(root,tip,.64f+row*.11f);
                organic(b,p,{.065f,.039f,.061f},(row+n)%2?flowers:pale,row+n,6,3);
            }
            const auto p=glm::mix(root,tip,.48f);
            b.face(p,p+glm::vec3(-.08f,.04f,.015f),p+glm::vec3(0,.13f,0),p+glm::vec3(.08f,.04f,.015f),foliage);
        }
        b.ring(.14f,.24f,.025f,cord,10);b.ring(.145f,.28f,.025f,cord,10);
    } else if(shape=="tackle_box") {
        b.board({.94f,.10f,.91f},{0,0,0},darkWood,.04f);
        b.board({.91f,.57f,.87f},{0,.10f,0},oak,.035f);
        b.board({.98f,.105f,.94f},{0,.67f,0},oakLight,.045f);
        for(float x:{-.31f,.31f})b.box({.055f,.66f,.014f},{x,.09f,.442f},darkWood);
        for(int n=-2;n<=2;++n)b.box({.006f,.006f,.79f},{n*.15f,.777f,0},oak);
        for(float x:{-.18f,.18f})b.box({.045f,.17f,.065f},{x,.78f,0},iron);
        b.board({.41f,.045f,.07f},{0,.945f,0},hide,.01f);
        b.board({.10f,.13f,.026f},{0,.58f,.455f},brass,.01f);
        for(float x:{-.30f,.30f})b.box({.075f,.12f,.024f},{x,.62f,-.459f},iron);
    } else if(shape=="terracotta_planter") {
        b.vessel({{0,0},{.30f,0},{.33f,.08f},{.43f,.77f},{.485f,.80f},
            {.49f,.96f},{.47f,1},{.395f,1},{.38f,.83f},{.26f,.16f},{0,.13f}},clay,16);
        b.ring(.49f,.87f,.016f,shade(clay,1.15f));b.ring(.318f,.045f,.016f,shade(clay,.81f));
        for(int n=0;n<16;++n) {
            const float a=n*6.28318531f/16;
            b.beam({.345f*std::cos(a),.22f,.345f*std::sin(a)},
                {.412f*std::cos(a),.70f,.412f*std::sin(a)},.007f,shade(clay,.89f),4);
        }
    } else if(shape=="pottery_amphora") {
        b.vessel({{0,0},{.22f,0},{.27f,.08f},{.41f,.30f},{.43f,.49f},
            {.34f,.70f},{.18f,.83f},{.18f,.94f},{.23f,.96f},{.22f,1},{.15f,1},
            {.13f,.84f},{.29f,.68f},{.36f,.46f},{.32f,.23f},{.18f,.12f},{0,.12f}},clay,16);
        for(float sign:{-1.f,1.f}) {
            const glm::vec3 handle[]={{sign*.19f,.85f,0},{sign*.38f,.84f,0},{sign*.47f,.72f,0},
                {sign*.47f,.57f,0},{sign*.36f,.45f,0}};
            for(int n=1;n<5;++n)b.beam(handle[n-1],handle[n],.023f,shade(clay,.89f),6);
        }
        b.ring(.224f,.958f,.013f,linen);b.ring(.421f,.40f,.013f,linen);
        b.ring(.407f,.31f,.013f,rust);
        mesh.material.roughness=.73f;
    } else if(shape=="metal_lantern") {
        b.vessel({{0,0},{.38f,0},{.45f,.055f},{.43f,.13f},{.36f,.16f},{0,.16f}},iron,12);
        for(float x:{-.32f,.32f})for(float z:{-.32f,.32f})b.box({.032f,.55f,.032f},{x,.14f,z},iron);
        // Pierced metal panels have real square openings; there is no glass.
        for(float sign:{-1.f,1.f}) {
            for(int n=0;n<5;++n) {
                b.box({.64f,.025f,.016f},{0,.20f+n*.10f,sign*.33f},iron);
                b.box({.016f,.025f,.64f},{sign*.33f,.20f+n*.10f,0},iron);
            }
            for(int n=0;n<4;++n) {
                b.box({.025f,.425f,.016f},{(n-1.5f)*.18f,.20f,sign*.33f},iron);
                b.box({.016f,.425f,.025f},{sign*.33f,.20f,(n-1.5f)*.18f},iron);
            }
        }
        b.vessel({{0,.68f},{.45f,.68f},{.45f,.72f},{.21f,.84f},{.10f,.85f},{0,.85f}},iron,12);
        b.vessel({{0,.17f},{.09f,.17f},{.085f,.51f},{.06f,.53f},{0,.53f}},cord,10);
        b.beam({0,.52f,0},{0,.585f,0},.016f,darkWood,6);
        for(int n=0;n<8;++n) {
            const float a=n*3.14159265f/8,c=(n+1)*3.14159265f/8;
            b.beam({std::cos(a)*.18f,.835f+std::sin(a)*.145f,0},
                {std::cos(c)*.18f,.835f+std::sin(c)*.145f,0},.013f,iron,5);
        }
        mesh.material.roughness=.54f;
    } else if(shape=="stone_hearth") {
        b.board({.98f,.10f,.96f},{0,0,0},stone,.04f);
        for(int row=0;row<4;++row)for(float sign:{-1.f,1.f})
            b.board({.225f,.15f,.82f},{sign*.365f,.10f+row*.16f,0},shade(stone,.88f+row*.05f),.018f);
        for(int row=0;row<4;++row)b.board({.57f,.15f,.15f},{0,.10f+row*.16f,-.345f},shade(stone,.82f),.018f);
        b.board({.94f,.13f,.91f},{0,.74f,0},stoneLight,.04f);
        b.board({.99f,.075f,.98f},{0,.87f,0},stone,.04f);
        b.board({.46f,.055f,.57f},{0,.945f,-.13f},shade(stone,.86f),.024f);
        b.board({.53f,.020f,.60f},{0,.10f,.03f},shade(stone,.46f),.02f);
        for(int n=-2;n<=2;++n)b.box({.025f,.025f,.42f},{n*.095f,.145f,.10f},iron);
        for(float z:{-.055f,.25f})b.box({.44f,.028f,.025f},{0,.132f,z},iron);
    } else if(shape=="embroidered_cushion") {
        auto point=[](float x,float z,bool top) {
            const float puff=(1-x*x/(.48f*.48f))*(1-z*z/(.48f*.48f));
            return glm::vec3(x,top?.38f+.56f*puff:.30f-.30f*puff,z);
        };
        for(int x=0;x<4;++x)for(int z=0;z<4;++z) {
            const float a=-.48f+x*.24f,c=a+.24f,d=-.48f+z*.24f,e=d+.24f;
            b.face(point(a,d,true),point(a,e,true),point(c,e,true),point(c,d,true),shade(rust,1.f+.02f*((x+z)%3)));
            b.face(point(a,d,false),point(c,d,false),point(c,e,false),point(a,e,false),shade(rust,.84f));
            if(x==0)b.face(point(a,d,false),point(a,e,false),point(a,e,true),point(a,d,true),rust);
            if(x==3)b.face(point(c,e,false),point(c,d,false),point(c,d,true),point(c,e,true),rust);
            if(z==0)b.face(point(c,d,false),point(a,d,false),point(a,d,true),point(c,d,true),rust);
            if(z==3)b.face(point(a,e,false),point(c,e,false),point(c,e,true),point(a,e,true),rust);
        }
        for(int layer=0;layer<3;++layer) {
            const float radius=layer==0?.29f:layer==1?.20f:.075f;
            const glm::vec3 rim[]={point(-radius,0,true),point(0,radius,true),point(radius,0,true),point(0,-radius,true)};
            const glm::vec3 lift{0,.014f+layer*.012f,0};
            const Colour c=layer==0?cord:layer==1?teal:cord;
            for(int n=0;n<4;++n)b.triangle(point(0,0,true)+lift,rim[n]+lift,rim[(n+1)%4]+lift,c);
        }
        for(int n=0;n<14;++n)for(float sign:{-1.f,1.f}) {
            b.box({.015f,.016f,.013f},{(n-6.5f)*.064f,.40f,sign*.474f},cord);
            b.box({.013f,.016f,.015f},{sign*.474f,.40f,(n-6.5f)*.064f},cord);
        }
    } else if(shape=="framed_tapestry") {
        for(float x:{-.46f,.46f}) {
            b.board({.06f,.97f,.18f},{x,0,0},oak,.014f);
            b.board({.20f,.055f,.98f},{x*.8f,0,0},darkWood,.025f);
        }
        for(float y:{.105f,.935f})b.board({.96f,.055f,.22f},{0,y,0},oakLight,.018f);
        for(int n=0;n<8;++n) {
            const float x0=-.40f+n*.10f,x1=x0+.10f;
            const float z0=.017f*std::cos(n*1.5707963f),z1=.017f*std::cos((n+1)*1.5707963f);
            const float y0=.17f+.022f*std::abs(x0),y1=.17f+.022f*std::abs(x1);
            const Colour c=n==0||n==7?cord:teal;
            b.face({x0,.91f,z0+.013f},{x0,y0,z0+.013f},{x1,y1,z1+.013f},{x1,.91f,z1+.013f},c);
            b.face({x1,.91f,z1-.013f},{x1,y1,z1-.013f},{x0,y0,z0-.013f},{x0,.91f,z0-.013f},c);
        }
        for(float sign:{-1.f,1.f}) {
            const float z=sign*.039f;
            auto motif=[&](glm::vec3 a,glm::vec3 c,glm::vec3 d,Colour colour) {
                if(sign>0)b.triangle(a,c,d,colour);else b.triangle(d,c,a,colour);
            };
            for(int n=-1;n<=1;++n) {
                const float x=n*.19f,top=n==0?.71f:.64f;
                motif({x-.105f,.31f,z},{x+.105f,.31f,z},{x,top,z},linen);
                motif({x-.075f,.39f,z+sign*.002f},{x+.075f,.39f,z+sign*.002f},{x,top-.07f,z+sign*.002f},rust);
                b.box({.020f,.075f,.009f},{x,.255f,z},cord);
            }
            motif({-.068f,.80f,z},{0,.74f,z},{.068f,.80f,z},cord);
            motif({-.068f,.80f,z},{.068f,.80f,z},{0,.86f,z},cord);
        }
    } else if(shape=="carved_game_board") {
        b.board({.98f,.37f,.98f},{0,0,0},oak,.055f);
        b.board({.89f,.055f,.89f},{0,.37f,0},endgrain,.022f);
        for(int x=0;x<8;++x)for(int z=0;z<8;++z) {
            const float a=-.416f+x*.104f,c=a+.104f,d=-.416f+z*.104f,e=d+.104f;
            b.face({a,.434f,d},{a,.434f,e},{c,.434f,e},{c,.434f,d},(x+z)%2?darkWood:oakLight);
        }
        for(int n=0;n<6;++n) {
            const glm::vec3 p{(n%3-1)*.208f,.44f,n<3?-.26f:.26f};
            b.vessel({{0,0},{.041f,0},{.045f,.045f},{.039f,.34f},{.033f,.40f},{0,.40f}},n<3?teal:linen,8,p);
        }
        for(float z:{-.455f,.455f})b.box({.88f,.018f,.018f},{0,.397f,z},darkWood);
    } else if(shape=="clay_relief") {
        b.board({.98f,.085f,.95f},{0,0,0},shade(clay,.85f),.04f);
        b.board({.86f,.91f,.48f},{0,.085f,0},clay,.06f);
        for(float x:{-.365f,.365f})b.box({.022f,.78f,.018f},{x,.15f,.245f},shade(clay,1.13f));
        for(float y:{.15f,.91f})b.box({.75f,.024f,.018f},{0,y,.245f},shade(clay,1.13f));
        b.beam({0,.18f,.25f},{0,.63f,.25f},.022f,shade(clay,1.20f),6);
        for(float sign:{-1.f,1.f})organic(b,{sign*.13f,.37f,.25f},{.14f,.061f,.064f},shade(clay,1.10f),2,8,3);
        for(int n=0;n<6;++n) {
            const float a=n*6.28318531f/6;
            organic(b,{std::cos(a)*.16f,.68f+std::sin(a)*.13f,.25f},
                {.10f,.08f,.075f},shade(clay,1.17f),n,8,3);
        }
        organic(b,{0,.68f,.305f},{.10f,.085f,.05f},shade(clay,.86f),3,8,3);
    } else if(shape=="stone_owl") {
        b.vessel({{0,0},{.35f,0},{.42f,.035f},{.37f,.075f},{0,.075f}},shade(stone,.85f),12);
        organic(b,{0,.42f,0},{.35f,.35f,.30f},stone,4,12,4);
        organic(b,{0,.73f,0},{.42f,.23f,.32f},stoneLight,3,12,4);
        for(float sign:{-1.f,1.f}) {
            organic(b,{sign*.285f,.41f,-.015f},{.115f,.285f,.235f},shade(stone,.86f),5,8,4);
            organic(b,{sign*.172f,.763f,.288f},{.125f,.105f,.070f},shade(stone,.73f),2,10,3);
            organic(b,{sign*.172f,.769f,.348f},{.070f,.066f,.033f},stoneLight,3,8,3);
            organic(b,{sign*.172f,.775f,.376f},{.029f,.043f,.016f},shade(stone,.38f),4,8,3);
            const glm::vec3 earA{sign*.15f,.89f,.06f},earB{sign*.34f,.87f,.06f},earTip{sign*.30f,1,.04f};
            const glm::vec3 earBackA{sign*.15f,.89f,-.08f},earBackB{sign*.34f,.87f,-.08f};
            if(sign>0) {b.triangle(earA,earB,earTip,stone);b.triangle(earTip,earBackB,earBackA,stone);}
            else {b.triangle(earB,earA,earTip,stone);b.triangle(earTip,earBackA,earBackB,stone);}
            b.triangle(earA,earBackA,earTip,stone);b.triangle(earBackB,earB,earTip,stone);
            organic(b,{sign*.15f,.085f,.23f},{.12f,.043f,.095f},shade(stone,.73f),5,8,3);
        }
        b.triangle({-.075f,.69f,.335f},{0,.575f,.42f},{0,.705f,.42f},shade(stone,.77f));
        b.triangle({0,.705f,.42f},{0,.575f,.42f},{.075f,.69f,.335f},shade(stone,.93f));
    } else if(shape=="carved_die") {
        b.board({.96f,.944f,.96f},{0,.008f,0},endgrain,.055f);
        auto pip=[&](glm::vec3 centre,glm::vec3 u,glm::vec3 v) {
            for(int n=0;n<10;++n) {
                const float a=n*6.28318531f/10,c=(n+1)*6.28318531f/10;
                b.triangle(centre,centre+(u*std::cos(a)+v*std::sin(a))*.064f,
                    centre+(u*std::cos(c)+v*std::sin(c))*.064f,darkWood);
            }
        };
        auto facePips=[&](int count,glm::vec3 centre,glm::vec3 u,glm::vec3 v) {
            if(count%2)pip(centre,u,v);
            if(count>=2)for(float s:{-1.f,1.f})pip(centre+u*(s*.23f)+v*(s*.23f),u,v);
            if(count>=4)for(float s:{-1.f,1.f})pip(centre+u*(s*.23f)-v*(s*.23f),u,v);
            if(count==6)for(float s:{-1.f,1.f})pip(centre+u*(s*.23f),u,v);
        };
        facePips(1,{0,.96f,0},{1,0,0},{0,0,-1});facePips(6,{0,0,0},{1,0,0},{0,0,1});
        facePips(2,{-.486f,.48f,0},{0,0,1},{0,1,0});facePips(5,{.486f,.48f,0},{0,0,-1},{0,1,0});
        facePips(3,{0,.48f,.486f},{1,0,0},{0,1,0});facePips(4,{0,.48f,-.486f},{-1,0,0},{0,1,0});
    } else return false;
    mesh.optimizeCache=true;
    return true;
}
} // namespace yonder::hearthcraft
