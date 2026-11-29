#pragma once
#include "TrailCraftMeshes.h"

namespace yonder::floral {
// The imported bouquet and this fallback share a narrow tied stem, leaving
// its first leaves above the vase rim. Vertex alpha is the pigment mask for
// this texture-free mesh: flowers inherit colour, foliage and twine do not.
inline void bouquet(graphics::Mesh& mesh,glm::vec3 size) {
    using namespace furnishings;
    Builder b{mesh,size/glm::vec3(.35f,.45f,.35f)};
    const Colour stem{.22f,.31f,.13f,0},leafGreen{.29f,.39f,.17f,0};
    const Colour petal{.94f,.91f,.84f,1},twine{.64f,.53f,.32f,0};
    const glm::vec3 heads[]={{-.065f,.295f,.025f},{.052f,.375f,-.018f},{.050f,.275f,.085f}};
    for(int n=0;n<5;++n) {
        const float angle=n*2.399963f;
        const glm::vec3 root{std::cos(angle)*.026f,0,std::sin(angle)*.026f};
        const auto head=heads[n%3];
        b.beam(root,{root.x*.28f,.105f,root.z*.28f},.004f,stem,5);
        b.beam({root.x*.28f,.105f,root.z*.28f},head,.0032f,stem,5);
    }
    for(int n=0;n<8;++n) {
        const float angle=n*2.399963f;
        const glm::vec3 direction{std::cos(angle),0,std::sin(angle)};
        const glm::vec3 cross{-direction.z,0,direction.x};
        const glm::vec3 base=direction*.020f+glm::vec3(0,.145f+.021f*(n%4),0);
        const auto tip=direction*(.125f+.009f*(n%3))+glm::vec3(0,.25f+.032f*(n%4),0);
        const auto mid=glm::mix(base,tip,.53f),ridge=mid+glm::vec3(0,.009f,0);
        const auto left=mid+cross*.027f,right=mid-cross*.027f;
        b.triangle(base,left,ridge,leafGreen);b.triangle(left,tip,ridge,shade(leafGreen,1.12f));
        b.triangle(tip,right,ridge,shade(leafGreen,.86f));b.triangle(right,base,ridge,leafGreen);
    }
    b.ring(.030f,.083f,.005f,twine,10);b.ring(.029f,.091f,.004f,twine,10);
    b.beam({.026f,.086f,.016f},{.045f,.055f,.028f},.003f,twine,4);
    b.beam({.027f,.086f,.014f},{.051f,.071f,.007f},.003f,twine,4);
    // Beam end grain uses the wood palette; keep those tiny ends untinted too.
    for(auto& vertex:mesh.vertices)vertex.color.a=0;
    for(int flower=0;flower<3;++flower) {
        const auto centre=heads[flower];
        const auto front=glm::normalize(glm::vec3(flower==0?-.20f:.15f,.52f,1));
        const auto right=glm::normalize(glm::cross(glm::vec3(0,1,0),front));
        const auto up=glm::cross(front,right);
        for(int layer=0;layer<2;++layer)for(int n=0;n<(layer?5:6);++n) {
            const float angle=n*6.28318531f/(layer?5:6)+layer*.45f+flower*.21f;
            const auto along=right*std::cos(angle)+up*std::sin(angle);
            const auto across=glm::cross(front,along);
            const float radius=(layer?.036f:.068f)*(flower==2?.90f:1.f);
            const auto origin=centre+front*(layer?.020f:0);
            const auto base=origin+along*.007f;
            const auto tip=origin+along*radius+front*.022f;
            const auto ridge=origin+along*(radius*.55f)+front*.005f;
            const auto a=origin+along*(radius*.61f)+across*(radius*.43f)+front*.012f;
            const auto c=origin+along*(radius*.61f)-across*(radius*.43f)+front*.012f;
            b.triangle(base,ridge,a,shade(petal,.95f));b.triangle(a,ridge,tip,petal);
            b.triangle(tip,ridge,c,shade(petal,1.025f));b.triangle(c,ridge,base,shade(petal,.91f));
        }
        trailcraft::organic(b,centre+front*.041f,{.015f,.016f,.012f},{.69f,.56f,.23f,0},flower,7,3);
    }
    float bottom=0;
    for(const auto& vertex:mesh.vertices)bottom=std::min(bottom,vertex.position.y);
    for(auto& vertex:mesh.vertices)vertex.position.y-=bottom;
    mesh.material.petalTint=true;
    mesh.material.roughness=.93f;
    mesh.optimizeCache=true;
}
} // namespace yonder::floral
