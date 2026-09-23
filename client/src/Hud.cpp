#include "Equipment.h"
#include "Hud.h"
#include "VesselPrediction.h"
#include "Paths.h"
#include "ImportedModels.h"

#include <imgui.h>

#include <algorithm>
#include <cmath>
#include <cstdio>
#include <iomanip>
#include <sstream>

namespace yonder {
namespace {

constexpr const char* kVitalNames[] = {
    "Damage", "Stamina", "Hunger", "Thirst", "Malnutr.", "Temp."};
constexpr const char* kBodyPartNames[] = {
    "head", "torso", "left arm", "right arm", "left hand", "right hand",
    "left leg", "right leg", "left foot", "right foot"
};
constexpr ImVec4 kVitalFill[] = {
    {0.78f, 0.18f, 0.16f, 1.f},
    {0.32f, 0.62f, 0.28f, 1.f},
    {0.78f, 0.48f, 0.18f, 1.f},
    {0.28f, 0.52f, 0.78f, 1.f},
    {0.58f, 0.32f, 0.55f, 1.f},
    {0.82f, 0.32f, 0.22f, 1.f},
};

constexpr float kPad = 12.f;
constexpr float kVitalsW = 248.f;
constexpr float kSkillsW = 240.f;
constexpr float kInvW = 380.f;
constexpr float kInvH = 560.f;
constexpr float kChatW = 460.f;
constexpr float kChatH = 168.f;

void drawItemHeat(const InvItem& item, float size) {
    if (item.temperature <= 20.f) return;
    ImGui::SameLine();
    // One absolute colour scale for all materials: grey -> yellow -> red.
    const float heat = std::clamp((item.temperature-20.f)/980.f,0.f,1.f);
    const ImVec4 grey(.55f,.57f,.60f,1.f), yellow(1.f,.85f,.12f,1.f), red(.95f,.18f,.12f,1.f);
    const auto& a = heat < .5f ? grey : yellow;
    const auto& b = heat < .5f ? yellow : red;
    const float t = heat < .5f ? heat*2.f : (heat-.5f)*2.f;
    const ImVec4 color(a.x+(b.x-a.x)*t,a.y+(b.y-a.y)*t,a.z+(b.z-a.z)*t,1.f);
    const bool workable = item.workingTemperature && item.temperature >= item.workingTemperature;
    const ImVec2 pos = ImGui::GetCursorScreenPos();
    const float height = ImGui::GetTextLineHeight();
    ImGui::InvisibleButton("##heat",ImVec2(size,height));
    const ImVec2 center(pos.x+size*.5f,pos.y+height*.5f);
    auto* draw = ImGui::GetWindowDrawList();
    draw->AddCircleFilled(center,size*.36f,ImGui::ColorConvertFloat4ToU32(color),16);
    if (workable) draw->AddCircle(center,size*.48f,IM_COL32(255,245,220,255),16);
    if (ImGui::IsItemHovered()) {
        ImGui::BeginTooltip();
        ImGui::Text("Heat: %.0f C",std::floor(item.temperature));
        if (item.workingTemperature)
            ImGui::Text("%s (needs %u C)",workable ? "Hot enough to work" : "Too cool to work",unsigned(item.workingTemperature));
        ImGui::EndTooltip();
    }
}

bool isInventoryContainer(ItemType type) {
    switch (uint16_t(type)) {
    case 321: // Stone crucible
    case 17: // Corpse
    case 316: case 129: case 130: case 131: // Cupboard, chest, barrel
    case 136: case 137: case 138: // Campfire, furnace, oven
    case 154: case 169: case 171: case 197: // Feeder, settlement marker, stall, hold
    case 228: case 309: case 312: // Watering can, ink bottle, fountain pen
        return true;
    default:
        return false;
    }
}

bool isFluid(ItemType type) { return type==ItemType::Water || uint16_t(type)==308; }
bool isFluidContainer(ItemType type) {
    return uint16_t(type)==131 || uint16_t(type)==228 || uint16_t(type)==309 || uint16_t(type)==312;
}
struct ItemDrag { EntityId id; uint8_t sourceCommand; };
struct ContainedDrag { EntityId id, container; };
void containedSource(const InvItem& item,EntityId container) {
    if (ImGui::BeginDragDropSource(ImGuiDragDropFlags_SourceAllowNullID)) {
        const ContainedDrag drag{item.id,container};
        ImGui::SetDragDropPayload("YONDER_CONTAINED_ITEM",&drag,sizeof(drag));
        ImGui::TextUnformatted(itemDisplayName(item.type,item.material).c_str());
        ImGui::EndDragDropSource();
    }
}
void containerTarget(EntityId container,const std::vector<InvItem>* inventory,const HudCallbacks& cb) {
    if (ImGui::BeginDragDropTarget()) {
        if (const auto* payload=ImGui::AcceptDragDropPayload("YONDER_INVENTORY_ITEM")) {
            if (payload->DataSize==sizeof(ItemDrag) && cb.containerCommand && inventory) {
                const auto& drag=*static_cast<const ItemDrag*>(payload->Data);
                if (drag.id!=container && std::any_of(inventory->begin(),inventory->end(),[&](const auto& i){return i.id==drag.id;}))
                    cb.containerCommand(1,container,drag.id);
            }
        }
        ImGui::EndDragDropTarget();
    }
}
struct FluidDrag { EntityId source; ItemType fluid; };
void fluidSource(EntityId source, ItemType fluid) {
    if(ImGui::BeginDragDropSource(ImGuiDragDropFlags_SourceAllowNullID)) {
        const FluidDrag drag{source,fluid};ImGui::SetDragDropPayload("YONDER_FLUID",&drag,sizeof(drag));
        ImGui::Text("%s: drop into a fluid container",itemName(fluid));ImGui::EndDragDropSource();
    }
}
void fluidTarget(EntityId target,const HudCallbacks& cb) {
    if(ImGui::BeginDragDropTarget()) {
        if(const auto* p=ImGui::AcceptDragDropPayload("YONDER_FLUID"))
            if(p->DataSize==sizeof(FluidDrag) && cb.pourFluid) {
                const auto& drag=*static_cast<const FluidDrag*>(p->Data);
                if(drag.source!=target) cb.pourFluid(drag.source,target,drag.fluid);
            }
        ImGui::EndDragDropTarget();
    }
}

bool displayReady() {
    const ImVec2 ds = ImGui::GetIO().DisplaySize;
    return ds.x >= 64.f && ds.y >= 64.f;
}

float menuBarBottom() {
    return ImGui::GetFrameHeight() + 4.f;
}

float scaled(float px) {
    return px * ImGui::GetFontSize() / 13.f;
}

void keepWindowOnScreen(ImVec2 defaultPos, ImVec2 defaultSize = ImVec2(0, 0)) {
    const ImVec2 ds = ImGui::GetIO().DisplaySize;
    if (!displayReady())
        return;
    const float top = menuBarBottom();
    ImVec2 p = ImGui::GetWindowPos();
    ImVec2 sz = ImGui::GetWindowSize();
    const bool lost = p.y + 28.f < 0.f || p.y > ds.y - 28.f ||
                      p.x + 48.f < 0.f || p.x > ds.x - 48.f ||
                      sz.x < 80.f || sz.y < 32.f;
    if (lost) {
        ImGui::SetWindowPos(defaultPos, ImGuiCond_Always);
        if (defaultSize.x > 0.f && defaultSize.y > 0.f)
            ImGui::SetWindowSize(defaultSize, ImGuiCond_Always);
        return;
    }
    ImVec2 np = p;
    np.x = std::clamp(np.x, 4.f, std::max(4.f, ds.x - 48.f));
    np.y = std::clamp(np.y, top, std::max(top, ds.y - 32.f));
    if (np.x != p.x || np.y != p.y)
        ImGui::SetWindowPos(np, ImGuiCond_Always);
}

void setDefaultPosSize(ImVec2 pos, ImVec2 size) {
    ImGui::SetNextWindowPos(pos, ImGuiCond_FirstUseEver);
    ImGui::SetNextWindowSize(size, ImGuiCond_FirstUseEver);
}

int filterUser(ImGuiInputTextCallbackData* data) {
    if (data->EventFlag != ImGuiInputTextFlags_CallbackCharFilter)
        return 0;
    const ImWchar c = data->EventChar;
    if ((c >= 'A' && c <= 'Z') || (c >= 'a' && c <= 'z') ||
        (c >= '0' && c <= '9') || c == '_')
        return 0;
    return 1;
}

ImVec4 lerpColor(ImVec4 a, ImVec4 b, float t) {
    t = std::clamp(t, 0.f, 1.f);
    return ImVec4(a.x + (b.x - a.x) * t, a.y + (b.y - a.y) * t,
                  a.z + (b.z - a.z) * t, a.w + (b.w - a.w) * t);
}

// 0 healthy, 1–2 grey scratches, 20 yellow, 40 orange, 50+ red.
ImVec4 damageColor(float dmg) {
    struct Stop {
        float d;
        ImVec4 c;
    };
    static const Stop kStops[] = {
        {0.f, {1.f, 1.f, 1.f, 1.f}},
        {2.f, {0.62f, 0.62f, 0.64f, 1.f}},
        {20.f, {1.f, 0.86f, 0.18f, 1.f}},
        {40.f, {1.f, 0.50f, 0.12f, 1.f}},
        {50.f, {0.95f, 0.18f, 0.14f, 1.f}},
    };
    if (dmg <= 0.f)
        return kStops[0].c;
    if (dmg >= 50.f)
        return kStops[4].c;
    for (int i = 1; i < 5; ++i) {
        if (dmg <= kStops[i].d) {
            const float span = kStops[i].d - kStops[i - 1].d;
            const float t = span > 0.f ? (dmg - kStops[i - 1].d) / span : 1.f;
            return lerpColor(kStops[i - 1].c, kStops[i].c, t);
        }
    }
    return kStops[4].c;
}

} // namespace

void Hud::setIniPath(const std::string& path) {
    iniPath_ = path;
    if (ImGui::GetCurrentContext())
        ImGui::GetIO().IniFilename = iniPath_.empty() ? nullptr : iniPath_.c_str();
}

void Hud::rescaleLayout(float previousScale, float displayScale) {
    if (!ImGui::GetCurrentContext() || previousScale == displayScale) return;
    // Load through ImGui so existing and newly opened windows share the same
    // coordinates. Only window geometry changes; user UI zoom stays separate.
    const float ratio = displayScale / std::max(1.f, previousScale);
    std::istringstream input(ImGui::SaveIniSettingsToMemory());
    std::ostringstream output;
    std::string line;
    bool window = false;
    while (std::getline(input, line)) {
        if (!line.empty() && line.front() == '[') window = line.rfind("[Window][", 0) == 0;
        int x, y;
        if (window && std::sscanf(line.c_str(), "Pos=%d,%d", &x, &y) == 2)
            line = "Pos=" + std::to_string(std::lround(x * ratio)) + "," + std::to_string(std::lround(y * ratio));
        else if (window && std::sscanf(line.c_str(), "Size=%d,%d", &x, &y) == 2)
            line = "Size=" + std::to_string(std::lround(x * ratio)) + "," + std::to_string(std::lround(y * ratio));
        output << line << '\n';
    }
    const std::string settings = output.str();
    ImGui::LoadIniSettingsFromMemory(settings.c_str(), settings.size());
    ImGui::SaveIniSettingsToDisk(iniPath_.c_str());
}

void Hud::setup(graphics::Renderer* renderer) {
    renderer_ = renderer;
    loadItemIcons();
}

void Hud::shutdown() {
    if (ImGui::GetCurrentContext())
        ImGui::GetIO().IniFilename = nullptr;
    for (auto& tex : itemIcons_)
        tex = 0;
}

void Hud::applyScale(float scale, float displayScale, float fontRasterScale) {
    displayScale_ = std::max(1.f, displayScale);
    fontRasterScale_ = std::max(1.f, fontRasterScale);
    uiScale = std::max(0.5f, std::min(3.f, scale));
    applyStyle();
}

void Hud::applyStyle() {
    if (!ImGui::GetCurrentContext())
        return;
    ImGui::GetStyle() = ImGuiStyle();
    ImGui::StyleColorsDark();
    ImGuiStyle& st = ImGui::GetStyle();
    st.WindowRounding = 4.f;
    st.FrameRounding = 3.f;
    st.GrabRounding = 3.f;
    st.WindowBorderSize = 1.f;
    st.WindowPadding = ImVec2(10.f, 8.f);
    st.Colors[ImGuiCol_WindowBg] = ImVec4(0.05f, 0.06f, 0.08f, 0.92f);
    st.Colors[ImGuiCol_TitleBg] = ImVec4(0.07f, 0.08f, 0.10f, 1.f);
    st.Colors[ImGuiCol_TitleBgActive] = ImVec4(0.12f, 0.18f, 0.12f, 1.f);
    st.Colors[ImGuiCol_Header] = ImVec4(0.18f, 0.32f, 0.16f, 0.82f);
    st.Colors[ImGuiCol_HeaderHovered] = ImVec4(0.22f, 0.40f, 0.20f, 0.90f);
    st.Colors[ImGuiCol_HeaderActive] = ImVec4(0.24f, 0.44f, 0.22f, 1.f);
    st.Colors[ImGuiCol_Button] = ImVec4(0.10f, 0.11f, 0.14f, 0.90f);
    st.Colors[ImGuiCol_ButtonHovered] = ImVec4(0.18f, 0.32f, 0.16f, 0.90f);
    st.Colors[ImGuiCol_FrameBg] = ImVec4(0.10f, 0.11f, 0.14f, 0.80f);
    st.Colors[ImGuiCol_MenuBarBg] = ImVec4(0.05f, 0.06f, 0.08f, 0.94f);
    st.Colors[ImGuiCol_PopupBg] = ImVec4(0.07f, 0.08f, 0.10f, 0.96f);
    st.ScaleAllSizes(std::max(0.5f, uiScale * displayScale_));
    ImGui::GetIO().FontGlobalScale = uiScale * displayScale_ / fontRasterScale_;
    if (!iniPath_.empty())
        ImGui::GetIO().IniFilename = iniPath_.c_str();
}

void Hud::loadItemIcons() {
    if(!renderer_) return;
    for(int i=0;i<kItemTypeCount;++i) {
        std::string sprite;
        if(i>=242 && i<292)sprite="icon_worn_"+std::to_string(i)+".png";
        for(const auto& model:kImportedModels)if(model.type==i){sprite=std::string("icon_")+model.key+".png";break;}
        if(sprite.empty() && i>=234 && i<=241) {
            static const char* gardenIcons[]={"flower_seed","flower_seed","seedling_plug","daisy","dirt","dead_plant","dirt","seedling_plug"};
            sprite=std::string("icon_")+gardenIcons[i-234]+".png";
        }
        if(sprite.empty()) {
            if(i==int(ItemType::CrudeKnife))sprite="icon_crude_knife.png";
            else if(i==int(ItemType::WoodenWall))sprite="icon_wooden_wall.png";
            else if(i==int(ItemType::Stick)||i==int(ItemType::Shaft)||i==int(ItemType::Handle))sprite="stick.png";
        }
        std::shared_ptr<graphics::Texture> texture;
        if(!sprite.empty())try{texture=graphics::readTexture(assetDir()+"/"+sprite);}catch(...){}
        if(!texture){float r,g,b;itemRgb(ItemType(i),r,g,b);texture=std::make_shared<graphics::Texture>();texture->rgba={uint8_t(r*255),uint8_t(g*255),uint8_t(b*255),255};}
        itemIcons_[i]=ImTextureID(renderer_->uiTexture(texture));
    }
}

bool Hud::drawItemIcon(ItemType type, float size) {
    const auto writingType=uint16_t(type);
    if(writingType>=305 && writingType<=320) {
        for(const auto& model:kImportedModels) if(model.type==writingType) {
            if(const ImTextureID tex=itemIcon(type)) {
                ImGui::Image(tex,ImVec2(size,size));
                return true;
            }
            break;
        }
        ImGui::InvisibleButton("writing-icon",ImVec2(size,size));
        auto o=ImGui::GetItemRectMin(); auto* d=ImGui::GetWindowDrawList();
        auto p=[&](float x,float y){return ImVec2(o.x+x*size,o.y+y*size);};
        const auto paper=IM_COL32(230,217,177,255),ink=IM_COL32(28,35,48,255),wood=IM_COL32(130,85,44,255);
        auto rect=[&](float x,float y,float w,float h,ImU32 c){d->AddRectFilled(p(x,y),p(x+w,y+h),c);};
        if(writingType==307 || writingType==313 || writingType==320 || writingType==314 || writingType==315) {
            rect(.17f,.08f,.65f,.84f,paper);
            if(writingType==313 || writingType==320) {rect(.13f,.05f,.13f,.9f,wood);d->AddRect(p(.13f,.05f),p(.85f,.95f),wood,0,0,2);}
            for(int n=0;n<(writingType==320?0:writingType==307?2:5);++n) rect(.32f,.22f+n*.11f,.36f,.025f,ink);
            if(writingType==314) d->AddCircleFilled(p(.66f,.78f),size*.1f,IM_COL32(165,40,30,255));
            if(writingType==315) rect(.28f,.82f,.45f,.06f,wood);
        } else if(writingType>=310 && writingType<=312) {
            if(writingType!=310) d->AddLine(p(.26f,.84f),p(.64f,.28f),writingType==311?wood:ink,size*.12f);
            if(writingType!=311) d->AddTriangleFilled(p(.56f,.27f),p(.78f,.09f),p(.71f,.37f),IM_COL32(218,178,72,255));
        } else if(writingType==308 || writingType==309) {
            rect(.21f,.3f,.58f,.6f,ink);rect(.38f,.12f,.24f,.25f,wood);
            if(writingType==309) rect(.28f,.55f,.44f,.18f,paper);
        } else if(writingType==318 || writingType==319) {
            d->AddCircleFilled(p(.5f,.5f),size*.37f,writingType==318?IM_COL32(190,105,49,255):IM_COL32(235,189,52,255));
            d->AddCircle(p(.5f,.5f),size*.27f,wood,20,2);
        } else if(writingType==317) {
            rect(.12f,.12f,.76f,.1f,wood);rect(.18f,.12f,.08f,.78f,wood);rect(.74f,.12f,.08f,.78f,wood);
            rect(.46f,.19f,.08f,.42f,ink);rect(.3f,.59f,.4f,.09f,ink);rect(.08f,.77f,.84f,.1f,wood);
        } else if(writingType==316 || writingType==306) {
            d->AddRect(p(.14f,.08f),p(.86f,.92f),wood,0,0,3);
            for(int n=1;n<4;++n) rect(.17f,.08f+n*.21f,.66f,.04f,wood);
            if(writingType==316) for(int n=0;n<3;++n) rect(.24f+n*.15f,.55f,.08f,.17f,paper);
        } else {d->AddCircleFilled(p(.5f,.6f),size*.3f,paper);}
        return true;
    }
    if (type == ItemType::Water) {
        ImGui::InvisibleButton("water-icon", ImVec2(size, size));
        const auto origin = ImGui::GetItemRectMin();
        auto point = [&](float x, float y) { return ImVec2(origin.x + x * size, origin.y + y * size); };
        auto* draw = ImGui::GetWindowDrawList();
        draw->PathLineTo(point(.5f, .04f));
        draw->PathBezierCubicCurveTo(point(.42f, .29f), point(.15f, .48f), point(.15f, .65f));
        draw->PathBezierCubicCurveTo(point(.15f, 1.06f), point(.85f, 1.06f), point(.85f, .65f));
        draw->PathBezierCubicCurveTo(point(.85f, .48f), point(.58f, .29f), point(.5f, .04f));
        draw->PathFillConvex(IM_COL32(65, 165, 235, 255));
        draw->AddLine(point(.29f, .59f), point(.25f, .73f), IM_COL32(190, 235, 255, 255), std::max(1.f, size * .08f));
        return true;
    }
    if (const ImTextureID tex = itemIcon(type)) {
        ImGui::Image(tex, ImVec2(size, size));
        return true;
    }
    return false;
}
ImTextureID Hud::itemIcon(ItemType t) const {
    const int i=int(t);return i>=0&&i<kItemTypeCount?itemIcons_[i]:0;
}

bool Hud::wantCaptureMouse() {
    return ImGui::GetCurrentContext() && ImGui::GetIO().WantCaptureMouse;
}

bool Hud::wantCaptureKeyboard() {
    return ImGui::GetCurrentContext() && ImGui::GetIO().WantCaptureKeyboard;
}

void Hud::draw(const HudCallbacks& cb) {
    hoverTarget = {};
    if (!ImGui::GetCurrentContext())
        return;
    if (!deathVisible && ImGui::IsPopupOpen("You died") && ImGui::BeginPopupModal("You died")) {
        ImGui::CloseCurrentPopup();
        ImGui::EndPopup();
    }
    if (loginVisible) {
        drawLogin(cb);
        drawFps();
        return;
    }
    if (deathVisible) {
        drawDeath(cb);
        return;
    }
    drawBar();
    if (!displayReady())
        return;
    drawVitals();
    if(vesselPlacementAction) {
        ImGui::SetNextWindowBgAlpha(.9f);
        if(ImGui::Begin("Place unfinished vessel",nullptr,ImGuiWindowFlags_AlwaysAutoResize)) {
            ImGui::TextUnformatted("Check the hull's position. Ships built on land remain grounded.");
            ImGui::TextUnformatted("Confirm uses one keel and one stem piece.");
            if(ImGui::Button("Confirm placement") && cb.vesselPlacement) cb.vesselPlacement(true);
            ImGui::SameLine();
            if(ImGui::Button("Cancel") && cb.vesselPlacement) cb.vesselPlacement(false);
        }
        ImGui::End();
    }
    if(vessel) {
        ImGui::SetNextWindowBgAlpha(.8f);
        if(ImGui::Begin("Ship",nullptr,ImGuiWindowFlags_AlwaysAutoResize)) {
            const auto& v=*vessel;
            ImGui::Text("%s  %.1f m/s",itemName(ItemType(v.type)),v.speed);
            ImGui::Text("%s %.0f%%  |  Hull %u%%",(v.flags&2)?"Rowing":"Sails",v.throttle*100,100-v.damage);
            ImGui::Text("Wind from %s, %.1f m/s",windDirection(v.windX,v.windY),std::hypot(v.windX,v.windY));
            ImGui::Text("People %zu/%u  Animals %u/%u",v.passengers.size(),v.peopleCapacity,v.animals,v.animalCapacity);
            ImGui::Text("Cargo %.1f / %.1f kg",v.cargoKg,v.capacityKg);
            ImGui::TextUnformatted((v.flags&1)?"Anchored":"Under way");
            ImGui::TextUnformatted("At helm: W/S effort, A/D steer");
        }
        ImGui::End();
    }
    if (skillsVisible)
        drawSkills();
    if (invVisible)
        drawInventory(cb);
    if (containerOpen && !inlineContainerId)
        drawContainer(cb);
    drawChat(cb);
    if (actionActive || queuedActions > 0)
        drawAction();
    combatRemaining=std::max(0.f,combatRemaining-ImGui::GetIO().DeltaTime);
    guardBreakSeconds=std::max(0.f,guardBreakSeconds-ImGui::GetIO().DeltaTime);
    if (combat.target || combat.mainHand || combat.offHand || guardBreakSeconds>0) {
        ImGui::SetNextWindowSize(ImVec2(390,0),ImGuiCond_FirstUseEver);
        if (ImGui::Begin("Combat")) {
            if (combat.target) ImGui::Text("Target: %s",combatTargetName.c_str());
            else ImGui::TextUnformatted("No target");
            if(combat.target == animalId && !animalDescription.empty())
                ImGui::TextUnformatted(animalDescription.substr(0,animalDescription.find('\n')).c_str());
            const char* phases[]={"Idle","Waiting for reach / stamina","Attacking","Recovering","Threatening","Chasing","Searching","Withdrawing"};
            ImGui::TextUnformatted(phases[std::min<int>(combat.phase,7)]);
            if (combatRemaining>0 && combatDuration>0) ImGui::ProgressBar(1.f-combatRemaining/combatDuration,ImVec2(-1,0));
            if (!combat.mainHand) ImGui::TextUnformatted("Right hand: bare hands");
            if (inventory) for (const auto& item : *inventory) {
                if (item.id == combat.mainHand || item.id == combat.offHand)
                    ImGui::Text("%s: %s (QL %.0f, condition %u%%)",item.id == combat.mainHand ? "Right hand" : "Left hand",
                        itemDisplayName(item.type,item.material).c_str(),item.quality,100u-std::min(100u,unsigned(item.damage)));
            }
            ImGui::Text("Weaponry: %.1f   Defence: %.1f",skills.weaponry,skills.defence);
            ImGui::Text("Stamina: %.0f",condition.stamina);
            if(combat.target && ImGui::Button("Stop attacking (Esc)") && cb.combatCommand) cb.combatCommand(0,0);
            ImGui::TextWrapped("Move into reach to attack with your right-hand weapon. Defence is automatic. Combat events appear in chat.");
        }
        ImGui::End();
    }
    if (civicVisible) drawCivic(cb);
    if (documentVisible) drawDocuments(cb);
    if (tradeVisible) drawTrade(cb);
    if (animalVisible) drawAnimal(cb);
    drawContextMenu(cb);
    if(documentDropMode>=0) drawDocumentDrop(cb);
    drawHover();
    drawFps();
}

void Hud::drawDeath(const HudCallbacks& cb) {
    constexpr const char* title = "You died";
    if (!ImGui::IsPopupOpen(title)) ImGui::OpenPopup(title);
    const ImVec2 ds = ImGui::GetIO().DisplaySize;
    ImGui::SetNextWindowPos(ImVec2(ds.x * 0.5f, ds.y * 0.5f), ImGuiCond_Always, ImVec2(0.5f, 0.5f));
    ImGui::SetNextWindowSize(ImVec2(scaled(300.f), 0.f), ImGuiCond_Always);
    if (ImGui::BeginPopupModal(title, nullptr,
            ImGuiWindowFlags_AlwaysAutoResize | ImGuiWindowFlags_NoMove | ImGuiWindowFlags_NoSavedSettings)) {
        ImGui::TextWrapped(respawnPending ? "Returning to spawn..." : "Click OK to return to spawn.");
        ImGui::Spacing();
        ImGui::BeginDisabled(respawnPending);
        if (ImGui::Button("OK", ImVec2(-1.f, 0.f)) && cb.respawn) cb.respawn();
        ImGui::EndDisabled();
        ImGui::EndPopup();
    }
}

void Hud::drawLogin(const HudCallbacks& cb) {
    ImVec2 ds = ImGui::GetIO().DisplaySize;
    ImGui::SetNextWindowPos(ImVec2(ds.x * 0.5f, ds.y * 0.5f), ImGuiCond_Always, ImVec2(0.5f, 0.5f));
    ImGui::SetNextWindowSize(ImVec2(scaled(440.f), 0.f), ImGuiCond_Always);
    ImGui::Begin("Yonder", nullptr,
                 ImGuiWindowFlags_NoCollapse | ImGuiWindowFlags_NoResize |
                     ImGuiWindowFlags_AlwaysAutoResize | ImGuiWindowFlags_NoSavedSettings);
    char userBuf[17] = {};
    char passBuf[65] = {};
    if (user)
        std::snprintf(userBuf, sizeof(userBuf), "%s", user->c_str());
    if (pass)
        std::snprintf(passBuf, sizeof(passBuf), "%s", pass->c_str());
    const ImGuiInputTextFlags userFlags =
        ImGuiInputTextFlags_CallbackCharFilter | ImGuiInputTextFlags_EnterReturnsTrue;
    if (ImGui::InputText("Name", userBuf, sizeof(userBuf), userFlags, filterUser)) {
        if (user)
            *user = userBuf;
        if (cb.tryConnect)
            cb.tryConnect();
    } else if (user) {
        *user = userBuf;
    }
    const ImGuiInputTextFlags passFlags =
        ImGuiInputTextFlags_Password | ImGuiInputTextFlags_EnterReturnsTrue;
    if (ImGui::InputText("Password", passBuf, sizeof(passBuf), passFlags)) {
        if (pass)
            *pass = passBuf;
        if (cb.tryConnect)
            cb.tryConnect();
    } else if (pass) {
        *pass = passBuf;
    }
    ImGui::TextDisabled("New names are registered. Tab switches fields. Enter plays.");
    if (!loginStatus.empty())
        ImGui::TextColored(ImVec4(0.95f, 0.72f, 0.45f, 1.f), "%s", loginStatus.c_str());
    if (ImGui::Button("Play", ImVec2(-1.f, 0.f)) && cb.tryConnect)
        cb.tryConnect();
    ImGui::End();
}

void Hud::drawBar() {
        if (ImGui::BeginMainMenuBar()) {
        const bool invOpen = invVisible;
        const bool skillsOpen = skillsVisible;
        if (invOpen)
            ImGui::PushStyleColor(ImGuiCol_Button, ImVec4(0.18f, 0.32f, 0.16f, 0.90f));
        if (ImGui::Button("Inventory"))
            invVisible = !invVisible;
        if (invOpen)
            ImGui::PopStyleColor();
        if (skillsOpen)
            ImGui::PushStyleColor(ImGuiCol_Button, ImVec4(0.18f, 0.32f, 0.16f, 0.90f));
        if (ImGui::Button("Skills"))
            skillsVisible = !skillsVisible;
        if (skillsOpen)
            ImGui::PopStyleColor();
        ImGui::EndMainMenuBar();
    }
}

void Hud::drawVitals() {
    const float w = scaled(kVitalsW);
    const ImVec2 pos(scaled(kPad), menuBarBottom());
    setDefaultPosSize(pos, ImVec2(w, 0.f));
    ImGui::SetNextWindowSizeConstraints(ImVec2(w, 0.f), ImVec2(w * 1.6f, 10000.f));
    ImGui::Begin("Vitals", nullptr, ImGuiWindowFlags_AlwaysAutoResize);
    keepWindowOnScreen(pos);
    const float vals[6] = {
        visDamage, visStamina, visHunger, visThirst, visMalnutrition, visTemperature};
    const float labelW = scaled(72.f);
    const float barW = scaled(148.f);
    const float barH = ImGui::GetFrameHeight();
    for (int i = 0; i < 6; ++i) {
        ImGui::AlignTextToFramePadding();
        ImGui::TextUnformatted(kVitalNames[i]);
        ImGui::SameLine(labelW);
        ImGui::PushStyleColor(ImGuiCol_PlotHistogram, kVitalFill[i]);
        char overlay[32];
        const char* mode=i==1 && locomotionMode==1 ? " Climbing" : i==1 && locomotionMode==2 ? " Falling" : "";
        std::snprintf(overlay, sizeof(overlay), "%.0f%s", vals[i], mode);
        ImGui::ProgressBar(std::clamp(vals[i] / 100.f, 0.f, 1.f), ImVec2(barW, barH), overlay);
        ImGui::PopStyleColor();
    }
    ImGui::Text("Speed: %.4f km/s", currentSpeedKms);
    ImGui::End();
}

void Hud::drawSkills() {
    const float w = scaled(kSkillsW);
    const ImVec2 pos(scaled(kPad), menuBarBottom() + scaled(148.f));
    setDefaultPosSize(pos, ImVec2(w, 0.f));
    if (!ImGui::Begin("Skills", &skillsVisible, ImGuiWindowFlags_AlwaysAutoResize)) {
        ImGui::End();
        return;
    }
    keepWindowOnScreen(pos);
    const struct { const char* name; float value; } rows[] = {
        {"Animal Husbandry", skills.animalHusbandry},
        {"Blacksmithing", skills.blacksmithing},
        {"Clothmaking", skills.clothmaking}, {"Leatherworking", skills.leatherworking}, {"Strength", skills.strength}, {"Writing", skills.writing}, {"Lockpicking", skills.lockpicking}, {"Goldsmithing", skills.goldsmithing},
        {"Butchering", skills.butchering},
        {"Carpentry", skills.carpentry},
        {"Climbing", skills.climbing},
        {"Construction", skills.construction},
        {"Defence", skills.defence},
        {"Digging", skills.digging},
        {"Farming", skills.farming},
        {"Fishing", skills.fishing},
        {"Foraging", skills.foraging},
        {"Gardening", skills.gardening},
        {"Hunting", skills.hunting},
        {"Lawkeeper", skills.lawkeeper},
        {"Masonry", skills.masonry},
        {"Mind", skills.mind},
        {"Mining", skills.mining},
        {"Paving", skills.paving},
        {"Pottery", skills.pottery},
        {"Prospecting", skills.prospecting},
        {"Rope making", skills.ropeMaking},
        {"Weaponry", skills.weaponry},
        {"Weaving", skills.weaving},
        {"Woodcutting", skills.woodcutting},
    };
    if (ImGui::BeginTable("skills", 2, ImGuiTableFlags_SizingStretchProp)) {
        for (const auto& row : rows) {
            ImGui::TableNextRow();
            ImGui::TableNextColumn();
            ImGui::TextUnformatted(row.name);
            ImGui::TableNextColumn();
            ImGui::Text("%.1f", row.value);
        }
        ImGui::EndTable();
    }
    ImGui::End();
}

void Hud::drawInventory(const HudCallbacks& cb) {
    const ImVec2 ds = ImGui::GetIO().DisplaySize;
    const float w = scaled(kInvW);
    const float h = scaled(kInvH);
    const ImVec2 pos(std::max(scaled(kPad), ds.x - w - scaled(kPad)), menuBarBottom());
    const ImVec2 size(w, h);
    setDefaultPosSize(pos, size);
    if (!ImGui::Begin("Inventory", &invVisible)) {
        ImGui::End();
        return;
    }
    keepWindowOnScreen(pos, size);
    // Use entity IDs rather than inventory indexes: server updates may reorder
    // the bag while a drag is in progress. Equipment only changes on confirmation.
    constexpr const char* payloadType = "YONDER_INVENTORY_ITEM";
    auto findItem = [&](EntityId id) -> const InvItem* {
        if (inventory) for (const auto& item : *inventory)
            if (item.id == id) return &item;
        return nullptr;
    };
    auto draggedItem = [&]() -> const ItemDrag* {
        const auto* payload = ImGui::GetDragDropPayload();
        return payload && payload->IsDataType(payloadType) && payload->DataSize == sizeof(ItemDrag)
            ? static_cast<const ItemDrag*>(payload->Data) : nullptr;
    };
    auto dragSource = [&](const InvItem& item, uint8_t sourceCommand) {
        if(isFluid(item.type)) {fluidSource(item.id,item.type);return;}
        if (ImGui::BeginDragDropSource(ImGuiDragDropFlags_SourceAllowNullID)) {
            const ItemDrag drag{item.id, sourceCommand};
            ImGui::SetDragDropPayload(payloadType, &drag, sizeof(drag));
            ImGui::TextUnformatted(itemDisplayName(item.type, item.material).c_str());
            ImGui::TextDisabled("Drop into an open container, onto a body part to wear, or a hand to hold");
            ImGui::EndDragDropSource();
        }
    };
    auto bagTarget = [&]() {
        const auto* payload=ImGui::GetDragDropPayload();
        if (payload && payload->IsDataType("YONDER_CONTAINED_ITEM") && payload->DataSize==sizeof(ContainedDrag)) {
            const auto& drag=*static_cast<const ContainedDrag*>(payload->Data);
            if (containerOpen && drag.container==containerId && containerItems &&
                std::any_of(containerItems->begin(),containerItems->end(),[&](const auto& i){return i.id==drag.id;}) && ImGui::BeginDragDropTarget()) {
                if (ImGui::AcceptDragDropPayload("YONDER_CONTAINED_ITEM") && cb.containerCommand)
                    cb.containerCommand(2,drag.container,drag.id);
                ImGui::EndDragDropTarget();
            }
            return;
        }
        const auto* drag = draggedItem();
        if (!drag || !drag->sourceCommand || !findItem(drag->id)) return;
        const EntityId held = drag->sourceCommand == 7 ? combat.mainHand : drag->sourceCommand == 8 ? combat.offHand : drag->sourceCommand>=9 && drag->sourceCommand<=18 ? equipment.worn[drag->sourceCommand-9].id : 0;
        if (held == drag->id && ImGui::BeginDragDropTarget()) {
            if (ImGui::AcceptDragDropPayload(payloadType) && cb.combatCommand)
                cb.combatCommand(drag->sourceCommand, 0);
            ImGui::EndDragDropTarget();
        }
    };
    // The server's carried-item list includes body contents. Keep its original
    // indexes for activation/context actions, but display each item only once.
    const size_t carriedCount = inventory ? inventory->size() : 0;
    if (highlighted >= carriedCount) highlighted = 255;
    if (inlineContainerId && !findItem(inlineContainerId)) {
        inlineContainerId = 0;
        inlineContainerExpanded = false;
        containerOpen = false;
    }
    auto drawItem = [&](size_t index, uint8_t sourceCommand) {
        const auto& item = (*inventory)[index];
        ImGui::PushID(std::to_string(item.id).c_str());
        if (isInventoryContainer(item.type)) {
            const bool expanded = inlineContainerId == item.id && inlineContainerExpanded;
            // Use the tree gutter for disclosure, keeping every item icon in
            // the same column whether or not its contents can be expanded.
            const ImVec2 rowStart=ImGui::GetCursorScreenPos();
            ImGui::SetCursorScreenPos(ImVec2(rowStart.x-ImGui::GetStyle().IndentSpacing,rowStart.y));
            ImGui::SetNextItemOpen(expanded,ImGuiCond_Always);
            const bool open=ImGui::TreeNodeEx("##contents",ImGuiTreeNodeFlags_NoTreePushOnOpen|ImGuiTreeNodeFlags_NoAutoOpenOnLog);
            if (open!=expanded) {
                inlineContainerId = item.id;
                inlineContainerExpanded = open;
                if (open && cb.openInvContainer) cb.openInvContainer(item.id);
                if (!open) containerOpen = false;
            }
            if (ImGui::IsItemHovered()) ImGui::SetTooltip(expanded ? "Hide contents" : "Show contents");
            ImGui::SameLine(0,0);
            ImGui::SetCursorScreenPos(rowStart);
        }
        const float icon = scaled(18.f);
        if (drawItemIcon(item.type, icon)) {
            if (ImGui::IsItemHovered()) hoverTarget = {6, 0, 0, 0, item.id};
            dragSource(item, sourceCommand);
            if(isFluidContainer(item.type)) fluidTarget(item.id,cb);
            ImGui::SameLine();
        }
        const bool active = selected == uint8_t(index);
        std::ostringstream row;
        row << itemDisplayName(item.type, item.material)
            << "  QL " << std::fixed << std::setprecision(1) << item.quality
            << "  dmg " << int(item.damage)
            << "  " << std::setprecision(item.weight < 0.1f ? 3 : 2) << item.weight << "kg";
        if (!item.gems.empty()) {const char* names[]={"","diamond","ruby","sapphire","emerald","amethyst","topaz"};
            for(const auto& g:item.gems)row<<"  "<<names[g.species]<<" "<<std::setprecision(3)<<g.microkilograms/200.0<<"ct";}
        if (active) row << "  active";
        row << "###item";
        if (active) ImGui::PushStyleColor(ImGuiCol_Text, ImVec4(0.72f, 1.f, 0.58f, 1.f));
        const float rowWidth = item.temperature > 20.f ? ImGui::CalcTextSize(row.str().c_str(),nullptr,true).x : 0.f;
        ImGui::Selectable(row.str().c_str(), highlighted == uint8_t(index), ImGuiSelectableFlags_AllowDoubleClick,ImVec2(rowWidth,0));
        if (ImGui::IsItemHovered()) hoverTarget = {6, 0, 0, 0, item.id};
        if (active) ImGui::PopStyleColor();
        if (ImGui::IsItemClicked(ImGuiMouseButton_Left)) {
            highlighted = uint8_t(index);
            if (ImGui::IsMouseDoubleClicked(ImGuiMouseButton_Left) && cb.selectSlot)
                cb.selectSlot(active ? uint8_t(255) : uint8_t(index));
        }
        if (active) {
            const ImVec2 rmin = ImGui::GetItemRectMin();
            const ImVec2 rmax = ImGui::GetItemRectMax();
            ImGui::GetWindowDrawList()->AddRectFilled(
                rmin, ImVec2(rmin.x + 3.f, rmax.y), IM_COL32(90, 200, 80, 255));
        }
        if (ImGui::IsItemClicked(ImGuiMouseButton_Right) && cb.queryInvContext) {
            highlighted = uint8_t(index);
            cb.queryInvContext(item.id);
        }
        if (!sourceCommand) bagTarget();
        dragSource(item, sourceCommand);
        if(isFluidContainer(item.type)) fluidTarget(item.id,cb);
        drawItemHeat(item,scaled(12.f));
        if (inlineContainerId == item.id && inlineContainerExpanded) {
            ImGui::Indent();
            if (containerOpen && containerId == item.id) drawContainerItems(cb);
            else ImGui::TextDisabled("Loading contents...");
            ImGui::Unindent();
        }
        ImGui::PopID();
    };
    ImGui::TextWrapped("Drag equipment onto its body part. Drag back to inventory to put away.");
    ImGui::Text("Load %.1f kg  |  Full speed to %.1f kg  |  Maximum %.1f kg",burden.kg,burden.comfortable,burden.maximum);
    ImGui::Text("Strength %.1f  |  Movement %.0f%%",skills.strength,burden.speed*100);
    if(burden.speed<=0)ImGui::TextColored(ImVec4(1,.45f,.3f,1),"Overloaded: drop or store items to move.");
    float bodySum = 0.f;
    for (int i = 0; i < kBodyPartCount; ++i)
        bodySum += condition.damage[i];
    ImGui::PushStyleColor(ImGuiCol_Text, damageColor(bodySum));
    ImGui::SetNextItemOpen(true, ImGuiCond_Once);
    const bool bodyOpen = ImGui::TreeNode("body");
    ImGui::PopStyleColor();
    if (bodyOpen) {
        for (int i = 0; i < kBodyPartCount; ++i) {
            const float dmg = condition.damage[i];
            const uint8_t command = i == 5 ? 7 : i == 4 ? 8 : 0;
            const InvItem* held = findItem(command == 7 ? combat.mainHand : command == 8 ? combat.offHand : 0);
            const InvItem* worn=findItem(equipment.worn[i].id);
            std::string label = kBodyPartNames[i];
            label += (held || worn) ? "  ("+std::to_string(int(held!=nullptr)+int(worn!=nullptr))+")" : ": empty";
            ImGui::PushID(i);
            const ImGuiID contentsKey = ImGui::GetID("has-contents");
            auto* storage = ImGui::GetStateStorage();
            if ((held || worn) && !storage->GetBool(contentsKey)) ImGui::SetNextItemOpen(true);
            storage->SetBool(contentsKey, held || worn);
            ImGui::PushStyleColor(ImGuiCol_Text, damageColor(dmg));
            const auto flags = ImGuiTreeNodeFlags_SpanAvailWidth | ImGuiTreeNodeFlags_NoTreePushOnOpen |
                (!held && !worn && dmg <= 0.f ? ImGuiTreeNodeFlags_Leaf : 0);
            const bool open = ImGui::TreeNodeEx("part", flags, "%s", label.c_str());
            ImGui::PopStyleColor();
            if (const auto* drag = draggedItem()) {
                const InvItem* item = findItem(drag->id);
                const uint8_t dropCommand=item && wearableSlot(item->type)==i ? uint8_t(9+i) : command;
                if (dropCommand && item && item->damage < 100) {
                    if (ImGui::BeginDragDropTarget()) {
                        if (ImGui::AcceptDragDropPayload(payloadType) && cb.combatCommand)
                            cb.combatCommand(dropCommand, drag->id);
                        ImGui::EndDragDropTarget();
                    }
                } else if (ImGui::IsItemHovered(ImGuiHoveredFlags_AllowWhenBlockedByActiveItem)) {
                    ImGui::SetTooltip(!command ? "This item cannot be worn on this body part." :
                        "This item is no longer available to hold.");
                }
            }
            if (held || worn) {
                if (ImGui::BeginPopupContextItem("held-item")) {
                    if (held && ImGui::MenuItem("Put away") && cb.combatCommand) cb.combatCommand(command, 0);
                    if(worn && ImGui::MenuItem("Take off") && cb.combatCommand) cb.combatCommand(uint8_t(9+i),0);
                    ImGui::EndPopup();
                }
                if(worn) dragSource(*worn,uint8_t(9+i)); else if(held) dragSource(*held,command);
            }
            if (open && (held || worn || dmg > 0.f)) {
                ImGui::TreePush("contents");
                if(worn) { drawItem(size_t(worn-inventory->data()),uint8_t(9+i)); ImGui::TextDisabled("Protection %.0f%% | Condition %u%%",wearableProtection(*worn)*100,unsigned(100-worn->damage)); }
                if (held) drawItem(size_t(held - inventory->data()), command);
                const auto& wounds = condition.wounds[i];
                for (size_t w = 0; w < wounds.size(); ++w) {
                    ImGui::PushID(int(w));
                    ImGui::PushStyleColor(ImGuiCol_Text, damageColor(wounds[w].damage));
                    char woundLabel[64];
                    std::snprintf(woundLabel, sizeof(woundLabel), "%s  %.0f",
                                  woundTypeName(wounds[w].type), wounds[w].damage);
                    ImGui::Selectable(woundLabel, false);
                    if (ImGui::IsItemHovered()) hoverTarget = {8, uint16_t(i), 0, 0, EntityId(w)};
                    ImGui::PopStyleColor();
                    if (ImGui::IsItemClicked(ImGuiMouseButton_Right) && cb.queryWoundContext)
                        cb.queryWoundContext(uint8_t(i), uint32_t(w));
                    ImGui::PopID();
                }
                ImGui::TreePop();
            }
            ImGui::PopID();
        }
        ImGui::TreePop();
    }

    float kg = 0.f;
    std::vector<size_t> bagItems;
    for (size_t i = 0; i < carriedCount; ++i) {
        const auto& item = (*inventory)[i];
        if (item.id == combat.mainHand || item.id == combat.offHand || std::any_of(equipment.worn.begin(),equipment.worn.end(),[&](const auto& w){return w.id==item.id;})) continue;
        bagItems.push_back(i);
        kg += item.weight;
    }
    const size_t n = bagItems.size();
    std::ostringstream title;
    title << "inventory";
    if (n > 0)
        title << "  (" << n << ")  " << std::fixed << std::setprecision(2) << kg << " kg";
    ImGui::SetNextItemOpen(true, ImGuiCond_Once);
    const bool inventoryOpen = ImGui::TreeNode("invroot", "%s", title.str().c_str());
    bagTarget();
    if (inventoryOpen) {
        if (n == 0) {
            ImGui::TextDisabled("Empty");
            bagTarget();
        } else {
            ImGui::PushStyleColor(ImGuiCol_Header, ImVec4(0.28f, 0.32f, 0.40f, 0.90f));
            ImGui::PushStyleColor(ImGuiCol_HeaderHovered, ImVec4(0.34f, 0.38f, 0.46f, 0.95f));
            ImGui::PushStyleColor(ImGuiCol_HeaderActive, ImVec4(0.38f, 0.42f, 0.52f, 1.f));
            for (size_t index : bagItems) drawItem(index, 0);
            ImGui::PopStyleColor(3);
        }
        ImGui::InvisibleButton("bag-drop-area", ImVec2(-1.f, std::max(scaled(24.f), ImGui::GetContentRegionAvail().y)));
        bagTarget();
        ImGui::TreePop();
    }
    ImGui::End();
}

void Hud::drawContainer(const HudCallbacks& cb) {
    const ImVec2 ds = ImGui::GetIO().DisplaySize;
    const float w = scaled(kInvW);
    const float h = scaled(kInvH * 0.55f);
    const ImVec2 pos(std::max(scaled(kPad), ds.x - w - scaled(kPad)), menuBarBottom() + scaled(kInvH) + 8.f);
    const ImVec2 size(w, h);
    setDefaultPosSize(pos, size);
    const char* title = containerTitle.empty() ? "Container" : containerTitle.c_str();
    if (!ImGui::Begin(title, &containerOpen)) {
        ImGui::End();
        return;
    }
    keepWindowOnScreen(pos, size);
    drawContainerItems(cb);
    ImGui::End();
}

void Hud::drawContainerItems(const HudCallbacks& cb) {
    const size_t n = containerItems ? containerItems->size() : 0;
    const bool acceptsFluid=inventory && std::any_of(inventory->begin(),inventory->end(),[&](const InvItem& i){return i.id==containerId && isFluidContainer(i.type);});
    if (n == 0) {
        if(acceptsFluid) {ImGui::InvisibleButton("##empty-fluid",ImVec2(-1.f,ImGui::GetTextLineHeight()));fluidTarget(containerId,cb);}
        else ImGui::TextDisabled("Empty");
        containerTarget(containerId,inventory,cb);
    } else {
        const float icon = scaled(18.f);
        for (size_t i = 0; i < n; ++i) {
            const auto& it = (*containerItems)[i];
            ImGui::PushID(std::to_string(it.id).c_str());
            const bool water = it.type == ItemType::Water;
            const bool active = activeWaterContainer == containerId && activeWaterItem == it.id;
            if (drawItemIcon(it.type, icon)) {
                if (ImGui::IsItemHovered()) hoverTarget = {9, 0, 0, 0, it.id};
                if (water && ImGui::IsItemHovered() && ImGui::IsMouseDoubleClicked(ImGuiMouseButton_Left) && cb.activateContainedWater)
                    cb.activateContainedWater(it.id);
                if(isFluid(it.type)) {fluidSource(containerId,it.type);if(acceptsFluid) fluidTarget(containerId,cb);}
                else containedSource(it,containerId);
                containerTarget(containerId,inventory,cb);
                ImGui::SameLine();
            }
            std::ostringstream row;
            row << itemDisplayName(it.type, it.material)
                << "  QL " << std::fixed << std::setprecision(1) << it.quality
                << "  dmg " << int(it.damage)
                << "  " << std::setprecision(it.weight < 0.1f ? 3 : 2) << it.weight << "kg";
            if (isFluid(it.type)) {
                const double ul=it.fluidMicrolitres?it.fluidMicrolitres:it.weight*1000000.0;
                if(ul>=100000) row<<"  ("<<std::setprecision(2)<<ul/1000000.0<<" L)";
                else row<<"  ("<<std::setprecision(3)<<ul/1000.0<<" mL)";
            }
            if (!it.gems.empty()) {const char* names[]={"","diamond","ruby","sapphire","emerald","amethyst","topaz"};
                for(const auto& g:it.gems)row<<"  "<<names[g.species]<<" "<<std::setprecision(3)<<g.microkilograms/200.0<<"ct";}
            if (active) row << "  active";
            row << "###contained-item";
            if (active) ImGui::PushStyleColor(ImGuiCol_Text, ImVec4(0.72f, 1.f, 0.58f, 1.f));
            const float rowWidth = it.temperature > 20.f ? ImGui::CalcTextSize(row.str().c_str(),nullptr,true).x : 0.f;
            ImGui::Selectable(row.str().c_str(), active, ImGuiSelectableFlags_AllowDoubleClick,ImVec2(rowWidth,0));
            if (active) ImGui::PopStyleColor();
            if (ImGui::IsItemHovered()) hoverTarget = {9, 0, 0, 0, it.id};
            if (water && ImGui::IsItemClicked(ImGuiMouseButton_Left) && ImGui::IsMouseDoubleClicked(ImGuiMouseButton_Left) && cb.activateContainedWater)
                cb.activateContainedWater(it.id);
            if (it.id && ImGui::IsItemClicked(ImGuiMouseButton_Right) && cb.queryContainedContext)
                cb.queryContainedContext(it.id);
            if(isFluid(it.type)) {fluidSource(containerId,it.type);if(acceptsFluid) fluidTarget(containerId,cb);}
            else containedSource(it,containerId);
            containerTarget(containerId,inventory,cb);
            drawItemHeat(it,scaled(12.f));
            ImGui::PopID();
        }
    }
    if (!inlineContainerId) {
        ImGui::InvisibleButton("container-drop-area",ImVec2(-1.f,std::max(scaled(24.f),ImGui::GetContentRegionAvail().y)));
        containerTarget(containerId,inventory,cb);
        if(acceptsFluid) fluidTarget(containerId,cb);
    }
}

void Hud::drawChat(const HudCallbacks& cb) {
    const ImVec2 ds = ImGui::GetIO().DisplaySize;
    const float w = scaled(kChatW);
    const float h = scaled(kChatH);
    const ImVec2 pos(scaled(kPad), std::max(menuBarBottom(), ds.y - h - scaled(kPad)));
    const ImVec2 size(w, h);
    setDefaultPosSize(pos, size);
    ImGui::Begin("Chat", nullptr, ImGuiWindowFlags_NoCollapse);
    keepWindowOnScreen(pos, size);
    ImGui::PushStyleVar(ImGuiStyleVar_WindowPadding, ImVec2(6.f, 4.f));
    ImGui::PushStyleVar(ImGuiStyleVar_ItemSpacing, ImVec2(4.f, 1.f));
    const float footer = ImGui::GetFrameHeight() + 4.f;
    if (ImGui::BeginChild("log", ImVec2(0.f, -footer), ImGuiChildFlags_None)) {
        if (chatLines) {
            for (const auto& line : *chatLines) {
                ImVec4 col(0.92f, 0.9f, 0.8f, 1.f);
                if (line.kind == ChatKind::Say)
                    col = ImVec4(0.72f, 0.86f, 1.f, 1.f);
                else if (line.kind == ChatKind::Fail)
                    col = ImVec4(1.f, 0.48f, 0.38f, 1.f);
                ImGui::PushStyleColor(ImGuiCol_Text, col);
                ImGui::TextUnformatted(line.text.c_str());
                ImGui::PopStyleColor();
            }
            if (ImGui::GetScrollY() >= ImGui::GetScrollMaxY() - 4.f)
                ImGui::SetScrollHereY(1.f);
        }
    }
    ImGui::EndChild();
    ImGui::PopStyleVar(2);
    if (unfocusChat) {
        ImGui::SetKeyboardFocusHere();
        ImGui::InvisibleButton("##defocus", ImVec2(1.f, 1.f));
        unfocusChat = false;
        chatFocus = false;
    }
    char buf[181] = {};
    if (chatDraft)
        std::snprintf(buf, sizeof(buf), "%s", chatDraft->c_str());
    const bool focusing = requestChatFocus;
    if (requestChatFocus) {
        ImGui::SetKeyboardFocusHere();
        requestChatFocus = false;
    }
    ImGui::SetNextItemWidth(-1.f);
    const bool submitted = ImGui::InputTextWithHint(
        "##chat", "Press Enter to chat", buf, sizeof(buf),
        ImGuiInputTextFlags_EnterReturnsTrue);
    if (chatDraft)
        *chatDraft = buf;
    chatFocus = ImGui::IsItemActive();
    if (submitted && !focusing && cb.sendChat)
        cb.sendChat();
    ImGui::End();
}

void Hud::drawAction() {
    ImVec2 ds = ImGui::GetIO().DisplaySize;
    ImGui::SetNextWindowPos(
        ImVec2(ds.x * 0.5f, ds.y - scaled(96.f)), ImGuiCond_Always, ImVec2(0.5f, 1.f));
    ImGui::SetNextWindowSize(ImVec2(scaled(280.f), 0.f), ImGuiCond_Always);
    ImGui::Begin("##action", nullptr,
                 ImGuiWindowFlags_NoTitleBar | ImGuiWindowFlags_NoResize |
                     ImGuiWindowFlags_NoMove | ImGuiWindowFlags_AlwaysAutoResize |
                     ImGuiWindowFlags_NoSavedSettings);
    ImGui::Text("Queued: %d / %d  (Esc to clear)", queuedActions, queueCapacity);
    const float t = actionDuration <= 0.f ? 1.f : std::min(1.f, actionElapsed / actionDuration);
    const float remain = std::max(0.f, actionDuration - actionElapsed);
    std::ostringstream os;
    os << (actionActive ? actionLabel : "Waiting") << "  " << std::fixed << std::setprecision(1) << remain << "s";
    ImGui::PushStyleColor(ImGuiCol_PlotHistogram, ImVec4(0.28f, 0.52f, 0.22f, 0.92f));
    ImGui::ProgressBar(t, ImVec2(-1.f, 0.f), os.str().c_str());
    ImGui::PopStyleColor();
    ImGui::End();
}

void Hud::drawAnimal(const HudCallbacks& cb) {
    ImGui::SetNextWindowSize(ImVec2(scaled(440),scaled(360)),ImGuiCond_FirstUseEver);
    if (ImGui::Begin("Animal",&animalVisible)) {
        ImGui::TextWrapped("%s",animalDescription.c_str());
        if (ImGui::Button("Refresh") && cb.inspectAnimal) cb.inspectAnimal(animalId);
        if (ImGui::Button("Attack") && cb.combatCommand) cb.combatCommand(1,animalId);
        if (animalOwner) {
            ImGui::Separator();
            ImGui::InputText("Name",animalName,sizeof(animalName));
            if (ImGui::Button("Rename") && animalName[0] && cb.animalCommand)
                cb.animalCommand(1,animalId,0,animalName);
            animalMate=std::max(0,std::min(animalMate,int(animalMates.size())-1));
            const char* selectedMate=animalMates.empty()?"No available mates nearby":animalMates[animalMate].second.c_str();
            if (ImGui::BeginCombo("Mate",selectedMate)) {
                for (int i=0;i<int(animalMates.size());++i)
                    if (ImGui::Selectable(animalMates[i].second.c_str(),animalMate==i)) animalMate=i;
                ImGui::EndCombo();
            }
            if (!animalMates.empty() && ImGui::Button("Breed with selected mate") && cb.animalCommand)
                cb.animalCommand(2,animalId,animalMates[animalMate].first,"");
            ImGui::TextWrapped("Activate suitable food, then use Feed / tame. Use the animal's context menu to follow or stay.");
        }
    }
    ImGui::End();
}

void Hud::drawContextMenu(const HudCallbacks& cb) {
    if (openMenuPopup) {
        ImGui::OpenPopup("##ctx");
        openMenuPopup = false;
    }
    ImGui::SetNextWindowPos(ImVec2(float(menuX), float(menuY)), ImGuiCond_Appearing);
    if (ImGui::BeginPopup("##ctx")) {
        menuOpen = true;
        auto pick = [&](uint16_t act) {
            if (cb.runMenu) cb.runMenu(act);
            ImGui::CloseCurrentPopup();
        };
        const char* groups[]={"", "Craft", "Create", "Build", "Pave"};
        if (menuAll) {
            for (const auto& a:*menuAll)
                if (a.group==0 || a.group==5) {
                    if(!drawDocumentContext(a.id,cb) && ImGui::Selectable(a.label.c_str())) pick(a.id);
                }
            for (uint8_t group=1;group<5;++group) {
                bool present=false;
                for (const auto& a:*menuAll) present |= a.group==group;
                if (present && ImGui::BeginMenu(groups[group])) {
                    for (const auto& a:*menuAll)
                        if (a.group==group && ImGui::MenuItem(a.label.c_str())) pick(a.id);
                    ImGui::EndMenu();
                }
            }
        }
        ImGui::EndPopup();
    } else if (menuOpen) {
        menuOpen = false;
        if (cb.closeMenu)
            cb.closeMenu();
    }
}

void Hud::drawHover() {
    if (!hoverLabel || hoverLabel[0] == '\0')
        return;
    if (wantCaptureMouse())
        return;
    ImGui::SetTooltip("%s", hoverLabel);
}

void Hud::drawFps() {
    if (ImGui::IsKeyPressed(ImGuiKey_F3, false)) detailedPerformance_ = !detailedPerformance_;
    if (fps <= 0.f)
        return;
    ImVec2 ds = ImGui::GetIO().DisplaySize;
    ImGui::SetNextWindowPos(ImVec2(ds.x - scaled(8.f), ds.y - scaled(8.f)), ImGuiCond_Always,
                            ImVec2(1.f, 1.f));
    ImGui::SetNextWindowBgAlpha(0.45f);
    ImGui::Begin("##fps", nullptr,
                 ImGuiWindowFlags_NoDecoration | ImGuiWindowFlags_NoInputs |
                     ImGuiWindowFlags_AlwaysAutoResize | ImGuiWindowFlags_NoNav |
                     ImGuiWindowFlags_NoSavedSettings | ImGuiWindowFlags_NoFocusOnAppearing);
    char buf[32];
    std::snprintf(buf, sizeof(buf), "%.0f fps  %.1f ms", fps, fps > 0.f ? 1000.f / fps : 0.f);
    ImGui::TextUnformatted(buf);
    if (detailedPerformance_ && renderer_) {
        const auto stats = renderer_->stats();
        ImGui::Text("GPU: %.2f ms shadows (%.2f local), %.2f ms scene", stats.gpuShadowsMs,
                    stats.gpuLocalShadowsMs, stats.gpuOpaqueMs + stats.gpuMainMs);
        ImGui::Text("Visibility: %.2f ms  Upload: %.1f KB", stats.gpuCullMs, stats.uploadedBytes / 1024.);
        ImGui::Text("CPU: %.2f ms updates, %.2f ms extract, %.2f ms render",
                    cpuUpdatesMs, cpuExtractionMs, stats.cpuPrepareMs);
        ImGui::Text("Scenery rebuilt: %u instances  Shadow refreshes: %u",
                    stats.sceneryPackedInstances, stats.shadowCacheUpdates);
        ImGui::Text("Visible: %u / %u  Triangles: %llu", stats.visible, stats.candidates,
                    static_cast<unsigned long long>(stats.visibleTriangles));
    }
    ImGui::End();
}

void Hud::drawCivic(const HudCallbacks& cb) {
    ImGui::SetNextWindowSize(ImVec2(720,680),ImGuiCond_FirstUseEver);
    if (!ImGui::Begin("Settlement management",&civicVisible)) { ImGui::End(); return; }
    static double refreshed=-10;
    const auto send=[&](uint8_t op,EntityId id=0,uint64_t arg=0,const std::string& text="") {
        if(cb.civicCommand) cb.civicCommand(op,id,arg,text);
    };
    if(ImGui::GetTime()-refreshed>3) { send(0,settlementWrit); refreshed=ImGui::GetTime(); }
    if(ImGui::Button("Refresh")) send(0,settlementWrit);
    ImGui::SameLine(); ImGui::TextUnformatted("Settlement life, trade, and law");
    ImGui::TextWrapped("%s",civicSummary.empty()?"Loading civic records...":civicSummary.c_str());
    EntityId& settlement=managedSettlement;
    static EntityId kingdom=0,tower=0,market=0,mint=0,person=0,court=0,stock=0,successor=0;
    const auto find=[&](uint8_t kind,EntityId id)->const CivicRecord* { for(const auto& r:civicRecords) if(r.kind==kind && r.id==id) return &r;return nullptr; };
    const auto choose=[&](const char* label,uint8_t kind,EntityId& id,EntityId parent=0) {
        const CivicRecord* selectedRecord=nullptr;
        for(const auto& r:civicRecords) if(r.kind==kind && (!parent || r.parent==parent)) {
            if(!id) id=r.id;
            if(r.id==id) selectedRecord=&r;
        }
        if(ImGui::BeginCombo(label,selectedRecord?selectedRecord->label.c_str():"Choose...")) {
            for(const auto& r:civicRecords) if(r.kind==kind && (!parent || r.parent==parent)) {
                ImGui::PushID(reinterpret_cast<const void*>(uintptr_t(r.id)));
                if(ImGui::Selectable(r.label.c_str(),id==r.id)) id=r.id;
                ImGui::PopID();
            }
            ImGui::EndCombo();
        }
    };
    const auto detail=[&](uint8_t kind,EntityId id) { if(const auto* r=find(kind,id)) ImGui::TextWrapped("%s",r->detail.c_str()); };
    const auto tab=[&](const char* name) {
        const bool select=civicPreviewTab==name;
        const bool visible=ImGui::BeginTabItem(name,nullptr,select?ImGuiTabItemFlags_SetSelected:ImGuiTabItemFlags_None);
        if(select) civicPreviewTab.clear();
        return visible;
    };
    if(foundingSettlement) {
        ImGui::SeparatorText("Use settlement writ");
        ImGui::InputText("Settlement name",settlementName,sizeof(settlementName));
        ImGui::InputInt("Claim side (tiles)", &claimSide);
        claimSide=std::clamp(claimSide,10,128);
        ImGui::Text("Claim: %d x %d tiles | Price: %d silver",claimSide,claimSide,claimSide*claimSide-100);
        ImGui::TextWrapped("10 x 10 is free. Each additional tile of area costs 1 silver. Place at your current position on dry, unoccupied ground. No building materials or tool required.");
        ImGui::BeginDisabled(settlementPending || settlementName[0]=='\0');
        if(ImGui::Button("Place settlement foundation")) {
            send(1,settlementWrit,claimSide,settlementName);
            settlementPending=true;
        }
        ImGui::EndDisabled();
        ImGui::SameLine();
        if(ImGui::Button("Cancel")) { foundingSettlement=false; civicVisible=false; }
        ImGui::Separator();
    }
    if(ImGui::BeginTabBar("Civic tabs")) {
        if(tab("Territory")) {
            static float span=160;
            ImGui::SliderFloat("View width (tiles)",&span,64,1024,"%.0f");
            const auto origin=ImGui::GetCursorScreenPos();
            const float edge=std::min(440.f,ImGui::GetContentRegionAvail().x);
            ImGui::InvisibleButton("Territory map",ImVec2(edge,edge));
            auto* draw=ImGui::GetWindowDrawList();
            draw->AddRectFilled(origin,ImVec2(origin.x+edge,origin.y+edge),IM_COL32(21,31,27,255));
            draw->PushClipRect(origin,ImVec2(origin.x+edge,origin.y+edge),true);
            const auto point=[&](float x,float y) { return ImVec2(origin.x+edge*(.5f+(x-civicX)/span),origin.y+edge*(.5f-(y-civicY)/span)); };
            const auto square=[&](float x,float y,float radius,ImU32 color,bool filled) {
                const auto a=point(x-radius,y+radius),b=point(x+radius,y-radius);
                if(filled) draw->AddRectFilled(a,b,color); else draw->AddRect(a,b,color,0,0,1.5f);
            };
            for(const auto& r:civicRecords) if(r.kind==2) square(r.x,r.y,r.radius,
                r.flags==1?IM_COL32(180,55,45,70):r.flags==2?IM_COL32(100,100,100,35):IM_COL32(55,145,185,65),true);
            for(const auto& r:civicRecords) {
                if(r.kind==1 && r.radius>0) {
                    square(r.x,r.y,r.radius+5,IM_COL32(220,165,85,150),false);
                    square(r.x,r.y,r.radius,IM_COL32(215,225,200,255),false);
                    draw->AddText(point(r.x-r.radius,r.y),IM_COL32_WHITE,r.label.c_str());
                }
            }
            if(foundingSettlement) {
                square(std::floor(civicX)+(claimSide%2)/2.f,std::floor(civicY)+(claimSide%2)/2.f,claimSide/2.f,IM_COL32(110,235,125,180),false);
                square(std::floor(civicX)+(claimSide%2)/2.f,std::floor(civicY)+(claimSide%2)/2.f,claimSide/2.f+5,IM_COL32(110,235,125,100),false);
            }
            draw->AddCircleFilled(point(civicX,civicY),4,IM_COL32_WHITE);
            draw->PopClipRect();
            ImGui::TextWrapped("Blue: tower coverage. White: settlement claims. Amber: five-tile buffer. Red: outlaw coverage. Green: proposed claim at your position. North is up.");
            ImGui::EndTabItem();
        }
        if(tab("Settlements")) {
            choose("Settlement",1,settlement); detail(1,settlement);
            ImGui::TextWrapped("Upkeep: 1 silver every 30 real-world days. Open the settlement token and drag silver coins from your inventory into it. Coins in the token pay renewals automatically. Unpaid settlements dissolve after a seven-day grace period.");
            if(ImGui::Button("Request membership")) send(5,settlement);
            ImGui::SameLine(); if(ImGui::Button("Leave my settlement")) send(7);
            choose("Resident / applicant",4,person);
            if(ImGui::Button("Accept applicant")) send(6,person);
            ImGui::SeparatorText("Build at your position");
            ImGui::TextWrapped("Watchtower: 2,000 kg brick, 200 kg mortar, 100 kg planks. Market: 30 kg planks and 0.5 kg large nails. Mint: 200 kg brick, 20 kg mortar, 20 kg metal.");
            if(ImGui::Button("Place tower foundation")) send(2);
            ImGui::SameLine(); if(ImGui::Button("Place market foundation")) send(3);
            ImGui::SameLine(); if(ImGui::Button("Place mint foundation")) send(4);
            ImGui::TextWrapped("Leaders place foundations. Residents bring materials and build together in the Construction tab. Towers support one guard per ten quality; no recurring tower guard fee.");
            if(ImGui::Button("Rebuild destroyed token")) send(32,settlement);
            ImGui::SeparatorText("Kingdom guard service");
            if(ImGui::Button("Enable paid settlement guards")) send(29,settlement,1);
            ImGui::SameLine(); if(ImGui::Button("Stop new guard payments")) send(29,settlement,0);
            ImGui::TextWrapped("Kingdom members can fund up to ten guards at their local market. When service expires, survivors stay, but casualties are not replaced. Disabling service preserves purchased time.");
            ImGui::SeparatorText("Outlaw allegiance");
            ImGui::TextWrapped("Every lawful tower attacks outlaws. Declaring your settlement outlaw also makes all its residents targets. A court is required to revoke the status.");
            if(ImGui::Button("Declare myself outlaw")) send(8,0,0);
            ImGui::SameLine(); if(ImGui::Button("Declare my settlement outlaw")) send(8,0,1);
            ImGui::EndTabItem();
        }
        if(tab("Kingdom")) {
            ImGui::TextWrapped("Kingdoms form automatically after three lawful settlements, each with three established active residents, maintain six connected operational towers for seven days. Population and network position lead the capital score; broad community contributions can add up to 20%%.");
            choose("Kingdom",3,kingdom); detail(3,kingdom);
            if(ImGui::Button("Affiliate my settlement")) send(9,kingdom);
            ImGui::SameLine(); if(ImGui::Button("Give seven-day departure notice")) send(10);
            static int rate=5; ImGui::SliderInt("Sales tax (%)",&rate,0,10);
            if(ImGui::Button("Announce tax change")) send(11,kingdom,rate);
            ImGui::TextWrapped("Tax changes take effect after 24 hours. Twenty percent of collected tax belongs to the reigning leader; the remainder funds the shared treasury.");
            static char title[49]=""; ImGui::InputText("Kingdom name",title,sizeof(title));
            if(ImGui::Button("Rename kingdom")) send(12,kingdom,0,title);
            static char announcement[193]="",banner[49]="";
            ImGui::InputText("Announcement",announcement,sizeof(announcement));
            if(ImGui::Button("Publish announcement")) send(27,kingdom,0,announcement);
            ImGui::InputText("Banner emblem",banner,sizeof(banner));
            static float colour[3]={0.2f,0.5f,0.7f}; ImGui::ColorEdit3("Banner colour",colour);
            if(ImGui::Button("Set banner")) send(28,kingdom,(uint32_t(colour[0]*255)<<16)|(uint32_t(colour[1]*255)<<8)|uint32_t(colour[2]*255),banner);
            ImGui::EndTabItem();
        }
        if(tab("Markets")) {
            choose("Market",7,market); detail(7,market);
            choose("Goods for sale",9,stock,market);
            if(ImGui::Button("Buy listed goods")) send(15,market,stock);
            static EntityId sell=0;
            const InvItem* selectedItem=nullptr;
            if(inventory) for(const auto& i:*inventory) if(i.id==sell) selectedItem=&i;
            if(ImGui::BeginCombo("Goods to list",selectedItem?itemName(selectedItem->type):"Choose inventory item...")) {
                if(inventory) for(const auto& i:*inventory) {
                    ImGui::PushID(reinterpret_cast<const void*>(uintptr_t(i.id)));
                    if(ImGui::Selectable(itemDisplayName(i.type,i.material).c_str(),sell==i.id)) sell=i.id;
                    ImGui::PopID();
                } ImGui::EndCombo();
            }
            static int price=10; ImGui::InputInt("Sale price (coins)",&price);
            if(ImGui::Button("List goods")) send(14,market,sell,std::to_string(std::max(1,price)));
            if(ImGui::Button("Collect sale proceeds")) send(16,market);
            ImGui::SameLine(); if(ImGui::Button("Collect royal income")) send(25,market);
            ImGui::SeparatorText("Prepay settlement guards");
            static EntityId guardSlot=1;
            const auto* selectedMarket=find(7,market);
            choose("Guard slot",12,guardSlot,selectedMarket?selectedMarket->parent:0); detail(12,guardSlot);
            static int guardDays=1; ImGui::SliderInt("Days of replacement service",&guardDays,1,30);
            if(ImGui::Button("Pay for selected guard slot")) send(30,market,guardSlot,std::to_string(guardDays));
            ImGui::TextWrapped("Price is shown in your settlement details. The full payment becomes physical kingdom treasury coins at this market; no royal share is deducted.");
            ImGui::SeparatorText("Shared treasury");
            if(ImGui::Button("Collect treasury for transport")) send(17,market);
            if(ImGui::Button("Deposit selected coin parcel")) send(26,market,sell);
            ImGui::TextWrapped("Choose a treasury coin parcel in the inventory selector above. Deposits must stay within their kingdom.");
            choose("Grant recipient",1,settlement);
            if(ImGui::Button("Allocate treasury to settlement")) send(18,market,settlement);
            ImGui::TextWrapped("Grants become physical coins held for the recipient settlement's leader at this market. Collection and transport are required.");
            ImGui::SeparatorText("Mint coins");
            static int coinMetal=0; const char* metals[]={"silver","copper","gold"}; ImGui::Combo("Coin metal",&coinMetal,metals,3);
            choose("Mint",8,mint); static int count=100; ImGui::InputInt("Coins to mint",&count);
            ImGui::TextUnformatted("One coin consumes 0.01 kg of its metal. Coins have no fixed exchange rates.");
            if(ImGui::Button("Mint coins")) send(13,mint,std::clamp(count,1,10000),metals[coinMetal]);
            ImGui::EndTabItem();
        }
        if(tab("Courts")) {
            ImGui::TextWrapped("Proceedings remain public for 72 hours. Lawkeeper experience reduces required lawful supporters from ten to one. Political changes also require a majority of the affected community.");
            static int type=0;
            const char* types[]={"Pardon player","Pardon settlement","Replace settlement leader","Expel resident","Change kingdom name"};
            ImGui::Combo("Proceeding",&type,types,5);
            if(type==0 || type==3) choose("Subject",4,person);
            else if(type==4) choose("Subject",3,kingdom);
            else choose("Subject",1,settlement);
            static char proposal[49]="";
            if(type==2) choose("Proposed successor",4,successor);
            if(type==4) ImGui::InputText("Proposed name",proposal,sizeof(proposal));
            if(ImGui::Button("Open proceeding")) send(19,type==0 || type==3?person:type==4?kingdom:settlement,type,type==2?std::to_string(successor):proposal);
            ImGui::Separator(); choose("Proceeding history",5,court); detail(5,court);
            if(ImGui::Button("Support")) send(20,court,1);
            ImGui::SameLine(); if(ImGui::Button("Oppose")) send(20,court,0);
            ImGui::EndTabItem();
        }
        if(tab("Construction")) {
            static EntityId structure=0, material=0;
            const CivicRecord* selected=find(2,structure);
            if(!selected) selected=find(7,structure);
            if(!selected) selected=find(8,structure);
            if(!selected) selected=find(1,structure);
            if(ImGui::BeginCombo("Civic structure",selected?selected->label.c_str():"Choose...")) {
                for(const auto& r:civicRecords) if(r.kind==1 || r.kind==2 || r.kind==7 || r.kind==8) {
                    ImGui::PushID(reinterpret_cast<const void*>(uintptr_t(r.id)));
                    if(ImGui::Selectable(r.label.c_str(),r.id==structure)) structure=r.id;
                    ImGui::PopID();
                } ImGui::EndCombo();
            }
            if(selected) ImGui::TextWrapped("%s",selected->detail.c_str());
            const InvItem* ingredient=nullptr;
            if(inventory) for(const auto& i:*inventory) if(i.id==material) ingredient=&i;
            if(ImGui::BeginCombo("Material",ingredient?itemName(ingredient->type):"Choose inventory material...")) {
                if(inventory) for(const auto& i:*inventory) {
                    ImGui::PushID(reinterpret_cast<const void*>(uintptr_t(i.id)));
                    if(ImGui::Selectable(itemDisplayName(i.type,i.material).c_str(),i.id==material)) material=i.id;
                    ImGui::PopID();
                } ImGui::EndCombo();
            }
            static float kilograms=10; ImGui::InputFloat("Contribution (kg)",&kilograms,1,10,"%.2f");
            if(ImGui::Button("Contribute materials")) send(31,structure,material,std::to_string(kilograms));
            if(ImGui::Button("Repair structure")) send(22,structure);
            ImGui::TextWrapped("Stand within reach with a mallet or metal hammer selected. Only required material is accepted. Completed quality reflects the materials and builders' skill. Repairs cost 20 kg brick and 2 kg mortar.");
            ImGui::EndTabItem();
        }
        if(tab("Refuge")) {
            static EntityId refuge=0; choose("Starter refuge",10,refuge); detail(10,refuge);
            if(ImGui::Button("House my paid guards at this fort")) send(33,refuge);
            if(ImGui::Button("House my paid guards at my marker")) send(33,0);
            ImGui::TextWrapped("Choose a guard post while your settlement garrison is empty. This uses the same ten paid slots.");
            ImGui::TextWrapped("The refuge can be conquered. Newcomers continue to arrive here under its current controller.");
            ImGui::EndTabItem();
        }
        if(tab("Towers")) {
            choose("Tower",2,tower); detail(2,tower);
            ImGui::TextWrapped("Towers can be attacked at any time. Defeat the garrison and keep members of your settlement within two tiles of the tower for fifteen uninterrupted minutes. Other players contest the capture. Crime and outlaw rules still apply.");
            if(ImGui::Button("Repair settlement tower")) send(22,tower);
            ImGui::TextUnformatted("Repair: 20 kg brick and 2 kg mortar.");
            ImGui::EndTabItem();
        }
        ImGui::EndTabBar();
    }
    ImGui::End();
}

} // namespace yonder
