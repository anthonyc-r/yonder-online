#include "ItemMeshes.h"
#include "Protocol.h"
#include "ExpansionVisuals.h"
#include "FurnishingMeshes.h"
#include "TrailCraftMeshes.h"
#include "HearthCraftMeshes.h"
#include "TableCraftMeshes.h"
#include "CartMeshes.h"
#include "BouquetMeshes.h"
#include "BiomeWildlifeMeshes.h"
#include "UnderwaterLife.h"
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
// Construction clipping keeps position/normal/UV, so encode branch colours in
// a tiny linear palette texture that also survives partial-section rebuilding.
void constructionPalette(Mesh& mesh) {
    std::vector<glm::vec4> colours;
    std::vector<size_t> slots;
    for(auto& vertex:mesh.vertices) {
        auto found=std::find(colours.begin(),colours.end(),vertex.color);
        const size_t slot=size_t(found-colours.begin());
        if(found==colours.end())colours.push_back(vertex.color);
        slots.push_back(slot);vertex.color=glm::vec4(1);
    }
    auto palette=std::make_shared<Texture>();palette->width=int(colours.size());palette->srgb=false;
    palette->rgba.clear();
    for(const auto colour:colours)for(int channel=0;channel<4;++channel)
        palette->rgba.push_back(uint8_t(std::round(std::clamp(colour[channel],0.f,1.f)*255)));
    for(size_t n=0;n<mesh.vertices.size();++n)mesh.vertices[n].uv={(slots[n]+.5f)/palette->width,.5f};
    mesh.material.albedo=std::move(palette);
}
// Small tapered branches retain a rough silhouette without imported textures.
void twig(Mesh& mesh, glm::vec3 a, glm::vec3 b, float radius, glm::vec4 colour,
          int sides=6, float tipScale=.87f) {
    const auto direction=glm::normalize(b-a);
    const auto right=glm::normalize(glm::cross(direction,std::abs(direction.y)<.9f?glm::vec3(0,1,0):glm::vec3(1,0,0)));
    const auto up=glm::cross(direction,right);
    const uint32_t first=uint32_t(mesh.vertices.size());
    for(int end=0;end<2;++end)for(int n=0;n<sides;++n) {
        const float angle=n*6.28318531f/sides;
        const auto normal=std::cos(angle)*right+std::sin(angle)*up;
        Vertex v;v.position=(end?b:a)+normal*radius*(end?tipScale:1.f);
        v.normal=normal;v.color=colour;mesh.vertices.push_back(v);
    }
    for(int n=0;n<sides;++n) {
        const uint32_t x=first+n,y=first+(n+1)%sides;
        mesh.indices.insert(mesh.indices.end(),{x,y,x+sides,y,y+sides,x+sides});
    }
    for(int n=1;n<sides-1;++n)
        mesh.indices.insert(mesh.indices.end(),{first,first+uint32_t(n+1),first+uint32_t(n),
            first+sides,first+sides+uint32_t(n),first+sides+uint32_t(n+1)});
}
const SurfaceMaterial& ropeMaterial() {
    // One seamless tile shared by every strand. U wraps the 8cm rope; V
    // repeats every 12cm along it, independent of the terrain subdivisions.
    static const SurfaceMaterial material=[] {
        SurfaceMaterial result;result.roughness=.96f;
        constexpr int width=256,height=128;
        constexpr float tau=6.283185307f,repeat=.12f,circumference=tau*.04f;
        auto texture=[width,height](bool srgb) {
            auto map=std::make_shared<Texture>();map->width=width;map->height=height;map->srgb=srgb;
            map->rgba.resize(width*height*4);return map;
        };
        result.albedo=texture(true);result.normal=texture(false);result.orm=texture(false);
        auto phase=[tau](float u,float v) {
            return 3*u-v+.018f*std::sin(tau*(2*u+v));
        };
        auto relief=[&](float u,float v) {
            const float p=phase(u,v);
            const float fibres=18*p+.08f*std::sin(tau*(u+2*v));
            return .0028f*std::cos(tau*p)+.00016f*std::cos(tau*fibres)+
                .00006f*std::sin(tau*(31*p+u));
        };
        auto byte=[](float value) {return uint8_t(std::round(std::clamp(value,0.f,1.f)*255));};
        for(int y=0;y<height;++y)for(int x=0;x<width;++x) {
            const float u=(x+.5f)/width,v=(y+.5f)/height,p=phase(u,v);
            const float strand=std::cos(tau*p),groove=std::pow(.5f-.5f*strand,8.f);
            const float fibres=std::cos(tau*(18*p+.08f*std::sin(tau*(u+2*v))));
            const float flecks=std::sin(tau*(117*u+43*v))*std::sin(tau*(71*u-29*v));
            const float tone=.96f+.065f*strand-.24f*groove+.055f*fibres+.025f*flecks;
            const glm::vec3 colour=glm::vec3(.73f,.62f,.44f)*tone;
            const float du=(relief(u+1.f/width,v)-relief(u-1.f/width,v))*width*.5f/circumference;
            const float dv=(relief(u,v+1.f/height)-relief(u,v-1.f/height))*height*.5f/repeat;
            const auto normal=glm::normalize(glm::vec3(-du,-dv,1));
            const size_t pixel=size_t(y*width+x)*4;
            for(int channel=0;channel<3;++channel) {
                result.albedo->rgba[pixel+channel]=byte(colour[channel]);
                result.normal->rgba[pixel+channel]=byte(normal[channel]*.5f+.5f);
            }
            result.albedo->rgba[pixel+3]=result.normal->rgba[pixel+3]=255;
            result.orm->rgba[pixel]=byte(1-.18f*groove);
            result.orm->rgba[pixel+1]=byte(.94f+.04f*fibres);
            result.orm->rgba[pixel+2]=0;result.orm->rgba[pixel+3]=255;
        }
        return result;
    }();
    return material;
}
void ropeStrand(Mesh& mesh) {
    constexpr uint32_t sides=12;
    for(int end=0;end<2;++end)for(uint32_t side=0;side<=sides;++side) {
        const float u=float(side)/sides,angle=u*6.283185307f;
        Vertex v;v.normal={std::cos(angle),0,std::sin(angle)};
        v.position=glm::vec3(0,end,0)+v.normal*.04f;v.uv={u,end/.12f};
        mesh.vertices.push_back(v);
    }
    for(uint32_t side=0;side<sides;++side) {
        const uint32_t next=side+sides+1;
        mesh.indices.insert(mesh.indices.end(),{side,next,side+1,side+1,next,next+1});
    }
    for(uint32_t end=0;end<2;++end) {
        const uint32_t first=uint32_t(mesh.vertices.size());
        for(uint32_t side=0;side<sides;++side) {
            auto v=mesh.vertices[end*(sides+1)+side];v.normal={0,end?1.f:-1.f,0};
            v.uv={v.position.x*3+.5f,v.position.z*3+.5f};mesh.vertices.push_back(v);
        }
        for(uint32_t side=1;side<sides-1;++side) {
            if(end)mesh.indices.insert(mesh.indices.end(),{first,first+side+1,first+side});
            else mesh.indices.insert(mesh.indices.end(),{first,first+side,first+side+1});
        }
    }
    mesh.material=ropeMaterial();
}
const SurfaceMaterial& leanToMaterial() {
    // Keep the timber atlas layout, replacing its neutral quadrant with reeds
    // and cord. All lean-tos share these maps and remain a single draw.
    static const SurfaceMaterial material=[] {
        SurfaceMaterial result;result.roughness=1;
        constexpr int size=512;
        constexpr float tau=6.283185307f;
        auto copyWood=[size](const std::shared_ptr<Texture>& source) {
            auto map=std::make_shared<Texture>();map->width=map->height=size;map->srgb=false;
            map->rgba.resize(size*size*4);
            for(int y=0;y<size;++y)for(int x=0;x<size;++x)for(int c=0;c<4;++c)
                map->rgba[(y*size+x)*4+c]=source->rgba[((y*2)*source->width+x*2)*4+c];
            return map;
        };
        const auto& timber=woodgrain::material();
        result.albedo=copyWood(timber.albedo);result.normal=copyWood(timber.normal);result.orm=copyWood(timber.orm);
        auto reed=[tau](float x,float y) {
            const float stalk=x*92.f+.07f*std::sin(y*3.f+x*21.f);
            const float ridge=std::cos(tau*stalk);
            const float groove=std::pow(.5f-.5f*ridge,5.f);
            const float fibre=std::sin(tau*(stalk*3.f+y*.3f));
            const float node=std::pow(.5f+.5f*std::cos(tau*(y*3.7f+.37f*std::floor(stalk))),24.f);
            return glm::vec2(.90f+.07f*ridge-.32f*groove+.035f*fibre-.13f*node,
                .00065f*ridge+.00008f*fibre+.00025f*node);
        };
        auto cord=[tau](float x,float y) {
            const float strand=std::cos(tau*(x*100.f-y*140.f));
            const float groove=std::pow(.5f-.5f*strand,5.f);
            return glm::vec2(.93f-.31f*groove,.0004f*strand);
        };
        auto byte=[](float v){return uint8_t(std::round(std::clamp(v,0.f,1.f)*255));};
        for(int y=size/2;y<size;++y)for(int x=size/2;x<size;++x) {
            const bool binding=y>=size*7/8;
            const float px=(x-size/2+.5f)/(size/2)*(binding?.16f:.4f);
            const float py=binding?(y-size*7/8+.5f)/(size/8)*.03f:
                (y-size/2+.5f)/(size*3/8)*3.2f;
            auto sample=[&](float u,float v){return binding?cord(u,v):reed(u,v);};
            const auto value=sample(px,py);
            const float du=(sample(px+.0005f,py).y-sample(px-.0005f,py).y)/.001f;
            const float dv=(sample(px,py+.0005f).y-sample(px,py-.0005f).y)/.001f;
            const auto normal=glm::normalize(glm::vec3(-du,-dv,1));
            const size_t pixel=size_t(y*size+x)*4;
            for(int c=0;c<3;++c) {
                result.albedo->rgba[pixel+c]=byte(value.x);
                result.normal->rgba[pixel+c]=byte(normal[c]*.5f+.5f);
            }
            result.orm->rgba[pixel]=byte(.85f+.15f*value.x);
            result.orm->rgba[pixel+1]=byte(binding?.97f:.93f);
            result.orm->rgba[pixel+2]=0;
        }
        return result;
    }();
    return material;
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
void reedBand(Mesh& mesh,float radius,float thickness,float height,glm::vec3 centre,glm::vec4 colour) {
    const auto first=mesh.vertices.size(),index=mesh.indices.size();
    band(mesh,radius,thickness,height,centre);
    for(size_t n=first;n<mesh.vertices.size();++n) {
        auto& v=mesh.vertices[n];v.color=colour;
        if(std::abs(v.normal.y)<.5f)v.normal=-v.normal;
    }
    for(size_t n=index;n<mesh.indices.size();n+=3)
        if(std::abs(mesh.vertices[mesh.indices[n]].normal.y)<.5f)std::swap(mesh.indices[n+1],mesh.indices[n+2]);
}
} // namespace
std::shared_ptr<Mesh> itemPileMesh() {
    auto mesh=std::make_shared<Mesh>();
    const glm::vec4 wood{.40f,.28f,.16f,1},cloth{.50f,.43f,.30f,1},stone{.42f,.44f,.42f,1};
    // A broad, uneven heap has its own silhouette at normal play distance.
    // The individual contents remain discoverable through the container view.
    blob(*mesh,{.66f,.38f,.61f},{-.29f,0,.08f},cloth);
    blob(*mesh,{.57f,.31f,.52f},{.31f,0,-.09f},stone);
    blob(*mesh,{.55f,.34f,.50f},{.02f,.22f,.04f},{.36f,.32f,.23f,1});
    blob(*mesh,{.30f,.20f,.29f},{-.20f,0,-.39f},stone);
    blob(*mesh,{.27f,.18f,.32f},{.43f,0,.30f},cloth);
    twig(*mesh,{-.62f,.13f,-.26f},{.57f,.22f,.37f},.065f,wood);
    twig(*mesh,{-.53f,.36f,.30f},{.38f,.42f,-.31f},.053f,{.50f,.35f,.19f,1});
    box(*mesh,{.39f,.095f,.30f},{.14f,.40f,.04f},{.57f,.45f,.29f,1});
    mesh->material.roughness=.95f;
    mesh->bounds();
    return mesh;
}
std::shared_ptr<Mesh> primitiveItemMesh(uint16_t type) {
    if(type>=513 && type<=532)return underwater::resourceMesh(type);
    if(type==402 || type==403)return biomevisual::tapir(type==403);
    auto mesh = std::make_shared<Mesh>();
    float r, g, b;
    itemRgb(ItemType(type), r, g, b);
    glm::vec4 tint{r, g, b, 1}, wood{.36, .23, .12, 1}, stone{.38, .4, .4, 1}, green{.25, .43, .12, 1};
    auto spec = expansionVisual(type);
    glm::vec3 size{spec.x, spec.y, spec.z};
    std::string shape = spec.shape;
    if(shape=="saddle") {
        const glm::vec4 leather{.30f,.14f,.07f,1}, edge{.48f,.26f,.13f,1}, iron{.30f,.32f,.34f,1};
        box(*mesh,{.38f,.10f,.54f},{0,.17f,0},leather);
        for(float side:{-1.f,1.f}) {
            box(*mesh,{.16f,.15f,.55f},{side*.21f,.08f,0},leather);
            box(*mesh,{.055f,.17f,.045f},{side*.27f,.09f,.06f},edge);
            box(*mesh,{.11f,.025f,.055f},{side*.27f,.01f,.06f},iron);
            for(float z:{-.045f,.165f})box(*mesh,{.025f,.09f,.025f},{side*.27f,.05f,z},iron);
        }
        box(*mesh,{.43f,.13f,.08f},{0,.265f,.25f},edge);
        box(*mesh,{.40f,.12f,.08f},{0,.26f,-.25f},edge);
    } else if(shape=="bridle") {
        const glm::vec4 leather{.28f,.13f,.065f,1}, buckle{.58f,.51f,.31f,1};
        for(int n=0;n<28;++n) {
            const float a=n*6.28318531f/28,b=(n+1)*6.28318531f/28;
            twig(*mesh,{std::cos(a)*.11f,.025f,std::sin(a)*.16f},
                {std::cos(b)*.11f,.025f,std::sin(b)*.16f},.008f,leather);
        }
        for(float x:{-.075f,.075f})box(*mesh,{.018f,.012f,.31f},{x,.04f,0},leather);
        box(*mesh,{.23f,.015f,.025f},{0,.045f,.075f},leather);
        box(*mesh,{.025f,.025f,.035f},{.11f,.03f,.05f},buckle);
    } else if(shape=="saddle_blanket") {
        const glm::vec4 cloth{.39f,.16f,.12f,1}, border{.77f,.63f,.37f,1};
        box(*mesh,{.65f,.035f,.80f},{0,.018f,0},cloth);
        for(float x:{-.295f,.295f})box(*mesh,{.035f,.004f,.75f},{x,.038f,0},border);
        for(float z:{-.36f,.36f})box(*mesh,{.60f,.004f,.035f},{0,.038f,z},border);
    } else if(shape=="grooming_brush") {
        box(*mesh,{.12f,.025f,.22f},{0,.04f,0},wood);
        box(*mesh,{.095f,.02f,.06f},{0,.068f,0},{.31f,.16f,.08f,1});
        for(int x=-3;x<=3;++x)for(int z=-6;z<=6;++z)
            twig(*mesh,{x*.015f,.006f,z*.015f},{x*.015f,.03f,z*.015f},.003f,{.64f,.54f,.36f,1});
    } else if(shape=="hoof_pick") {
        twig(*mesh,{0,.08f,0},{0,.20f,0},.009f,stone);
        twig(*mesh,{0,.08f,0},{.038f,.025f,0},.007f,stone);
        twig(*mesh,{.038f,.025f,0},{.055f,.018f,0},.006f,stone,6,.2f);
        box(*mesh,{.024f,.10f,.025f},{0,.15f,0},wood);
    } else if(type==510) {
        carts::build(*mesh);
    } else if(type==229) {
        floral::bouquet(*mesh,size);
    } else if(furnishings::build(*mesh,shape,size) || trailcraft::build(*mesh,shape,size) ||
       hearthcraft::build(*mesh,shape,size) || tablecraft::build(*mesh,shape,size)) {
        // Static furnishings share the normal cached primitive-item path.
    } else if(shape.rfind("trap_",0)==0) {
        const glm::vec4 cord{.59f,.48f,.29f,1}, iron{.26f,.29f,.31f,1}, earth{.23f,.17f,.10f,1};
        auto ring=[&](glm::vec3 center,float radius,glm::vec4 color,bool vertical=false) {
            for(int n=0;n<32;++n) {
                const float a=n*6.28318531f/32,b=(n+1)*6.28318531f/32;
                twig(*mesh,center+glm::vec3(std::cos(a)*radius,vertical?std::sin(a)*radius:0,vertical?0:std::sin(a)*radius),
                    center+glm::vec3(std::cos(b)*radius,vertical?std::sin(b)*radius:0,vertical?0:std::sin(b)*radius),.014f,color);
            }
        };
        auto spike=[&](glm::vec3 base,float height,glm::vec4 color) {
            const uint32_t first=uint32_t(mesh->vertices.size());
            for(int n=0;n<4;++n) {
                const float a=n*1.570796327f,b=(n+1)*1.570796327f;
                const glm::vec3 p[3]={base+glm::vec3(std::cos(a)*.045f,0,std::sin(a)*.045f),
                    base+glm::vec3(std::cos(b)*.045f,0,std::sin(b)*.045f),base+glm::vec3(0,height,0)};
                auto normal=glm::normalize(glm::cross(p[1]-p[0],p[2]-p[0]));
                for(auto point:p) {Vertex v;v.position=point;v.normal=normal;v.color=color;mesh->vertices.push_back(v);}
                mesh->indices.insert(mesh->indices.end(),{first+uint32_t(n*3),first+uint32_t(n*3+1),first+uint32_t(n*3+2)});
            }
        };
        auto spring=[&](glm::vec3 base,float radius,float length) {
            for(int n=0;n<100;++n) {
                const float a=n*.45f,b=(n+1)*.45f;
                twig(*mesh,base+glm::vec3(std::cos(a)*radius,n*length/100,std::sin(a)*radius),
                    base+glm::vec3(std::cos(b)*radius,(n+1)*length/100,std::sin(b)*radius),.012f,iron);
            }
        };
        if(shape=="trap_stakes") {
            for(int n=0;n<3;++n)spike({(n-1)*.11f,0,0},.3f,type==420 || type==423?iron:wood);
        } else if(shape=="trap_spring") spring({0,0,0},.12f,.28f);
        else if(shape=="trap_rattle" && type==425) {
            // A broad grounded lip surrounds a real downward-facing mouth.
            // The clay rattle keeps its separate, closed-body silhouette.
            furnishings::Builder bell{*mesh,glm::vec3(1)};
            const glm::vec4 metal{.34f,.37f,.39f,1},bright{.46f,.49f,.51f,1},inside{.17f,.20f,.22f,1};
            bell.vessel({{.14f,0},{.14f,.016f},{.123f,.032f},{.098f,.085f},
                {.075f,.171f},{.056f,.20f},{.024f,.214f},{0,.214f}},metal,16);
            bell.vessel({{0,.194f},{.026f,.194f},{.047f,.178f},{.060f,.149f},
                {.081f,.082f},{.105f,.031f},{.124f,.009f},{.124f,0},{.14f,0}},inside,16);
            // Rolled lower rim and one narrow raised shoulder band.
            bell.vessel({{.14f,.017f},{.139f,.021f},{.125f,.035f}},bright,16);
            bell.vessel({{.075f,.171f},{.078f,.173f},{.070f,.184f},{.066f,.184f}},bright,16);
            bell.vessel({{0,.209f},{.020f,.209f},{.020f,.226f},{0,.226f}},metal,16);
            // A continuous six-sided tube gives the loop an open centre,
            // without the overlapping caps used by a chain of cylinders.
            auto loopPoint=[](int section,int side) {
                const float a=section*6.28318531f/12,b=side*6.28318531f/6;
                return glm::vec3(std::cos(a)*(.028f+.006f*std::cos(b)),
                    .256f+std::sin(a)*(.034f+.006f*std::cos(b)),.006f*std::sin(b));
            };
            for(int section=0;section<12;++section)for(int side=0;side<6;++side)
                bell.face(loopPoint(section,side),loopPoint(section+1,side),
                    loopPoint(section+1,side+1),loopPoint(section,side+1),
                    furnishings::shade(bright,.94f+.025f*(side%3)));
            bell.beam({0,.04f,0},{0,.198f,0},.005f,inside,5);
            trailcraft::organic(bell,{0,.038f,0},{.019f,.022f,.019f},metal,0,6,3);
            mesh->material.metallic=.72f;mesh->material.roughness=.38f;mesh->optimizeCache=true;
        } else if(shape=="trap_rattle") {
            blob(*mesh,{.24f,.22f,.24f},{0,0,0},glm::vec4(.60f,.35f,.21f,1));
            ring({0,.25f,0},.045f,cord,true);
            twig(*mesh,{-.08f,.08f,.1f},{.08f,.08f,.1f},.013f,earth);
        } else if(shape=="trap_pit" || shape=="trap_clue") {
            // A shallow concave earth rim stays local to this mesh. It does
            // not alter the terrain corners shared with neighbouring tiles.
            blob(*mesh,{1.15f,.018f,1.15f},{0,0,0},earth*.65f+glm::vec4(0,0,0,.35f));
            for(int n=0;n<32;++n) {
                const float a=n*6.28318531f/32,b=(n+1)*6.28318531f/32;
                glm::vec3 p[4]={{std::cos(a)*.75f,.10f,std::sin(a)*.75f},
                    {std::cos(b)*.75f,.10f,std::sin(b)*.75f},
                    {std::cos(a)*.54f,.02f,std::sin(a)*.54f},
                    {std::cos(b)*.54f,.02f,std::sin(b)*.54f}};
                for(auto tri:{glm::ivec3(0,2,1),glm::ivec3(1,2,3)}) {
                    const auto first=uint32_t(mesh->vertices.size());
                    auto normal=glm::normalize(glm::cross(p[tri.y]-p[tri.x],p[tri.z]-p[tri.x]));
                    for(int k:{tri.x,tri.y,tri.z}) {Vertex v;v.position=p[k];v.normal=normal;v.color=earth;mesh->vertices.push_back(v);}
                    mesh->indices.insert(mesh->indices.end(),{first,first+1,first+2});
                }
            }
            if(shape=="trap_clue") {
                for(int n=0;n<18;++n) {
                    const float z=(n-8.5f)*.068f;
                    twig(*mesh,{-.51f,.075f,z},{.51f,.075f,z+.023f},.018f,n%3?cord:wood);
                }
                twig(*mesh,{-.7f,.05f,-.1f},{-.5f,.11f,.3f},.025f,green);
            } else if(type!=438) {
                for(int x=-1;x<=1;++x)for(int z=-1;z<=1;++z)
                    spike({x*.32f,.04f,z*.32f},.28f,type==434?iron:wood);
            }
        } else if(shape=="trap_snare") {
            ring({0,.035f,0},.5f,cord);
            twig(*mesh,{.48f,.04f,0},{.52f,.22f,.12f},.018f,cord);
            spike({.52f,0,.12f},.22f,wood);
        } else if(shape=="trap_line" || shape=="trap_alarm") {
            for(float x:{-1.95f,1.95f})spike({x,0,0},.30f,wood);
            twig(*mesh,{-1.95f,.18f,0},{1.95f,.18f,0},.012f,cord);
            if(shape=="trap_alarm")for(int n=-2;n<=2;++n) {
                twig(*mesh,{n*.17f,.18f,0},{n*.17f,.05f,0},.01f,cord);
                blob(*mesh,{.11f,.13f,.11f},{n*.17f,.015f,0},n%2?iron:glm::vec4(.65f,.40f,.23f,1));
            }
        } else if(shape=="trap_jaw" || shape=="trap_jaws") {
            ring({0,.035f,0},shape=="trap_jaw"?.45f:.16f,iron);
            const float radius=shape=="trap_jaw"?.4f:.14f;
            for(int n=0;n<12;++n) {float a=n*6.28318531f/12;spike({std::cos(a)*radius,.045f,std::sin(a)*radius},.13f,iron);}
            box(*mesh,{radius,.035f,radius},{0,.05f,0},iron);
            spring({radius+.025f,0,0},.045f,.13f);
        } else if(shape=="trap_lash") {
            box(*mesh,{.3f,.035f,.25f},{0,0,0},wood);
            twig(*mesh,{-.13f,.045f,-.1f},{.12f,.12f,.1f},.018f,cord);
            spike({.05f,.04f,0},.15f,type==437?iron:wood);
            if(type==437)spring({-.08f,.03f,0},.035f,.1f);
        } else if(shape=="trap_spear") {
            box(*mesh,{1.2f,.2f,.27f},{0,0,0},wood);
            twig(*mesh,{-.85f,.12f,0},{.95f,.12f,0},.032f,iron);
            for(float x:{-.45f,.45f})ring({x,.15f,0},.14f,iron,true);
        } else {
            const bool drop=shape=="trap_drop",log=shape=="trap_log",frame=shape=="trap_frame";
            const float height=frame?.3f:log?2.5f:drop?.5f:1.8f,half=frame?.14f:log?1.35f:.6f;
            for(float x:{-half,half})twig(*mesh,{x,0,0},{x,height,0},frame?.025f:.06f,wood);
            twig(*mesh,{-half,height,0},{half,height,0},frame?.025f:.06f,wood);
            if(!frame) {
                const float y=height*.6f;
                for(float x:{-half*.6f,half*.6f})twig(*mesh,{x,height,0},{x,y,0},.02f,cord);
                if(log)twig(*mesh,{-1.15f,y,0},{1.15f,y,0},.24f,wood);
                else for(int n=-1;n<=1;++n)blob(*mesh,{.42f,.35f,.43f},{n*.33f,y,0},stone);
                twig(*mesh,{0,.04f,.65f},{half*.7f,y,0},.018f,cord);
            }
        }
    } else if(shape == "rough_table" || shape == "rough_shelf") {
        // Split timber and visible fibre lashings, with no metal fittings.
        furnishings::Builder timber{*mesh,glm::vec3(1),true};
        const glm::vec4 binding{.68f,.57f,.36f,1};
        for(float x:{-.4f,.4f})for(float z:{-.38f,.38f}) {
            timber.box({.065f,size.y,.065f},{x*size.x,0,z*size.z},furnishings::oak);
            for(float y:{size.y*.25f,size.y*.8f})
                timber.box({.08f,.035f,.08f},{x*size.x,y,z*size.z},binding);
        }
        const int levels=shape=="rough_shelf"?3:1;
        for(int level=0;level<levels;++level) {
            const float y=levels==1?size.y*.88f:size.y*(.15f+level*.37f);
            for(int n=0;n<5;++n)
                timber.box({size.x,.055f,size.z*.19f},{0,y,(n-2)*size.z*.2f},
                    furnishings::shade(furnishings::oak,.86f+n*.07f));
        }
    } else if(shape == "brush_bed" || shape == "brush_roof") {
        const bool bed=shape=="brush_bed";
        const int rows=bed?46:58;
        for(int n=0;n<rows;++n) {
            const float z=(float(n)/(rows-1)-.5f)*size.z*.96f;
            const float y=.055f+.007f*(n%4),half=size.x*(.47f+.006f*(n%5));
            const glm::vec4 brush{.42f+.012f*(n%5),.34f+.008f*(n%5),.18f,1};
            twig(*mesh,{-half,y,z},{half,y+.007f,z+.014f},bed?.027f:.041f,brush);
        }
        for(float x:{-.4f,.4f}) {
            twig(*mesh,{x*size.x,.035f,-size.z*.49f},{x*size.x,.035f,size.z*.49f},.035f,wood);
            for(int n=0;n<8;++n) {
                const float z=(n-3.5f)*size.z*.11f;
                box(*mesh,{.02f,.03f,.07f},{x*size.x,.09f,z},{.66f,.55f,.32f,1});
            }
        }
        if(bed)for(int n=0;n<10;++n)
            twig(*mesh,{-.34f,.10f,.53f+n*.019f},{.33f,.10f,.53f+n*.019f},.035f,{.58f,.47f,.25f,1});
    } else if(shape == "wattle" || shape == "wattle_gate" || shape == "wattle_window" || shape == "wattle_doorway") {
        const bool window=shape=="wattle_window",door=shape=="wattle_doorway",gate=shape=="wattle_gate";
        for(int n=0;n<13;++n) {
            const float x=(n-6)*size.x/12;
            if(door && std::abs(x)<.65f)continue;
            if(window && std::abs(x)<.65f) {
                twig(*mesh,{x,.025f,0},{x,1.0f,0},.03f,wood);
                twig(*mesh,{x,2.0f,0},{x,size.y-.03f,0},.03f,wood);
            } else twig(*mesh,{x,.025f,0},{x+.012f*std::sin(float(n)),size.y-.03f,0},n%6==0?.04f:.028f,wood);
        }
        int row=0;
        for(float y=.10f;y<size.y-.05f;y+=.075f,++row) {
            const bool gap=(door && y<2.1f)||(window && y>1.0f && y<2.0f);
            for(int n=0;n<12;++n) {
                const float x=(n-6)*size.x/12,next=(n-5)*size.x/12;
                if(gap && x<.65f && next>-.65f)continue;
                const float weave=((n+row)%2?1.f:-1.f)*.047f;
                const float rise=.011f*std::sin(float(n*3+row));
                twig(*mesh,{x,y+rise,weave},{next,y-rise,-weave},.022f,
                    {.40f+.018f*(row%4),.29f+.014f*(row%4),.15f,1});
            }
        }
        if(gate) {
            twig(*mesh,{-1.92f,.12f,.065f},{1.92f,size.y-.12f,.065f},.055f,wood);
            for(float x:{-1.93f,1.93f})for(float y:{.15f,size.y-.2f})
                box(*mesh,{.12f,.065f,.14f},{x,y,0},{.68f,.55f,.32f,1});
        }
    } else if(type>=398 && type<=403) {
        const bool camel=type==400 || type==401,reindeer=type==398 || type==399,dead=type%2==1;
        const glm::vec4 coat=camel?glm::vec4(.66,.47,.25,1):reindeer?glm::vec4(.37,.29,.22,1):glm::vec4(.2,.22,.23,1);
        const float legs=dead?.05f:size.y*.38f;
        blob(*mesh,{size.x,size.y*.42f,size.z*.7f},{0,legs,0},coat);
        for(float x:{-.32f,.32f})for(float z:{-.28f,.28f})
            blob(*mesh,{size.x*.15f,legs,size.x*.16f},{x*size.x,0,z*size.z},coat);
        blob(*mesh,{size.x*.42f,size.y*.3f,size.z*.2f},{0,legs+size.y*.2f,size.z*.34f},coat);
        if(camel) {blob(*mesh,{size.x*.75f,size.y*.32f,size.z*.3f},{0,legs+size.y*.3f,0},coat);
            blob(*mesh,{size.x*.3f,size.y*.55f,size.z*.13f},{0,legs+size.y*.15f,size.z*.29f},coat);}
        if(reindeer && !dead)for(float sign:{-1.f,1.f}) {
            box(*mesh,{.035f,.5f,.035f},{sign*.15f,size.y*.75f,size.z*.36f},wood);
            for(int n=0;n<3;++n)box(*mesh,{.25f,.025f,.03f},{sign*.24f,size.y*.8f+n*.13f,size.z*.36f},wood);
        }
        if(!camel && !reindeer)blob(*mesh,{.14f,.16f,.3f},{0,legs+size.y*.25f,size.z*.44f},coat);
    } else if(type==339 || type==340) {
        for(int n=0;n<4;++n)box(*mesh,{size.x*(1-.035f*n),size.y*.24f,size.z*(1-.025f*n)},
            {.003f*(n%2),n*size.y*.25f,0},{.29f+.018f*n,.33f+.018f*n,.36f+.018f*n,1});
    } else if(type==352 || shape=="twig_basket") {
        // Open woven basket: thin horizontal reeds, uprights and a raised rim.
        const glm::vec4 reed{.62f,.47f,.27f,1},light{.73f,.58f,.35f,1};
        for(int row=0;row<17;++row) {
            const float y=.018f+row*.018f;
            reedBand(*mesh,.175f+y*.13f,.009f,.014f,{0,y,0},row%2?reed:light);
        }
        for(int n=0;n<32;++n) {
            const float a=n*6.28318531f/32;
            auto strip=boxMesh({.009f,.32f,.009f},reed);
            for(auto& v:strip->vertices) {const float radius=.177f+v.position.y*.13f;
                v.position+=glm::vec3(std::cos(a)*radius,0,std::sin(a)*radius);}
            append(*mesh,*strip,{});
        }
        for(int n=-8;n<=8;++n) {
            const float p=n*.019f,len=2*std::sqrt(std::max(0.f,.17f*.17f-p*p));
            box(*mesh,{.015f,.008f,len},{p,.006f,0},light);
            box(*mesh,{len,.008f,.015f},{0,.014f,p},reed);
        }
        reedBand(*mesh,.22f,.016f,.025f,{0,.325f,0},reed);
        mesh->material.roughness=.92f;
    } else if(type==353) {
        for(int n=0;n<60;++n)box(*mesh,{1.2f,.009f,.024f},{0,.008f+(n%2)*.003f,(n-29.5f)*.03f},{.62f,.48f,.28f,1});
        for(int n=0;n<40;++n)box(*mesh,{.014f,.009f,1.8f},{(n-19.5f)*.03f,.019f,0},{.74f,.58f,.34f,1});
    } else if(type==341 || type==367) {
        const bool broom=type==367;
        if(broom)box(*mesh,{.026f,.94f,.026f},{0,.06f,0},wood);
        for(int n=0;n<24;++n) {
            const float a=n*2.399963f,r=.018f+.045f*(n%5)/4;
            const glm::vec3 base{std::cos(a)*r,0,std::sin(a)*r};
            if(broom) {
                const glm::vec3 tip{base.x*.24f,.36f,base.z*.24f};
                leaf(*mesh,base*glm::vec3(2,1,1),tip,{.008f,0,.003f},{.32f+.008f*n,.24f,.15f,1});
                leaf(*mesh,base*glm::vec3(2,1,1),tip,{.003f,0,-.008f},{.4f,.3f,.19f,1});
            } else {
                const float h=.51f+.025f*(n%7);
                box(*mesh,{.009f,h,.009f},base,{.59f,.54f,.3f,1});
                blob(*mesh,{.016f,.10f,.016f},base+glm::vec3(0,h-.08f,0),{.36f,.27f,.16f,1});
            }
        }
        for(float y:broom?std::initializer_list<float>{.23f,.28f}:std::initializer_list<float>{.2f,.4f}) {
            reedBand(*mesh,broom?.035f:.066f,.006f,.016f,{0,y,0},wood);
        }
    } else if(type==345 || type==346) {
        const bool cooked=type==346;
        blob(*mesh,{.025f,cooked?.028f:.075f,.025f},{0,0,0},{.76f,.68f,.51f,1});
        blob(*mesh,{.105f,.034f,.10f},{0,cooked?.022f:.066f,0},cooked?glm::vec4(.34f,.22f,.13f,1):glm::vec4(.51f,.32f,.16f,1));
    } else if(type==343 || type==344) {
        blob(*mesh,size,{},type==343?glm::vec4(.22f,.25f,.24f,1):glm::vec4(.48f,.38f,.25f,1));
        // Follow the shell's curved surface; a straight tip-to-centre strip
        // passes through the dome and disappears beneath it.
        for(int n=0;n<12;++n) {
            const float a=n*6.28318531f/12;
            auto point=[&](float r,float angle) {
                return glm::vec3(std::cos(angle)*r*size.x*.5f,
                    size.y*.5f*(1+std::sqrt(1-r*r))+.0006f,
                    std::sin(angle)*r*size.z*.5f);
            };
            for(int segment=0;segment<8;++segment) {
                const float r0=.08f+segment*.11f,r1=r0+.11f;
                const auto first=mesh->vertices.size();
                quad(*mesh,point(r0,a-.025f),point(r0,a+.025f),
                    point(r1,a+.025f),point(r1,a-.025f));
                for(size_t i=first;i<mesh->vertices.size();++i)
                    mesh->vertices[i].color={.60f,.55f,.44f,1};
            }
        }
    } else if(type==347 || type==354 || type==350 || type==348 || type==351) {
        for(int n=0;n<15;++n) {
            const float a=n*2.399963f,r=std::sqrt(float(n)/15)*.38f;
            const auto colour=type==347?glm::vec4(.79f,.68f,.45f,1):type==350?glm::vec4(.25f,.35f,.10f,1):
                type==348?glm::vec4(.20f,.14f,.08f,1):type==351?glm::vec4(.88f,.87f,.8f,1):glm::vec4(.42f+.012f*n,.40f+.01f*n,.35f+.01f*n,1);
            const glm::vec3 at{std::cos(a)*size.x*r,0,std::sin(a)*size.z*r};
            if(type==351)box(*mesh,size*.18f,at,colour);
            else blob(*mesh,size*glm::vec3(type==347?.16f:.3f,.35f,type==347?.28f:.3f),at,colour);
        }
    } else if(type==365) {
        for(int n=0;n<4;++n) {
            blob(*mesh,{.036f,.022f,.06f},{(n-1.5f)*.028f,0,0},{.53f,.39f,.23f,1});
            leaf(*mesh,{(n-1.5f)*.028f,.018f,0},{(n-1.5f)*.028f+.02f,.10f,.012f},{.012f,0,0},green);
        }
    } else if(type>=362 && type<=364) {
        blob(*mesh,{.07f,.021f,.07f},{},type==362?glm::vec4(.16f,.27f,.61f,1):type==363?glm::vec4(.75f,.60f,.12f,1):glm::vec4(.61f,.13f,.11f,1));
    } else if(type>=326 && type<=337) {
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
    if(!mesh->vertices.empty()) {
        if(type>=410 && type<=414)constructionPalette(*mesh);
        mesh->bounds();return mesh;
    }
    if (shape=="compass") {
        band(*mesh,.04f,.004f,.016f,{});
        blob(*mesh,{.072f,.009f,.072f},{0,.004f,0},{.89f,.84f,.69f,1});
        leaf(*mesh,{0,.017f,0},{0,.017f,-.028f},{.007f,0,0},{.72f,.10f,.07f,1});
        leaf(*mesh,{0,.017f,0},{0,.017f,.028f},{-.007f,0,0},{.13f,.16f,.20f,1});
        for(int n=0;n<4;++n) {
            const float a=n*1.570796327f;
            box(*mesh,{.003f,.002f,.003f},{std::sin(a)*.031f,.013f,std::cos(a)*.031f},{.12f,.12f,.10f,1});
        }
        mesh->bounds();return mesh;
    }
    if (shape=="banner") {
        // boxMesh is bottom-anchored: the crossbar sits above the cloth.
        const glm::vec4 cloth(.48f,.08f,.10f,1), trim(.85f,.67f,.30f,1);
        box(*mesh,{.78f,.035f,.035f},{0,1.30f,0},wood);
        box(*mesh,{.70f,1.30f,.018f},{0,0,0},cloth);
        for(float x:{-.33f,.33f})box(*mesh,{.022f,1.26f,.024f},{x,.02f,0},trim);
        for(float y:{.02f,1.26f})box(*mesh,{.66f,.022f,.024f},{0,y,0},trim);
        for(float z:{-.015f,.015f})leaf(*mesh,{0,.49f,z},{0,.84f,z},{z<0?.14f:-.14f,0,0},trim);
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
            if(type==342 || type==366 || (type>=359 && type<=361)) {
                const auto colour=(type==342 || type==366)?glm::vec4(.55f,.28f,.45f,1):
                    type==361?glm::vec4(.63f,.61f,.30f,1):glm::vec4(.79f,.70f,.24f,1);
                for(int n=0;n<5;++n)blob(*mesh,{.019f,.015f,.019f},
                    root+glm::vec3(std::sin(float(n)*2.4f)*.014f,height*(.69f+.065f*n),std::cos(float(n)*2.4f)*.014f),colour);
            }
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
        furnishings::Builder timber{*mesh,glm::vec3(1),true};
        float seat = size.y * (shape == "chair" ? .45f : .85f);
        for (float x : {-1.f, 1.f})
            for (float z : {-1.f, 1.f})
                timber.box({size.x * .12f, seat, size.z * .12f}, {x * size.x * .4f, 0, z * size.z * .4f}, furnishings::oak);
        timber.box({size.x, size.y * .15f, size.z}, {0, seat, 0}, furnishings::oakLight);
        if (shape == "chair")
            timber.box({size.x, size.y * .55f, size.z * .12f}, {0, seat, -size.z * .44f}, furnishings::oak);
    } else if (shape == "shelf") {
        furnishings::Builder timber{*mesh,glm::vec3(1),true};
        for (float side : {-1.f, 1.f})
            timber.box(size * glm::vec3(.1f, 1, 1), {side * size.x * .45f, 0, 0}, furnishings::oak);
        for (int shelf = 0; shelf < 4; ++shelf)
            timber.box(size * glm::vec3(.8f, .05f, 1), {0, shelf * size.y * .31f, 0}, furnishings::oakLight);
        timber.box(size * glm::vec3(.8f, 1, .07f), {0, 0, -size.z * .465f}, furnishings::oak);
    } else if (shape == "anvil") {
        box(*mesh, size * glm::vec3(.85f, .2f, 1), {0, 0, 0}, stone);
        box(*mesh, size * glm::vec3(.45f, .55f, .6f), {0, size.y * .2f, 0}, stone);
        box(*mesh, size * glm::vec3(1, .25f, .8f), {0, size.y * .75f, 0}, stone);
    } else if (shape == "nail") {
        box(*mesh, size * glm::vec3(.25f, 1, .25f), {0, 0, 0}, stone);
        box(*mesh, size * glm::vec3(1, .1f, 1), {0, size.y * .9f, 0}, stone);
    } else if (shape == "stone_pickaxe" || shape == "stone_pickaxe_head") {
        const bool assembled=shape=="stone_pickaxe";
        const float headY=assembled?.98f:.10f;
        if(assembled) {
            twig(*mesh,{0,.03f,0},{0,1.14f,0},.028f,wood);
            for(float y:{headY-.055f,headY,headY+.055f})
                box(*mesh,{.085f,.025f,.19f},{0,y,0},{.68f,.55f,.32f,1});
        }
        blob(*mesh,{.5f,.18f,.15f},{0,headY,0},stone);
    } else if (shape == "rappel_line") {
        // The unit strand also supplies the shared fibre material to
        // WorldView's continuous, terrain-following rope tube.
        ropeStrand(*mesh);
    } else if (shape == "lean_to") {
        furnishings::Builder timber{*mesh,glm::vec3(1),true};
        const auto frameWood=furnishings::oak;
        const glm::vec4 lash{.65f,.53f,.32f,1};
        auto roofHeight=[](float z) { return 1.95f+.60f*z; };
        for(float x:{-1.30f,1.30f}) {
            for(float z:{-1.12f,1.12f}) {
                const float top=roofHeight(z);
                timber.beam({x,.06f,z},{x,top,z},.06f,frameWood);
                for(float y:{top-.12f,top-.075f,top-.03f}) {
                    auto binding=boxMesh({.15f,.022f,.15f},lash);
                    for(auto& v:binding->vertices)v.uv={.52f+v.uv.x*.46f,.89f+v.uv.y*.095f};
                    append(*mesh,*binding,{x,y,z});
                }
            }
            timber.beam({x,roofHeight(-1.22f),-1.22f},{x,roofHeight(1.22f),1.22f},.055f,frameWood);
            timber.beam({x,.6f,-1.12f},{x,roofHeight(-.35f),-.35f},.035f,frameWood);
        }
        for(float z:{-1.12f,0.f,1.12f})
            timber.beam({-1.43f,roofHeight(z),z},{1.43f,roofHeight(z),z},.045f,frameWood);
        for(int row=0;row<10;++row) {
            const float y=.12f+row*.12f;
            timber.beam({-1.32f,y,-1.12f},{1.32f,y+.015f,-1.12f},.035f,
                furnishings::shade(frameWood,.84f+.05f*(row%3)));
        }
        // Overlapping reed bundles make an opaque sloping roof with a ragged
        // edge and visible underside; the front and sides stay open to walk in.
        for(int strip=0;strip<42;++strip) {
            const float x=-1.45f+strip*(2.9f/41), z0=-1.25f-.01f*(strip%3), z1=1.25f+.01f*(strip%4);
            const glm::vec4 reed{.52f+.016f*(strip%5),.42f+.014f*(strip%5),.23f+.009f*(strip%4),1};
            auto bundle=boxMesh({.078f,.12f,z1-z0},reed);
            for(auto &v:bundle->vertices) {
                // Project each face before shearing the roof: fibres run down
                // the slope, including the underside and narrow bundle edges.
                const auto p=v.position;
                const float across=std::abs(v.normal.x)>.5f?p.y:p.x;
                const float along=std::abs(v.normal.z)>.5f?p.y:p.z*std::sqrt(1.36f);
                v.uv={.75f+across/.4f*.46f+.021f*(strip%5-2),.6875f+along/3.2f*.34f};
                v.position.z+=(z0+z1)*.5f;
                v.position.y+=roofHeight(v.position.z)+.035f;
                v.normal=glm::normalize(glm::vec3(v.normal.x,v.normal.y,v.normal.z-.60f*v.normal.y));
            }
            append(*mesh,*bundle,{x,0,0});
        }
        mesh->material=leanToMaterial();mesh->optimizeCache=true;
    } else if (shape == "wooden_rake_head") {
        const glm::vec4 paleWood{.52f,.36f,.19f,1};
        twig(*mesh,{-.235f,.105f,0},{.235f,.105f,0},.027f,paleWood);
        for(int tooth=0;tooth<7;++tooth) {
            const float x=(tooth-3)*.072f;
            twig(*mesh,{x,.105f,.012f},{x,.025f,.15f},.012f,paleWood);
        }
        // A short mortise collar visually identifies the missing shaft.
        for(float x:{-.031f,.031f})box(*mesh,{.014f,.11f,.07f},{x,.04f,0},wood);
    } else if (shape == "heather_broom_head") {
        const glm::vec4 branch{.42f,.29f,.17f,1},tip{.38f,.33f,.23f,1},cord{.60f,.48f,.29f,1};
        for(int n=0;n<22;++n) {
            float a=n*2.39996f,r=.05f+.08f*(n%4)/3.f;
            glm::vec3 base(std::cos(a)*r,.015f,std::sin(a)*r*.75f),top(std::cos(a)*.04f,.41f,std::sin(a)*.04f);
            twig(*mesh,base,top,.008f,branch);
            for(int j=0;j<3;++j)twig(*mesh,glm::mix(base,top,.2f+j*.16f),base+glm::vec3(std::cos(a+j)*.025f,.03f+j*.065f,std::sin(a+j)*.03f),.004f,tip);
        }
        for(float y:{.27f,.295f,.32f})box(*mesh,{.115f,.012f,.11f},{0,y,0},cord);
    } else if (shape == "wooden_fishing_hook") {
        const glm::vec4 hookWood{.61f,.43f,.23f,1};
        twig(*mesh,{-.011f,.057f,0},{-.011f,.018f,0},.0045f,hookWood);
        twig(*mesh,{-.011f,.018f,0},{.005f,.005f,0},.004f,hookWood);
        twig(*mesh,{.005f,.005f,0},{.022f,.018f,0},.0035f,hookWood);
        twig(*mesh,{.022f,.018f,0},{.021f,.032f,0},.003f,hookWood);
        twig(*mesh,{.021f,.031f,0},{.012f,.023f,0},.0015f,hookWood);
    } else if (shape == "wooden_rake") {
        const glm::vec4 paleWood{.52f,.36f,.19f,1}, cord{.56f,.46f,.28f,1};
        // A whittled handle, pegged crossbar and seven separate wooden teeth.
        twig(*mesh,{0,0,0},{0,1.35f,0},.025f,wood);
        twig(*mesh,{-.235f,1.12f,0},{.235f,1.12f,0},.027f,paleWood);
        for(int tooth=0;tooth<7;++tooth) {
            const float x=(tooth-3)*.072f;
            twig(*mesh,{x,1.12f,.012f},{x,1.04f,.15f},.012f,paleWood);
        }
        twig(*mesh,{0,.90f,0},{-.17f,1.12f,0},.012f,wood);
        twig(*mesh,{0,.90f,0},{.17f,1.12f,0},.012f,wood);
        for(float y:{1.09f,1.115f,1.14f})
            box(*mesh,{.07f,.015f,.07f},{0,y,0},cord);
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
std::shared_ptr<Mesh> biomeTreeMesh(uint8_t type,int lod) {
    auto mesh=std::make_shared<Mesh>();
    if(type==3) {
        biomevisual::kapok(*mesh,lod);
        biomevisual::treePalette(*mesh);mesh->bounds();return mesh;
    }
    const glm::vec4 bark{.31f,.23f,.14f,1},green{.16f,.34f,.11f,1};
    const float height=type==1?1.8f:type==2?8.f:13.f;
    blob(*mesh,{type==3?.8f:.25f,height,.3f},{0,0,0},bark);
    if(type==2) {
        for(int n=0;n<14;++n) {
            const float a=n*6.2831853f/14;glm::vec3 direction{std::cos(a),0,std::sin(a)};
            for(int k=0;k<7;++k) {
                const float f=(k+1)/7.f;
                glm::vec3 root=glm::vec3(0,height,0)+direction*(f*3.f)+glm::vec3(0,-f*f*1.5f,0);
                leaf(*mesh,root,root+direction*.65f+glm::vec3(0,-.15f,0),glm::vec3(-direction.z,0,direction.x)*(.3f*(1-f)+.04f),green);
            }
        }
    } else for(int n=0;n<9;++n) {
        const float a=n*2.39996f,r=type==1?.6f:2.5f;
        blob(*mesh,{r*1.8f,r*.8f,r*1.4f},{std::cos(a)*r*.6f,height*.62f+(n%3)*r*.3f,std::sin(a)*r*.6f},green*glm::vec4(.8f+.03f*n,1,.9f,1));
    }
    biomevisual::treePalette(*mesh);mesh->bounds();return mesh;
}
} // namespace yonder
