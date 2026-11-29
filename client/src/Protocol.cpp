#include "Protocol.h"
#include "ExpansionVisuals.h"
#include "EcologySurface.h"
#include "Equipment.h"
#include "Emotes.h"
#include <cmath>

#include <cstring>
#include <algorithm>

namespace yonder {
namespace {

void pushU8(std::vector<uint8_t>& b, uint8_t v) { b.push_back(v); }

void pushU16(std::vector<uint8_t>& b, uint16_t v) {
    b.push_back(uint8_t(v));
    b.push_back(uint8_t(v >> 8));
}

void pushU32(std::vector<uint8_t>& b, uint32_t v) {
    b.push_back(uint8_t(v));
    b.push_back(uint8_t(v >> 8));
    b.push_back(uint8_t(v >> 16));
    b.push_back(uint8_t(v >> 24));
}

void pushU64(std::vector<uint8_t>& b, uint64_t v) {
    for (unsigned shift = 0; shift < 64; shift += 8) b.push_back(uint8_t(v >> shift));
}

void pushF32(std::vector<uint8_t>& b, float v) {
    uint32_t u;
    std::memcpy(&u, &v, 4);
    pushU32(b, u);
}

void pushStr(std::vector<uint8_t>& b, const std::string& s) {
    pushU16(b, uint16_t(s.size()));
    b.insert(b.end(), s.begin(), s.end());
}

uint8_t rdU8(const uint8_t*& p, const uint8_t* end, bool& ok) {
    if (p >= end) { ok = false; return 0; }
    return *p++;
}

uint16_t rdU16(const uint8_t*& p, const uint8_t* end, bool& ok) {
    if (p + 2 > end) { ok = false; return 0; }
    uint16_t v = uint16_t(p[0]) | (uint16_t(p[1]) << 8);
    p += 2;
    return v;
}

int32_t rdI32(const uint8_t*& p, const uint8_t* end, bool& ok) {
    if (end - p < 4) { ok = false; return 0; }
    uint32_t v = uint32_t(p[0]) | (uint32_t(p[1]) << 8) | (uint32_t(p[2]) << 16) | (uint32_t(p[3]) << 24);
    p += 4; return int32_t(v);
}

uint32_t rdU32(const uint8_t*& p, const uint8_t* end, bool& ok) {
    if (p + 4 > end) { ok = false; return 0; }
    uint32_t v = uint32_t(p[0]) | (uint32_t(p[1]) << 8) | (uint32_t(p[2]) << 16) | (uint32_t(p[3]) << 24);
    p += 4;
    return v;
}

uint64_t rdU64(const uint8_t*& p, const uint8_t* end, bool& ok) {
    if (end - p < 8) { ok = false; return 0; }
    uint64_t v = 0;
    for (unsigned i = 0; i < 8; ++i) v |= uint64_t(p[i]) << (i * 8);
    p += 8;
    return v;
}

float rdF32(const uint8_t*& p, const uint8_t* end, bool& ok) {
    uint32_t u = rdU32(p, end, ok);
    float f = 0;
    std::memcpy(&f, &u, 4);
    return f;
}

void readGoldDetail(const uint8_t*& p, const uint8_t* end, bool& ok, InvItem& item) {
    const auto mass=rdU64(p,end,ok);const auto count=rdU8(p,end,ok);
    if(!ok || count>5 || size_t(end-p)<size_t(count)*13) {ok=false;return;}
    item.weight=float(double(mass)/1000000.0);
    std::array<bool,256> seen{};
    for(unsigned n=0;n<count;++n) {
        GemDetail g;g.socket=rdU8(p,end,ok);g.species=rdU8(p,end,ok);g.microkilograms=rdU32(p,end,ok);
        g.naturalQuality=rdU16(p,end,ok)/100.f;g.cutQuality=rdU16(p,end,ok)/100.f;
        g.damage=rdU8(p,end,ok);g.settingQuality=rdU16(p,end,ok)/100.f;
        if((g.socket>=5 && !(g.socket==255 && count==1)) || seen[g.socket] || g.species<1 || g.species>6 || !g.microkilograms || g.damage>100 || g.naturalQuality>100 || g.cutQuality>100 || g.settingQuality>100)ok=false;
        seen[g.socket]=true;item.gems.push_back(g);
    }
}
std::string rdStr(const uint8_t*& p, const uint8_t* end, bool& ok);
void readItemHeat(const uint8_t*& p, const uint8_t* end, bool& ok, std::vector<InvItem>& items) {
    if (!ok || p == end) return;
    if (size_t(end-p) < items.size()*6) { ok = false; return; }
    for (auto& item : items) {
        item.temperature = rdF32(p,end,ok);
        item.workingTemperature = rdU16(p,end,ok);
        if (!std::isfinite(item.temperature) || item.temperature < 20.f || item.temperature > 65535.f) ok = false;
    }
    if(ok && p!=end) {
        if(rdU8(p,end,ok)!=71 || rdU8(p,end,ok)!=83) {ok=false;return;}
        for(auto& item:items)readGoldDetail(p,end,ok,item);
        if(ok && p!=end) {
            if(rdU8(p,end,ok)!=73 || rdU8(p,end,ok)!=68) {ok=false;return;}
            for(auto& item:items) {item.displayName=rdStr(p,end,ok); if(item.displayName.size()>1024)ok=false;}
            if(ok && end-p>=2 && p[0]==68 && p[1]==89) {
                if(rdU8(p,end,ok)!=68 || rdU8(p,end,ok)!=89) {ok=false;return;}
                for(auto& item:items) {item.dye=rdU8(p,end,ok);if(item.dye>3)ok=false;}
            }
        }
    }
}

std::string rdStr(const uint8_t*& p, const uint8_t* end, bool& ok) {
    uint16_t n = rdU16(p, end, ok);
    if (!ok || p + n > end) { ok = false; return {}; }
    std::string s(reinterpret_cast<const char*>(p), n);
    p += n;
    return s;
}

Material rdMaterial(const uint8_t*& p, const uint8_t* end, bool& ok) {
    const auto value = rdU8(p, end, ok);
    if (!validTerrainMaterial(value)) ok = false;
    return ok ? Material(value) : Material::Grass;
}

float ql(uint16_t x100) { return x100 / 100.f; }
void readRender(const uint8_t*& p, const uint8_t* end, bool& ok, GroundItem& item) {
    item.mineCell=rdU64(p,end,ok);item.floorZ=rdF32(p,end,ok);item.lightSeconds=rdU32(p,end,ok)/1000.f;
    item.mine.present=rdU8(p,end,ok)!=0;
    if(item.mine.present) {
        auto& m=item.mine;m.floor=rdF32(p,end,ok);m.rise=rdF32(p,end,ok);
        m.dir=rdU8(p,end,ok);m.status=rdU8(p,end,ok);m.openFaces=rdU8(p,end,ok);
        const auto flags=rdU8(p,end,ok);m.entrance=flags&1;m.supported=flags&2;m.worn=flags&4;m.warning=flags&8;
        m.mineral=rdU16(p,end,ok);for(auto& mineral:m.faceMinerals)mineral=rdU16(p,end,ok);
        if(!std::isfinite(m.floor)||!std::isfinite(m.rise)||std::abs(m.rise)>1||m.dir>3||m.status>2)ok=false;
    }
    if(!std::isfinite(item.floorZ))ok=false;
    const auto count=rdU16(p,end,ok);
    if (count & 0x2000) {
        item.pileCount=rdU32(p,end,ok);
        if (count!=0x2000 || item.pileCount<4 || item.mine.present || !item.id) ok=false;
        return;
    }
    item.pileEligible=(count & 0x4000)!=0;
    const auto n=count & 0x3fff;
    if (!ok || n>1536 || size_t(end-p)<size_t(n)*48) { ok=false; return; }
    item.renderParts.resize(n);
    for (auto& part:item.renderParts) {
        part.type=rdU16(p,end,ok);
        float* values[]={&part.x,&part.y,&part.z,&part.sx,&part.sy,&part.sz,&part.yaw,&part.r,&part.g,&part.b};
        for (auto* value:values) { *value=rdF32(p,end,ok); if (!std::isfinite(*value)) ok=false; }
        part.targetKind=rdU8(p,end,ok); part.targetX=rdU16(p,end,ok); part.targetY=rdU16(p,end,ok); part.targetEdge=rdU8(p,end,ok);
        if (part.targetKind==12 || part.targetKind==13) {
            part.expectedChild=rdU64(p,end,ok);
            part.lightSeconds=rdU32(p,end,ok)/1000.f;
            if (!part.expectedChild || (part.targetKind==12 ? part.targetX>=8 : part.targetX!=0) || part.targetY || part.targetEdge) ok=false;
        }
        if (part.sx<0 || part.sy<0 || part.sz<0 || part.sx>100 || part.sy>100 || part.sz>100) ok=false;
    }
    if(count & 32768) {item.displayName=rdStr(p,end,ok);if(item.displayName.size()>1024)ok=false;}
}


} // namespace

std::vector<uint8_t> frame(uint16_t msgId, const uint8_t* payload, uint32_t payloadLen) {
    std::vector<uint8_t> out;
    uint32_t body = 2 + payloadLen;
    pushU32(out, body);
    pushU16(out, msgId);
    if (payload && payloadLen) out.insert(out.end(), payload, payload + payloadLen);
    return out;
}

std::vector<uint8_t> encodeRespawn(bool atBody) {
    const uint8_t mode = atBody ? 1 : 0;
    return frame(18, &mode, 1);
}

std::vector<uint8_t> encodeCommand(const std::array<uint8_t,16>& id, uint64_t revision, const std::vector<uint8_t>& inner) {
    if (inner.size() < 6 || inner.size() > 1028) return {};
    std::vector<uint8_t> p(id.begin(), id.end());
    pushU64(p, revision);
    p.insert(p.end(), inner.begin() + 4, inner.end());
    return frame(14, p.data(), uint32_t(p.size()));
}

std::vector<uint8_t> encodeHandshake(uint16_t version) {
    uint8_t p[2] = {uint8_t(version), uint8_t(version >> 8)};
    return frame(1, p, 2);
}

std::vector<uint8_t> encodeLogin(const std::string& user, const std::string& pass) {
    std::vector<uint8_t> p;
    pushStr(p, user);
    pushStr(p, pass);
    return frame(2, p.data(), uint32_t(p.size()));
}

std::vector<uint8_t> encodeMove(uint32_t sequence, float yaw, int8_t forward, int8_t strafe, int8_t vertical) {
    std::vector<uint8_t> p;
    pushU32(p, sequence);
    pushF32(p, yaw);
    p.push_back(uint8_t(forward));
    p.push_back(uint8_t(strafe));
    p.push_back(uint8_t(vertical));
    return frame(3, p.data(), uint32_t(p.size()));
}

std::vector<uint8_t> encodeEmpty(uint16_t msgId) { return frame(msgId, nullptr, 0); }

std::vector<uint8_t> encodePlaceWall(EdgeKind kind, uint16_t x, uint16_t y) {
    std::vector<uint8_t> p;
    pushU8(p, uint8_t(kind));
    pushU16(p, x);
    pushU16(p, y);
    return frame(7, p.data(), uint32_t(p.size()));
}

std::vector<uint8_t> encodeSelect(uint8_t slot) {
    return frame(9, &slot, 1);
}

std::vector<uint8_t> encodeChat(const std::string& text) {
    std::vector<uint8_t> p;
    pushStr(p, text);
    return frame(10, p.data(), uint32_t(p.size()));
}

std::vector<uint8_t> encodeContextQuery(uint32_t token, const ContextTarget& t) {
    std::vector<uint8_t> p;
    pushU32(p, token);
    pushU8(p, t.kind);
    pushU16(p, t.x);
    pushU16(p, t.y);
    pushU8(p, t.edge);
    pushU64(p, t.id);
    if (t.kind==12 || t.kind==13) pushU64(p,t.expectedChild);
    return frame(11, p.data(), uint32_t(p.size()));
}

std::vector<uint8_t> encodeContextAct(uint16_t act, const ContextTarget& t) {
    std::vector<uint8_t> p;
    pushU16(p, act);
    pushU8(p, t.kind);
    pushU16(p, t.x);
    pushU16(p, t.y);
    pushU8(p, t.edge);
    pushU64(p, t.id);
    if (t.kind==12 || t.kind==13) pushU64(p,t.expectedChild);
    return frame(12, p.data(), uint32_t(p.size()));
}

std::vector<uint8_t> encodeDropItems(const std::vector<EntityId>& ids) {
    if (ids.empty() || ids.size() > 60) return {};
    std::vector<uint8_t> p;
    pushU16(p, uint16_t(ids.size()));
    for (const auto id : ids) pushU64(p, id);
    return frame(6, p.data(), uint32_t(p.size()));
}

std::vector<uint8_t> encodeDropPileItems(const std::vector<EntityId>& ids) {
    if (ids.empty() || ids.size() > 60) return {};
    std::vector<uint8_t> p;
    pushU16(p, uint16_t(ids.size()));
    for (const auto id : ids) pushU64(p, id);
    return frame(28, p.data(), uint32_t(p.size()));
}

std::vector<uint8_t> encodeCombat(uint8_t op, uint32_t seq, EntityId target) {
    std::vector<uint8_t> p; pushU8(p,op); pushU32(p,seq); pushU64(p,target);
    return frame(16,p.data(),uint32_t(p.size()));
}
std::vector<uint8_t> encodeAnimalCommand(uint8_t operation, EntityId animal, EntityId mate, const std::string& name) {
    std::vector<uint8_t> p;
    pushU8(p,operation); pushU64(p,animal); pushU64(p,mate); pushStr(p,name);
    return frame(15,p.data(),uint32_t(p.size()));
}

std::vector<uint8_t> encodeIdentity(uint8_t operation, EntityId target, EntityId tool, const std::string& text) {
    std::vector<uint8_t> p;pushU8(p,operation);pushU64(p,target);pushU64(p,tool);pushStr(p,text);
    return frame(23,p.data(),uint32_t(p.size()));
}
std::vector<uint8_t> encodeTrade(uint8_t op, EntityId trade, uint32_t revision, EntityId item, uint32_t quantity) {
    std::vector<uint8_t> p; pushU8(p,op); pushU64(p,trade); pushU32(p,revision); pushU64(p,item); pushU32(p,quantity); return frame(20,p.data(),uint32_t(p.size()));
}
std::vector<uint8_t> encodeDocument(uint8_t op, EntityId id, EntityId auxiliary, const std::string& text) {
    std::vector<uint8_t> p; pushU8(p,op); pushU64(p,id); pushU64(p,auxiliary); pushStr(p,text);
    return frame(19,p.data(),uint32_t(p.size()));
}
std::vector<uint8_t> encodeContainerCommand(uint8_t op, EntityId container, EntityId item) {
    std::vector<uint8_t> p; pushU8(p,op); pushU64(p,container); pushU64(p,item);
    return frame(22,p.data(),uint32_t(p.size()));
}
std::vector<uint8_t> encodeContainerTransfer(EntityId source, EntityId target, const std::vector<EntityId>& items) {
    if (source == target || items.empty() || items.size() > kMaxContainerTransferItems) return {};
    std::vector<EntityId> unique;
    for (auto id : items) {
        if (!id || id == target || std::find(unique.begin(),unique.end(),id) != unique.end()) return {};
        unique.push_back(id);
    }
    std::vector<uint8_t> p; pushU64(p,source); pushU64(p,target); pushU16(p,uint16_t(items.size()));
    for (auto id : items) pushU64(p,id);
    return frame(26,p.data(),uint32_t(p.size()));
}
std::vector<uint8_t> encodePourFluid(EntityId source, EntityId target, ItemType fluid) {
    std::vector<uint8_t> p;pushU64(p,source);pushU64(p,target);pushU16(p,uint16_t(fluid));
    return frame(21,p.data(),uint32_t(p.size()));
}
std::vector<uint8_t> encodeCivic(uint8_t operation, EntityId target, uint64_t argument, const std::string& text) {
    std::vector<uint8_t> p;
    pushU8(p,operation); pushU64(p,target); pushU64(p,argument); pushStr(p,text);
    return frame(17,p.data(),uint32_t(p.size()));
}

std::vector<uint8_t> encodeCivicContext(uint16_t action, const ContextTarget& t, uint64_t argument, uint64_t auxiliary, const std::string& text) {
    if(text.size()>512) return {};
    std::vector<uint8_t> p;
    pushU16(p,action); pushU8(p,t.kind); pushU16(p,t.x); pushU16(p,t.y); pushU8(p,t.edge); pushU64(p,t.id);
    if(t.kind==12 || t.kind==13) pushU64(p,t.expectedChild);
    pushU64(p,argument); pushU64(p,auxiliary); pushStr(p,text);
    return frame(27,p.data(),uint32_t(p.size()));
}

std::vector<uint8_t> encodeEcologyRecovery(uint16_t x,uint16_t y) {
    std::vector<uint8_t> p;pushU16(p,x);pushU16(p,y);return frame(24,p.data(),uint32_t(p.size()));
}

static bool decodeOne(uint16_t id, const uint8_t* p, const uint8_t* end, Incoming& m) {
    bool ok = true;
    switch (id) {
    case 160: {
        m.kind=Incoming::Kind::Environment;
        m.chunk.x=rdU16(p,end,ok);m.chunk.y=rdU16(p,end,ok);
        m.baseRevision=rdU64(p,end,ok);m.revision=rdU64(p,end,ok);
        if(!ok || end-p>2048 || (end-p)%8 || !m.baseRevision || m.revision<=m.baseRevision)return false;
        for(auto entry=p;entry<end;entry+=8)if((unsigned(entry[0])+(unsigned(entry[1])<<8))>=1024)return false;
        m.ecology.assign(p,end);p=end;break;
    }
    case 159: {
        m.kind=Incoming::Kind::Environment;
        m.chunk.x=rdU16(p,end,ok);m.chunk.y=rdU16(p,end,ok);m.revision=rdU64(p,end,ok);
        if(end-p!=6144 || !m.revision) {ok=false;break;}
        m.ecology.assign(p,end);p=end;break;
    }
    case 158: {
        m.kind=Incoming::Kind::Ecology;m.chunk.x=rdU16(p,end,ok);m.chunk.y=rdU16(p,end,ok);
        if(!ok || end-p>1164) return false;
        m.ecology.assign(p,end);EcologySurface check;
        return check.apply(m.ecology)!=EcologySurface::Result::Invalid;
    }
    case 157: {
        m.kind=Incoming::Kind::LockEdges;
        const auto reset=rdU8(p,end,ok); m.lockEdgesReset=reset!=0;
        const auto count=rdU16(p,end,ok);
        if (!ok || reset>1 || count>1024 || size_t(end-p)!=size_t(count)*5) return false;
        for (uint16_t i=0;i<count;++i) {
            Wall edge; const auto axis=rdU8(p,end,ok);
            if (axis>1) return false;
            edge.kind=axis ? EdgeKind::Vertical : EdgeKind::Horizontal;
            edge.x=rdU16(p,end,ok); edge.y=rdU16(p,end,ok); m.lockEdges.push_back(edge);
        }
        return ok && p==end;
    }
    case 156: m.kind=Incoming::Kind::PrintProgress; m.itemId=rdU64(p,end,ok); m.documentPage=rdU16(p,end,ok); m.documentPages=rdU16(p,end,ok); return ok && p==end && m.documentPage<=m.documentPages && m.documentPages<=100;
    case 155: m.kind=Incoming::Kind::TradeClosed; m.text=rdStr(p,end,ok); return ok && p==end;
    case 154: {
        m.kind=Incoming::Kind::TradeState; auto& t=m.trade; t.id=rdU64(p,end,ok); t.revision=rdU32(p,end,ok); t.committing=rdU8(p,end,ok)!=0; t.peer=rdStr(p,end,ok);
        for(auto* s:{&t.own,&t.other}) {
            s->finalized=rdU8(p,end,ok)!=0; s->accepted=rdU8(p,end,ok)!=0; auto n=rdU8(p,end,ok); if(n>60) return false;
            for(unsigned j=0;j<n && ok;++j) { TradeItem i; i.id=rdU64(p,end,ok); i.type=ItemType(rdU16(p,end,ok)); i.quality=ql(rdU16(p,end,ok)); i.damage=rdU8(p,end,ok); i.weight=rdU32(p,end,ok)/1000.f; i.coins=rdU32(p,end,ok); i.material=ItemMaterial(rdU8(p,end,ok)); InvItem detail; readGoldDetail(p,end,ok,detail); if(!i.coins)i.weight=detail.weight; i.gems=std::move(detail.gems); if(i.damage & 128) {i.damage &= 127;i.displayName=rdStr(p,end,ok);if(i.displayName.size()>1024)ok=false;} s->items.push_back(i); }
        }
        return ok && p==end && t.own.items.size()+t.other.items.size()<=60;
    }
    case 152:
        m.kind=Incoming::Kind::DocumentView; m.itemId=rdU64(p,end,ok);
        m.documentPage=rdU16(p,end,ok); m.documentPages=rdU16(p,end,ok);
        m.documentCharacters=rdU32(p,end,ok); m.documentQuality=ql(rdU16(p,end,ok));
        m.documentMode=rdU8(p,end,ok); m.text=rdStr(p,end,ok); m.documentClue=rdStr(p,end,ok);
        return ok && p==end && m.documentPages<=100 && m.documentPage<=m.documentPages && m.documentCharacters<=200000;
    case 153: m.kind=Incoming::Kind::DocumentSaved; m.itemId=rdU64(p,end,ok); return ok && p==end;
    case 145: {
        m.kind=Incoming::Kind::CivicState; m.civicAction=rdU16(p,end,ok);
        auto& target=m.civicTarget;
        target.kind=rdU8(p,end,ok); target.x=rdU16(p,end,ok); target.y=rdU16(p,end,ok);
        target.edge=rdU8(p,end,ok); target.id=rdU64(p,end,ok);
        if(target.kind==12 || target.kind==13) target.expectedChild=rdU64(p,end,ok);
        if(target.kind>14 || target.edge>1) return false;
        m.text=rdStr(p,end,ok);
        auto count=rdU16(p,end,ok); if(count>256) return false;
        for(unsigned i=0; i<count && ok; ++i) {
            CivicRecord r; r.kind=rdU8(p,end,ok); r.id=rdU64(p,end,ok); r.parent=rdU64(p,end,ok);
            r.x=rdF32(p,end,ok); r.y=rdF32(p,end,ok); r.radius=rdF32(p,end,ok); r.flags=rdU8(p,end,ok);
            r.label=rdStr(p,end,ok); r.detail=rdStr(p,end,ok);
            r.quality=rdF32(p,end,ok);r.capacity=rdU8(p,end,ok);r.home=rdU8(p,end,ok);r.deployed=rdU8(p,end,ok);r.incoming=rdU8(p,end,ok);
            r.alarmUntil=rdU64(p,end,ok);r.paidUntil=rdU64(p,end,ok);r.guardId=rdU64(p,end,ok);
            if(r.kind<1 || r.kind>12 || r.flags>2 || !std::isfinite(r.quality) || r.quality<0 || r.quality>100 || r.capacity>10 || r.home>10 || r.deployed>10 || r.incoming>4 || !std::isfinite(r.x) || !std::isfinite(r.y) || !std::isfinite(r.radius) || r.radius<0) return false;
            m.civicRecords.push_back(std::move(r));
        }
        break;
    }
    case 144: {
        m.kind=Incoming::Kind::Locomotion; auto& l=m.locomotion;
        l.mode=rdU8(p,end,ok); l.walkSpeed=rdF32(p,end,ok); l.slowAngle=rdF32(p,end,ok);
        l.walkAngle=rdF32(p,end,ok); l.exitAngle=rdF32(p,end,ok); l.climbSpeed=rdF32(p,end,ok); l.exhaustedSpeed=rdF32(p,end,ok);
        if(!std::isfinite(l.exhaustedSpeed) || l.exhaustedSpeed<0 || l.mode>3 || !std::isfinite(l.walkSpeed) || l.walkSpeed<0 ||
           !std::isfinite(l.slowAngle) || !std::isfinite(l.walkAngle) || !std::isfinite(l.exitAngle) ||
           !std::isfinite(l.climbSpeed) || l.slowAngle<0 || l.walkAngle<=l.slowAngle ||
           l.walkAngle>=90 || l.exitAngle<=0 || l.exitAngle>=l.walkAngle || l.climbSpeed<0) return false;
        break;
    }
    case 142: {
        m.kind=Incoming::Kind::CombatState; auto& c=m.combat;
        c.actorKind=rdU8(p,end,ok); c.actor=rdU64(p,end,ok); c.life=rdU64(p,end,ok);
        c.sequence=rdU32(p,end,ok); c.target=rdU64(p,end,ok);
        c.phase=rdU8(p,end,ok); c.stance=rdU8(p,end,ok); c.remainingMs=rdU32(p,end,ok);
        c.mainHand=rdU64(p,end,ok); c.offHand=rdU64(p,end,ok);
        if(c.actorKind>1 || c.phase>7 || c.stance>2) return false;
        break;
    }
    case 143: {
        m.kind=Incoming::Kind::CombatOutcome;
        m.combat.actor=rdU64(p,end,ok); m.combat.sequence=rdU32(p,end,ok);
        m.combat.target=rdU64(p,end,ok); m.combatDamage=rdF32(p,end,ok);
        const auto broken=rdU8(p,end,ok);
        if(broken>1 || !std::isfinite(m.combatDamage) || m.combatDamage<0) return false;
        m.guardBroken=broken!=0; break;
    }
    case 141: {
        m.kind = Incoming::Kind::AnimalInfo;
        m.itemId = rdU64(p,end,ok);
        m.animalOwner = rdU8(p,end,ok) != 0;
        m.text = rdStr(p,end,ok);
        const auto count = rdU8(p,end,ok);
        if (count > 32) return false;
        for (unsigned i=0;i<count && ok;++i) {
            const auto mate = rdU64(p,end,ok);
            auto label = rdStr(p,end,ok);
            m.animalMates.emplace_back(mate,std::move(label));
        }
        break;
    }
    case 100:
        m.kind = Incoming::Kind::HandshakeOk;
        m.proto = rdU16(p, end, ok);
        break;
    case 101:
        m.kind = Incoming::Kind::LoginOk;
        m.playerId = rdU64(p, end, ok);
        m.x = rdF32(p, end, ok);
        m.y = rdF32(p, end, ok);
        m.z = rdF32(p, end, ok);
        m.yaw = rdF32(p, end, ok);
        break;
    case 102:
        m.kind = Incoming::Kind::LoginFail;
        m.text = rdStr(p, end, ok);
        break;
    case 103: {
        m.kind = Incoming::Kind::Snapshot;
        auto& s = m.snapshot;
        s.width = rdU16(p, end, ok);
        s.height = rdU16(p, end, ok);
        s.chunkSize = rdU16(p, end, ok);
        s.waterHeight = rdI32(p, end, ok);
        uint16_t np = rdU16(p, end, ok);
        if (!ok || np > size_t(end - p) / 26) return false;
        s.players.resize(np);
        for (uint16_t i = 0; i < np && ok; ++i) {
            s.players[i].id = rdU64(p, end, ok);
            s.players[i].x = rdF32(p, end, ok);
            s.players[i].y = rdF32(p, end, ok);
            s.players[i].z = rdF32(p, end, ok);
            s.players[i].yaw = rdF32(p, end, ok);
            s.players[i].name = rdStr(p, end, ok);
        }
        break;
    }
    case 104:
        m.kind = Incoming::Kind::Joined;
        m.player.id = rdU64(p, end, ok);
        m.player.x = rdF32(p, end, ok);
        m.player.y = rdF32(p, end, ok);
        m.player.z = rdF32(p, end, ok);
        m.player.yaw = rdF32(p, end, ok);
        m.player.name = rdStr(p, end, ok);
        break;
    case 105:
        m.kind = Incoming::Kind::Left;
        m.playerId = rdU64(p, end, ok);
        break;
    case 164:
        m.kind = Incoming::Kind::Emote;
        m.emoteId = rdU8(p, end, ok);
        m.emoteActor = rdU64(p, end, ok);
        m.emoteTarget = rdU64(p, end, ok);
        m.x = rdF32(p, end, ok);
        m.y = rdF32(p, end, ok);
        m.z = rdF32(p, end, ok);
        m.text = rdStr(p, end, ok);
        return ok && p == end && m.emoteId >= 1 && m.emoteId <= kEmoteCount &&
            m.emoteActor && m.emoteTarget && m.emoteActor != m.emoteTarget &&
            std::isfinite(m.x) && std::isfinite(m.y) && std::isfinite(m.z) &&
            !m.text.empty() && m.text.size() <= 160;
    case 163: {
        m.kind=Incoming::Kind::RestState;
        auto& r=m.rest;
        r.actor=rdU64(p,end,ok);r.life=rdU64(p,end,ok);r.revision=rdU64(p,end,ok);
        r.mode=rdU8(p,end,ok);r.support=rdU64(p,end,ok);r.slot=rdU8(p,end,ok);
        r.surfaceHeight=rdF32(p,end,ok);r.yaw=rdF32(p,end,ok);
        if (p!=end || !r.actor || !r.life || !r.revision || r.mode>2 || r.slot>1 ||
            !std::isfinite(r.surfaceHeight) || r.surfaceHeight<0 || r.surfaceHeight>3 ||
            !std::isfinite(r.yaw) || (r.mode ? !r.support : (r.support || r.slot || r.surfaceHeight))) ok=false;
        break;
    }
    case 150: {
        m.kind=Incoming::Kind::Equipment;
        auto& e=m.equipment;e.actor=rdU64(p,end,ok);e.life=rdU64(p,end,ok);e.revision=rdU64(p,end,ok);
        size_t slot=0;
        for(auto& i:e.worn) { i.id=rdU64(p,end,ok);i.type=ItemType(rdU16(p,end,ok));i.material=ItemMaterial(rdU8(p,end,ok));i.quality=ql(rdU16(p,end,ok));i.damage=rdU8(p,end,ok);
            if(i.damage>100 || i.quality>100 || (i.id ? (wearableSlot(i.type)!=int(slot)) : (uint16_t(i.type)!=65535 || uint8_t(i.material)!=255 || i.quality!=0 || i.damage!=0)))ok=false;
            ++slot; }
        if(p!=end && ok) {
            const auto count=rdU8(p,end,ok);std::array<unsigned,8> counts{};
            constexpr unsigned limits[]={3,4,4,5,5,1,1,1};
            if(count>24) {ok=false;break;}
            for(unsigned n=0;n<count && ok;++n) {
                const auto z=rdU8(p,end,ok);InvItem i;
                i.id=rdU64(p,end,ok);i.type=ItemType(rdU16(p,end,ok));i.material=ItemMaterial(rdU8(p,end,ok));i.quality=ql(rdU16(p,end,ok));i.damage=rdU8(p,end,ok);
                readGoldDetail(p,end,ok,i);
                const unsigned type=uint16_t(i.type);
                const bool fits=z==0?type==331:z==1||z==2?type==332:z==3||z==4?type==330:z==5?type==333:type>=330&&type<=337;
                if(z>7 || !i.id || i.damage>=100 || i.quality>100 || !fits || ++counts[z]>limits[z]) {ok=false;break;}
                for(const auto& old:e.accessories)if(old.second.id==i.id)ok=false;
                e.accessories.emplace_back(z,std::move(i));
            }
            if(ok && end-p>=2 && p[0]==68 && p[1]==89) {
                if(rdU8(p,end,ok)!=68 || rdU8(p,end,ok)!=89) {ok=false;break;}
                for(auto& item:e.worn) {item.dye=rdU8(p,end,ok);if(item.dye>3 || (!item.id && item.dye))ok=false;}
            }
            if(ok && p!=end) {
                if(rdU8(p,end,ok)!=67 || rdU8(p,end,ok)!=84) {ok=false;break;}
                e.cart=rdU64(p,end,ok);
            }
            if(ok && p!=end) {
                if(rdU8(p,end,ok)!=77 || rdU8(p,end,ok)!=84) {ok=false;break;}
                e.mount=rdU64(p,end,ok);
                if(e.mount && (e.mount>>56)!=5)ok=false;
            }
        }
        break;
    }
    case 151:
        m.kind=Incoming::Kind::Burden;
        m.burden.kg=rdF32(p,end,ok);m.burden.comfortable=rdF32(p,end,ok);m.burden.maximum=rdF32(p,end,ok);m.burden.speed=rdF32(p,end,ok);
        if(!std::isfinite(m.burden.kg)||!std::isfinite(m.burden.comfortable)||!std::isfinite(m.burden.maximum)||!std::isfinite(m.burden.speed)||m.burden.kg<0||m.burden.comfortable<=0||m.burden.maximum<=m.burden.comfortable||m.burden.speed<0||m.burden.speed>1)ok=false;
        break;
    case 106:
        m.kind = Incoming::Kind::Moved;
        m.playerId = rdU64(p, end, ok);
        m.x = rdF32(p, end, ok);
        m.y = rdF32(p, end, ok);
        m.z = rdF32(p, end, ok);
        m.yaw = rdF32(p, end, ok);
        break;
    case 130:
        m.kind = Incoming::Kind::InputAck;
        m.sequence = rdU32(p, end, ok);
        m.x = rdF32(p, end, ok);
        m.y = rdF32(p, end, ok);
        m.z = rdF32(p, end, ok);
        m.yaw = rdF32(p, end, ok);
        break;
    case 107: {
        m.kind = Incoming::Kind::Corners;
        uint16_t n = rdU16(p, end, ok);
        for (uint16_t i = 0; i < n && ok; ++i) {
            uint16_t cx = rdU16(p, end, ok);
            uint16_t cy = rdU16(p, end, ok);
            int32_t h = rdI32(p, end, ok);
            Material mat = rdMaterial(p, end, ok);
            m.corners.emplace_back(cx, cy, h, mat);
        }
        break;
    }
    case 149:
        m.kind=Incoming::Kind::VesselConstruction;m.itemId=rdU64(p,end,ok);m.actionStatus=rdU8(p,end,ok);m.text=rdStr(p,end,ok);
        if(m.actionStatus>1) ok=false;
        break;
    case 148: {
        m.kind=Incoming::Kind::VesselPreview;
        m.actionId=rdU16(p,end,ok);m.itemId=rdU64(p,end,ok);m.vessel.type=rdU16(p,end,ok);
        m.x=rdF32(p,end,ok);m.y=rdF32(p,end,ok);m.yaw=rdF32(p,end,ok);
        if(m.actionId<800||m.actionId>804||m.vessel.type!=m.actionId-800+187||
           !std::isfinite(m.x)||!std::isfinite(m.y)||!std::isfinite(m.yaw)||m.x<0||m.y<0) ok=false;
        break;
    }
    case 147: {
        m.kind=Incoming::Kind::Vessel;
        auto& v=m.vessel;
        v.id=rdU64(p,end,ok);v.type=rdU16(p,end,ok);
        v.x=rdF32(p,end,ok);v.y=rdF32(p,end,ok);v.yaw=rdF32(p,end,ok);
        v.speed=rdF32(p,end,ok);v.throttle=rdF32(p,end,ok);
        v.flags=rdU8(p,end,ok);v.damage=rdU8(p,end,ok);v.helm=rdU64(p,end,ok);
        const unsigned n=rdU8(p,end,ok);
        if(n>24 || v.type<187 || v.type>191 || !std::isfinite(v.x) || !std::isfinite(v.y) ||
           !std::isfinite(v.yaw) || !std::isfinite(v.speed) || !std::isfinite(v.throttle)) {ok=false;break;}
        for(unsigned i=0;i<n && ok;++i) {
            VesselPassenger a;a.id=rdU64(p,end,ok);a.x=rdF32(p,end,ok);a.y=rdF32(p,end,ok);a.z=rdF32(p,end,ok);
            if(!std::isfinite(a.x)||!std::isfinite(a.y)||!std::isfinite(a.z)) ok=false;
            v.passengers.push_back(a);
        }
        v.windX=rdF32(p,end,ok);v.windY=rdF32(p,end,ok);
        v.cargoKg=rdF32(p,end,ok);v.capacityKg=rdF32(p,end,ok);
        v.peopleCapacity=rdU8(p,end,ok);v.animals=rdU8(p,end,ok);v.animalCapacity=rdU8(p,end,ok);
        if(!std::isfinite(v.windX)||!std::isfinite(v.windY)||!std::isfinite(v.cargoKg)||!std::isfinite(v.capacityKg)||
           v.damage>100||v.flags>7||v.throttle<0||v.throttle>1||v.cargoKg<0||v.capacityKg<=0||
           v.peopleCapacity>24||n>v.peopleCapacity||v.animalCapacity>8||v.animals>v.animalCapacity) ok=false;
        break;
    }
    case 108:
        m.kind = Incoming::Kind::ItemSpawn;
        m.item.id = rdU64(p, end, ok);
        m.item.type = ItemType(rdU16(p, end, ok));
        m.item.material = ItemMaterial(rdU8(p, end, ok));
        m.item.quality = ql(rdU16(p, end, ok));
        m.item.damage = rdU8(p, end, ok);
        m.item.weight = rdU32(p, end, ok) / 1000.f;
        m.item.tileX = rdU16(p, end, ok);
        m.item.tileY = rdU16(p, end, ok);
        m.item.ox = rdF32(p, end, ok);
        m.item.oy = rdF32(p, end, ok);
        m.item.deathSpawn = (rdU8(p, end, ok) & 1) != 0;
        readRender(p,end,ok,m.item);
        break;
    case 109:
        m.kind = Incoming::Kind::ItemRemove;
        m.itemId = rdU64(p, end, ok);
        break;
    case 139:
        m.kind=Incoming::Kind::WallRemoved;
        m.wall.kind=EdgeKind(rdU8(p,end,ok));m.wall.x=rdU16(p,end,ok);m.wall.y=rdU16(p,end,ok);break;
    case 110:
        m.kind = Incoming::Kind::Wall;
        m.wall.kind = EdgeKind(rdU8(p, end, ok));
        m.wall.x = rdU16(p, end, ok);
        m.wall.y = rdU16(p, end, ok);
        m.wall.type = ItemType(rdU16(p, end, ok));
        m.wall.quality = ql(rdU16(p, end, ok));
        break;
    case 111: {
        m.kind = Incoming::Kind::Inventory;
        m.selected = rdU8(p, end, ok);
        uint16_t n = rdU16(p, end, ok);
        m.inventory.resize(n);
        for (uint16_t i = 0; i < n && ok; ++i) {
            m.inventory[i].id = rdU64(p, end, ok);
            m.inventory[i].type = ItemType(rdU16(p, end, ok));
            m.inventory[i].material = ItemMaterial(rdU8(p, end, ok));
            m.inventory[i].quality = ql(rdU16(p, end, ok));
            m.inventory[i].damage = rdU8(p, end, ok);
            m.inventory[i].weight = rdU32(p, end, ok) / 1000.f;
        }
        m.carriedLightSeconds=rdU32(p,end,ok)/1000.f;
        if (p != end) {
            m.activeWaterContainer = rdU64(p,end,ok);
            m.activeWaterItem = rdU64(p,end,ok);
            if ((m.activeWaterContainer == 0) != (m.activeWaterItem == 0) ||
                (m.activeWaterItem && m.selected != 255)) return false;
        }
        readItemHeat(p,end,ok,m.inventory);
        break;
    }
    case 140:
        m.kind = Incoming::Kind::ActionQueue;
        m.queuedActions = rdU8(p, end, ok);
        m.queueCapacity = rdU8(p, end, ok);
        if (m.queueCapacity < 1 || m.queueCapacity > 100 || m.queuedActions > m.queueCapacity) return false;
        break;
    case 112:
        m.kind = Incoming::Kind::Skills;
        m.skills.foraging = ql(rdU16(p, end, ok));
        m.skills.carpentry = ql(rdU16(p, end, ok));
        m.skills.digging = ql(rdU16(p, end, ok));
        m.skills.woodcutting = ql(rdU16(p, end, ok));
        m.skills.blacksmithing=ql(rdU16(p,end,ok)); m.skills.masonry=ql(rdU16(p,end,ok));
        m.skills.farming=ql(rdU16(p,end,ok)); m.skills.hunting=ql(rdU16(p,end,ok));
        m.skills.pottery=ql(rdU16(p,end,ok)); m.skills.ropeMaking=ql(rdU16(p,end,ok));
        m.skills.mind=ql(rdU16(p,end,ok));
        m.skills.mining=ql(rdU16(p,end,ok)); m.skills.prospecting=ql(rdU16(p,end,ok));
        m.skills.construction=ql(rdU16(p,end,ok));
        m.skills.paving=ql(rdU16(p,end,ok));
        m.skills.animalHusbandry=ql(rdU16(p,end,ok));
        m.skills.weaponry=ql(rdU16(p,end,ok)); m.skills.defence=ql(rdU16(p,end,ok));
        m.skills.butchering=ql(rdU16(p,end,ok));
        m.skills.climbing=ql(rdU16(p,end,ok));
        m.skills.fishing=ql(rdU16(p,end,ok));
        m.skills.lawkeeper=ql(rdU16(p,end,ok));
        m.skills.weaving=ql(rdU16(p,end,ok));
        m.skills.gardening=ql(rdU16(p,end,ok));
        m.skills.clothmaking=ql(rdU16(p,end,ok)); m.skills.leatherworking=ql(rdU16(p,end,ok)); m.skills.strength=ql(rdU16(p,end,ok)); m.skills.writing=ql(rdU16(p,end,ok)); m.skills.lockpicking=ql(rdU16(p,end,ok)); m.skills.goldsmithing=ql(rdU16(p,end,ok)); m.skills.repair=ql(rdU16(p,end,ok)); m.skills.swimming=ql(rdU16(p,end,ok));
        break;
    case 113:
        m.kind = Incoming::Kind::Log;
        m.text = rdStr(p, end, ok);
        break;
    case 114:
        m.kind = Incoming::Kind::Error;
        m.text = rdStr(p, end, ok);
        break;
    case 115:
        m.kind = Incoming::Kind::Chat;
        m.player.name = rdStr(p, end, ok);
        m.text = rdStr(p, end, ok);
        break;
    case 116: {
        m.kind = Incoming::Kind::ContextMenu;
        m.token = rdU32(p, end, ok);
        uint8_t n = rdU8(p, end, ok);
        m.actions.resize(n);
        for (uint8_t i = 0; i < n && ok; ++i) {
            uint16_t act = rdU16(p, end, ok);
            uint8_t group = rdU8(p, end, ok);
            std::string label = rdStr(p, end, ok);
            m.actions[i] = {act, group, std::move(label)};
        }
        break;
    }
    case 137:
    case 138:
    case 117: {
        m.kind = id==137 ? Incoming::Kind::ChunkBegin : (id==138 ? Incoming::Kind::ObjectPage : Incoming::Kind::Chunk);
        if(id!=117) { m.revision=rdU64(p,end,ok); if(!m.revision) return false; }
        if(id==138) { m.pageOffset=rdU32(p,end,ok); const auto last=rdU8(p,end,ok); if(last>1) return false; m.pageLast=last; }
        auto& c = m.chunk;
        c.x = rdU16(p, end, ok);
        c.y = rdU16(p, end, ok);
        if(id!=138) {
        c.tileW = rdU16(p, end, ok);
        c.tileH = rdU16(p, end, ok);
        const size_t nCorners = size_t(c.tileW + 1) * size_t(c.tileH + 1);
        if (!ok || !c.tileW || !c.tileH || c.tileW > 32 || c.tileH > 32 || nCorners > size_t(end - p) / 5) return false;
        c.corners.resize(nCorners);
        for (size_t i = 0; i < nCorners && ok; ++i) {
            c.corners[i].height = rdI32(p, end, ok);
            c.corners[i].material = rdMaterial(p, end, ok);
        }
        for(auto &h:c.habitat) h=rdU8(p,end,ok);
        }
        uint16_t nw = rdU16(p, end, ok);
        if (!ok || (id==138 && nw>64) || nw > size_t(end - p) / 8) return false;
        c.walls.resize(nw);
        for (uint16_t i = 0; i < nw && ok; ++i) {
            c.walls[i].kind = EdgeKind(rdU8(p, end, ok));
            c.walls[i].x = rdU16(p, end, ok);
            c.walls[i].y = rdU16(p, end, ok);
            c.walls[i].type = ItemType(rdU16(p, end, ok));
            c.walls[i].quality = ql(rdU16(p, end, ok));
        }
        uint16_t ni = rdU16(p, end, ok);
        if (!ok || (id==138 && size_t(nw)+ni>64) || ni > size_t(end - p) / 29) return false;
        c.items.resize(ni);
        for (uint16_t i = 0; i < ni && ok; ++i) {
            c.items[i].id = rdU64(p, end, ok);
            c.items[i].type = ItemType(rdU16(p, end, ok));
            c.items[i].material = ItemMaterial(rdU8(p, end, ok));
            c.items[i].quality = ql(rdU16(p, end, ok));
            c.items[i].damage = rdU8(p, end, ok);
            c.items[i].weight = rdU32(p, end, ok) / 1000.f;
            c.items[i].tileX = rdU16(p, end, ok);
            c.items[i].tileY = rdU16(p, end, ok);
            c.items[i].ox = rdF32(p, end, ok);
            c.items[i].oy = rdF32(p, end, ok);
            readRender(p,end,ok,c.items[i]);
        }
        uint16_t nt = rdU16(p, end, ok);
        if (!ok || (id==138 && size_t(nw)+ni+nt>64) || nt > size_t(end - p) / 24) return false;
        c.trees.resize(nt);
        for (uint16_t i = 0; i < nt && ok; ++i) {
            c.trees[i].id = rdU64(p, end, ok);
            c.trees[i].type = rdU8(p, end, ok);
            c.trees[i].stage = rdU8(p, end, ok);
            c.trees[i].tileX = rdU16(p, end, ok);
            c.trees[i].tileY = rdU16(p, end, ok);
            c.trees[i].ox = rdF32(p, end, ok);
            c.trees[i].oy = rdF32(p, end, ok);
            c.trees[i].yaw = rdU8(p, end, ok);
            c.trees[i].scale = rdU8(p, end, ok);
        }
        if(id==137 && (nw || ni || nt)) return false;
        break;
    }
    case 118:
        m.kind = Incoming::Kind::ChunkUnload;
        m.unloadX = rdU16(p, end, ok);
        m.unloadY = rdU16(p, end, ok);
        break;
    case 119:
        m.kind = Incoming::Kind::ActionStarted;
        m.actionId = rdU16(p, end, ok);
        m.durationMs = rdU32(p, end, ok);
        m.text = rdStr(p, end, ok);
        break;
    case 120:
        m.kind = Incoming::Kind::ActionDone;
        m.actionId = rdU16(p, end, ok);
        m.actionStatus = rdU8(p, end, ok);
        break;
    case 121: {
        m.kind = Incoming::Kind::Distant;
        auto& d = m.distant;
        d.stride = rdU16(p, end, ok);
        d.samplesX = rdU16(p, end, ok);
        d.samplesY = rdU16(p, end, ok);
        const size_t n = size_t(d.samplesX) * size_t(d.samplesY);
        if (!ok || !d.stride || !d.samplesX || !d.samplesY || n > size_t(end - p) / 6) return false;
        d.corners.resize(n);
        for (size_t i = 0; i < n && ok; ++i) {
            d.corners[i].height = rdI32(p, end, ok);
            d.corners[i].material = rdMaterial(p, end, ok);
        }
        d.treeOccupancy.resize(n);
        for (size_t i = 0; i < n && ok; ++i)
            d.treeOccupancy[i] = rdU8(p, end, ok);
        break;
    }
    case 122: {
        m.kind = Incoming::Kind::Climate;
        auto& c = m.climate;
        c.timeOfDayMs = rdU32(p, end, ok);
        c.dayLengthMs = rdU32(p, end, ok);
        c.calendarDay = rdU32(p, end, ok);
        c.worldHeight = rdU32(p, end, ok);
        c.temperatureOverride = rdF32(p, end, ok);
        if (!c.worldHeight || c.worldHeight>65535) ok=false;
        uint8_t n = rdU8(p, end, ok);
        c.systems.clear();
        c.systems.reserve(n);
        for (uint8_t i = 0; i < n && ok; ++i) {
            WeatherSystem s;
            s.kind = WeatherKind(rdU8(p, end, ok));
            s.intensity = rdU8(p, end, ok);
            s.x = rdF32(p, end, ok);
            s.y = rdF32(p, end, ok);
            s.radius = rdF32(p, end, ok);
            s.vx = rdF32(p, end, ok);
            s.vy = rdF32(p, end, ok);
            if (s.kind == WeatherKind::Rain || s.kind == WeatherKind::Fog ||
                s.kind == WeatherKind::Wind || s.kind == WeatherKind::Snow)
                c.systems.push_back(s);
        }
        break;
    }
    case 123:
    case 124: {
        m.kind = id == 123 ? Incoming::Kind::TreeSpawn : Incoming::Kind::TreeUpdate;
        m.tree.id = rdU64(p, end, ok);
        m.tree.type = rdU8(p, end, ok);
        m.tree.stage = rdU8(p, end, ok);
        m.tree.tileX = rdU16(p, end, ok);
        m.tree.tileY = rdU16(p, end, ok);
        m.tree.ox = rdF32(p, end, ok);
        m.tree.oy = rdF32(p, end, ok);
        m.tree.yaw = rdU8(p, end, ok);
        m.tree.scale = rdU8(p, end, ok);
        break;
    }
    case 125:
        m.kind = Incoming::Kind::TreeRemove;
        m.itemId = rdU64(p, end, ok);
        break;
    case 162:
        m.kind = Incoming::Kind::TrapAlarm;
        break;
    case 161:
        m.kind = Incoming::Kind::TrapDiscovered;
        m.itemId = rdU64(p, end, ok);
        break;
    case 126:
        m.kind = Incoming::Kind::Condition;
        m.condition.stamina = rdF32(p, end, ok);
        m.condition.hunger = rdF32(p, end, ok);
        m.condition.thirst = rdF32(p, end, ok);
        m.condition.malnutrition = rdF32(p, end, ok);
        m.condition.temperature = rdF32(p, end, ok);
        m.condition.maxHealth = rdF32(p,end,ok);
        if (!std::isfinite(m.condition.maxHealth) || m.condition.maxHealth<=0) ok=false;
        for (int i = 0; i < kBodyPartCount; ++i) {
            m.condition.wounds[i].clear();
            m.condition.damage[i] = 0.f;
            const uint8_t n = rdU8(p, end, ok);
            m.condition.wounds[i].reserve(n);
            for (uint8_t w = 0; w < n; ++w) {
                Wound wound;
                wound.type = WoundType(rdU8(p, end, ok));
                wound.damage = rdF32(p, end, ok);
                m.condition.wounds[i].push_back(wound);
                m.condition.damage[i] += wound.damage;
            }
        }
        m.condition.trapSlowMs = rdU32(p, end, ok);
        if(m.condition.trapSlowMs > 6000) ok=false;
        break;
    case 146: {
        m.kind = Incoming::Kind::Died;
        m.death.protectionSeconds = rdU32(p, end, ok);
        const auto canRevive = rdU8(p, end, ok);
        m.death.canReviveAtBody = canRevive == 1;
        m.death.cause = rdStr(p, end, ok);
        m.death.survivalTip = rdStr(p, end, ok);
        m.death.unavailableReason = rdStr(p, end, ok);
        return ok && p == end && canRevive <= 1;
    }
    case 127:
        m.kind = Incoming::Kind::Respawned;
        m.x = rdF32(p, end, ok);
        m.y = rdF32(p, end, ok);
        m.z = rdF32(p, end, ok);
        m.yaw = rdF32(p, end, ok);
        break;
    case 128: {
        m.kind = Incoming::Kind::Container;
        m.containerId = rdU64(p, end, ok);
        m.containerLabel = rdStr(p, end, ok);
        uint16_t n = rdU16(p, end, ok);
        m.containerItems.resize(n);
        for (uint16_t i = 0; i < n && ok; ++i) {
            m.containerItems[i].id = rdU64(p, end, ok);
            m.containerItems[i].type = ItemType(rdU16(p, end, ok));
            m.containerItems[i].material = ItemMaterial(rdU8(p, end, ok));
            m.containerItems[i].quality = ql(rdU16(p, end, ok));
            m.containerItems[i].damage = rdU8(p, end, ok);
            m.containerItems[i].weight = rdU32(p, end, ok) / 1000.f;
            m.containerItems[i].fluidMicrolitres = rdU32(p,end,ok);
            if(m.containerItems[i].fluidMicrolitres) {
                if(m.containerItems[i].type!=ItemType::Water && uint16_t(m.containerItems[i].type)!=308) ok=false;
                m.containerItems[i].weight=m.containerItems[i].fluidMicrolitres/1000000.f;
            }
        }
        readItemHeat(p,end,ok,m.containerItems);
        break;
    }
    case 136: {
        m.kind = Incoming::Kind::DistantPage;
        m.revision = rdU64(p,end,ok);
        m.distant.stride = rdU16(p,end,ok);
        m.distant.samplesX = rdU16(p,end,ok); m.distant.samplesY = rdU16(p,end,ok);
        m.pageOffset = rdU32(p,end,ok);
        const size_t count = rdU16(p,end,ok), total = size_t(m.distant.samplesX)*m.distant.samplesY;
        if (!ok || !m.revision || !m.distant.stride || !count || count>1024 || total>1048576 ||
            m.pageOffset>=total || m.pageOffset%1024 || count!=std::min(size_t(1024),total-m.pageOffset) || size_t(end-p)!=count*6) return false;
        m.distant.corners.resize(count); m.distant.treeOccupancy.resize(count);
        for (auto& corner : m.distant.corners) { corner.height=rdI32(p,end,ok); const auto material=rdU8(p,end,ok); if(!validTerrainMaterial(material)) return false; corner.material=Material(material); }
        for (auto& occupancy : m.distant.treeOccupancy) occupancy=rdU8(p,end,ok);
        break;
    }
    case 133:
        if (end - p != 8) return false;
        m.kind = Incoming::Kind::CommandRevision;
        m.revision = rdU64(p, end, ok);
        break;
    case 134:
        if (end - p != 25) return false;
        m.kind = Incoming::Kind::CommandResult;
        std::copy(p, p + 16, m.commandId.begin()); p += 16;
        m.commandStatus = rdU8(p, end, ok);
        if (m.commandStatus > 3) return false;
        m.revision = rdU64(p, end, ok);
        break;
    case 135:
        m.kind = Incoming::Kind::CommandScope;
        m.text = rdStr(p, end, ok);
        m.revision = rdU64(p, end, ok);
        if (p != end) return false;
        break;
    case 132: {
        m.kind = Incoming::Kind::Poses;
        const uint16_t n = rdU16(p, end, ok);
        if (!ok || n == 0 || n > 256 || size_t(end - p) != size_t(n) * 24) return false;
        m.poses.resize(n);
        for (auto& pose : m.poses) {
            pose.id = rdU64(p, end, ok);
            pose.x = rdF32(p, end, ok); pose.y = rdF32(p, end, ok);
            pose.z = rdF32(p, end, ok); pose.yaw = rdF32(p, end, ok);
        }
        break;
    }
    case 129:
        m.kind = Incoming::Kind::ContainerClosed;
        m.containerId = rdU64(p, end, ok);
        break;
    default:
        m.kind = Incoming::Kind::Unknown;
        return true;
    }
    return ok;
}

bool decodeFrames(std::vector<uint8_t>& buf, std::vector<Incoming>& out, DecodeBudget budget) {
    if (!budget.frames || !budget.bytes || !budget.terrain) return false;
    size_t off = 0, emitted = 0, terrain = 0;
    while (buf.size() - off >= 4 && emitted < budget.frames) {
        uint32_t len = uint32_t(buf[off]) | (uint32_t(buf[off + 1]) << 8) |
                       (uint32_t(buf[off + 2]) << 16) | (uint32_t(buf[off + 3]) << 24);
        if (len < 2 || len > 1048576) return false;
        if (buf.size() - off < 4 + len) break;
        if (emitted && (off >= budget.bytes || 4 + len > budget.bytes - off)) break;
        const uint8_t* p = buf.data() + off + 4;
        const uint8_t* end = p + len;
        bool ok = true;
        uint16_t id = rdU16(p, end, ok);
        const bool terrainMessage = id == 117 || id == 121 || id == 136 || id == 137 || id == 138;
        if (terrainMessage && terrain >= budget.terrain) break;
        Incoming msg;
        if (!ok || !decodeOne(id, p, end, msg)) return false;
        out.push_back(std::move(msg));
        off += 4 + len;
        ++emitted;
        terrain += terrainMessage;
    }
    if (off > 0) buf.erase(buf.begin(), buf.begin() + off);
    return true;
}

bool decodeMovementFrames(std::vector<uint8_t>& buf, std::vector<Incoming>& out,
                          size_t maxFrames, size_t maxScanBytes) {
    size_t read = 0, kept = 0, emitted = 0;
    while (buf.size() - read >= 4 && emitted < maxFrames) {
        const uint32_t len = uint32_t(buf[read]) | (uint32_t(buf[read + 1]) << 8) |
                             (uint32_t(buf[read + 2]) << 16) | (uint32_t(buf[read + 3]) << 24);
        if (len < 2 || len > 1048576) return false;
        const size_t size = 4 + len;
        if (buf.size() - read < size || read > maxScanBytes || size > maxScanBytes - read) break;
        const uint8_t* p = buf.data() + read + 4;
        const uint8_t* end = p + len;
        bool ok = true;
        const uint16_t id = rdU16(p, end, ok);
        // Posture anchors use the preceding ordinary pose. Later movement must
        // not overtake a sit/stand transition in the fast movement lane.
        if (id == 101 || id == 103 || id == 104 || id == 105 || id == 127 || id == 163) break;
        if (id == 106 || id == 130 || id == 132) {
            Incoming message;
            if (!decodeOne(id, p, end, message)) return false;
            out.push_back(std::move(message));
            ++emitted;
        } else {
            if (kept != read) std::memmove(buf.data() + kept, buf.data() + read, size);
            kept += size;
        }
        read += size;
    }
    // Compact once; all non-pose frames and any incomplete tail keep FIFO order.
    if (kept != read) {
        std::memmove(buf.data() + kept, buf.data() + read, buf.size() - read);
        buf.resize(kept + buf.size() - read);
    }
    return true;
}

const char* itemName(ItemType t) {
    if (uint16_t(t)>=23) return expansionVisual(uint16_t(t)).name;
    switch (t) {
    case ItemType::Stick: return "stick";
    case ItemType::Dirt: return "dirt";
    case ItemType::Sand: return "sand";
    case ItemType::Peat: return "peat";
    case ItemType::Rock: return "rock";
    case ItemType::WoodenWall: return "wooden wall";
    case ItemType::Scrap: return "scraps";
    case ItemType::CrudeKnife: return "crude knife";
    case ItemType::Shaft: return "shaft";
    case ItemType::Handle: return "handle";
    case ItemType::ShovelHead: return "shovel head";
    case ItemType::Shovel: return "shovel";
    case ItemType::Blackberry: return "blackberries";
    case ItemType::Bread: return "bread";
    case ItemType::CookedMeat: return "cooked meat";
    case ItemType::Stew: return "stew";
    case ItemType::Water: return "water";
    case ItemType::Corpse: return "corpse";
    case ItemType::Skeleton: return "skeleton";
    case ItemType::HatchetHead: return "hatchet head";
    case ItemType::Hatchet: return "hatchet";
    case ItemType::Log: return "log";
    case ItemType::FelledTree: return "felled tree";
    }
    return "item";
}

const char* materialName(Material m) {
    return validTerrainMaterial(uint8_t(m)) ? terrainTraits[uint8_t(m)].name : "ground";
}

const char* itemMaterialName(ItemMaterial m) {
    switch (m) {
    case ItemMaterial::Stone: return "stone";
    case ItemMaterial::Iron: return "iron";
    case ItemMaterial::Steel: return "steel";
    case ItemMaterial::Gold: return "gold";
    case ItemMaterial::Silver: return "silver";
    case ItemMaterial::Copper: return "copper";
    case ItemMaterial::Tin: return "tin";
    case ItemMaterial::Bronze: return "bronze";
    case ItemMaterial::Lead: return "lead";
    case ItemMaterial::Willow:return "willow";
    case ItemMaterial::DatePalm:return "date palm";
    case ItemMaterial::Kapok:return "kapok";
    case ItemMaterial::Pine: return "pine";
    case ItemMaterial::None: return "";
    }
    return "";
}

std::string itemDisplayName(ItemType t, ItemMaterial m) {
    const char* matName = itemMaterialName(m);
    if (!matName || matName[0] == '\0')
        return itemName(t);
    if (t == ItemType::FelledTree)
        return std::string("felled ") + matName + " tree";
    std::string name=itemName(t);
    if(name.rfind("metal ",0)==0)name=name.substr(6);
    if(name=="metal")name="lump";
    return std::string(matName) + " " + name;
}

void itemRgb(ItemType t, float& r, float& g, float& b) {
    switch(uint16_t(t)) {
    case 362:r=.22f;g=.38f;b=.85f;return;
    case 363:r=.95f;g=.78f;b=.15f;return;
    case 364:r=.8f;g=.18f;b=.14f;return;
    default:break;
    }
    switch (t) {
    case ItemType::Stick: r = 0.40f; g = 0.26f; b = 0.12f; return;
    case ItemType::Dirt: r = 0.45f; g = 0.32f; b = 0.18f; return;
    case ItemType::Sand: r = 0.76f; g = 0.70f; b = 0.45f; return;
    case ItemType::Peat: r = 0.22f; g = 0.16f; b = 0.10f; return;
    case ItemType::Rock: r = 0.52f; g = 0.52f; b = 0.54f; return;
    case ItemType::WoodenWall: r = 0.48f; g = 0.32f; b = 0.16f; return;
    case ItemType::Scrap: r = 0.58f; g = 0.50f; b = 0.38f; return;
    case ItemType::CrudeKnife: r = 0.62f; g = 0.60f; b = 0.55f; return;
    case ItemType::Shaft: r = 0.52f; g = 0.34f; b = 0.16f; return;
    case ItemType::Handle: r = 0.48f; g = 0.30f; b = 0.14f; return;
    case ItemType::ShovelHead: r = 0.50f; g = 0.48f; b = 0.44f; return;
    case ItemType::Shovel: r = 0.42f; g = 0.40f; b = 0.30f; return;
    case ItemType::Blackberry: r = 0.28f; g = 0.12f; b = 0.32f; return;
    case ItemType::Bread: r = 0.78f; g = 0.62f; b = 0.32f; return;
    case ItemType::CookedMeat: r = 0.62f; g = 0.28f; b = 0.18f; return;
    case ItemType::Stew: r = 0.55f; g = 0.38f; b = 0.18f; return;
    case ItemType::Water: r = 0.35f; g = 0.55f; b = 0.72f; return;
    case ItemType::Corpse: r = 0.42f; g = 0.22f; b = 0.18f; return;
    case ItemType::Skeleton: r = 0.78f; g = 0.74f; b = 0.64f; return;
    case ItemType::HatchetHead: r = 0.48f; g = 0.46f; b = 0.42f; return;
    case ItemType::Hatchet: r = 0.40f; g = 0.32f; b = 0.20f; return;
    case ItemType::Log: r = 0.42f; g = 0.28f; b = 0.14f; return;
    case ItemType::FelledTree: r = 0.36f; g = 0.22f; b = 0.10f; return;
    }
    const auto v=expansionVisual(uint16_t(t)); const std::string n=v.name;
    r=.55f;g=.52f;b=.47f;
    if(n.find("wood")!=std::string::npos || n.find("timber")!=std::string::npos || n.find("plank")!=std::string::npos || std::string(v.shape)=="table" || std::string(v.shape)=="chair" || std::string(v.shape)=="shelf") {r=.52f;g=.32f;b=.16f;}
    else if(std::string(v.shape)=="plant") {
        r=.2f+float(uint16_t(t)%5)*.045f;g=.4f+float(uint16_t(t)%7)*.04f;b=.18f;
        if(n.find("wheat")!=std::string::npos || n.find("barley")!=std::string::npos){r=.8f;g=.65f;b=.25f;}
        if(n.find("flower")!=std::string::npos){r=.8f;g=.3f;b=.55f;}
        if(n.find("flax")!=std::string::npos){r=.35f;g=.55f;b=.8f;}
    }
    else if(n=="wax" || n=="candle") {r=.95f;g=.85f;b=.55f;}
    else if(n=="raw meat") {r=.7f;g=.22f;b=.2f;}
    else if(n.find("clay")!=std::string::npos || n=="brick") {r=.65f;g=.33f;b=.22f;}
    else if(n.find("lime")!=std::string::npos) {r=.82f;g=.82f;b=.72f;}
    else if(n=="charcoal") {r=.12f;g=.12f;b=.12f;}
    else if(n=="fibre" || n=="rope" || n=="wick") {r=.75f;g=.65f;b=.43f;}
    else {const float variation=float(uint16_t(t)%7)*.025f;r+=variation;g+=variation*.7f;}
}

} // namespace yonder
