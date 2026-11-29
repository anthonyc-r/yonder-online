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
        outfit.worn[2].dye=1;
        const auto dyed=assembly.assemble(base,&outfit);
        require(dyed[0].color==base.color && dyed[1].color==glm::vec4(.22f,.38f,.85f,1.f),"Dye must tint only the garment");
        outfit.worn[2].dye=0;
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
            require(triangles<=19000,"Complete outfit exceeds its triangle budget");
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
        {
            const auto guard=model("guard");
            require(!guard->bones.empty() && guard->bones.size()<=16,"Guard needs a compact articulated rig");
            const auto pose=[&](const char* clip,float time) {
                const auto bones=animate(*guard,clip,time);
                std::vector<glm::vec3> points;
                for(const auto& vertex:guard->vertices) {
                    glm::vec4 point(0);float weight=0;
                    for(int joint=0;joint<4;++joint) {
                        point+=bones[vertex.joints[joint]]*glm::vec4(vertex.position,1)*vertex.weights[joint];
                        weight+=vertex.weights[joint];
                    }
                    require(std::abs(weight-1)<.001f,"Guard has an unweighted surface");
                    points.emplace_back(point);
                }
                return points;
            };
            const auto idle=pose("idle",0),start=pose("walk",0),end=pose("walk",.95f);
            float travel[2]={0,0};
            for(size_t i=0;i<idle.size();++i) {
                require(glm::length(start[i]-end[i])<.0001f,"Guard walk does not loop cleanly");
            }
            float lookout=0;
            for(int sample=0;sample<=240;++sample) {
                const float time=7.6f*sample/240;
                const auto resting=pose("idle",time);
                const auto bones=animate(*guard,"idle",time);
                const glm::vec4 grip(guard->bones[12].position,1);
                require(glm::length(glm::vec3(bones[2]*grip-bones[12]*grip))<.0001f,
                        "Guard idle loses its spear grip");
                for(size_t i=0;i<idle.size();++i) {
                    require(resting[i].y>-.003f,"Guard idle penetrates ground");
                    if(idle[i].y<.08f && idle[i].x>-.2f)
                        require(glm::length(resting[i]-idle[i])<.001f,"Idle guard slides a planted boot");
                    if(idle[i].y>1.62f && idle[i].x>-.2f)
                        lookout=std::max(lookout,glm::length(resting[i]-idle[i]));
                }
            }
            require(lookout>.004f && lookout<.045f,"Guard idle lacks restrained lookout motion");
            // Four subdivisions per exported interval include interpolation,
            // toe-off, landing and the final interval before the loop seam.
            for(int sample=0;sample<=192;++sample) {
                const float time=.95f*sample/192;
                const auto walking=pose("walk",time);
                const auto bones=animate(*guard,"walk",time);
                const glm::vec4 grip(guard->bones[2].position,1);
                require(glm::length(glm::vec3(bones[2]*grip-bones[0]*grip))<.0001f,
                        "Guard spear slides through its closed grip");
                float sole[2]={100,100};
                for(size_t i=0;i<idle.size();++i) {
                    require(walking[i].y>-.003f,"Guard walk pushes a boot or spear through the ground");
                    if(idle[i].y<.08f && idle[i].x>-.2f) {
                        const int leg=idle[i].x>.035f;
                        travel[leg]=std::max(travel[leg],std::abs(walking[i].z-idle[i].z));
                        sole[leg]=std::min(sole[leg],walking[i].y);
                    }
                }
                require(std::min(sole[0],sole[1])<.003f,"Guard walk floats both feet above the ground");
            }
            require(travel[0]>.12f && travel[1]>.12f,"Guard walk leaves a leg static");
            require(std::any_of(guard->animations.begin(),guard->animations.end(),
                [](const auto& clip){return clip.name=="run";}),"Guard pursuit lacks a running gait");
            float aerialClearance=0;
            for(int sample=0;sample<=480;++sample) {
                const float time=.62f*sample/480;
                const auto running=pose("run",time);
                const auto bones=animate(*guard,"run",time);
                for(int hip:{3,6})for(int joint=hip;joint<hip+2;++joint) {
                    const auto a=glm::vec3(bones[joint]*glm::vec4(guard->bones[joint].position,1));
                    const auto b=glm::vec3(bones[joint+1]*glm::vec4(guard->bones[joint+1].position,1));
                    const float length=glm::length(guard->bones[joint].position-guard->bones[joint+1].position);
                    require(std::abs(glm::length(a-b)-length)<.002f,"Guard run stretches a limb between keys");
                }
                const glm::vec4 grip(guard->bones[2].position,1);
                require(glm::length(glm::vec3(bones[2]*grip-bones[0]*grip))<.0001f,
                        "Guard loses spear grip while running");
                float floor=1e6f;
                for(const auto& point:running)floor=std::min(floor,point.y);
                require(floor>-.003f,"Running guard penetrates the ground");
                aerialClearance=std::max(aerialClearance,floor);
            }
            require(aerialClearance>.025f && aerialClearance<.2f,"Guard run has no controlled aerial phase");
            require(guard->bones.size()==14 && std::any_of(guard->animations.begin(),guard->animations.end(),
                [](const auto& clip){return clip.name=="attack";}),"Guard requires a spear arm and attack clip");
            float thrust=0;
            for(int sample=0;sample<=480;++sample) {
                const float time=.95f*sample/480;
                const auto bones=animate(*guard,"attack",time,false);
                const auto points=pose("attack",time);
                const glm::vec4 grip(guard->bones[12].position,1);
                require(glm::length(bones[2]*grip-bones[12]*grip)<.0001f,"Guard thrust loses its spear grip");
                thrust=std::max(thrust,(bones[12]*grip).z-grip.z);
                for(int joint:{10,11}) {
                    const auto a=glm::vec3(bones[joint]*glm::vec4(guard->bones[joint].position,1));
                    const auto b=glm::vec3(bones[joint+1]*glm::vec4(guard->bones[joint+1].position,1));
                    const float length=glm::length(guard->bones[joint].position-guard->bones[joint+1].position);
                    require(std::abs(glm::length(a-b)-length)<.002f,"Guard spear thrust stretches its arm");
                }
                for(size_t i=0;i<idle.size();++i) {
                    require(points[i].y>-.003f,"Guard attack penetrates the ground");
                    if(idle[i].y<.08f && idle[i].x>-.2f)
                        require(glm::length(points[i]-idle[i])<.0001f,"Guard attack slides a planted boot");
                }
            }
            require(thrust>.25f && thrust<.34f,"Guard spear thrust is missing or overextended");
            const auto running=animate(*guard,"run",.12f*.62f);
            for(int hip:{3,6}) {
                const glm::vec3 a=running[hip]*glm::vec4(guard->bones[hip].position,1);
                const glm::vec3 b=running[hip+1]*glm::vec4(guard->bones[hip+1].position,1);
                const glm::vec3 c=running[hip+2]*glm::vec4(guard->bones[hip+2].position,1);
                const float straightZ=a.z+(c.z-a.z)*(b.y-a.y)/(c.y-a.y);
                require(b.z>straightZ+.025f,"Human guard knee bends backwards like an animal hock");
            }
            require(model("guard_corpse")->bones.empty(),"Walking rig leaked onto the guard corpse");
            const auto tower=model("watchtower");
            require(tower->indices.size()/3<6000,"Tower repair exceeded its triangle budget");
            for(int axis:{0,2})for(int sign:{-1,1})for(float side:{-2.f,-1.f,1.f,2.f})
                for(float height:{4.2f,6.8f,8.6f,10.2f}) {
                    Ray ray;ray.origin={0,height,0};ray.origin[axis]=sign*4.5;ray.origin[2-axis]=side;
                    ray.direction=glm::vec3(0);ray.direction[axis]=-float(sign);float distance=0;
                    require(intersect(*tower,ray,0,1.45f,distance),"Tower facade still has an open wall span");
                }
        }
        // These shipped rigs were fitted to their animated first pose, whose
        // scale differs from the bind mesh. Stopping (or an absent action)
        // must keep that visible scale, and must not walk on the spot.
        for (const char* species : {"deer"}) {
            auto animal = model(species);
            require(!animal->bones.empty(), "Animal regression requires a skinned model");
            // Retain compatibility coverage even though reviewed replacements
            // now ship explicit idle/walk/run instead of the old move-only GLBs.
            const auto walk=std::find_if(animal->animations.begin(),animal->animations.end(),
                [](const auto& clip){return clip.name=="walk";});
            require(walk!=animal->animations.end(),"Detailed animal walk is missing");
            auto legacyMovement=*walk;legacyMovement.name="move";
            animal->animations={legacyMovement};
            auto move = animate(*animal, "move", 0);
            require(animate(*animal, "idle", 0) == move && animate(*animal, "idle", 17) == move,
                    "Idle animal reverted to a differently scaled bind pose or kept walking");
            require(animate(*animal, "attack", .2f, false) == move,
                    "Missing animal action reverted to a differently scaled bind pose");
            for (float time : {.0f, .2f, .7f})
                require(animate(*animal, "walk", time) == animate(*animal, "move", time),
                        "Animal walk lost its movement clip");
            const auto& movement=animal->animations.front();
            require(movement.tracks.front().keys.size()>=97,"Animal contact bake is missing");
            // Exercise the actual runtime sampler between its contact keys.
            // Checking only keyframes previously missed deep paw penetration.
            for(int sample=0;sample<=960;++sample) {
                const auto bones=animate(*animal,"walk",movement.duration*sample/960);
                float floor=1e6f;
                for(const auto& vertex:animal->vertices) {
                    glm::vec4 point(0);
                    for(int joint=0;joint<4;++joint)if(vertex.weights[joint]>0)
                        point+=bones[vertex.joints[joint]]*glm::vec4(vertex.position,1)*vertex.weights[joint];
                    require(std::isfinite(point.y),"Animal contact solve is nonfinite");
                    floor=std::min(floor,point.y);
                }
                require(floor>-.002f,"Animal paw penetrates the ground between keys");
                require(floor<.003f,"Walking animal floats without a support foot");
            }
            const auto endpoint=animate(*animal,"walk",movement.duration,false);
            for(size_t joint=0;joint<move.size();++joint)
                for(int column=0;column<4;++column)
                    require(glm::length(move[joint][column]-endpoint[joint][column])<.0001f,
                            "Animal movement loop has a discontinuity");
            auto explicitIdle = animal->animations.front();
            explicitIdle.name = "idle";
            // Make the explicit resting scale distinct so this checks that
            // an authored idle is preferred over the compatibility fallback.
            for (auto& track : explicitIdle.tracks)
                for (auto& key : track.keys) key.scale *= .9f;
            animal->animations.push_back(explicitIdle);
            require(animate(*animal, "idle", 0) != move,
                    "Authored animal idle was replaced by the movement fallback");
        }
        // Review the new wildlife through the same skinning path as live
        // animals. A valid rig must move all four feet without deforming the
        // torso or changing size when the animal stops.
        for (const char* species : {"camel", "reindeer", "tapir", "bear", "deer", "horse", "wolf", "dog", "rabbit"}) {
            const auto animal=model(species);
            const auto check=[&](bool value,const char* message) {
                if(!value)throw std::runtime_error(std::string(species)+": "+message);
            };
            check(!animal->bones.empty(),"missing live animal rig");
            check(animal->bones.size()==16,"quadruped requires body, neck, head, tail and four articulated legs");
            const auto clip=[&](const char* name)->const Animation& {
                const auto found=std::find_if(animal->animations.begin(),animal->animations.end(),
                    [&](const auto& animation){return animation.name==name;});
                check(found!=animal->animations.end(),"missing explicit idle or walk clip");
                return *found;
            };
            const auto& idle=clip("idle");
            const auto& walk=clip("walk");
            const auto& run=clip("run");
            const auto& attack=clip("attack");
            for(const auto& vertex:animal->vertices) {
                float sum=0;
                for(int joint=0;joint<4;++joint) {
                    const float weight=vertex.weights[joint];
                    check(std::isfinite(weight) && weight>=0 && weight<=1,"invalid skin weight");
                    check(weight==0 || vertex.joints[joint]<animal->bones.size(),"invalid weighted joint");
                    sum+=weight;
                }
                check(std::abs(sum-1)<.001f,"skin weights do not sum to one");
            }
            const auto posed=[&](const char* name,float time) {
                const auto bones=animate(*animal,name,time);
                for(const auto& bone:bones)for(int column=0;column<4;++column)for(int row=0;row<4;++row)
                    check(std::isfinite(bone[column][row]),"nonfinite animation matrix");
                std::vector<glm::vec3> points;
                points.reserve(animal->vertices.size());
                for(const auto& vertex:animal->vertices) {
                    glm::vec4 point(0);
                    for(int joint=0;joint<4;++joint)if(vertex.weights[joint]>0)
                        point+=bones[vertex.joints[joint]]*glm::vec4(vertex.position,1)*vertex.weights[joint];
                    points.emplace_back(point);
                }
                return points;
            };
            const auto neutral=posed("idle",0);
            for(const auto* movement:{&idle,&walk,&run,&attack}) {
                for(int sample=0;sample<=480;++sample) {
                    const auto moving=posed(movement->name.c_str(),movement->duration*sample/480);
                    const auto bones=animate(*animal,movement->name,movement->duration*sample/480);
                    for(int hip:{4,7,10,13})for(int joint=hip;joint<hip+2;++joint) {
                        const auto a=glm::vec3(bones[joint]*glm::vec4(animal->bones[joint].position,1));
                        const auto b=glm::vec3(bones[joint+1]*glm::vec4(animal->bones[joint+1].position,1));
                        const float length=glm::length(animal->bones[joint].position-animal->bones[joint+1].position);
                        check(std::abs(glm::length(a-b)-length)<.001f,"gait stretches a limb between exported keys");
                    }
                    float floor=1e6f;
                    for(const auto& point:moving)floor=std::min(floor,point.y);
                    check(floor>-.003f,"paw penetrates ground between exported keys");
                    if(movement!=&run)check(floor<.003f,"planted action floats without a supporting foot");
                }
                const auto first=animate(*animal,movement->name,0,false);
                const auto last=animate(*animal,movement->name,movement->duration,false);
                for(size_t joint=0;joint<first.size();++joint)
                    for(int column=0;column<4;++column)
                        check(glm::length(first[joint][column]-last[joint][column])<.0001f,"gait loop seam is open");
            }
            glm::vec3 low(1e6f),high(-1e6f);
            for(const auto& point:neutral) {low=glm::min(low,point);high=glm::max(high,point);}
            const auto extent=high-low,centre=(high+low)*.5f;
            const auto strike=posed("attack",attack.duration*.39f);
            const auto recovered=posed("attack",attack.duration);
            float strikeTravel=0;
            for(size_t vertex=0;vertex<neutral.size();++vertex) {
                strikeTravel=std::max(strikeTravel,glm::length(strike[vertex]-neutral[vertex]));
                check(glm::length(recovered[vertex]-neutral[vertex])<.001f,"attack does not recover to neutral");
            }
            check(strikeTravel>extent.y*.025f,"animal attack is a static idle fallback");
            const bool camel=std::string(species)=="camel";
            const bool tapir=std::string(species)=="tapir";
            check(std::abs(low.y)<.015f,"neutral feet do not meet the ground");
            const std::string name=species;
            const float expectedHeight=camel?2.2f:tapir?.88f:name=="reindeer"?1.79f:name=="bear"?1.4f:
                name=="deer"?1.5f:name=="horse"?1.9f:name=="wolf"?.85f:name=="dog"?.65f:.4f;
            check(extent.y>expectedHeight*.95f && extent.y<expectedHeight*1.05f &&
                  extent.z>expectedHeight*.6f && extent.z<expectedHeight*2.2f &&
                  extent.x>expectedHeight*.12f && extent.x<expectedHeight*.9f,
                  "neutral body is outside the reviewed species scale range");
            float idleMotion=0;
            for(float phase:{.23f,.61f,2.37f}) {
                const auto resting=posed("idle",phase*idle.duration);
                for(size_t vertex=0;vertex<neutral.size();++vertex) {
                    const float movement=glm::length(resting[vertex]-neutral[vertex]);
                    idleMotion=std::max(idleMotion,movement);
                    // Antlers make the reindeer's full bounds unusually tall;
                    // a height-only mask also selects the bending lower shin.
                    float footWeight=0;
                    for(int influence=0;influence<4;++influence) {
                        const auto joint=animal->vertices[vertex].joints[influence];
                        if(joint==6 || joint==9 || joint==12 || joint==15)
                            footWeight+=animal->vertices[vertex].weights[influence];
                    }
                    if(footWeight>.95f || neutral[vertex].y<std::min(.015f,extent.y*.03f))
                        check(movement<.002f,"animal idle moves a planted paw");
                }
            }
            check(idle.duration>4 && idleMotion>extent.y*.003f && idleMotion<extent.y*.09f,
                  "animal idle lacks restrained breathing/look motion");
            std::array<size_t,4> feet{};
            std::array<float,4> movement{};
            size_t torso=0;
            const auto centralTorso=[&](glm::vec3 point) {
                // The full silhouette includes the projecting head/neck, so
                // its longitudinal centre cuts through the front legs. Sample
                // the abdomen behind them, between the two pairs of limbs.
                return point.y>low.y+extent.y*.40f && point.y<low.y+extent.y*.85f &&
                       point.z>centre.z-extent.z*.19f && point.z<centre.z-extent.z*.04f;
            };
            const auto rigidTorso=[&](size_t vertex) {
                if(!centralTorso(neutral[vertex]))return false;
                // Stocky species have upper legs inside the abdomen's bounding
                // box. Their shoulder/hip blends should bend; the central body
                // surface must remain rigid independently of those blends.
                float body=0;
                for(int joint=0;joint<4;++joint)
                    if(animal->vertices[vertex].joints[joint]==0)body+=animal->vertices[vertex].weights[joint];
                return body>.999f;
            };
            for(size_t vertex=0;vertex<neutral.size();++vertex) {
                const auto& point=neutral[vertex];
                if(point.y<low.y+extent.y*.22f)
                    ++feet[(point.x>centre.x?1:0)+(point.z>centre.z?2:0)];
                if(rigidTorso(vertex))++torso;
            }
            check(torso>0,"missing central torso surface");
            for(float phase:{.125f,.375f,.625f,.875f}) {
                const auto moving=posed("walk",phase*walk.duration);
                glm::vec3 bodyMotion(0);
                for(size_t vertex=0;vertex<neutral.size();++vertex)
                    if(rigidTorso(vertex))bodyMotion+=moving[vertex]-neutral[vertex];
                bodyMotion/=float(torso);
                check(std::abs(bodyMotion.y)<extent.y*.10f && glm::length(glm::vec2(bodyMotion.x,bodyMotion.z))<.005f,
                      "walk drags or excessively bobs the torso");
                for(size_t vertex=0;vertex<neutral.size();++vertex) {
                    const auto& point=neutral[vertex];
                    const float distance=glm::length(moving[vertex]-point);
                    if(point.y<low.y+extent.y*.22f) {
                        auto& travel=movement[(point.x>centre.x?1:0)+(point.z>centre.z?2:0)];
                        travel=std::max(travel,distance);
                    }
                    if(rigidTorso(vertex))
                        check(glm::length(moving[vertex]-point-bodyMotion)<.01f,"walk deforms the central torso");
                }
            }
            for(size_t foot=0;foot<feet.size();++foot) {
                check(feet[foot]>0,"missing one of the four grounded feet");
                check(movement[foot]>extent.y*.025f,"walk leaves a foot stationary");
            }
            const auto carcass=model((std::string(species)+"_carcass").c_str());
            check(carcass->bones.empty() && carcass->animations.empty(),"carcass still has a live rig");
            const auto deadExtent=carcass->maximum-carcass->minimum;
            check(std::abs(carcass->minimum.y)<.015f,"carcass does not meet the ground");
            check(deadExtent.x>extent.y*.50f && deadExtent.y<extent.y*.85f &&
                  deadExtent.z>extent.z*.70f && deadExtent.z<extent.z*1.25f,
                  "carcass does not lie on its side at the live animal's scale");
            // The carcass uses the same skin with relaxed joints. Compare
            // local proportions so bent legs or antlers need not retain the
            // standing bounding box, while a vertically squashed copy fails.
            check(carcass->vertices.size()==animal->vertices.size() && carcass->indices==animal->indices,
                  "carcass no longer shares the live animal's surface topology");
            size_t edges=0,preservedEdges=0;
            for(size_t triangle=0;triangle<animal->indices.size();triangle+=3)
                for(size_t edge=0;edge<3;++edge) {
                    const auto a=animal->indices[triangle+edge],b=animal->indices[triangle+(edge+1)%3];
                    const float before=glm::length(neutral[a]-neutral[b]);
                    if(before<.0001f)continue;
                    const float after=glm::length(carcass->vertices[a].position-carcass->vertices[b].position);
                    ++edges;
                    if(after>before*.9f && after<before*1.1f)++preservedEdges;
                }
            check(edges>0 && preservedEdges>edges*.90f,"carcass squashes or stretches the animal's surface");
            float torsoGround=1e6f;
            for(size_t vertex=0;vertex<neutral.size();++vertex)
                if(centralTorso(neutral[vertex]))torsoGround=std::min(torsoGround,carcass->vertices[vertex].position.y);
            check(torsoGround<.08f,"carcass torso floats above its supporting legs or antlers");
        }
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
        for (int species = 0; species < groundcoverKindCount; ++species) {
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
        std::set<size_t> flowerShapes;
        float shortestFlower = 10, tallestFlower = 0;
        for (int kind : wildflowerKinds) {
            auto flower = groundcoverMesh(kind, true, {}), repeated = groundcoverMesh(kind, true, {});
            require(flower->indices == repeated->indices && flower->vertices.size() == repeated->vertices.size(),
                    "wildflower topology depends on construction order");
            for (size_t i = 0; i < flower->vertices.size(); ++i) {
                const auto &a = flower->vertices[i], &b = repeated->vertices[i];
                require(a.position == b.position && a.normal == b.normal && a.uv == b.uv && a.color == b.color,
                        "wildflower geometry or pigment is nondeterministic");
            }
            require(!flower->crawlPaths.empty(), "wildflower foliage lost insect attachment surfaces");
            // The tallest poppy has a 69 cm stem plus its curled cup, reaching 86 cm.
            require(flower->minimum.y >= -.001f && flower->maximum.y < .9f &&
                    glm::length(glm::vec2(flower->maximum.x, flower->maximum.z)) < .8f,
                    "wildflower escaped its meadow clump bounds");
            flowerShapes.insert(flower->indices.size());
            shortestFlower = std::min(shortestFlower, flower->maximum.y);
            tallestFlower = std::max(tallestFlower, flower->maximum.y);
        }
        require(flowerShapes.size() == wildflowerKinds.size() && tallestFlower > shortestFlower * 2,
                "wildflower species lost their distinct forms and heights");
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
            uint32_t acceleratedTriangle=0, linearTriangle=0;
            bool a = intersect(*tree, ray, 0, 40, accelerated, &acceleratedTriangle),
                 b = intersect(reference, ray, 0, 40, linear, &linearTriangle);
            require(a == b && (!a || std::abs(accelerated - linear) < .0002f),
                    "BVH differs from triangle picking reference");
            require(!a || acceleratedTriangle==linearTriangle,
                    "BVH returned a reordered triangle rather than the original mesh triangle");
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
