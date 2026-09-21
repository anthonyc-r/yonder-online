#include "render/RenderTypes.h"
#include "render/Groundcover.h"
#include "AvatarAssembly.h"
#include <algorithm>
#include <fstream>
#include <filesystem>
#include <iostream>
#include <set>
#include <stdexcept>
using namespace yonder::graphics;
void require(bool value, const char *text) {
    if (!value)
        throw std::runtime_error(text);
}
int main(int argc, char **argv) {
    try {
        require(argc == 2, "asset directory required");
        // A garment uses the existing pose and masks only its reviewed surfaces.
        auto avatar=readYms(std::string(argv[1])+"/player.yms");
        require(avatar->bones.size()==24 && avatar->animations.size()==8,"Canonical avatar contract changed");
        for(const char* name : {"idle","walk","run","attack","swim_idle","swim","die","craft"})
            require(std::any_of(avatar->animations.begin(),avatar->animations.end(),[&](const auto& clip){return clip.name==name;}),"Missing player action");
        require(avatar->indices.size()>20000,"Detailed avatar was replaced with the old mesh");
        yonder::AvatarAssembly assembly;assembly.reset(avatar);
        auto sleeve=std::make_shared<Mesh>(*avatar);sleeve->id=resourceId();sleeve->indices.resize(3);
        std::vector<uint8_t> bodyCoverage(avatar->indices.size()/3);bodyCoverage[0]=1;
        assembly.garment(244,sleeve,bodyCoverage);
        yonder::EquipmentState outfit;outfit.worn[2].id=9;outfit.worn[2].type=yonder::ItemType(244);
        Draw base;base.mesh=avatar;base.object=42;base.reflectionOnly=true;
        for(const auto& clip:avatar->animations) {
            base.bones=animate(*avatar,clip.name,clip.duration*.37f);
            auto clothed=assembly.assemble(base,&outfit),bare=assembly.assemble(base,nullptr);
            require(clothed.size()==2 && bare.size()==1,"Garment assembly count");
            require(clothed[0].mesh->indices.size()+3==avatar->indices.size(),"Coverage erased uncovered body");
            require(clothed[0].pose==clothed[1].pose && *clothed[0].pose==*bare[0].pose,"Equipment restarted or forked the animation");
            require(clothed[1].object==42 && clothed[1].objectPart==2 && clothed[1].reflectionOnly,"Garment lost picking/reflection identity");
        }
        auto invalid=std::make_shared<Mesh>(*sleeve);invalid->bones[1].parent=-1;
        bool rejected=false;try {assembly.garment(245,invalid,bodyCoverage);}catch(const std::runtime_error&){rejected=true;}
        require(rejected,"Noncanonical skeleton accepted");
        // Check the shipped body/garment bundles, not only a synthetic sleeve.
        std::set<uint16_t> shipped;
        for(const auto& entry:std::filesystem::directory_iterator(argv[1])) {
            const auto stem=entry.path().stem().string();
            if(entry.path().extension()!=".yms" || stem.rfind("worn_",0)!=0)continue;
            const auto type=uint16_t(std::stoi(stem.substr(5)));
            shipped.insert(type);
            std::ifstream mask(std::string(argv[1])+"/"+stem+".coverage",std::ios::binary);
            std::vector<uint8_t> coverage((std::istreambuf_iterator<char>(mask)),std::istreambuf_iterator<char>());
            require(std::any_of(coverage.begin(),coverage.end(),[](auto b){return b==1;}),"Shipped garment lacks body coverage");
            assembly.garment(type,readYms(entry.path().string()),std::move(coverage));
        }
        require(shipped.size()==50,"Complete wardrobe requires 50 shipped pieces");
        for(int family=0;family<5;++family) {
            yonder::EquipmentState full;
            for(int slot=0;slot<10;++slot) {
                const auto type=uint16_t(242+family*10+slot);
                require(shipped.count(type),"Planned wearable asset missing");
                full.worn[slot].id=type;full.worn[slot].type=yonder::ItemType(type);
                require(std::filesystem::exists(std::string(argv[1])+"/icon_worn_"+std::to_string(type)+".png"),"Wearable icon missing");
            }
            auto draws=assembly.assemble(base,&full);
            require(draws.size()==11,"Full outfit lost a piece or erased the exposed face");
            size_t triangles=0;
            for(size_t i=1;i<draws.size();++i) {
                triangles+=draws[i].mesh->indices.size()/3;
                require(draws[i].pose==draws[0].pose,"Full outfit does not share one animation pose");
                require(draws[i].object==42 && draws[i].objectPart==i-1 && draws[i].reflectionOnly,"Full outfit lost picking or reflection identity");
            }
            require(triangles<=5800,"Complete outfit exceeds its triangle budget");
        }
        outfit.worn[3]=outfit.worn[2];outfit.worn[2]={};
        require(assembly.assemble(base,&outfit).size()==1,"Wrong-side sleeve accepted");
        size_t count = 0, animated = 0;
        for (const auto &entry : std::filesystem::directory_iterator(argv[1]))
            if (entry.path().extension() == ".yms") {
                auto mesh = readYms(entry.path().string());
                require(!mesh->vertices.empty() && !mesh->indices.empty(), "empty asset");
                for (const auto &v : mesh->vertices)
                    require(std::isfinite(v.position.x) && std::isfinite(v.position.y) && std::isfinite(v.position.z),
                            "nonfinite vertex");
                for (auto index : mesh->indices)
                    require(index < mesh->vertices.size(), "invalid index");
                if (!mesh->bones.empty()) {
                    ++animated;
                    auto bind = animate(*mesh, "no_clip", 0);
                    for (const auto &m : bind)
                        for (int c = 0; c < 4; ++c)
                            for (int r = 0; r < 4; ++r)
                                require(std::abs(m[c][r] - (c == r ? 1.f : 0.f)) < .003f,
                                        "bind pose does not produce identity skinning");
                    for (const auto &clip : mesh->animations) {
                        auto matrices = animate(*mesh, clip.name, clip.duration * .37f);
                        for (const auto &m : matrices)
                            require(std::isfinite(m[3][0]), "invalid animation matrix");
                    }
                }
                ++count;
            }
        require(count > 80 && animated > 1, "asset coverage missing");
        auto model=[&](const char *key) { return readYms(std::string(argv[1])+"/model_"+key+".yms"); };
        auto blocked=[](const Mesh &mesh,float x,float y) {
            Ray ray; ray.origin={x,y,2}; ray.direction={0,0,-1};
            float distance=0; return intersect(mesh,ray,0,4,distance);
        };
        auto window=model("wooden_window"), shelf=model("shelf"), wall=model("timber_wall"), door=model("wooden_door");
        for(float x:{-.25f,0.f,.25f})
            require(!blocked(*window,x,1.5f),"Wooden window has faces across its opening");
        require(!blocked(*shelf,0,.7f),"Shelf opening covered by a stray sheet");
        for(float x:{-1.99f,-1.5f,0.f,1.5f,1.99f}) {
            require(blocked(*wall,x,2.75f),"Timber wall leaks below roof");
            require(blocked(*wall,x,1.4f),"Timber wall leaks at a join");
            require(blocked(*door,x,1.4f),"Door leaf has a gap between boards");
        }

        for (const auto &mesh : {grassVolumeMesh(), groundClutterMesh(0, {}), groundClutterMesh(1, {}), groundClutterMesh(2, {})})
            for (size_t i = 0; i < mesh->indices.size(); i += 3) {
                // All shoreline decisions must agree across the entire triangle.
                const auto &a = mesh->vertices.at(mesh->indices[i]).joints;
                for (size_t j = 1; j < 3; ++j) {
                    const auto &b = mesh->vertices.at(mesh->indices[i + j]).joints;
                    require(a.z == b.z && a.w == b.w, "shore rejection can stretch a partially hidden triangle");
                }
                const float x = a.z * (4.f / 65535), z = -float(a.w) * (4.f / 65535);
                require(x > 0 && x < 4 && z < 0 && z > -4, "shore root must lie inside the terrain tile");
            }
        for (int species = 0; species < 5; ++species) {
            auto near = groundcoverMesh(species, true, {}), far = groundcoverMesh(species, false, {});
            require(near->indices.size() > far->indices.size(), "plant detail must drop at the distant LOD");
            for (const auto &mesh : {near, far}) {
                for (const auto &v : mesh->vertices) {
                    require(std::isfinite(glm::length(v.normal)) && std::abs(glm::length(v.normal) - 1) < .001f,
                            "curved plant surface produced an invalid normal");
                    require(v.uv.x >= 0 && v.uv.x <= 1 && v.uv.y >= 0 && v.uv.y <= 1,
                            "plant surface escaped its texture atlas");
                }
                for (size_t i = 0; i < mesh->indices.size(); i += 3) {
                    auto a = mesh->vertices.at(mesh->indices[i]).position;
                    auto b = mesh->vertices.at(mesh->indices[i + 1]).position;
                    auto c = mesh->vertices.at(mesh->indices[i + 2]).position;
                    require(glm::length(glm::cross(b - a, c - a)) > 1e-9f,
                            "collapsed tip/pole submitted a degenerate plant triangle");
                }
            }
            require(glm::length(near->maximum - far->maximum) < .04f &&
                        glm::length(near->minimum - far->minimum) < .04f,
                    "plant LODs changed the overall silhouette");
        }
        auto card = readTexture(std::string(argv[1]) + "/pine-card.png");
        cutoutMipmaps(*card);
        auto coverage = [](const auto &pixels) {
            size_t count = 0;
            for (size_t i = 3; i < pixels.size(); i += 4)
                count += pixels[i] >= 90;
            return double(count) / (pixels.size() / 4);
        };
        double baseCoverage = coverage(card->rgba);
        require(card->mipmaps.size() >= 8 && baseCoverage > .02, "tree billboard lacks cutout mipmaps");
        for (const auto &mip : card->mipmaps)
            if (mip.size() >= 16 * 16 * 4)
                require(std::abs(coverage(mip) - baseCoverage) < .04, "tree canopy disappears in distant mipmaps");
        auto tree = readYms(std::string(argv[1]) + "/pine_lod0.yms");
        Mesh reference = *tree;
        reference.picking.reset();
        for (int i = 0; i < 120; ++i) {
            float angle = i * .618f;
            Ray ray;
            ray.origin = {std::sin(angle) * 15, 1 + (i % 20) * .6f, std::cos(angle) * 15};
            ray.direction = glm::normalize(glm::vec3(0, ray.origin.y, 0) - glm::vec3(ray.origin));
            float accelerated = 0, linear = 0;
            bool a = intersect(*tree, ray, 0, 40, accelerated), b = intersect(reference, ray, 0, 40, linear);
            require(a == b && (!a || std::abs(accelerated - linear) < .0002f),
                    "BVH differs from triangle picking reference");
        }
        Camera c;
        c.position = {8294817.32, 10, 4192817.91};
        auto projection = c.projection();
        auto depthAt = [&](float distance) {
            auto clip = projection * glm::vec4(0, 0, -distance, 1);
            return clip.z / clip.w;
        };
        require(std::abs(depthAt(c.nearPlane) - 1) < 1e-5 && std::abs(depthAt(c.farPlane)) < 1e-7,
                "main-view reversed depth endpoints changed");
        require(depthAt(4000) > depthAt(4000.01f), "distant water/terrain separation lost float depth precision");
        for (float distance : {.1f, 10.f, 1000.f, 8000.f}) {
            float restored = c.nearPlane * c.farPlane / (c.nearPlane + depthAt(distance) * (c.farPlane - c.nearPlane));
            require(std::abs(restored - distance) < std::max(.00001f, distance * 1e-5f),
                    "water/fog depth reconstruction diverged from projection");
        }
        auto ray = c.ray(.5, .5);
        require(glm::length(ray.direction - glm::vec3(0, 0, -1)) < .0001f, "camera ray direction");
        require(sphereVisible(c.viewProjection(), {0, 0, -10}, 1) && !sphereVisible(c.viewProjection(), {0, 0, 10}, 1),
                "frustum classification");
        std::cout << "Loaded " << count << " YMS assets, " << animated
                  << " skeletons; skinning, bounds and camera checks passed\n";
        return 0;
    } catch (const std::exception &e) {
        std::cerr << e.what() << '\n';
        return 1;
    }
}
