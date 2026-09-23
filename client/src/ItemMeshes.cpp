#include "ItemMeshes.h"
#include "Protocol.h"
#include "ExpansionVisuals.h"
#include <cmath>
#include <algorithm>
namespace yonder {
using namespace graphics;
namespace {
void append(Mesh &out, const Mesh &part, glm::vec3 position) {
    uint32_t base = uint32_t(out.vertices.size());
    for (auto v : part.vertices) {
        v.position += position;
        out.vertices.push_back(v);
    }
    for (auto i : part.indices)
        out.indices.push_back(base + i);
}
void box(Mesh &out, glm::vec3 size, glm::vec3 position, glm::vec4 color) {
    append(out, *boxMesh(size, color), position);
}
void leaf(Mesh &mesh, glm::vec3 root, glm::vec3 tip, glm::vec3 side, glm::vec4 color) {
    glm::vec3 p[]{root, glm::mix(root, tip, .45f) + side, tip, glm::mix(root, tip, .45f) - side};
    uint32_t base = uint32_t(mesh.vertices.size());
    auto normal = glm::normalize(glm::cross(p[1] - p[0], p[2] - p[0]));
    for (int i = 0; i < 4; ++i) {
        Vertex v;
        v.position = p[i];
        v.normal = normal;
        v.color = color;
        v.uv = {i & 1, i / 2};
        mesh.vertices.push_back(v);
    }
    mesh.indices.insert(mesh.indices.end(), {base, base + 1, base + 2, base, base + 2, base + 3});
}
void blob(Mesh &mesh, glm::vec3 size, glm::vec3 position, glm::vec4 color) {
    constexpr int rings = 6, sides = 12;
    uint32_t first = uint32_t(mesh.vertices.size());
    for (int y = 0; y <= rings; ++y)
        for (int x = 0; x <= sides; ++x) {
            float latitude = float(y) / rings * 3.14159265f, longitude = float(x) / sides * 6.28318531f;
            glm::vec3 n{std::sin(latitude) * std::cos(longitude), std::cos(latitude),
                        std::sin(latitude) * std::sin(longitude)};
            Vertex v;
            v.position = position + (n + glm::vec3(0, 1, 0)) * size * .5f;
            v.normal = glm::normalize(n / size);
            v.color = color;
            v.uv = {float(x) / sides, float(y) / rings};
            mesh.vertices.push_back(v);
        }
    for (int y = 0; y < rings; ++y)
        for (int x = 0; x < sides; ++x) {
            uint32_t a = first + y * (sides + 1) + x, b = a + sides + 1;
            mesh.indices.insert(mesh.indices.end(), {a, b, a + 1, a + 1, b, b + 1});
        }
}
void quad(Mesh& mesh, glm::vec3 a, glm::vec3 b, glm::vec3 c, glm::vec3 d) {
    const auto normal=glm::normalize(glm::cross(b-a,c-a));
    const uint32_t first=uint32_t(mesh.vertices.size());
    for(auto point:{a,b,c,d}) {Vertex v;v.position=point;v.normal=normal;v.color=glm::vec4(1);mesh.vertices.push_back(v);}
    mesh.indices.insert(mesh.indices.end(),{first,first+1,first+2});
    if(glm::length(glm::cross(c-a,d-a))>1e-12f)
        mesh.indices.insert(mesh.indices.end(),{first,first+2,first+3});
}
void band(Mesh& mesh,float radius,float thickness,float height,glm::vec3 centre) {
    constexpr int sides=32;
    for(int n=0;n<sides;++n) {
        float a=n*6.28318531f/sides,b=(n+1)*6.28318531f/sides;
        auto point=[&](float angle,float r,float y){return centre+glm::vec3(std::cos(angle)*r,y,std::sin(angle)*r);};
        for(auto radii:{std::pair<float,float>{radius-thickness,radius},std::pair<float,float>{radius,radius-thickness}}) {
            const float y=radii.first<radii.second?height:0;
            quad(mesh,point(a,radii.first,y),point(b,radii.first,y),point(b,radii.second,y),point(a,radii.second,y));
        }
        quad(mesh,point(a,radius,0),point(b,radius,0),point(b,radius,height),point(a,radius,height));
        quad(mesh,point(b,radius-thickness,0),point(a,radius-thickness,0),point(a,radius-thickness,height),point(b,radius-thickness,height));
    }
}
} // namespace
std::shared_ptr<Mesh> primitiveItemMesh(uint16_t type) {
    auto mesh = std::make_shared<Mesh>();
    float r, g, b;
    itemRgb(ItemType(type), r, g, b);
    glm::vec4 tint{r, g, b, 1}, wood{.36, .23, .12, 1}, stone{.38, .4, .4, 1}, green{.25, .43, .12, 1};
    auto spec = expansionVisual(type);
    glm::vec3 size{spec.x, spec.y, spec.z};
    std::string shape = spec.shape;
    if(type>=326 && type<=337) {
        const glm::vec4 white{1};mesh->material.metallic=type>=328?1:0;mesh->material.roughness=type>=328?.22f:.08f;
        if(type==326 || type==327) {
            for(int n=0;n<8;++n) {
                const float a=n*6.28318531f/8,b=(n+1)*6.28318531f/8;
                const glm::vec3 p{std::cos(a)*.007f,.004f,std::sin(a)*.007f},q{std::cos(b)*.007f,.004f,std::sin(b)*.007f};
                quad(*mesh,{0,0,0},q,p,{0,0,0});quad(*mesh,p,q,q*.55f+glm::vec3(0,.006f,0),p*.55f+glm::vec3(0,.006f,0));
                quad(*mesh,{0,.0082f,0},p*.55f+glm::vec3(0,.006f,0),q*.55f+glm::vec3(0,.006f,0),{0,.0082f,0});
            }
        } else if(type==330 || type==332 || type==333) {
            const float r=type==330?.0125f:type==332?.0375f:.12f,h=type==330?.006f:type==332?.022f:.035f;
            band(*mesh,r,r*.14f,h,{});
            if(type==333)for(int n=0;n<5;++n)box(*mesh,{.016f,.06f,.012f},{(n-2)*.045f,.035f,-.09f},white);
        } else if(type==331) {
            band(*mesh,.095f,.004f,.006f,{});
            for(auto& v:mesh->vertices)v.position={v.position.x,v.position.z*1.15f+.11f,v.position.y};
            box(*mesh,{.022f,.02f,.007f},{0,0,-.012f},white);
        } else if(type==334) {
            box(*mesh,{.018f,.59f,.018f},{0,0,0},white);blob(*mesh,{.09f,.075f,.09f},{0,.575f,0},white);
        } else if(type==335) {
            for(float x:{-.42f,.42f})box(*mesh,{.06f,2,.08f},{x,0,0},white);
            for(float y:{.12f,1.92f})box(*mesh,{.9f,.07f,.08f},{0,y,0},white);
            for(float x:{-.36f,.36f})box(*mesh,{.12f,.1f,.45f},{x,0,0},white);
        } else if(type==337) {
            for(float x:{-.28f,.28f})for(float z:{-.28f,.28f})box(*mesh,{.055f,.48f,.055f},{x,0,z},white);
            box(*mesh,{.65f,.06f,.65f},{0,.48f,0},white);
            for(float x:{-.28f,.28f})box(*mesh,{.055f,.82f,.055f},{x,.48f,.28f},white);
            box(*mesh,{.65f,.12f,.06f},{0,1.18f,.28f},white);
        } else if(type==336) {
            band(*mesh,.05f,.008f,.07f,{0,.13f,0});box(*mesh,{.015f,.13f,.015f},{0,0,0},white);band(*mesh,.045f,.04f,.008f,{});
        } else {box(*mesh,{.018f,.18f,.018f},{0,0,0},white);if(type==329)box(*mesh,{.018f,.14f,.018f},{.028f,0,0},white);}
        mesh->bounds();return mesh;
    }
    if (shape=="lock") {
        box(*mesh,{.10f,.08f,.04f},{0,.04f,0},tint);
        box(*mesh,{.012f,.065f,.012f},{-.034f,.11f,0},stone);
        box(*mesh,{.012f,.065f,.012f},{.034f,.11f,0},stone);
        box(*mesh,{.08f,.012f,.012f},{0,.14f,0},stone);
        box(*mesh,{.009f,.025f,.002f},{0,.045f,-.021f},{.06f,.06f,.06f,1});
        mesh->bounds(); return mesh;
    }
    if (shape=="key" || shape=="key_mold") {
        if(shape=="key_mold") box(*mesh,{.08f,.14f,.025f},{0,.065f,.013f},{.55f,.36f,.22f,1});
        const glm::vec4 c=shape=="key"?tint:glm::vec4(.25f,.16f,.09f,1);
        box(*mesh,{.008f,.075f,.008f},{0,.04f,-.003f},c);
        for(int sign:{-1,1}) box(*mesh,{.008f,.03f,.008f},{sign*.015f,.09f,-.003f},c);
        for(float y:{.075f,.105f}) box(*mesh,{.038f,.008f,.008f},{0,y,-.003f},c);
        for(float y:{.01f,.023f}) box(*mesh,{.026f,.007f,.008f},{.01f,y,-.003f},c);
        mesh->bounds(); return mesh;
    }
    if (shape=="lockpicks") {
        for(int n=0;n<3;++n) {
            const float x=(n-1)*.012f;
            box(*mesh,{.006f,.15f,.006f},{x,.075f,n*.003f},tint);
            box(*mesh,{.017f,.006f,.006f},{x+.006f,.15f,n*.003f},tint);
        }
        mesh->bounds(); return mesh;
    }
    if(type==320) {
        const glm::vec4 leather{.28f,.12f,.08f,1};
        box(*mesh,{.23f,.006f,.32f},{0,.003f,0},leather);
        box(*mesh,{.23f,.006f,.32f},{0,.015f,0},leather);
        box(*mesh,{.012f,.018f,.32f},{-.11f,.009f,0},leather);
        mesh->bounds();return mesh;
    }
    if(type==307 || type==314 || type==315 || type==313) {
        const glm::vec4 paper{.9f,.85f,.68f,1}, ink{.1f,.12f,.16f,1};
        const float height=type==313?.04f:.003f;
        box(*mesh,{.21f,height,.3f},{0,.004f,0},paper);
        if(type==313) {
            box(*mesh,{.23f,.006f,.32f},{0,0,0},{.28f,.12f,.08f,1});
            box(*mesh,{.23f,.006f,.32f},{0,height+.004f,0},{.28f,.12f,.08f,1});
            box(*mesh,{.012f,height,.32f},{-.11f,.004f,0},{.4f,.2f,.1f,1});
        } else {
            for(int n=0;n<(type==307?2:8);++n) box(*mesh,{.15f,.001f,.002f},{0,.008f,-.1f+n*.023f},ink);
            if(type==314) blob(*mesh,{.03f,.002f,.03f},{.06f,.009f,.1f},{.55f,.12f,.08f,1});
            if(type==315) box(*mesh,{.18f,.001f,.013f},{0,.009f,.12f},{.4f,.25f,.18f,1});
        }
    } else if(type==310 || type==311 || type==312) {
        if(type!=310) box(*mesh,{.015f,.13f,.015f},{0,0,0},type==312?glm::vec4(.06f,.08f,.12f,1):wood);
        if(type!=311) {
            const float nibBase=type==310?0.f:.13f;
            leaf(*mesh,{-.007f,nibBase,0},{0,nibBase+.03f,0},{.009f,0,0},{.8f,.68f,.3f,1});
            box(*mesh,{.018f,.008f,.018f},{0,std::max(0.f,nibBase-.006f),0},{.7f,.58f,.25f,1});
        }
    } else if(type==308 || type==309) {
        blob(*mesh,{.07f,.075f,.07f},{0,0,0},{.08f,.1f,.2f,1});
        box(*mesh,{.025f,.025f,.025f},{0,.068f,0},stone);
        box(*mesh,{.03f,.01f,.03f},{0,.093f,0},wood);
    } else if(type==306) {
        for(int sign:{-1,1}) {
            box(*mesh,{.015f,.02f,.4f},{sign*.145f,0,0},wood);
            box(*mesh,{.3f,.02f,.015f},{0,0,sign*.195f},wood);
        }
        for(int n=-6;n<=6;++n) box(*mesh,{.28f,.002f,.002f},{0,.008f,n*.028f},{.6f,.55f,.4f,1});
    } else if(type==317) {
        box(*mesh,{1.3f,.12f,.9f},{0,.65f,0},wood);
        for(int sign:{-1,1}) {
            box(*mesh,{.13f,1.5f,.13f},{sign*.5f,0,0},wood);
            box(*mesh,{.16f,.65f,.16f},{sign*.5f,0,.35f},wood);
        }
        box(*mesh,{1.3f,.15f,.2f},{0,1.4f,0},wood);
        box(*mesh,{.8f,.1f,.7f},{0,.8f,0},stone);
        box(*mesh,{.06f,.65f,.06f},{0,.9f,0},stone);
        box(*mesh,{.55f,.035f,.035f},{0,1.25f,0},stone);
    } else if(type==316) {
        for(int sign:{-1,1}) box(*mesh,{.06f,1.8f,.35f},{sign*.47f,0,0},wood);
        box(*mesh,{1,1.8f,.035f},{0,0,.16f},wood);
        for(int shelf=0;shelf<5;++shelf) {
            box(*mesh,{1,.04f,.35f},{0,shelf*.44f,0},wood);
            if(shelf<4) for(int n=0;n<4;++n) box(*mesh,{.055f,.29f,.23f},{-.32f+n*.1f,shelf*.44f+.04f,0},{.22f+n*.09f,.16f,.12f,1});
        }
    } else if(type==318 || type==319) {
        blob(*mesh,{.025f,.003f,.025f},{0,0,0},type==318?glm::vec4(.72f,.36f,.17f,1):glm::vec4(.93f,.73f,.22f,1));
    } else if(type==170) {
        box(*mesh,{8,1,8},{0,0,0},stone);
        box(*mesh,{6,10,6},{0,1,0},stone*.85f);
        box(*mesh,{8,.7f,8},{0,10.5f,0},stone);
        for(int a=-3;a<=3;a+=2) for(int sign:{-1,1}) {
            box(*mesh,{1,1,1},{float(a),11.2f,float(sign)*3.5f},stone);
            box(*mesh,{1,1,1},{float(sign)*3.5f,11.2f,float(a)},stone);
        }
        box(*mesh,{1.6f,2.5f,.15f},{0,1,-3.05f},{.12,.09,.06,1});
        for(int y=4;y<=8;y+=4) for(int sign:{-1,1}) box(*mesh,{.5f,1.2f,.1f},{float(sign)*1.5f,float(y),-3.05f},{.05,.06,.06,1});
    } else if(type==169) {
        box(*mesh,{2,.5f,2},{0,0,0},stone);
        box(*mesh,{.7f,2,.7f},{0,.5f,0},stone);
        box(*mesh,{.08f,3,.08f},{.6f,0,0},wood);
        box(*mesh,{1,.7f,.03f},{1.05f,2,0},{.15,.35,.6,1});
    } else if(type==171) {
        for(int x:{-1,1}) for(int z:{-1,1}) box(*mesh,{.12f,2.4f,.12f},{x*1.3f,0,z*.85f},wood);
        box(*mesh,{3,.12f,2},{0,2.4f,0},{.25,.4,.22,1});
        box(*mesh,{2.6f,1,.8f},{0,0,-.5f},wood);
        box(*mesh,{2.8f,.1f,1},{0,1,-.5f},{.55,.39,.22,1});
    } else if(type==172) {
        box(*mesh,{2,1.2f,2},{0,0,0},stone);
        box(*mesh,{.9f,.2f,.9f},{0,1.2f,0},{.2,.22,.24,1});
        box(*mesh,{.15f,.5f,.15f},{0,1.4f,0},wood);
    } else if(type==173) {
        blob(*mesh,{.025f,.003f,.025f},{0,0,0},{.8,.82,.85,1});
    } else if(type==174) {
        for(int sign:{-1,1}) {
            box(*mesh,{.16f,.75f,.2f},{sign*.14f,0,0},{.22,.23,.26,1});
            box(*mesh,{.14f,.6f,.16f},{sign*.3f,.85f,0},{.45,.47,.5,1});
        }
        box(*mesh,{.48f,.65f,.3f},{0,.75f,0},{.15,.3,.5,1});
        blob(*mesh,{.26f,.3f,.26f},{0,1.43f,0},{.65,.48,.35,1});
        blob(*mesh,{.3f,.17f,.3f},{0,1.66f,0},{.48,.5,.54,1});
        box(*mesh,{.035f,1.85f,.035f},{.4f,0,0},wood);
        leaf(*mesh,{.4f,1.8f,0},{.4f,2.05f,0},{.055f,0,0},stone);
    } else if(type==177) {
        for(int sign:{-1,1}) {
            box(*mesh,{.16f,.75f,.2f},{sign*.14f,0,0},{.22,.18,.13,1});
            box(*mesh,{.14f,.6f,.16f},{sign*.3f,.8f,0},{.31,.42,.27,1});
        }
        box(*mesh,{.48f,.65f,.3f},{0,.75f,0},{.31,.42,.27,1});
        blob(*mesh,{.26f,.3f,.26f},{0,1.43f,0},{.65,.48,.35,1});
        box(*mesh,{.34f,.1f,.34f},{0,1.73f,0},{.28,.2,.12,1});
        box(*mesh,{1.4f,.85f,.55f},{0,0,-.5f},wood);
        box(*mesh,{1.5f,.08f,.65f},{0,.85f,-.5f},{.6,.43,.25,1});
        box(*mesh,{.25f,.015f,.35f},{.35f,.93f,-.5f},{.83,.72,.49,1});
    } else if(type==176) {
        const glm::vec4 parchment{.83f,.72f,.49f,1};
        box(*mesh,{.25f,.01f,.35f},{0,.006f,0},parchment);
        for(int end:{-1,1}) blob(*mesh,{.27f,.025f,.03f},{0,.006f,end*.17f},parchment);
        blob(*mesh,{.045f,.008f,.045f},{.065f,.017f,.09f},{.55f,.12f,.08f,1});
    } else if(type==175) {
        blob(*mesh,{.6f,.25f,1.85f},{0,0,0},{.2,.27,.36,1});
    } else if(type>=160 && type<=168) {
        const bool eel=type==162;
        glm::vec4 fish=type==164?glm::vec4(.45,.34,.16,1):type==165?glm::vec4(.13,.35,.46,1):
            type==162?glm::vec4(.22,.28,.19,1):type==168?glm::vec4(.5,.3,.13,1):glm::vec4(.33,.45,.36,1);
        blob(*mesh,size,{0,0,0},fish);
        const float tail=size.z*.48f;
        leaf(*mesh,{0,size.y*.5f,tail},{0,size.y*.5f,tail+size.z*.2f},{0,size.y*(eel?.3f:.65f),0},fish*.8f);
        leaf(*mesh,{0,size.y*.8f,-size.z*.2f},{0,size.y*.8f,size.z*.2f},{0,size.y*.65f,0},fish*.75f);
        for(int sign:{-1,1}){
            blob(*mesh,{.012,.012,.012},{sign*size.x*.36f,size.y*.6f,-size.z*.34f},{.025,.025,.02,1});
            leaf(*mesh,{sign*size.x*.3f,size.y*.3f,0},{sign*size.x,size.y*.1f,size.z*.18f},{0,.025,0},fish*.7f);
        }
    } else if(type==158){
        box(*mesh,{.03f,2.f,.03f},{0,0,0},wood);
        box(*mesh,{.004f,1.4f,.004f},{.08f,.6f,0},{.65,.6,.45,1});
        box(*mesh,{.08f,.005f,.005f},{.04f,1.99f,0},{.65,.6,.45,1});
    } else if(type==157){
        box(*mesh,{.006f,.04f,.006f},{0,0,0},stone);
        box(*mesh,{.025f,.006f,.006f},{.01f,0,0},stone);
        box(*mesh,{.005f,.015f,.005f},{.02f,.01f,0},stone);
    } else if(type==159){
        for(int i=0;i<3;++i)blob(*mesh,{.008f,.01f,.06f},{i*.015f,0,0},{.4,.15,.12,1});
    } else if (type == 0 || type == 8 || type == 9) {
        float height = type == 8 ? 1.2f : type == 9 ? .3f : .75f;
        box(*mesh, {.045f, height, .045f}, {0, 0, 0}, wood);
    } else if (type == 11 || type == 20) {
        float height = type == 11 ? 1.2f : .55f;
        box(*mesh, {.04f, height, .04f}, {0, 0, 0}, wood);
        box(*mesh, type == 11 ? glm::vec3(.22f, .28f, .045f) : glm::vec3(.23f, .16f, .065f), {0, height * .72f, 0},
            stone);
    } else if (type == 10 || type == 19)
        box(*mesh, type == 10 ? glm::vec3(.22f, .28f, .045f) : glm::vec3(.23f, .16f, .065f), {0, 0, 0}, stone);
    else if (type == 12)
        blob(*mesh, {.045f, .04f, .045f}, {0, 0, 0}, {.1, .035, .1, 1});
    else if (type == 13 || type == 14)
        blob(*mesh, {.25f, .12f, .16f}, {0, 0, 0},
             type == 13 ? glm::vec4(.68, .43, .18, 1) : glm::vec4(.3, .13, .08, 1));
    else if (type == 15 || type == 16) {
        blob(*mesh, {.2f, .08f, .2f}, {0, 0, 0}, wood);
        box(*mesh, {.14f, .008f, .14f}, {0, .065f, 0},
            type == 16 ? glm::vec4(.1, .35, .5, 1) : glm::vec4(.35, .22, .08, 1));
    } else if (type < 23)
        blob(*mesh, {.22f, .12f, .18f}, {0, 0, 0}, tint);
    else if (type == 155) {
        box(*mesh, {.035f, 1.85f, .035f}, {0, 0, 0}, wood);
        leaf(*mesh, {0, 1.75f, 0}, {0, 2, 0}, {.05f, 0, 0}, stone);
        leaf(*mesh, {0, 1.75f, 0}, {0, 2, 0}, {0, 0, .05f}, stone);
    } else if (type == 156) {
        for (int i = 0; i < 5; ++i)
            box(*mesh, {.126f, .06f, .8f * (1 - .1f * std::abs(i - 2))}, {(i - 2) * .13f, 0, 0},
                wood * glm::vec4(1 + i * .035f, 1 + i * .035f, 1 + i * .035f, 1));
        box(*mesh, {.6f, .025f, .045f}, {0, .06f, -.22f}, stone);
        box(*mesh, {.6f, .025f, .045f}, {0, .06f, .22f}, stone);
    } else if (shape == "plant") {
        for (int stem = 0; stem < 5; ++stem) {
            float angle = stem * 2.399963f;
            glm::vec3 root{std::cos(angle) * size.x * .22f, 0, std::sin(angle) * size.z * .22f};
            float height = size.y * (.7f + .3f * (stem % 3) / 2);
            box(*mesh, {.013f, height, .013f}, root, green);
            for (int i = 0; i < 4; ++i) {
                float a = angle + i * 2.4f;
                glm::vec3 start = root + glm::vec3(0, height * (.22f + i * .16f), 0),
                          end =
                              start + glm::vec3(std::cos(a) * size.x * .4f, height * .15f, std::sin(a) * size.z * .4f),
                          side{std::sin(a) * .06f, 0, -std::cos(a) * .06f};
                leaf(*mesh, start, end, side, green);
            }
            if (type == 97 || type == 100)
                blob(*mesh, {.05f, height * .25f, .05f}, root + glm::vec3(0, height * .82f, 0), {.72, .58, .25, 1});
            if (type == 117 || type == 118)
                for (int petal = 0; petal < 5; ++petal) {
                    float a = petal * 1.256637f;
                    glm::vec3 top = root + glm::vec3(0, height, 0);
                    leaf(*mesh, top, top + glm::vec3(std::cos(a) * .12f, .02f, std::sin(a) * .12f),
                         {std::sin(a) * .04f, 0, -std::cos(a) * .04f}, {.7, .3, .55, 1});
                }
        }
    } else if (shape == "fire") {
        for (int i = 0; i < 9; ++i) {
            float angle = i * 6.28318531f / 9;
            blob(*mesh, {.18f, .13f, .16f}, {std::cos(angle) * .32f, 0, std::sin(angle) * .32f}, stone);
        }
        box(*mesh, {.55f, .065f, .08f}, {0, .03f, -.10f}, wood);
        box(*mesh, {.55f, .065f, .08f}, {0, .03f, .10f}, wood);
        box(*mesh, {.09f, .07f, .5f}, {-.1f, .10f, 0}, wood);
        box(*mesh, {.09f, .07f, .5f}, {.1f, .10f, 0}, wood);
    } else if (shape == "candle") {
        if (type == 134) {
            blob(*mesh, size * glm::vec3(1, .18f, 1), {0, 0, 0}, stone);
            box(*mesh, size * glm::vec3(.18f, .8f, .18f), {0, size.y * .1f, 0}, stone);
            blob(*mesh, size * glm::vec3(.7f, .12f, .7f), {0, size.y * .85f, 0}, stone);
        } else {
            box(*mesh, size, {0, 0, 0}, {.82f, .75f, .52f, 1});
            box(*mesh, {.009f, .025f, .009f}, {0, size.y, 0}, {.07f, .045f, .02f, 1});
        }
    } else if (shape == "oven") {
        // Open firebox framed by masonry, with a solid roof and rear wall.
        for (float side : {-1.f, 1.f})
            box(*mesh, size * glm::vec3(.23f, 1, 1), {side * size.x * .385f, 0, 0}, tint);
        box(*mesh, size * glm::vec3(.54f, .25f, 1), {0, size.y * .75f, 0}, tint);
        box(*mesh, size * glm::vec3(.54f, .75f, .15f), {0, 0, -size.z * .425f}, tint);
        box(*mesh, size * glm::vec3(.54f, .07f, .85f), {0, 0, size.z * .075f}, stone);
    } else if (shape == "table" || shape == "chair") {
        float seat = size.y * (shape == "chair" ? .45f : .85f);
        for (float x : {-1.f, 1.f})
            for (float z : {-1.f, 1.f})
                box(*mesh, {size.x * .12f, seat, size.z * .12f}, {x * size.x * .4f, 0, z * size.z * .4f}, wood);
        box(*mesh, {size.x, size.y * .15f, size.z}, {0, seat, 0}, wood);
        if (shape == "chair")
            box(*mesh, {size.x, size.y * .55f, size.z * .12f}, {0, seat, -size.z * .44f}, wood);
    } else if (shape == "shelf") {
        for (float side : {-1.f, 1.f})
            box(*mesh, size * glm::vec3(.1f, 1, 1), {side * size.x * .45f, 0, 0}, wood);
        for (int shelf = 0; shelf < 4; ++shelf)
            box(*mesh, size * glm::vec3(.8f, .05f, 1), {0, shelf * size.y * .31f, 0}, wood);
        box(*mesh, size * glm::vec3(.8f, 1, .07f), {0, 0, -size.z * .465f}, wood);
    } else if (shape == "anvil") {
        box(*mesh, size * glm::vec3(.85f, .2f, 1), {0, 0, 0}, stone);
        box(*mesh, size * glm::vec3(.45f, .55f, .6f), {0, size.y * .2f, 0}, stone);
        box(*mesh, size * glm::vec3(1, .25f, .8f), {0, size.y * .75f, 0}, stone);
    } else if (shape == "nail") {
        box(*mesh, size * glm::vec3(.25f, 1, .25f), {0, 0, 0}, stone);
        box(*mesh, size * glm::vec3(1, .1f, 1), {0, size.y * .9f, 0}, stone);
    } else if (shape == "tool" || shape == "head") {
        if (shape == "tool")
            box(*mesh, {size.x * .12f, size.y * .7f, size.z * .25f}, {0, 0, 0}, wood);
        box(*mesh, {size.x, size.y * .3f, size.z}, {0, shape == "tool" ? size.y * .65f : 0, 0}, tint);
    } else if (shape == "lump" || shape == "seed" || shape == "rope")
        blob(*mesh, size, {0, 0, 0}, tint);
    else
        box(*mesh, size, {0, 0, 0}, tint);
    mesh->bounds();
    return mesh;
}
} // namespace yonder
