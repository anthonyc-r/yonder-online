#pragma once
#include "FurnishingMeshes.h"
namespace yonder::carts {
inline void build(graphics::Mesh& mesh) {
    using namespace furnishings;
    Builder b{mesh,glm::vec3(1)};
    b.texturedWood=true;
    // Planked open bed, raised sides, iron corner straps and two pull shafts.
    for(int n=0;n<7;++n)
        b.board({.15f,.065f,1.5f},{-.48f+n*.16f,.53f,-.55f},n%2?oak:oakLight,.01f);
    for(float x:{-.55f,.55f}) {
        b.box({.10f,.11f,1.62f},{x,.43f,-.54f},darkWood);
        for(int n=0;n<3;++n)b.board({.055f,.14f,1.62f},{x,.62f+n*.17f,-.54f},n%2?oak:oakLight,.008f);
        for(float z:{-1.28f,.18f}) {
            b.box({.09f,.62f,.09f},{x,.50f,z},darkWood);
            b.box({.012f,.43f,.055f},{x+(x<0?-.05f:.05f),.65f,z},iron);
        }
    }
    for(float z:{-1.30f,.20f})for(int n=0;n<3;++n)
        b.board({1.06f,.14f,.05f},{0,.62f+n*.17f,z},n%2?oak:oakLight,.008f);
    for(float x:{-.44f,.44f}) {
        b.beam({x,.46f,-.10f},{x,.80f,1.35f},.045f,oakLight,6);
        b.beam({x,.78f,1.13f},{x,.80f,1.35f},.049f,darkWood,8);
        b.box({.07f,.48f,.08f},{x,0,.03f},darkWood);
    }
    b.beam({-.75f,.43f,-.55f},{.75f,.43f,-.55f},.065f,iron,10);
    for(float x:{-.68f,.68f}) {
        constexpr int segments=20;
        for(int n=0;n<segments;++n) {
            const float a=n*6.28318531f/segments,c=(n+1)*6.28318531f/segments;
            const glm::vec3 p{x,.43f+.40f*std::sin(a),-.55f+.40f*std::cos(a)};
            const glm::vec3 q{x,.43f+.40f*std::sin(c),-.55f+.40f*std::cos(c)};
            b.beam(p,q,.035f,iron,6,{1.5f,1,1});
        }
        for(int n=0;n<10;++n) {
            const float a=n*6.28318531f/10;
            b.beam({x,.43f,-.55f},{x,.43f+.38f*std::sin(a),-.55f+.38f*std::cos(a)},.027f,oakLight,5);
        }
        b.beam({x-.065f,.43f,-.55f},{x+.065f,.43f,-.55f},.10f,darkWood,10);
    }
    mesh.material.roughness=.88f;
}
}
