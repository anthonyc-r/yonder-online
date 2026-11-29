#include "Protocol.h"
#include "SkillProgress.h"
#include "MoveInput.h"
#include <cstdlib>
#include <cstring>
#include <cmath>
#include <iostream>
#include <limits>

#define require(value) do { if (!(value)) { std::cerr << "Failed at " << __LINE__ << ": " << #value << "\n"; std::abort(); } } while (false)

static void append(std::vector<uint8_t>& body, uint64_t value, unsigned bytes) {
    for (unsigned i = 0; i < bytes; ++i) body.push_back(uint8_t(value >> (i * 8)));
}
static yonder::Incoming decode(uint16_t type, const std::vector<uint8_t>& body) {
    auto buffer = yonder::frame(type, body.data(), uint32_t(body.size()));
    std::vector<yonder::Incoming> messages;
    const bool ok=yonder::decodeFrames(buffer, messages) && buffer.empty() && messages.size() == 1;
    if(!ok) std::cerr<<"Message "<<type<<" length "<<body.size()<<" failed to decode\n";
    require(ok);
    return messages.front();
}
static void reject(uint16_t type, const std::vector<uint8_t>& body) {
    auto buffer = yonder::frame(type, body.data(), uint32_t(body.size()));
    std::vector<yonder::Incoming> messages;
    require(!yonder::decodeFrames(buffer, messages));
}
static void deathProtocol() {
    for (uint32_t seconds : {0u, 1u, 3661u, 86400u}) for (uint8_t available : {0, 1}) {
        std::vector<uint8_t> body;
        append(body, seconds, 4); append(body, available, 1);
        const std::string cause = "You fell from a cliff — the landing was fatal.";
        const std::string tip = "Use a rope to descend safely.";
        const std::string reason = available ? "" : "There is no safe footing near your body.";
        for (const auto& value : {cause, tip, reason}) {
            append(body, value.size(), 2); body.insert(body.end(), value.begin(), value.end());
        }
        const auto message = decode(146, body);
        require(message.kind == yonder::Incoming::Kind::Died);
        require(message.death.protectionSeconds == seconds && message.death.canReviveAtBody == bool(available));
        require(message.death.cause == cause && message.death.survivalTip == tip && message.death.unavailableReason == reason);
        for (size_t size = 0; size < body.size(); ++size) reject(146, {body.begin(), body.begin() + size});
        auto invalid = body; invalid.push_back(0); reject(146, invalid);
        for (uint8_t flag : {2, 255}) { invalid = body; invalid[4] = flag; reject(146, invalid); }
    }
    for (uint8_t mode : {0, 1})
        require(yonder::encodeRespawn(mode == 1) == yonder::frame(18, &mode, 1));
}
static void emotes() {
    constexpr yonder::EntityId actor = (1ULL << 56) | 0x100000007ULL;
    constexpr yonder::EntityId target = (1ULL << 56) | 0x200000007ULL;
    std::vector<uint8_t> body{15};
    append(body, actor, 8); append(body, target, 8);
    for (float value : {12.5f, 19.f, -3.f}) {
        uint32_t bits; std::memcpy(&bits, &value, 4); append(body, bits, 4);
    }
    const std::string sentence = "Aster farts on Bramble.";
    append(body, sentence.size(), 2); body.insert(body.end(), sentence.begin(), sentence.end());
    for (uint8_t id = 1; id <= 16; ++id) {
        body[0] = id;
        const auto message = decode(164, body);
        require(message.kind == yonder::Incoming::Kind::Emote && message.emoteId == id);
        require(message.emoteActor == actor && message.emoteTarget == target);
        require(message.x == 12.5f && message.y == 19 && message.z == -3 && message.text == sentence);
    }
    for (size_t n = 0; n < body.size(); ++n) reject(164, {body.begin(), body.begin() + n});
    auto bad = body; bad.push_back(0); reject(164, bad);
    for (uint8_t invalid : {0, 17, 255}) { bad = body; bad[0] = invalid; reject(164, bad); }
    for (size_t offset : {size_t(1), size_t(9)}) {
        bad = body; std::fill(bad.begin() + offset, bad.begin() + offset + 8, 0); reject(164, bad);
    }
    bad = body; std::copy(bad.begin() + 1, bad.begin() + 9, bad.begin() + 9); reject(164, bad);
    for (size_t offset : {size_t(17), size_t(21), size_t(25)}) {
        for (float invalid : {std::numeric_limits<float>::quiet_NaN(), std::numeric_limits<float>::infinity()}) {
            bad = body; std::memcpy(bad.data() + offset, &invalid, 4); reject(164, bad);
        }
    }
    bad = body; bad.resize(29); append(bad, 0, 2); reject(164, bad);
    bad = body; bad.resize(29); append(bad, 161, 2); bad.resize(31 + 161, 'x'); reject(164, bad);
}
static void vessels() {
    std::vector<uint8_t> b;
    auto f=[&](float v){uint32_t n;std::memcpy(&n,&v,4);append(b,n,4);};
    append(b,(2ULL<<56)|22,8);append(b,191,2);
    f(100);f(200);f(1);f(4);f(.8f);b.push_back(4);b.push_back(12);append(b,(1ULL<<56)|1,8);
    b.push_back(1);append(b,(1ULL<<56)|1,8);f(2);f(3);f(2);
    f(1);f(0);f(120);f(8000);b.push_back(24);b.push_back(0);b.push_back(6);
    auto v=decode(147,b).vessel;
    require(v.type==191 && v.passengers.size()==1 && v.capacityKg==8000 && v.passengers[0].z==2);
    for(size_t i=0;i<b.size();++i) {
        auto wire=yonder::frame(147,b.data(),uint32_t(i));std::vector<yonder::Incoming> messages;
        require(!yonder::decodeFrames(wire,messages));
    }
    b.back()=9;auto wire=yonder::frame(147,b.data(),uint32_t(b.size()));std::vector<yonder::Incoming> messages;
    require(!yonder::decodeFrames(wire,messages));
}
static void animals() {
    constexpr yonder::EntityId id=(5ULL<<56)|123;
    auto command=yonder::encodeAnimalCommand(1,id,0,"Clover");
    require(command.size()==31 && command[4]==15 && command[6]==1);
    std::vector<uint8_t> body; append(body,id,8); body.push_back(1);
    append(body,4,2); for(char c:std::string("Info")) body.push_back(c);
    body.push_back(1); append(body,id+1,8); append(body,4,2);
    for(char c:std::string("Mate")) body.push_back(c);
    const auto message=decode(141,body);
    require(message.kind==yonder::Incoming::Kind::AnimalInfo && message.itemId==id);
    require(message.animalOwner && message.text=="Info" && message.animalMates.size()==1);
    require(message.animalMates.front().first==id+1);
    body[15]=33;
    auto malformed=yonder::frame(141,body.data(),uint32_t(body.size()));
    std::vector<yonder::Incoming> messages; require(!yonder::decodeFrames(malformed,messages));
}
static void wideIdentities() {
    constexpr yonder::EntityId id = 0x0400000100000007ULL;
    constexpr yonder::EntityId other = 0x0400000200000007ULL; // Same lower 32 bits.
    std::vector<uint8_t> identity; append(identity,id,8);
    auto pose = identity; pose.resize(24,0);
    require(decode(101,pose).playerId == id);
    require(decode(106,pose).playerId == id);
    require(decode(105,identity).playerId == id);
    std::vector<uint8_t> batch{2,0};
    batch.insert(batch.end(),pose.begin(),pose.end());
    append(batch,other,8); batch.resize(50,0);
    const auto poses = decode(132,batch).poses;
    require(poses.size() == 2 && poses[0].id == id && poses[1].id == other);
    auto named = pose; append(named,1,2); named.push_back('x');
    require(decode(104,named).player.id == id);
    std::vector<uint8_t> snapshot{32,0,32,0,32,0,0,0,0,0,1,0};
    snapshot.insert(snapshot.end(),named.begin(),named.end());
    require(decode(103,snapshot).snapshot.players[0].id == id);
    auto item = identity;
    item.insert(item.end(),{0,0,255,100,0,0,200,0,0,0}); // item body, no location
    std::vector<uint8_t> inventory{0,2,0};
    inventory.insert(inventory.end(),item.begin(),item.end());
    append(inventory,other,8); inventory.insert(inventory.end(),item.begin()+8,item.end());
    append(inventory,0,4);
    const auto inv = decode(111,inventory).inventory;
    require(inv.size() == 2 && inv[0].id == id && inv[1].id == other);
    auto ground = item; ground.resize(30,0);
    auto spawn = ground; spawn.push_back(0); spawn.resize(spawn.size()+17,0); ground.resize(ground.size()+17,0); append(spawn,0,2); append(ground,0,2);
    require(decode(108,spawn).item.id == id);
    require(!decode(108,spawn).item.pileEligible);
    auto pileSpawn=spawn;pileSpawn.back()=0x40;
    require(decode(108,pileSpawn).item.pileEligible && decode(108,pileSpawn).item.renderParts.empty());
    auto summary=spawn;summary.back()=0x20;append(summary,1000,4);
    auto decodedSummary=decode(108,summary).item;
    require(decodedSummary.id==id && decodedSummary.pileCount==1000 &&
            !decodedSummary.pileEligible && decodedSummary.renderParts.empty());
    auto invalidSummary=summary;invalidSummary.back()=0;invalidSummary[invalidSummary.size()-4]=3;
    invalidSummary[invalidSummary.size()-3]=0;
    reject(108,invalidSummary);
    invalidSummary=summary;invalidSummary.pop_back();reject(108,invalidSummary);
    invalidSummary=summary;invalidSummary[spawn.size()-1]=0x60;reject(108,invalidSummary);
    auto pileTarget=yonder::ContextTarget{14,0,0,0,id};
    require(yonder::encodeContextQuery(3,pileTarget).size()==24);
    require(yonder::encodeContextAct(6,pileTarget)[8]==14);
    require(decode(109,identity).itemId == id);
    auto tree = identity; tree.insert(tree.end(),{0,3}); tree.resize(24,0);
    require(decode(123,tree).tree.id == id);
    require(decode(124,tree).tree.id == id);
    require(decode(125,identity).itemId == id);
    std::vector<uint8_t> chunk{0,0,0,0,1,0,1,0};
    chunk.resize(28+256,0); append(chunk,0,2); append(chunk,1,2);
    chunk.insert(chunk.end(),ground.begin(),ground.end()); append(chunk,1,2);
    chunk.insert(chunk.end(),tree.begin(),tree.end());
    const auto parsed = decode(117,chunk).chunk;
    require(parsed.items[0].id == id && parsed.trees[0].id == id);
    auto container = identity; append(container,0,2); append(container,1,2);
    container.insert(container.end(),item.begin(),item.end());
    append(container,0,4); // exact fluid volume (non-fluid row)
    const auto contents = decode(128,container);
    require(contents.containerId == id && contents.containerItems[0].id == id);
    require(contents.containerItems[0].temperature == 20.f);
    auto heatRow=[](std::vector<uint8_t>& bytes,float temperature,uint16_t working) {
        uint32_t bits; std::memcpy(&bits,&temperature,4);
        append(bytes,bits,4); append(bytes,working,2);
    };
    append(inventory,0,8); append(inventory,0,8); // active water IDs precede heat
    heatRow(inventory,699.5f,700); heatRow(inventory,850.f,850);
    const auto heatedInventory=decode(111,inventory).inventory;
    require(heatedInventory[0].temperature==699.5f && heatedInventory[0].workingTemperature==700);
    auto dyedInventory=inventory;
    dyedInventory.insert(dyedInventory.end(),{71,83});
    for(int n=0;n<2;++n) {append(dyedInventory,200000,8);append(dyedInventory,0,1);}
    dyedInventory.insert(dyedInventory.end(),{73,68,0,0,0,0,68,89,1,3});
    const auto dyedRows=decode(111,dyedInventory).inventory;
    require(dyedRows.size()==2 && dyedRows[0].dye==1 && dyedRows[1].dye==3);
    dyedInventory.back()=4;
    auto invalidDye=yonder::frame(111,dyedInventory.data(),uint32_t(dyedInventory.size()));
    std::vector<yonder::Incoming> rejectedDye;
    require(!yonder::decodeFrames(invalidDye,rejectedDye));

    require(heatedInventory[1].temperature==850.f && heatedInventory[1].workingTemperature==850);
    heatRow(container,500.f,500);
    const auto hot=decode(128,container).containerItems[0];
    require(hot.temperature==500.f && hot.workingTemperature==500);
    for(uint16_t type : {111,128}) {
        const auto& valid=type==111 ? inventory : container;
        const size_t trailer=type==111 ? 12 : 6;
        for(size_t cut=1;cut<trailer;++cut) {
            auto truncated=yonder::frame(type,valid.data(),uint32_t(valid.size()-cut));
            std::vector<yonder::Incoming> messages;
            require(!yonder::decodeFrames(truncated,messages));
        }
    }
    auto invalidHeat=container;
    invalidHeat.resize(invalidHeat.size()-6);
    heatRow(invalidHeat,NAN,700);
    auto malformedHeat=yonder::frame(128,invalidHeat.data(),uint32_t(invalidHeat.size()));
    std::vector<yonder::Incoming> rejectedHeat;
    require(!yonder::decodeFrames(malformedHeat,rejectedHeat));
    std::vector<uint8_t> fluid;append(fluid,id,8);append(fluid,0,2);append(fluid,1,2);
    append(fluid,0,8);append(fluid,308,2);append(fluid,255,1);append(fluid,5000,2);
    append(fluid,0,1);append(fluid,0,4);append(fluid,1,4);
    const auto ink=decode(128,fluid).containerItems[0];
    require(ink.fluidMicrolitres==1 && std::abs(ink.weight-.000001f)<.00000001f);
    auto pour=yonder::encodePourFluid(id,other,yonder::ItemType(308));
    require(pour.size()==24 && pour[4]==21 && pour[22]==52 && pour[23]==1);
    require(decode(129,identity).containerId == id);
    yonder::ContextTarget target{4,0,0,0,id};
    auto query = yonder::encodeContextQuery(0x12345678,target);
    require(query.size() == 24 && std::vector<uint8_t>(query.end()-8,query.end()) == identity);
    auto action = yonder::encodeContextAct(5,target);
    require(action.size() == 22 && std::vector<uint8_t>(action.end()-8,action.end()) == identity);
}

static void expansionProtocol() {
    yonder::ContextTarget target{2,10,10,0,0};
    const auto action=yonder::encodeContextAct(627,target);
    require(action[6]==115 && action[7]==2);
    std::vector<uint8_t> menu;append(menu,123,4);append(menu,1,1);append(menu,627,2);append(menu,3,1);append(menu,4,2);
    menu.insert(menu.end(),{'G','a','t','e'});
    const auto parsed=decode(116,menu);require(parsed.actions[0].id==627 && parsed.actions[0].group==3);
    std::vector<uint8_t> timer;append(timer,627,2);append(timer,30000,4);append(timer,0,2);
    require(decode(119,timer).actionId==627);
    std::vector<uint8_t> spawn(31,0);spawn[8]=23;spawn.resize(48,0);append(spawn,1,2);append(spawn,23,2);
    for(float f:{0.f,0.f,0.f,1.f,1.f,1.f,0.f,.8f,.6f,.4f}) {uint32_t bits;std::memcpy(&bits,&f,4);append(spawn,bits,4);}
    append(spawn,2,1);append(spawn,10,2);append(spawn,10,2);append(spawn,1,1);
    const auto item=decode(108,spawn).item;require(item.renderParts.size()==1 && item.renderParts[0].targetEdge==1);
    spawn.pop_back();auto buffer=yonder::frame(108,spawn.data(),uint32_t(spawn.size()));std::vector<yonder::Incoming> messages;
    require(!yonder::decodeFrames(buffer,messages));
}

static void furnitureProtocol() {
    constexpr uint64_t actor=0x0100000000000031ULL, support=0x0400000000000041ULL, child=support+1;
    auto rejected=[](uint16_t id,const std::vector<uint8_t>& body) {
        auto wire=yonder::frame(id,body.data(),uint32_t(body.size()));
        std::vector<yonder::Incoming> messages;
        return !yonder::decodeFrames(wire,messages);
    };
    auto putFloat=[](std::vector<uint8_t>& body,float value) {
        uint32_t bits;std::memcpy(&bits,&value,4);append(body,bits,4);
    };
    for (uint8_t mode=0;mode<3;++mode) {
        std::vector<uint8_t> body;
        append(body,actor,8);append(body,3,8);append(body,9,8);append(body,mode,1);
        append(body,mode?support:0,8);append(body,mode==1?1:0,1);
        putFloat(body,mode?.455f:0);putFloat(body,1.2f);
        const auto message=decode(163,body);
        require(message.kind==yonder::Incoming::Kind::RestState);
        require(message.rest.actor==actor && message.rest.life==3 && message.rest.revision==9);
        require(message.rest.mode==mode && message.rest.support==(mode?support:0));
        for (size_t size=0;size<body.size();++size)
            require(rejected(163,{body.begin(),body.begin()+size}));
        auto bad=body;bad[24]=3;require(rejected(163,bad));
        bad=body;bad[33]=2;require(rejected(163,bad));
        bad=body;std::fill(bad.begin()+16,bad.begin()+24,0);require(rejected(163,bad));
        bad=body;bad.resize(34);putFloat(bad,NAN);putFloat(bad,0);require(rejected(163,bad));
        bad=body;bad.resize(38);putFloat(bad,INFINITY);require(rejected(163,bad));
        bad=body;bad.push_back(0);require(rejected(163,bad));
        const std::vector<uint8_t> pose(24,0);
        const auto first=yonder::frame(106,pose.data(),uint32_t(pose.size()));
        const auto fence=yonder::frame(163,body.data(),uint32_t(body.size()));
        auto queued=first;queued.insert(queued.end(),fence.begin(),fence.end());
        queued.insert(queued.end(),first.begin(),first.end());
        std::vector<yonder::Incoming> fast;
        require(yonder::decodeMovementFrames(queued,fast) && fast.size()==1);
        require(queued.size()==fence.size()+first.size() && queued[4]==163);
        std::vector<yonder::Incoming> ordered;
        require(yonder::decodeFrames(queued,ordered) && ordered.size()==2 &&
                ordered[0].kind==yonder::Incoming::Kind::RestState && ordered[1].kind==yonder::Incoming::Kind::Moved);
    }
    yonder::ContextTarget target{12,3,0,0,support,child};
    for (const auto& wire : {yonder::encodeContextQuery(7,target),yonder::encodeContextAct(1931,target)}) {
        std::vector<uint8_t> identity;append(identity,child,8);
        require(std::vector<uint8_t>(wire.end()-8,wire.end())==identity);
    }
    require(yonder::encodeContextQuery(7,target).size()==32);
    require(yonder::encodeContextAct(1931,target).size()==30);

    // A table, a lit clay lamp and an ordinary trailing part exercise conditional
    // metadata: only the attached child's row grows beyond the legacy 48 bytes.
    std::vector<uint8_t> spawn(31,0);spawn[8]=uint8_t(454);spawn[9]=uint8_t(454>>8);
    spawn.resize(48,0);append(spawn,3,2);
    size_t targetAt=0;
    for (uint16_t type : {454,484,445}) {
        append(spawn,type,2);
        for (float v : {0.f,.8f,0.f,1.f,1.f,1.f,0.f,1.f,1.f,1.f}) putFloat(spawn,v);
        if (type==484) targetAt=spawn.size();
        append(spawn,type==484?12:4,1);append(spawn,type==484?3:0,2);
        append(spawn,0,2);append(spawn,0,1);
        if (type==484) {append(spawn,child,8);append(spawn,12500,4);}
    }
    const auto item=decode(108,spawn).item;
    require(item.renderParts.size()==3 && item.renderParts[2].type==445);
    require(item.renderParts[1].expectedChild==child && item.renderParts[1].targetX==3);
    require(item.renderParts[1].lightSeconds==12.5f && item.renderParts[0].lightSeconds==0);
    for (size_t size=0;size<spawn.size();++size)
        require(rejected(108,{spawn.begin(),spawn.begin()+size}));
    auto deck=spawn;deck[targetAt]=13;deck[targetAt+1]=0;
    const auto deckItem=decode(108,deck).item;
    require(deckItem.renderParts[1].targetKind==13 && deckItem.renderParts[1].expectedChild==child);
    require(deckItem.renderParts[1].lightSeconds==12.5f);
    target.kind=13;target.x=0;
    require(yonder::encodeContextQuery(7,target).size()==32 && yonder::encodeContextAct(403,target).size()==30);
    deck[targetAt+1]=1;require(rejected(108,deck));
    auto bad=spawn;bad[targetAt+1]=8;require(rejected(108,bad));
    bad=spawn;std::fill(bad.begin()+targetAt+6,bad.begin()+targetAt+14,0);require(rejected(108,bad));
}

static void preciseTerrain() {
    require(std::abs(yonder::heightToMetres(100000) - 10000.f) < 0.001f);
    std::vector<uint8_t> edit; append(edit,1,2); append(edit,4,2); append(edit,7,2);
    append(edit,99999,4); append(edit,5,1);
    auto changed=decode(107,edit).corners.front();
    require(std::get<2>(changed)==99999 && std::get<3>(changed)==yonder::Material::Clay);
    std::vector<uint8_t> distant; append(distant,1,8); append(distant,16,2);
    append(distant,1,2); append(distant,1,2); append(distant,0,4); append(distant,1,2);
    append(distant,uint32_t(-10000),4); append(distant,5,1); append(distant,0,1);
    auto page=decode(136,distant).distant;
    require(page.corners[0].height==-10000 && page.corners[0].material==yonder::Material::Clay);
    for(unsigned id=0;id<yonder::terrainMaterialCount;++id) {
        edit.back()=uint8_t(id);distant[24]=uint8_t(id);
        require(uint8_t(std::get<3>(decode(107,edit).corners.front()))==id);
        require(uint8_t(decode(136,distant).distant.corners[0].material)==id);
        require(std::string(yonder::materialName(yonder::Material(id)))!="ground");
    }
    distant[24]=uint8_t(yonder::terrainMaterialCount);
    auto buffer=yonder::frame(136,distant.data(),uint32_t(distant.size()));
    std::vector<yonder::Incoming> messages;
    require(!yonder::decodeFrames(buffer,messages));
}

static void undergroundWire() {
    std::vector<uint8_t> body(31,0);body[8]=145;
    append(body,0,8);append(body,0,4);append(body,0,4);append(body,1,1);
    for(float f:{90.f,-1.f}){uint32_t bits;std::memcpy(&bits,&f,4);append(body,bits,4);}
    for(uint8_t v:{0,1,5,10})append(body,v,1);
    for(uint16_t v:{23,1,23,1,1})append(body,v,2);
    append(body,0,2);
    const auto item=decode(108,body).item;
    require(item.mine.present&&item.mine.floor==90&&item.mine.rise==-1&&item.mine.openFaces==5);
    require(item.mine.supported&&item.mine.warning&&item.mine.faceMinerals[1]==23);
    for(size_t n=0;n<body.size();++n){auto buffer=yonder::frame(108,body.data(),uint32_t(n));
        std::vector<yonder::Incoming> messages;require(!yonder::decodeFrames(buffer,messages));}
}


static void locomotionProtocol() {
    for(float scale : {.1f,1.f,5.f,20.f}) for(uint8_t mode=0;mode<4;++mode) {
        std::vector<uint8_t> body{mode};
        for(float value : {2.f*scale,10.f,45.f,40.f,.5f*scale,scale}) {
            uint32_t bits; std::memcpy(&bits,&value,4); append(body,bits,4);
        }
        auto message=decode(144,body);
        require(message.kind==yonder::Incoming::Kind::Locomotion && message.locomotion.mode==mode);
        require(message.locomotion.walkSpeed==2.f*scale && message.locomotion.climbSpeed==.5f*scale);
        require(message.locomotion.exhaustedSpeed==scale);
        for(size_t size=0;size<body.size();++size) {
            auto buffer=yonder::frame(144,body.data(),uint32_t(size));
            std::vector<yonder::Incoming> messages; require(!yonder::decodeFrames(buffer,messages));
        }
        body[0]=4;auto buffer=yonder::frame(144,body.data(),uint32_t(body.size()));
        std::vector<yonder::Incoming> messages; require(!yonder::decodeFrames(buffer,messages));
    }
}

static void civicProtocol() {
    constexpr yonder::EntityId id=0x0400000000000042ULL;
    const auto command=yonder::encodeCivic(26,id,17,"Town");
    require(command[4]==17 && command[6]==26 && command.size()==29);
    const yonder::ContextTarget target{12,2,3,0,id,0x0400000100000042ULL};
    const auto physical=yonder::encodeCivicContext(2219,target,2,19,"42");
    require(physical.size()==50 && physical[4]==27 && physical[6]==uint8_t(2219) && physical[8]==12);
    const auto read=[&](size_t at,unsigned count) {uint64_t value=0;for(unsigned n=0;n<count;++n)value|=uint64_t(physical[at+n])<<(8*n);return value;};
    require(read(9,2)==2 && read(11,2)==3 && read(14,8)==id && read(22,8)==target.expectedChild);
    require(read(30,8)==2 && read(38,8)==19 && physical[48]=='4' && physical[49]=='2');
    require(yonder::encodeCivicContext(2227,{},0,0,std::string(513,'a')).empty());
    require(yonder::encodeCivicContext(2227,{},0,0,std::string(512,'a')).size()==552);
    // Responses carry the physical origin, including attached surface children.
    std::vector<uint8_t> prefix(physical.begin()+6,physical.begin()+30);
    prefix[0]=uint8_t(2237); prefix[1]=uint8_t(2237>>8);
    std::vector<uint8_t> body=prefix;
    append(body,2,2);body.push_back('O');body.push_back('K');append(body,1,2);
    body.push_back(2);append(body,id,8);append(body,9,8);
    for(float f:{32.f,48.f,40.f}) { uint32_t bits;std::memcpy(&bits,&f,4);append(body,bits,4); }
    body.push_back(0);append(body,5,2);for(char c:std::string("Tower")) body.push_back(c);append(body,0,2);
    append(body,0,4);body.insert(body.end(),{5,3,2,1});append(body,123,8);append(body,456,8);append(body,789,8);
    const auto parsed=decode(145,body);
    require(parsed.kind==yonder::Incoming::Kind::CivicState && parsed.text=="OK" && parsed.civicRecords.size()==1);
    require(parsed.civicAction==2237 && yonder::sameContextTarget(parsed.civicTarget,target));
    require(parsed.civicRecords[0].id==id && parsed.civicRecords[0].radius==40.f);
    const auto& defence=parsed.civicRecords[0];
    require(defence.capacity==5 && defence.home==3 && defence.deployed==2 && defence.incoming==1);
    require(defence.alarmUntil==123 && defence.paidUntil==456 && defence.guardId==789);
    for(size_t size=0;size<body.size();++size) {
        auto buffer=yonder::frame(145,body.data(),uint32_t(size));std::vector<yonder::Incoming> messages;
        require(!yonder::decodeFrames(buffer,messages));
    }
    body[prefix.size()+6]=13;auto buffer=yonder::frame(145,body.data(),uint32_t(body.size()));std::vector<yonder::Incoming> messages;
    require(!yonder::decodeFrames(buffer,messages));
}

static void equipmentProtocol() {
    std::vector<uint8_t> body;append(body,42,8);append(body,3,8);append(body,10,8);
    for(unsigned slot=0;slot<10;++slot) {append(body,100+slot,8);append(body,282+slot,2);append(body,0,1);append(body,10000,2);append(body,5,1);}
    auto decoded=decode(150,body).equipment;
    require(decoded.actor==42 && decoded.life==3 && decoded.revision==10 && uint16_t(decoded.worn[9].type)==291);
    for(size_t n=0;n<body.size();++n) {auto wire=yonder::frame(150,body.data(),uint32_t(n));std::vector<yonder::Incoming> messages;require(!yonder::decodeFrames(wire,messages));}
    auto cartBody=body;cartBody.push_back(0); // No accessories.
    cartBody.push_back(67);cartBody.push_back(84);append(cartBody,123,8);
    require(decode(150,cartBody).equipment.cart==123);
    for(size_t n=body.size()+2;n<cartBody.size();++n) {
        auto truncated=yonder::frame(150,cartBody.data(),uint32_t(n));std::vector<yonder::Incoming> m;
        require(!yonder::decodeFrames(truncated,m));
    }
    auto mounted=cartBody;
    // Dragging adds no restriction on riding either.
    mounted.push_back(77);mounted.push_back(84);append(mounted,(uint64_t(5)<<56)|42,8);
    require(decode(150,mounted).equipment.mount==((uint64_t(5)<<56)|42));
    for(size_t n=cartBody.size()+1;n<mounted.size();++n) {
        auto truncated=yonder::frame(150,mounted.data(),uint32_t(n));std::vector<yonder::Incoming> m;
        require(!yonder::decodeFrames(truncated,m));
    }
    require(decode(150,mounted).equipment.cart==123);
    auto invalidMount=mounted;invalidMount.back()=3;
    auto invalidWire=yonder::frame(150,invalidMount.data(),uint32_t(invalidMount.size()));
    std::vector<yonder::Incoming> invalidMessages;require(!yonder::decodeFrames(invalidWire,invalidMessages));
    std::fill(mounted.end()-8,mounted.end(),0);
    require(decode(150,mounted).equipment.mount==0);
    body[32]=27; // 283 belongs to torso, not head.
    auto wire=yonder::frame(150,body.data(),uint32_t(body.size()));std::vector<yonder::Incoming> messages;require(!yonder::decodeFrames(wire,messages));
    for(unsigned base:{371u,381u}) {
        std::vector<uint8_t> climate;append(climate,42,8);append(climate,3,8);append(climate,10,8);
        for(unsigned slot=0;slot<10;++slot) {append(climate,100+slot,8);append(climate,base+slot,2);append(climate,0,1);append(climate,8000,2);append(climate,5,1);}
        const auto outfit=decode(150,climate).equipment;
        require(uint16_t(outfit.worn[9].type)==base+9);
    }
    std::vector<uint8_t> burden;for(float f:{75.f,30.f,120.f,.5f}) {uint32_t bits;std::memcpy(&bits,&f,4);append(burden,bits,4);}
    const auto b=decode(151,burden).burden;require(b.kg==75 && b.speed==.5f && b.maximum==120);
}

static void goldsmithingProtocol() {
    auto rejected=[](uint16_t type,const std::vector<uint8_t>& body) {
        auto wire=yonder::frame(type,body.data(),uint32_t(body.size()));
        std::vector<yonder::Incoming> messages;require(!yonder::decodeFrames(wire,messages));
    };
    auto detail=[](std::vector<uint8_t>& b,unsigned socket) {
        append(b,517,8);append(b,1,1);append(b,socket,1);append(b,4,1);append(b,517,4);
        append(b,9876,2);append(b,0,2);append(b,5,1);append(b,0,2);
    };
    // The legacy gram field truncates a sub-gram stone; the trailer preserves it.
    std::vector<uint8_t> container;append(container,1,8);append(container,0,2);append(container,1,2);
    append(container,2,8);append(container,326,2);append(container,255,1);append(container,9876,2);append(container,5,1);append(container,0,4);
    append(container,0,4);append(container,0x41a00000,4);append(container,0,2);
    append(container,71,1);append(container,83,1);const auto start=container.size();detail(container,255);
    auto gem=decode(128,container).containerItems[0];
    require(std::abs(gem.weight-.000517f)<1e-9 && gem.gems.size()==1);
    require(gem.gems[0].microkilograms==517 && gem.gems[0].cutQuality==0 && gem.gems[0].naturalQuality==98.76f);
    for(size_t n=start;n<container.size();++n)rejected(128,{container.begin(),container.begin()+n});
    for(auto [offset,value]:{std::pair<size_t,uint8_t>{8,6},{9,5},{10,7},{18,255},{19,101}}) {
        auto invalid=container;invalid[start+offset]=value;rejected(128,invalid);
    }
    std::vector<uint8_t> equipment;append(equipment,42,8);append(equipment,3,8);append(equipment,10,8);
    for(unsigned slot=0;slot<10;++slot) {append(equipment,0,8);append(equipment,65535,2);append(equipment,255,1);append(equipment,0,2);append(equipment,0,1);}
    const auto countOffset=equipment.size();append(equipment,5,1);
    const auto rowStart=equipment.size();
    for(unsigned n=0;n<5;++n) {append(equipment,3,1);append(equipment,100+n,8);append(equipment,330,2);append(equipment,3,1);append(equipment,8000,2);append(equipment,0,1);detail(equipment,0);}
    require(decode(150,equipment).equipment.accessories.size()==5);
    auto duplicate=equipment;duplicate[rowStart+37+1]=100;rejected(150,duplicate);
    auto invalidZone=equipment;invalidZone[rowStart]=8;rejected(150,invalidZone);
    auto tooMany=equipment;tooMany[countOffset]=6;tooMany.insert(tooMany.end(),equipment.begin()+rowStart,equipment.begin()+rowStart+37);rejected(150,tooMany);
}

static void identityNames() {
    const std::string name="banner [Dawn Standard]";
    const auto command=yonder::encodeIdentity(1,3,2,"Recovered from the wreck");
    require(command[4]==23 && command[6]==1);
    auto str=[](std::vector<uint8_t>& b,const std::string& s){append(b,s.size(),2);b.insert(b.end(),s.begin(),s.end());};
    // Container rows keep their existing shape, followed by heat, GS and ID.
    std::vector<uint8_t> b;append(b,9,8);str(b,"Chest");append(b,1,2);
    append(b,3,8);append(b,338,2);append(b,255,1);append(b,500,2);append(b,0,1);append(b,1020,4);append(b,0,4);
    float temp=20;uint32_t bits;std::memcpy(&bits,&temp,4);append(b,bits,4);append(b,0,2);
    b.push_back(71);b.push_back(83);append(b,1020000,8);b.push_back(0);
    b.push_back(73);b.push_back(68);const auto namesStart=b.size();str(b,name);
    auto decoded=decode(128,b);require(decoded.containerItems.size()==1);
    require(yonder::itemDisplayName(decoded.containerItems[0])==name);
    for(size_t n=namesStart;n<b.size();++n) {
        auto wire=yonder::frame(128,b.data(),uint32_t(n));std::vector<yonder::Incoming> messages;
        require(!yonder::decodeFrames(wire,messages));
    }
    // Ground render count high bit introduces the projected display name.
    b.clear();append(b,3,8);append(b,338,2);append(b,255,1);append(b,500,2);append(b,0,1);append(b,1020,4);
    append(b,10,2);append(b,10,2);append(b,0,4);append(b,0,4);append(b,0,1);
    append(b,0,8);append(b,0,4);append(b,0,4);append(b,0,1);append(b,0xc000,2);str(b,name);
    require(yonder::itemDisplayName(decode(108,b).item)==name);
    require(decode(108,b).item.pileEligible);
}

static void environment() {
    std::vector<uint8_t> b;append(b,4,2);append(b,8,2);append(b,123,8);b.resize(12+6144,0);
    std::vector<uint8_t> delta;append(delta,4,2);append(delta,8,2);append(delta,123,8);append(delta,124,8);
    delta.insert(delta.end(),{0,0,20,0,180,4,0,128});auto change=decode(160,delta);
    require(change.baseRevision==123 && change.revision==124 && change.ecology.size()==8);
    auto page=decode(159,b);require(page.kind==yonder::Incoming::Kind::Environment && page.revision==123 && page.ecology.size()==6144);
    for(size_t size:{size_t(0),size_t(11),size_t(12),b.size()-1}) {
        auto wire=yonder::frame(159,b.data(),uint32_t(size));std::vector<yonder::Incoming> messages;
        require(!yonder::decodeFrames(wire,messages));
    }
}
static void allSkillLevelThresholds() {
    // Match the complete wire roster, independently of the notification table.
    const char* names[] = {"Foraging", "Carpentry", "Digging", "Woodcutting", "Blacksmithing", "Masonry",
        "Farming", "Hunting", "Pottery", "Rope making", "Mind", "Mining", "Prospecting", "Construction",
        "Paving", "Animal Husbandry", "Weaponry", "Defence", "Butchering", "Climbing", "Fishing", "Lawkeeper",
        "Weaving", "Gardening", "Clothmaking", "Leatherworking", "Strength", "Writing", "Lockpicking", "Goldsmithing", "Repair", "Swimming"};
    std::vector<uint8_t> beforeBytes;
    for (const auto* name : names) { (void)name; append(beforeBytes, 199, 2); }
    const auto before = decode(112, beforeBytes).skills;
    for (size_t n = 0; n < sizeof(names) / sizeof(names[0]); ++n) {
        auto afterBytes = beforeBytes;
        afterBytes[n * 2] = 200;
        const auto after = decode(112, afterBytes).skills;
        const auto gains = yonder::skillMilestones(before, after);
        require(gains.size() == 1 && gains[0] == std::string(names[n]) + " increased to 2.");
        require(yonder::skillMilestones(after, after).empty());
        require(yonder::skillMilestones(after, before).empty());
    }
}
static void batchDrop() {
    const std::vector<yonder::EntityId> ids{(2ULL<<56)|7,(2ULL<<56)|19};
    const auto wire=yonder::encodeDropItems(ids);
    std::vector<uint8_t> body; append(body,2,2);
    for(auto id:ids) append(body,id,8);
    require(wire==yonder::frame(6,body.data(),uint32_t(body.size())));
    require(yonder::encodeDropItems({}).empty());
    require(yonder::encodeDropItems(std::vector<yonder::EntityId>(61,1)).empty());
    require(yonder::encodeDropItems(std::vector<yonder::EntityId>(60,1)).size()==488);
    require(yonder::encodeDropPileItems(ids)==yonder::frame(28,body.data(),uint32_t(body.size())));
    require(yonder::encodeDropPileItems({}).empty());
    require(yonder::encodeDropPileItems({ids.front()}).size()==16);
    require(yonder::encodeDropPileItems(std::vector<yonder::EntityId>(61,1)).empty());
    require(yonder::encodeDropPileItems(std::vector<yonder::EntityId>(60,1)).size()==488);
}

int main() {
    batchDrop();
    environment();
    allSkillLevelThresholds();
    yonder::Skills before, after;
    after.foraging=1.99f;require(yonder::skillMilestones(before,after).empty());
    before=after;after.foraging=2.f;after.butchering=3.f;
    auto gains=yonder::skillMilestones(before,after);require(gains.size()==2);
    require(gains[0]=="Butchering increased to 3." && gains[1]=="Foraging increased to 2.");
    require(yonder::skillMilestones(after,after).empty());
    require(yonder::skillMilestones(after,before).empty());
    identityNames();
    equipmentProtocol();
    goldsmithingProtocol();
    deathProtocol();
    civicProtocol();
    locomotionProtocol();
    animals();
    vessels();
    std::vector<uint8_t> transfer; append(transfer,1,1); append(transfer,303,8); append(transfer,404,8);
    require(yonder::encodeContainerCommand(1,303,404)==yonder::frame(22,transfer.data(),uint32_t(transfer.size())));
    const yonder::EntityId source=(4ULL<<56)|303,target=(4ULL<<56)|404;
    std::vector<uint8_t> batch; append(batch,source,8); append(batch,target,8); append(batch,2,2);
    append(batch,505,8); append(batch,606,8);
    require(yonder::encodeContainerTransfer(source,target,{505,606})==yonder::frame(26,batch.data(),uint32_t(batch.size())));
    require(yonder::encodeContainerTransfer(0,target,{}).empty());
    require(yonder::encodeContainerTransfer(source,source,{505}).empty());
    require(yonder::encodeContainerTransfer(0,target,{505,505}).empty());
    require(yonder::encodeContainerTransfer(0,target,{target}).empty());
    require(yonder::encodeContainerTransfer(0,target,{0}).empty());
    std::vector<yonder::EntityId> fullBatch;
    for (int i=0;i<60;++i) fullBatch.push_back(1000+i);
    require(yonder::encodeContainerTransfer(0,target,fullBatch).size()==504);
    fullBatch.push_back(2000);
    require(yonder::encodeContainerTransfer(0,target,fullBatch).empty());
    std::vector<uint8_t> condition;
    for(float value:{100.f,0.f,0.f,0.f,50.f,100.f}) {
        uint32_t bits; std::memcpy(&bits,&value,4); append(condition,bits,4);
    }
    for(int n=0;n<10;++n)append(condition,0,1);
    append(condition,6000,4);
    require(decode(126,condition).condition.trapSlowMs==6000);
    std::vector<uint8_t> hint;append(hint,123,8);
    require(decode(161,hint).itemId==123);
    require(decode(162,{}).kind==yonder::Incoming::Kind::TrapAlarm);
    static_assert(yonder::kProtocolVersion == 74);
    emotes();
    static_assert(yonder::kItemTypeCount == 546);
    require(std::string(yonder::itemName(yonder::ItemType(540)))=="unfinished craft");
    require(std::string(yonder::itemName(yonder::ItemType(370)))=="compass");
    require(std::string(yonder::itemName(yonder::ItemType(441)))=="sleeping mat");
    require(std::string(yonder::itemName(yonder::ItemType(464)))=="guild standard");
    require(std::string(yonder::itemName(yonder::ItemType(465)))=="berry nut ration");
    require(std::string(yonder::itemName(yonder::ItemType(482)))=="model rowboat");
    require(std::string(yonder::itemName(yonder::ItemType(483)))=="rushlight");
    require(std::string(yonder::itemName(yonder::ItemType(499)))=="carved die");
    require(std::string(yonder::itemName(yonder::ItemType(500)))=="wooden spoon");
    require(std::string(yonder::itemName(yonder::ItemType(507)))=="metal tankard");
    require(std::string(yonder::itemName(yonder::ItemType(508)))=="pickaxe head");
    require(std::string(yonder::itemName(yonder::ItemType(509)))=="pickaxe");
    require(std::string(yonder::itemName(yonder::ItemType(511)))=="wooden rake");
    require(std::string(yonder::itemName(yonder::ItemType(512)))=="lean to");
    const auto locks=decode(157,{1,2,0,0,10,0,11,0,1,12,0,13,0});
    require(locks.kind==yonder::Incoming::Kind::LockEdges && locks.lockEdges.size()==2);
    require(locks.lockEdges[0].kind==yonder::EdgeKind::Horizontal && locks.lockEdges[1].x==12);
    require(decode(157,{1,0,0}).lockEdges.empty());
    require(!decode(157,{0,1,0,1,4,0,5,0}).lockEdgesReset);
    for(const auto& bad:std::vector<std::vector<uint8_t>>{{1,1,0},{1,1,0,2,10,0,11,0},{1,0,0,1},{2,0,0}}) {
        auto bytes=yonder::frame(157,bad.data(),uint32_t(bad.size()));
        std::vector<yonder::Incoming> messages; require(!yonder::decodeFrames(bytes,messages));
    }
    std::vector<uint8_t> waterSelection = {255,0,0,0,0,0,0};
    append(waterSelection,303,8); append(waterSelection,404,8);
    auto activatedWater = decode(111,waterSelection);
    require(activatedWater.activeWaterContainer == 303 && activatedWater.activeWaterItem == 404);
    waterSelection.pop_back();
    auto truncatedWater = yonder::frame(111,waterSelection.data(),uint32_t(waterSelection.size()));
    std::vector<yonder::Incoming> invalidWaterMessages;
    require(!yonder::decodeFrames(truncatedWater,invalidWaterMessages));
    const auto queue = decode(140, {3, 10});
    require(queue.kind == yonder::Incoming::Kind::ActionQueue && queue.queuedActions == 3 && queue.queueCapacity == 10);
    const auto trainedQueue = decode(140, {0, 11});
    require(trainedQueue.queueCapacity == 11 && trainedQueue.queuedActions == 0);
    const auto fullQueue = decode(140, {100, 100});
    require(fullQueue.queueCapacity == 100 && fullQueue.queuedActions == 100);
    for (const std::vector<uint8_t> bad : {std::vector<uint8_t>{11,10}, {0,0}, {0,101}, {101,100}, {1}}) {
        auto buffer = yonder::frame(140, bad.data(), uint32_t(bad.size()));
        std::vector<yonder::Incoming> messages;
        require(!yonder::decodeFrames(buffer, messages));
    }
    std::vector<uint8_t> skillBytes(64, 0);
    skillBytes[62]=0x10;skillBytes[63]=0x27;
    require(decode(112,skillBytes).skills.swimming==100.f);
    skillBytes[60]=0x88;skillBytes[61]=0x13;
    require(decode(112,skillBytes).skills.repair==50.f);
    reject(112,std::vector<uint8_t>(skillBytes.begin(),skillBytes.end()-2));
    yonder::Skills repairBefore,repairAfter;repairAfter.repair=2.f;
    require(yonder::skillMilestones(repairBefore,repairAfter)==std::vector<std::string>{"Repair increased to 2."});
    skillBytes[56]=0x88; skillBytes[57]=0x13;
    require(decode(112,skillBytes).skills.lockpicking==50.f);
    skillBytes[20] = 0x10; skillBytes[21] = 0x27;
    skillBytes[26] = 0xC4; skillBytes[27] = 0x09;
    skillBytes[28] = 0x88; skillBytes[29] = 0x13;
    skillBytes[30] = 0x4C; skillBytes[31] = 0x1D;
    skillBytes[32] = 0xC4; skillBytes[33] = 0x09;
    skillBytes[34] = 0x88; skillBytes[35] = 0x13;
    skillBytes[36] = 0xC4; skillBytes[37] = 0x09;
    skillBytes[38]=0xC4; skillBytes[39]=0x09;
    skillBytes[40]=0x88;skillBytes[41]=0x13;
    skillBytes[42]=0x10;skillBytes[43]=0x27;
    skillBytes[44]=0xC4;skillBytes[45]=0x09;
    skillBytes[46]=0x88;skillBytes[47]=0x13;
    require(decode(112,skillBytes).skills.gardening==50.f);
    require(decode(112,skillBytes).skills.weaving==25.f);
    require(decode(112,skillBytes).skills.lawkeeper==100.f);
    require(decode(112,skillBytes).skills.fishing==50.f);
    require(decode(112, skillBytes).skills.climbing == 25.f);
    require(decode(112, skillBytes).skills.butchering == 25.f);
    require(decode(112, skillBytes).skills.weaponry == 25.f);
    require(decode(112, skillBytes).skills.defence == 50.f);
    require(decode(112, skillBytes).skills.animalHusbandry == 75.f);
    require(decode(112, skillBytes).skills.paving == 50.f);
    require(decode(112, skillBytes).skills.mind == 100.f);
    require(decode(112, skillBytes).skills.construction == 25.f);
    for (size_t size : {size_t(28), size_t(29), size_t(30), size_t(31), size_t(32), size_t(33), size_t(34), size_t(35), size_t(36), size_t(37), size_t(38), size_t(39), size_t(40), size_t(41), size_t(42), size_t(43), size_t(44), size_t(45), size_t(46), size_t(47), size_t(48), size_t(49), size_t(50), size_t(51), size_t(52), size_t(53), size_t(54), size_t(55), size_t(56), size_t(57)}) {
        auto oldSkills = yonder::frame(112, skillBytes.data(), uint32_t(size));
        std::vector<yonder::Incoming> messages;
        require(!yonder::decodeFrames(oldSkills, messages));
    }
    require(yonder::shouldSendMove(false,false,.05f,.05f,1.f,0.f));
    require(!yonder::shouldSendMove(false,false,.01f,.05f,1.f,0.f));
    require(!yonder::shouldSendMove(false,false,1.f,.05f,6.28318531f,0.f));
    require(yonder::shouldSendMove(true,false,0.f,.05f,0.f,0.f));
    require(yonder::shouldSendMove(false,true,0.f,.05f,0.f,0.f));
    undergroundWire();
    preciseTerrain();
    wideIdentities();
    expansionProtocol();
    furnitureProtocol();
    const auto move = yonder::encodeMove(0x12345678, 1.0f, 1, -1, -127);
    const std::vector<uint8_t> expected{
        13,0,0,0,3,0,0x78,0x56,0x34,0x12,0,0,0x80,0x3f,1,255,129};
    require(move == expected);
    // A server input acknowledgement, split across two socket reads.
    std::vector<uint8_t> payload{0x78,0x56,0x34,0x12};
    for (float f : {1.0f,2.0f,3.0f,0.0f}) {
        uint32_t value;
        std::memcpy(&value,&f,4);
        for (unsigned shift = 0; shift < 32; shift += 8)
            payload.push_back(uint8_t(value >> shift));
    }
    auto ack = yonder::frame(130,payload.data(),uint32_t(payload.size()));
    std::vector<uint8_t> buffer(ack.begin(),ack.begin()+8);
    std::vector<yonder::Incoming> messages;
    require(yonder::decodeFrames(buffer,messages));
    require(messages.empty());
    buffer.insert(buffer.end(),ack.begin()+8,ack.end());
    require(yonder::decodeFrames(buffer,messages));
    require(buffer.empty() && messages.size() == 1);
    const auto& m = messages.front();
    require(m.kind == yonder::Incoming::Kind::InputAck);
    require(m.sequence == 0x12345678 && m.x == 1.0f && m.y == 2.0f && m.z == 3.0f);
    // Decode preserves FIFO across its frame and terrain-work budgets.
    messages.clear(); buffer.clear();
    for (int i = 0; i < 5; ++i) buffer.insert(buffer.end(),ack.begin(),ack.end());
    require(yonder::decodeFrames(buffer,messages,{2,65536,1}));
    require(messages.size() == 2 && buffer.size() == ack.size() * 3);
    messages.clear();
    require(yonder::decodeFrames(buffer,messages,{128,ack.size(),1}));
    require(messages.size() == 1 && buffer.size() == ack.size() * 2);
    std::vector<uint8_t> chunkBody{0,0,0,0,32,0,32,0};
    chunkBody.resize(8 + 33 * 33 * 5 + 256 + 6, 0);
    auto chunk = yonder::frame(117,chunkBody.data(),uint32_t(chunkBody.size()));
    buffer = chunk; buffer.insert(buffer.end(),chunk.begin(),chunk.end());
    buffer.insert(buffer.end(),ack.begin(),ack.end()); messages.clear();
    require(yonder::decodeFrames(buffer,messages));
    require(messages.size() == 1 && messages[0].kind == yonder::Incoming::Kind::Chunk);
    messages.clear(); require(yonder::decodeFrames(buffer,messages));
    require(buffer.empty() && messages.size() == 2 && messages[1].kind == yonder::Incoming::Kind::InputAck);
    // Pose extraction skips paced scenery, preserving every other byte and
    // pose order. A partially received tail must survive in-place compaction.
    buffer = chunk;
    buffer.insert(buffer.end(),ack.begin(),ack.end());
    buffer.insert(buffer.end(),chunk.begin(),chunk.end());
    buffer.insert(buffer.end(),ack.begin(),ack.end());
    buffer.insert(buffer.end(),ack.begin(),ack.begin()+8);
    auto expectedScenery = chunk; expectedScenery.insert(expectedScenery.end(),chunk.begin(),chunk.end());
    expectedScenery.insert(expectedScenery.end(),ack.begin(),ack.begin()+8);
    messages.clear(); require(yonder::decodeMovementFrames(buffer,messages));
    require(messages.size() == 2 && buffer == expectedScenery);
    // Never move a pose ahead of a lifecycle or player-membership event.
    for (uint16_t barrier : {101,103,104,105,127}) {
        auto event = yonder::frame(barrier,nullptr,0);
        buffer = chunk; buffer.insert(buffer.end(),event.begin(),event.end());
        buffer.insert(buffer.end(),ack.begin(),ack.end()); expectedScenery = buffer;
        messages.clear(); require(yonder::decodeMovementFrames(buffer,messages));
        require(messages.empty() && buffer == expectedScenery);
    }
    // Scanning and extracted output are separately bounded.
    buffer = chunk; buffer.insert(buffer.end(),ack.begin(),ack.end()); expectedScenery = buffer;
    messages.clear(); require(yonder::decodeMovementFrames(buffer,messages,128,chunk.size()));
    require(messages.empty() && buffer == expectedScenery);
    buffer.insert(buffer.end(),ack.begin(),ack.end());
    require(yonder::decodeMovementFrames(buffer,messages,1));
    require(messages.size() == 1 && buffer == expectedScenery);
    // Malformed urgent frames are rejected even when scenery comes first.
    buffer = chunk; auto brokenAck = yonder::frame(130,nullptr,0);
    buffer.insert(buffer.end(),brokenAck.begin(),brokenAck.end());
    messages.clear(); require(!yonder::decodeMovementFrames(buffer,messages));
    // A legal legacy frame larger than the normal budget progresses alone.
    std::vector<uint8_t> padding(70000,0);
    auto large = yonder::frame(65530,padding.data(),uint32_t(padding.size()));
    buffer = large; buffer.insert(buffer.end(),ack.begin(),ack.end()); messages.clear();
    require(yonder::decodeFrames(buffer,messages));
    require(messages.size() == 1 && buffer == ack);
    // Small malformed headers cannot cause whole-map or multi-gigabyte allocation.
    for (auto pair : {std::pair<uint16_t,std::vector<uint8_t>>{117,{0,0,0,0,255,255,255,255}},
                      {121,{16,0,255,255,255,255}}, {132,{1,0}}, {132,{1,1}}}) {
        buffer = yonder::frame(pair.first,pair.second.data(),uint32_t(pair.second.size()));
        messages.clear(); require(!yonder::decodeFrames(buffer,messages));
    }
    buffer = {1,0,16,0}; messages.clear();
    require(!yonder::decodeFrames(buffer,messages));
    // Combat snapshots carry actor kind, life fence, attack sequence and timing.
    std::vector<uint8_t> combat;
    append(combat,1,1);append(combat,123,8);append(combat,7,8);append(combat,9,4);
    append(combat,456,8);append(combat,2,1);append(combat,1,1);append(combat,600,4);
    append(combat,10,8);append(combat,11,8);
    const auto state=decode(142,combat);
    require(state.kind==yonder::Incoming::Kind::CombatState && state.combat.actor==123 && state.combat.life==7);
    require(state.combat.sequence==9 && state.combat.remainingMs==600 && state.combat.offHand==11);
    combat.pop_back();buffer=yonder::frame(142,combat.data(),uint32_t(combat.size()));messages.clear();
    require(!yonder::decodeFrames(buffer,messages));
    auto engage=yonder::encodeCombat(1,42,123);
    require(engage.size()==19 && engage[4]==16 && engage[6]==1 && engage[7]==42);
    std::vector<uint8_t> doc;
    append(doc,123,8);append(doc,1,2);append(doc,2,2);append(doc,14,4);append(doc,5000,2);append(doc,0,1);
    append(doc,14,2);for(char c:std::string("Hello, holder."))doc.push_back(c);append(doc,0,2);
    const auto page=decode(152,doc);
    require(page.kind==yonder::Incoming::Kind::DocumentView && page.text=="Hello, holder." && page.documentClue.empty());
    require(page.documentPages==2 && page.documentQuality==50);
    for(size_t i=0;i<doc.size();++i) {auto wire=yonder::frame(152,doc.data(),uint32_t(i));messages.clear();require(!yonder::decodeFrames(wire,messages));}
    std::vector<uint8_t> trade;
    append(trade,77,8);append(trade,3,4);append(trade,0,1);append(trade,4,2);for(char c:std::string("Peer"))trade.push_back(c);
    append(trade,1,1);append(trade,0,1);append(trade,1,1);
    append(trade,123,8);append(trade,319,2);append(trade,5000,2);append(trade,0,1);append(trade,30,4);append(trade,3,4);append(trade,4,1);append(trade,30000,8);append(trade,0,1);
    append(trade,1,1);append(trade,0,1);append(trade,0,1);
    const auto offer=decode(154,trade).trade;
    require(offer.id==77 && offer.revision==3 && offer.own.items[0].coins==3 && offer.other.items.empty());
    for(size_t i=0;i<trade.size();++i) {auto wire=yonder::frame(154,trade.data(),uint32_t(i));messages.clear();require(!yonder::decodeFrames(wire,messages));}
    auto writing=yonder::encodeDocument(1,123,456,std::string(8000,'x'));
    require(writing.size()==8025 && writing[4]==19);
    std::cout << "Protocol " << yonder::kProtocolVersion << " client fixtures and bounded decoding passed\n";
}
