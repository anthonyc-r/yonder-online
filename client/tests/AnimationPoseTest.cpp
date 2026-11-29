#include "render/RenderTypes.h"
#include <iostream>
#include <stdexcept>
#include <chrono>
#include <algorithm>
#include <array>
#include <cmath>
using namespace yonder::graphics;
static void require(bool ok,const char* message) {if(!ok)throw std::runtime_error(message);}
static float error(const glm::mat4& a,const glm::mat4& b) {
    float maximum=0;
    for(int c=0;c<4;++c)for(int r=0;r<4;++r)maximum=std::max(maximum,std::abs(a[c][r]-b[c][r]));
    return maximum;
}
static glm::vec3 skinPoint(const Vertex& vertex,const std::vector<glm::mat4>& pose) {
    glm::vec4 point(0);
    for(int joint=0;joint<4;++joint)if(vertex.weights[joint]>0)
        point+=pose[vertex.joints[joint]]*glm::vec4(vertex.position,1)*vertex.weights[joint];
    return glm::vec3(point);
}
static std::array<float,2> shoulderElevations(const Mesh& mesh,const std::vector<glm::mat4>& skin) {
    const auto chest=skin[11]*glm::inverse(mesh.bones[11].inverseBind);
    std::array<float,2> elevations{};
    for(int side=0;side<2;++side) {
        const int shoulder=12+side*4,arm=shoulder+1;
        const auto anchor=skin[shoulder]*glm::inverse(mesh.bones[shoulder].inverseBind);
        const auto end=skin[arm]*glm::inverse(mesh.bones[arm].inverseBind);
        const auto direction=glm::inverse(glm::mat3(chest))*glm::vec3(end[3]-anchor[3]);
        elevations[side]=glm::degrees(std::asin(std::clamp(direction.y/glm::length(direction),-1.f,1.f)));
    }
    return elevations;
}
int main(int argc,char** argv) {
    try {
        require(argc==2,"Asset directory required");
        auto body=readYms(std::string(argv[1])+"/player.yms");
        require(body->bones.size()==24 && body->bones[12].parent==11 && body->bones[16].parent==11,
                "Native shoulder regression requires the player skeleton");
        const auto playerDuration=[&](const char* name) {
            for(const auto& clip:body->animations)if(clip.name==name)return clip.duration;
            throw std::runtime_error("Missing player posture clip");
        };
        const auto checkShoulders=[&](const std::vector<glm::mat4>& skin,const char* context) {
            const auto elevations=shoulderElevations(*body,skin);
            for(const auto angle:elevations)if(!std::isfinite(angle) || angle < -22.f || angle > -9.f)
                throw std::runtime_error(std::string(context)+": player shoulder is raised or over-depressed: "+std::to_string(angle)+" degrees");
            return elevations;
        };
        // The generated idle formerly raised the clavicles by 13-19 degrees,
        // while walking held them near -16. Starting to move then dropped the
        // shoulders by 7-9cm. Measure chest-relative posture, independent of
        // breathing/root height, across the actual shipped clips.
        std::array<std::array<float,2>,2> shoulderMeans{};
        for(int clip=0;clip<2;++clip) {
            const char* name=clip==0?"idle":"walk";
            for(int frame=0;frame<=120;++frame) {
                const auto angles=checkShoulders(animate(*body,name,playerDuration(name)*frame/120.f,false),name);
                for(int side=0;side<2;++side)shoulderMeans[clip][side]+=angles[side]/121.f;
            }
        }
        for(int side=0;side<2;++side)
            require(std::abs(shoulderMeans[0][side]-shoulderMeans[1][side])<3.f,"Idle/walk shoulder posture differs by more than three degrees");
        // Idle clocks and distance-driven gait phases are independent. Cover
        // their cross-product and the same local-TRS blending used at runtime.
        for(float idlePhase:{0.f,.17f,.49f,.83f,1.f})
            for(float walkPhase:{0.f,.11f,.37f,.71f,.97f}) {
                const auto target=sampleAnimationPose(*body,"walk",walkPhase*playerDuration("walk"),false);
                for(float weight:{0.f,.25f,.5f,.75f,1.f})
                    checkShoulders(animate(*body,"idle",idlePhase*playerDuration("idle"),false,&target,weight),"Idle/walk transition");
            }
        std::cout<<"Player clavicle means idle="<<shoulderMeans[0][0]<<","<<shoulderMeans[0][1]
                 <<" walk="<<shoulderMeans[1][0]<<","<<shoulderMeans[1][1]<<" degrees; 125 phase/blend combinations\n";
        for(const auto& clip:body->animations)for(float fraction:{0.f,.31f,.89f,1.f}) {
            const auto local=sampleAnimationPose(*body,clip.name,clip.duration*fraction,false);
            const auto expected=animate(*body,clip.name,clip.duration*fraction,false);
            const auto target=animate(*body,"unavailable",0,true,&local,1);
            require(target.size()==expected.size(),"Target lost joints");
            for(size_t i=0;i<expected.size();++i)
                require(error(expected[i],target[i])<1e-5f,"Local target does not reproduce the sampled pose");
        }
        // Exercise the shipped gait at endpoints and between baked keys. These
        // regressions caught the original 18/42cm loop pops and floating soles.
        for(const auto& clip:body->animations) {
            const bool grounded=clip.name=="idle" || clip.name=="walk" || clip.name=="craft" || clip.name=="attack";
            const bool periodic=(grounded && clip.name!="attack") || clip.name=="run" || clip.name=="swim_idle" || clip.name=="swim";
            if(periodic) {
                const auto first=animate(*body,clip.name,0,false),last=animate(*body,clip.name,clip.duration,false);
                for(const auto& vertex:body->vertices)
                    require(glm::length(skinPoint(vertex,first)-skinPoint(vertex,last))<.001f,"Gait loop pops at its boundary");
            }
            if(grounded || clip.name=="run")for(int frame=0;frame<=120;++frame) {
                const auto pose=animate(*body,clip.name,clip.duration*frame/120.f,false);
                float sole=100;
                for(const auto& vertex:body->vertices)if(vertex.position.y<.09f)
                    sole=std::min(sole,skinPoint(vertex,pose).y);
                if(sole<-.004f || (grounded && sole>.012f)) {
                    std::cerr<<clip.name<<" frame="<<frame<<" sole="<<sole<<'\n';
                    throw std::runtime_error("Support foot lost ground contact");
                }
            }
            if(clip.name=="idle")for(float fraction:{0.f,.5f,.9f}) {
                const auto pose=animate(*body,clip.name,clip.duration*fraction,false);
                for(int side:{-1,1}) {
                    float back=100,front=-100;
                    for(const auto& vertex:body->vertices)if(vertex.position.y<.13f && vertex.position.x*side>0) {
                        const auto point=skinPoint(vertex,pose);back=std::min(back,point.z);front=std::max(front,point.z);
                    }
                    float heel=100,toes=100;
                    for(const auto& vertex:body->vertices)if(vertex.position.y<.13f && vertex.position.x*side>0) {
                        const auto point=skinPoint(vertex,pose);
                        if(point.z<back+(front-back)*.25f)heel=std::min(heel,point.y);
                        if(point.z>back+(front-back)*.75f)toes=std::min(toes,point.y);
                    }
                    require(heel<.03f && toes<.03f,"Idle feet balance on heels or toes instead of resting flat");
                }
            }
        }
        // Individually grounded clips can penetrate when local transforms are
        // blended (the bear's rear paw previously reached -13.68mm). Exercise
        // actual shipped actors and all intermediate gait weights, measuring
        // every vertex rather than trusting the cached support subset itself.
        for(const std::string key:{"player","guard","bear","deer","horse","wolf","dog","rabbit","camel","reindeer","tapir"}) {
            const auto mesh=key=="player"?body:readYms(std::string(argv[1])+"/model_"+key+".yms");
            require(!mesh->groundSupport.empty() && mesh->groundSupport.size()<mesh->vertices.size(),"Missing compact contact sample cache");
            const auto duration=[&](const char* name) {
                for(const auto& clip:mesh->animations)if(clip.name==name)return clip.duration;
                throw std::runtime_error("Missing actor transition clip");
            };
            float maximumLift=0;
            const auto checkContact=[&](std::vector<glm::mat4> matrices,const std::string& context) {
                const auto raw=matrices;
                float floor=100;
                for(const auto& v:mesh->vertices)floor=std::min(floor,skinPoint(v,matrices).y);
                if(-floor>maximumBlendContactLift+.0001f)
                    throw std::runtime_error(key+": "+context+" floor="+std::to_string(floor)+
                        " exceeds the explicit contact correction cap");
                const float lift=liftPenetratingPose(*mesh,matrices);
                maximumLift=std::max(maximumLift,lift);
                for(const auto& v:mesh->vertices)
                    if(skinPoint(v,matrices).y<-.003f)
                        throw std::runtime_error(key+": blended contact samples missed a penetrating surface");
                if(floor>=0)require(lift==0 && raw==matrices,"Contact correction lowered an aerial pose or added hover");
                for(size_t bone=0;bone<matrices.size();++bone) {
                    auto expected=raw[bone];expected[3][1]+=lift;
                    require(error(expected,matrices[bone])<1e-6f,"Contact correction distorted the pose instead of translating it");
                }
                return std::pair(floor,lift);
            };
            for(int pair=0;pair<3;++pair)for(int frame=0;frame<=192;++frame)for(int step=1;step<10;++step) {
                const char* from=pair==0?"walk":"idle";
                const char* to=pair==1?"walk":"run";
                const float phase=frame/192.f,weight=step*.1f;
                const auto target=sampleAnimationPose(*mesh,to,phase*duration(to));
                const auto measured=checkContact(animate(*mesh,from,phase*duration(from),true,&target,weight),
                    std::string(from)+"/"+to+" phase="+std::to_string(phase)+" weight="+std::to_string(weight));
                if(key=="bear" && pair==0 && frame==168 && step==8)
                    require(measured.first<-.013f && measured.second>.013f,"Bear mixed-gait penetration fixture no longer exercises the regression");
            }
            // Starts/stops can fade an already mixed walk/run pose toward idle.
            // This exercises the actual nested local-TRS composition, which
            // cannot be reduced to a blend of its final skin matrices.
            for(int frame=0;frame<96;++frame)for(float runWeight:{.25f,.5f,.75f}) {
                const float phase=frame/96.f;
                auto gait=sampleAnimationPose(*mesh,"walk",phase*duration("walk"));
                const auto run=sampleAnimationPose(*mesh,"run",phase*duration("run"));
                for(size_t joint=0;joint<gait.size();++joint) {
                    gait[joint].position=glm::mix(gait[joint].position,run[joint].position,runWeight);
                    gait[joint].rotation=glm::slerp(gait[joint].rotation,run[joint].rotation,runWeight);
                    gait[joint].scale=glm::mix(gait[joint].scale,run[joint].scale,runWeight);
                }
                for(float idleWeight:{.25f,.5f,.75f})
                    checkContact(animate(*mesh,"idle",phase*duration("idle"),true,&gait,idleWeight),
                        "idle/mixed gait phase="+std::to_string(phase));
            }
            auto matrices=animate(*mesh,"walk",.375f*duration("walk"));
            const auto started=std::chrono::steady_clock::now();
            for(int repeat=0;repeat<1000;++repeat) {auto copy=matrices;liftPenetratingPose(*mesh,copy);}
            const double microseconds=std::chrono::duration<double,std::micro>(std::chrono::steady_clock::now()-started).count()/1000;
            std::cout<<key<<" contact samples="<<mesh->groundSupport.size()<<" max blend lift="<<maximumLift
                     <<"m mean correction="<<microseconds<<"us\n";
        }
        // Matrix interpolation collapses the limb halfway through a large turn.
        // Local quaternion interpolation must retain orthogonal unit axes and
        // the child joint's distance from its parent at every blend weight.
        Mesh rig;rig.bones.resize(2);rig.bones[1].parent=0;
        rig.bones[1].position={0,1,0};
        rig.bones[1].inverseBind=glm::translate(glm::mat4(1),glm::vec3(0,-1,0));
        auto pose=sampleAnimationPose(rig,"bind",0);
        pose[0].rotation=glm::angleAxis(glm::radians(170.f),glm::vec3(0,0,1));
        for(float blend:{0.f,.1f,.5f,.9f,1.f}) {
            const auto skin=animate(rig,"bind",0,true,&pose,blend);
            const auto parent=skin[0],child=skin[1]*glm::inverse(rig.bones[1].inverseBind);
            require(std::abs(glm::length(glm::vec3(child[3]-parent[3]))-1.f)<1e-5f,"Transition changed bone length");
            require(std::abs(glm::determinant(glm::mat3(parent))-1.f)<1e-5f,"Transition collapsed a rotation");
        }
        const std::vector<JointPose> wrongSize(1);
        require(animate(*body,"idle",.1f,true,&wrongSize,.5f)==animate(*body,"idle",.1f),"Invalid target altered pose");
        require(sampleAnimationPose(Mesh{},"idle",0).empty(),"Static mesh acquired joints");
        std::cout<<"PASS local pose sampling, relaxed shoulders, rigid transitions, periodic gaits and grounded support\n";
    } catch(const std::exception& e) {std::cerr<<e.what()<<'\n';return 1;}
}
