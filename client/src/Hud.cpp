#include "Equipment.h"
#include "Hud.h"
#include "Diving.h"
#include "VesselPrediction.h"
#include "Paths.h"
#include "ImportedModels.h"

#include <imgui.h>
#include <imgui_internal.h>

#include <algorithm>
#include <cmath>
#include <cstdio>
#include <iomanip>
#include <sstream>

namespace yonder {
namespace {

constexpr const char* kBodyPartNames[] = {
    "head", "torso", "left arm", "right arm", "left hand", "right hand",
    "left leg", "right leg", "left foot", "right foot"
};

constexpr float kPad = 12.f;
constexpr float kVitalsW = 248.f;
constexpr float kSkillsW = 240.f;
constexpr float kInvW = 440.f;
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
    case 352: // Reed basket
    case 321: // Stone crucible
    case 17: // Corpse
    case 316: case 129: case 130: case 131: // Cupboard, chest, barrel
    case 136: case 137: case 138: // Campfire, furnace, oven
    case 154: case 169: case 171: case 197: // Feeder, settlement marker, stall, hold
    case 228: case 309: case 312: // Watering can, ink bottle, fountain pen
    case 442: case 449: case 450: case 456: case 458: // Foraging tray, crate, sack, log rack, carved chest
    case 444: case 445: case 451: case 452: case 460: // Bowl, cup, jar, pitcher, stone basin
    case 471: case 472: case 473: case 474: case 475: // Satchels, tool roll, waterskin, bucket
    case 485: case 486: case 489: case 491: case 493: // Seed pouch, creel, tackle box, amphora, hearth
    case 510: // Handcart
    case 501: case 502: case 503: case 507: // Table basket, salt cellar, mug, tankard
        return true;
    default:
        return false;
    }
}

bool isFluid(ItemType type) { return type==ItemType::Water || uint16_t(type)==308; }
bool isFluidContainer(ItemType type) {
    switch(uint16_t(type)) {
    case 131: case 228: case 309: case 312:
    case 444: case 445: case 451: case 452: case 460:
    case 474: case 475: case 491:
    case 503: case 507:
        return true;
    default:
        return false;
    }
}
struct ItemDrag { EntityId id; uint8_t sourceCommand; };
struct ContainedDrag { EntityId id, container; };
// Freeze the selected identities and source in the payload for the whole gesture.
void containedSource(const InvItem& item,EntityId container,const std::vector<EntityId>& selected) {
    if (ImGui::BeginDragDropSource(ImGuiDragDropFlags_SourceAllowNullID)) {
        const auto* payload=ImGui::GetDragDropPayload();
        const bool multiple=payload && payload->DataSize>0 ? payload->IsDataType("YONDER_CONTAINED_ITEMS") :
            selected.size()>1 && std::find(selected.begin(),selected.end(),item.id)!=selected.end();
        if (multiple) {
            std::vector<EntityId> drag{container};
            drag.insert(drag.end(),selected.begin(),selected.end());
            ImGui::SetDragDropPayload("YONDER_CONTAINED_ITEMS",drag.data(),drag.size()*sizeof(EntityId),ImGuiCond_Once);
            payload=ImGui::GetDragDropPayload();
            ImGui::Text("%zu selected items",size_t(payload->DataSize)/sizeof(EntityId)-1);
        } else {
            const ContainedDrag drag{item.id,container};
            ImGui::SetDragDropPayload("YONDER_CONTAINED_ITEM",&drag,sizeof(drag),ImGuiCond_Once);
            ImGui::TextUnformatted(itemDisplayName(item).c_str());
        }
        ImGui::TextDisabled("Drop onto your inventory or another container");
        ImGui::EndDragDropSource();
    }
}
void transferItems(EntityId source,EntityId target,const EntityId* ids,size_t count,bool group,
                   const Hud& hud,const HudCallbacks& cb) {
    if (source==target || (source && (!hud.containerOpen || source!=hud.containerId))) return;
    const auto* contents=source ? hud.containerItems : hud.inventory;
    if (!contents) return;
    std::vector<EntityId> items;
    for (size_t i=0;i<count;++i)
        if (ids[i] && ids[i]!=target && std::none_of(items.begin(),items.end(),[&](auto id){return id==ids[i];}) &&
            std::any_of(contents->begin(),contents->end(),[&](const auto& item){return item.id==ids[i] && !isFluid(item.type);}))
            items.push_back(ids[i]);
    if (items.empty()) return;
    if (group || (source && target)) {
        if (cb.containerTransfer) cb.containerTransfer(source,target,items);
    } else if (cb.containerCommand) cb.containerCommand(source?2:1,source?source:target,items.front());
}
bool beginInventoryTarget(bool wholeWindow) {
    if (!wholeWindow) return ImGui::BeginDragDropTarget();
    // This fallback covers padding, headers, column gaps and unused space.
    // ImGui gives the smaller row/body targets precedence when they overlap.
    auto* window=ImGui::GetCurrentWindow();
    const auto rect=window->Rect();
    ImGui::PushClipRect(rect.Min,rect.Max,false);
    const bool accepted=ImGui::BeginDragDropTargetCustom(rect,window->GetID("##inventory-window-drop"));
    ImGui::PopClipRect();
    return accepted;
}
void containerTarget(EntityId target,const Hud& hud,const HudCallbacks& cb,bool wholeWindow=false) {
    if (beginInventoryTarget(wholeWindow)) {
        if (target) {
            if (const auto* payload=ImGui::AcceptDragDropPayload("YONDER_INVENTORY_ITEM"))
                if (payload->DataSize==sizeof(ItemDrag)) {
                    const auto id=static_cast<const ItemDrag*>(payload->Data)->id;
                    transferItems(0,target,&id,1,false,hud,cb);
                }
            if (const auto* payload=ImGui::AcceptDragDropPayload("YONDER_INVENTORY_ITEMS"))
                if (payload->DataSize>0 && payload->DataSize%sizeof(EntityId)==0)
                    transferItems(0,target,static_cast<const EntityId*>(payload->Data),size_t(payload->DataSize)/sizeof(EntityId),true,hud,cb);
        }
        if (const auto* payload=ImGui::AcceptDragDropPayload("YONDER_CONTAINED_ITEM"))
            if (payload->DataSize==sizeof(ContainedDrag)) {
                const auto& drag=*static_cast<const ContainedDrag*>(payload->Data);
                transferItems(drag.container,target,&drag.id,1,false,hud,cb);
            }
        if (const auto* payload=ImGui::AcceptDragDropPayload("YONDER_CONTAINED_ITEMS"))
            if (payload->DataSize>=2*sizeof(EntityId) && payload->DataSize%sizeof(EntityId)==0) {
                const auto* ids=static_cast<const EntityId*>(payload->Data);
                transferItems(ids[0],target,ids+1,size_t(payload->DataSize)/sizeof(EntityId)-1,true,hud,cb);
            }
        ImGui::EndDragDropTarget();
    }
}
void selectInventoryItem(EntityId clicked,const std::vector<EntityId>& visible,
                         std::vector<EntityId>& selected,EntityId& anchor) {
    const auto found=std::find(selected.begin(),selected.end(),clicked);
    const auto first=std::find(visible.begin(),visible.end(),anchor);
    const auto last=std::find(visible.begin(),visible.end(),clicked);
    if (ImGui::GetIO().KeyShift && first!=visible.end() && last!=visible.end()) {
        if (!ImGui::GetIO().KeyCtrl && !ImGui::GetIO().KeySuper) selected.clear();
        for (auto it=std::min(first,last);it<=std::max(first,last);++it)
            if (std::find(selected.begin(),selected.end(),*it)==selected.end()) selected.push_back(*it);
    } else if (ImGui::GetIO().KeyCtrl || ImGui::GetIO().KeySuper) {
        if (found==selected.end()) selected.push_back(clicked); else selected.erase(found);
        anchor=clicked;
    } else {
        // A selected row preserves its group when beginning a drag.
        if (found==selected.end()) selected={clicked};
        anchor=clicked;
    }
}
void pruneSelection(const std::vector<EntityId>& visible,std::vector<EntityId>& selected,EntityId& anchor) {
    const auto present=[&](EntityId id){return std::find(visible.begin(),visible.end(),id)!=visible.end();};
    selected.erase(std::remove_if(selected.begin(),selected.end(),[&](auto id){return !present(id);}),selected.end());
    if (!present(anchor)) anchor=0;
}
void selectAll(const std::vector<EntityId>& visible,std::vector<EntityId>& selected,EntityId& anchor) {
    if (ImGui::IsWindowFocused() && !ImGui::GetIO().WantTextInput &&
        (ImGui::GetIO().KeyCtrl || ImGui::GetIO().KeySuper) && ImGui::IsKeyPressed(ImGuiKey_A,false)) {
        selected=visible;
        anchor=visible.empty()?0:visible.front();
    }
}
struct FluidDrag { EntityId source; ItemType fluid; };
void fluidSource(EntityId source, ItemType fluid) {
    if(ImGui::BeginDragDropSource(ImGuiDragDropFlags_SourceAllowNullID)) {
        const FluidDrag drag{source,fluid};ImGui::SetDragDropPayload("YONDER_FLUID",&drag,sizeof(drag));
        ImGui::Text("%s: drop into a fluid container",itemName(fluid));ImGui::EndDragDropSource();
    }
}
void fluidTarget(EntityId target,const HudCallbacks& cb,bool wholeWindow=false) {
    if(beginInventoryTarget(wholeWindow)) {
        if(const auto* p=ImGui::AcceptDragDropPayload("YONDER_FLUID"))
            if(p->DataSize==sizeof(FluidDrag) && cb.pourFluid) {
                const auto& drag=*static_cast<const FluidDrag*>(p->Data);
                if(drag.source!=target) cb.pourFluid(drag.source,target,drag.fluid);
            }
        ImGui::EndDragDropTarget();
    }
}

bool beginItemTable(const char* id,bool resetSort=false) {
    const auto flags=ImGuiTableFlags_Sortable | ImGuiTableFlags_SortTristate |
        ImGuiTableFlags_RowBg | ImGuiTableFlags_BordersInnerV | ImGuiTableFlags_SizingStretchProp |
        ImGuiTableFlags_NoPadOuterX;
    if (!ImGui::BeginTable(id,4,flags)) return false;
    ImGui::TableSetupColumn("Name",ImGuiTableColumnFlags_WidthStretch,1.f,0);
    const float scale=ImGui::GetFontSize()/13.f;
    ImGui::TableSetupColumn("Weight",ImGuiTableColumnFlags_WidthFixed,66.f*scale,1);
    ImGui::TableSetupColumn("Ql",ImGuiTableColumnFlags_WidthFixed,44.f*scale,2);
    ImGui::TableSetupColumn("Dmg",ImGuiTableColumnFlags_WidthFixed,44.f*scale,3);
    if (resetSort) ImGui::TableSetColumnSortDirection(0,ImGuiSortDirection_None,false);
    ImGui::TableHeadersRow();
    return true;
}

void sortItemRows(std::vector<size_t>& rows,const std::vector<InvItem>& items) {
    const auto* specs=ImGui::TableGetSortSpecs();
    if (!specs || !specs->SpecsCount) return;
    const auto& sort=specs->Specs[0];
    std::stable_sort(rows.begin(),rows.end(),[&](size_t ai,size_t bi) {
        const auto& a=items[ai]; const auto& b=items[bi];
        int order=0;
        if (sort.ColumnUserID==1) order=a.weight<b.weight ? -1 : a.weight>b.weight ? 1 : 0;
        else if (sort.ColumnUserID==2) order=a.quality<b.quality ? -1 : a.quality>b.quality ? 1 : 0;
        else if (sort.ColumnUserID==3) order=a.damage<b.damage ? -1 : a.damage>b.damage ? 1 : 0;
        else order=itemDisplayName(a).compare(itemDisplayName(b));
        if (!order) return a.id<b.id;
        return sort.SortDirection==ImGuiSortDirection_Descending ? order>0 : order<0;
    });
}

void itemDetailsTooltip(const InvItem& item) {
    if (!ImGui::IsItemHovered() || ImGui::GetDragDropPayload()) return;
    ImGui::BeginTooltip();
    ImGui::TextUnformatted(itemDisplayName(item).c_str());
    ImGui::Text("Quality %.1f | Damage %u%%",item.quality,unsigned(item.damage));
    if (isFluid(item.type)) {
        const double ul=item.fluidMicrolitres ? item.fluidMicrolitres : item.weight*1000000.0;
        if (ul>=100000) ImGui::Text("%.2f L",ul/1000000.0);
        else ImGui::Text("%.3f mL",ul/1000.0);
    }
    const char* gems[]={"","diamond","ruby","sapphire","emerald","amethyst","topaz"};
    for (const auto& gem:item.gems)
        if (gem.species>0 && gem.species<7) ImGui::Text("%s %.3f ct",gems[gem.species],gem.microkilograms/200.0);
    ImGui::EndTooltip();
}

void itemTableValues(const InvItem& item) {
    ImGui::TableSetColumnIndex(1);
    ImGui::Text(item.weight<.1f ? "%.3f kg" : "%.2f kg",item.weight);
    ImGui::TableSetColumnIndex(2);
    ImGui::Text("%.1f",item.quality);
    ImGui::TableSetColumnIndex(3);
    ImGui::Text("%u%%",unsigned(item.damage));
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
        if(i>=371 && i<391)sprite="icon_worn_"+std::to_string(242+i-371)+".png";
        else if(i>=402 && i<kItemTypeCount) {
            sprite=std::string("icon_")+itemName(ItemType(i))+".png";
            std::replace(sprite.begin(),sprite.end(),' ','_');
        }
        else if(i>=242 && i<292)sprite="icon_worn_"+std::to_string(i)+".png";
        for(const auto& model:kImportedModels)if(model.type==i){sprite=std::string("icon_")+model.key+".png";break;}
        if(i==540)sprite="icon_storage_crate.png"; // Shared unfinished-craft icon.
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
    if(writingType==370) {
        ImGui::InvisibleButton("compass-icon",ImVec2(size,size));
        const auto o=ImGui::GetItemRectMin();auto* d=ImGui::GetWindowDrawList();
        auto p=[&](float x,float y){return ImVec2(o.x+x*size,o.y+y*size);};
        d->AddCircleFilled(p(.5f,.5f),size*.44f,IM_COL32(171,137,65,255),24);
        d->AddCircleFilled(p(.5f,.5f),size*.35f,IM_COL32(234,222,187,255),24);
        d->AddTriangleFilled(p(.5f,.19f),p(.40f,.5f),p(.60f,.5f),IM_COL32(173,42,32,255));
        d->AddTriangleFilled(p(.5f,.81f),p(.40f,.5f),p(.60f,.5f),IM_COL32(47,55,65,255));
        d->AddCircleFilled(p(.5f,.5f),size*.045f,IM_COL32(171,137,65,255));
        return true;
    }
    if(writingType==338) {
        ImGui::InvisibleButton("banner-icon",ImVec2(size,size));
        const auto o=ImGui::GetItemRectMin();auto* d=ImGui::GetWindowDrawList();
        auto p=[&](float x,float y){return ImVec2(o.x+x*size,o.y+y*size);};
        const auto gold=IM_COL32(218,172,76,255);
        d->AddRectFilled(p(.20f,.14f),p(.80f,.91f),IM_COL32(140,28,37,255));
        d->AddRect(p(.23f,.18f),p(.77f,.88f),gold);
        d->AddLine(p(.13f,.12f),p(.87f,.12f),IM_COL32(135,91,53,255),std::max(2.f,size*.05f));
        d->AddQuadFilled(p(.5f,.34f),p(.64f,.50f),p(.5f,.66f),p(.36f,.50f),gold);
        return true;
    }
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
    // Reconcile even while the inventory window is closed. Server snapshots
    // may change their list order; only new identities are appended to ours.
    const auto previousOrder=inventoryOrder_;
    inventoryOrder_.erase(std::remove_if(inventoryOrder_.begin(),inventoryOrder_.end(),[&](EntityId id) {
        return !inventory || std::none_of(inventory->begin(),inventory->end(),[&](const auto& item){return item.id==id;});
    }),inventoryOrder_.end());
    if (inventory) for (const auto& item:*inventory)
        if (std::find(inventoryOrder_.begin(),inventoryOrder_.end(),item.id)==inventoryOrder_.end())
            inventoryOrder_.push_back(item.id);
    if (previousOrder!=inventoryOrder_) inventorySortReset_=true;
    if (!deathVisible && ImGui::IsPopupOpen("You died") && ImGui::BeginPopupModal("You died")) {
        ImGui::CloseCurrentPopup();
        ImGui::EndPopup();
    }
    drawBar(cb);
    if (loginVisible) {
        identityVisible=false;
        drawLogin(cb);
        drawFps();
        return;
    }
    if (loading) return;
    if (deathVisible) {
        identityVisible=false;
        drawDeath(cb);
        return;
    }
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
                        itemDisplayName(item).c_str(),item.quality,100u-std::min(100u,unsigned(item.damage)));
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
    if(identityVisible) drawIdentityEditor(cb);
    if(documentDropMode>=0) drawDocumentDrop(cb);
    drawHover();
    drawFps();
    if (ImGui::IsMouseClicked(ImGuiMouseButton_Left) && hoverTarget.kind != 6 &&
        !ImGui::IsWindowHovered(ImGuiHoveredFlags_AnyWindow) &&
        !ImGui::IsAnyItemHovered() && !ImGui::IsAnyItemActive() && !ImGui::GetDragDropPayload())
        clearInventorySelection();
}

void Hud::drawDeath(const HudCallbacks& cb) {
    constexpr const char* title = "You died";
    if (!ImGui::IsPopupOpen(title)) ImGui::OpenPopup(title);
    const ImVec2 ds = ImGui::GetIO().DisplaySize;
    ImGui::SetNextWindowPos(ImVec2(ds.x * 0.5f, ds.y * 0.5f), ImGuiCond_Always, ImVec2(0.5f, 0.5f));
    ImGui::SetNextWindowSize(ImVec2(std::min(scaled(420.f),std::max(1.f,ds.x-scaled(24.f))), 0.f), ImGuiCond_Always);
    if (ImGui::BeginPopupModal(title, nullptr,
            ImGuiWindowFlags_AlwaysAutoResize | ImGuiWindowFlags_NoMove | ImGuiWindowFlags_NoSavedSettings)) {
        if (!death.cause.empty()) ImGui::TextWrapped("%s", death.cause.c_str());
        if (!death.survivalTip.empty()) {
            ImGui::Spacing();
            ImGui::TextWrapped("%s", death.survivalTip.c_str());
        }
        ImGui::Spacing();
        if (death.protectionSeconds) {
            const uint32_t minutes = death.protectionSeconds / 60 + (death.protectionSeconds % 60 != 0);
            ImGui::TextWrapped("New-player protection: %uh %um of playtime remaining.", minutes / 60, minutes % 60);
            ImGui::TextWrapped("Your belongings stay on your corpse. Respawn at your body, then right-click the corpse and open it to collect your things.");
            ImGui::Spacing();
            ImGui::TextWrapped("After your first 24 hours of playtime, death leaves your belongings on a corpse and you return to spawn.");
        } else {
            ImGui::TextWrapped("Your belongings remain on your corpse. Return to spawn to continue.");
        }
        if (respawnPending) {
            ImGui::Spacing();
            ImGui::TextWrapped("%s", respawnAtBody ? "Respawning at your body..." : "Returning to spawn...");
        }
        ImGui::Spacing();
        ImGui::BeginDisabled(respawnPending);
        if (death.protectionSeconds) {
            ImGui::BeginDisabled(!death.canReviveAtBody);
            if (ImGui::Button("Respawn at body", ImVec2(-1.f, 0.f)) && cb.respawn) cb.respawn(true);
            ImGui::EndDisabled();
            if (!death.canReviveAtBody && !death.unavailableReason.empty())
                ImGui::TextWrapped("%s", death.unavailableReason.c_str());
        }
        if (ImGui::Button("Return to spawn", ImVec2(-1.f, 0.f)) && cb.respawn) cb.respawn(false);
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

void Hud::drawBar(const HudCallbacks& cb) {
    if (ImGui::BeginMainMenuBar()) {
        if (!loginVisible && !deathVisible && !loading) {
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
        }
        if (ImGui::BeginMenu("Sound")) {
            bool changed = ImGui::Checkbox("Mute", &audioSettings.muted);
            const auto volume = [&](const char* label, float& value) {
                float percent = value * 100.f;
                ImGui::SetNextItemWidth(scaled(160.f));
                if (!ImGui::SliderFloat(label, &percent, 0.f, 100.f, "%.0f%%", ImGuiSliderFlags_AlwaysClamp)) return false;
                value = percent / 100.f;
                return true;
            };
            changed |= volume("Master", audioSettings.master);
            changed |= volume("Ambience", audioSettings.ambience);
            changed |= volume("Effects", audioSettings.effects);
            changed |= ImGui::Checkbox("Mute in background", &audioSettings.muteUnfocused);
            if (changed && cb.audioChanged) cb.audioChanged(audioSettings);
            ImGui::EndMenu();
        }
        if (ImGui::BeginMenu("Graphics")) {
            if (ImGui::IsWindowAppearing())
                renderScalePercent_ = graphicsSettings.renderScale * 100.f;
            ImGui::BeginDisabled(!fsr2Supported);
            ImGui::SetNextItemWidth(scaled(160.f));
            ImGui::SliderFloat("Render scale", &renderScalePercent_, 50.f, 100.f, "%.0f%%",
                               ImGuiSliderFlags_AlwaysClamp);
            // Reallocate scene targets only after the drag or keyboard edit finishes.
            bool changed = ImGui::IsItemDeactivatedAfterEdit();
            if (ImGui::IsItemHovered())
                ImGui::SetTooltip("Lower scales use FSR 2. Release to apply.");
            if (ImGui::Button("Native (100%)")) {
                renderScalePercent_ = 100.f;
                changed = true;
            }
            ImGui::EndDisabled();
            if (changed) {
                graphicsSettings.renderScale = clampRenderScale(renderScalePercent_ / 100.f);
                if (cb.graphicsChanged) cb.graphicsChanged(graphicsSettings);
            }
            if (!fsr2Supported)
                ImGui::TextDisabled("FSR 2 unavailable on this device.");
            else
                ImGui::TextDisabled("%s", graphicsSettings.renderScale < 1.f ? "FSR 2 enabled" : "Native rendering");
            ImGui::TextDisabled("UI stays at full resolution.");
            ImGui::EndMenu();
        }
        const float quitWidth = ImGui::CalcTextSize("Quit").x + 2.f * ImGui::GetStyle().FramePadding.x;
        ImGui::SetCursorPosX(std::max(ImGui::GetCursorPosX(), ImGui::GetWindowWidth() - quitWidth - ImGui::GetStyle().WindowPadding.x));
        if (ImGui::Button("Quit")) quitConfirmationOpen = true;
        ImGui::EndMainMenuBar();
    }
    if (quitConfirmationOpen && !ImGui::IsPopupOpen("Quit Yonder?")) ImGui::OpenPopup("Quit Yonder?");
    ImGui::SetNextWindowPos(ImGui::GetMainViewport()->GetCenter(),ImGuiCond_Appearing,ImVec2(.5f,.5f));
    if (ImGui::BeginPopupModal("Quit Yonder?", &quitConfirmationOpen, ImGuiWindowFlags_AlwaysAutoResize)) {
        ImGui::TextUnformatted("Leave Yonder and close the game?");
        if (ImGui::Button("Keep playing") || ImGui::IsKeyPressed(ImGuiKey_Escape)) {
            quitConfirmationOpen = false;
            ImGui::CloseCurrentPopup();
        }
        ImGui::SameLine();
        if (ImGui::Button("Quit game")) {
            quitConfirmationOpen = false;
            ImGui::CloseCurrentPopup();
            if (cb.quit) cb.quit();
        }
        ImGui::EndPopup();
    }
}

void Hud::drawVitals() {
    const float w = scaled(kVitalsW);
    const ImVec2 pos(scaled(kPad), menuBarBottom());
    setDefaultPosSize(pos, ImVec2(w, 0.f));
    ImGui::SetNextWindowSizeConstraints(ImVec2(w, 0.f), ImVec2(w * 1.6f, 10000.f));
    ImGui::Begin("Vitals", nullptr, ImGuiWindowFlags_AlwaysAutoResize);
    keepWindowOnScreen(pos);
    const float hurt = visDamage / std::max(1.f, condition.maxHealth);
    const float thermal = visTemperature<35 ? (35-visTemperature)/35 : visTemperature>65 ? (visTemperature-65)/35 : 0;
    const char* health = hurt>=.75f ? "Critical" : hurt>=.4f ? "Badly hurt" : hurt>0 ? "Wounded" : condition.maxHealth<95 ? "Weakened" : "Healthy";
    const char* energy = locomotionMode==1 ? "Climbing" : locomotionMode==2 ? "Falling" : diveDepth>.05f ? (visStamina<25 ? "Surface soon" : "Diving") : swimming ? "Swimming" : visStamina<25 ? "Exhausted" : visStamina<65 ? "Tiring" : "Rested";
    const struct { const char* label; float concern; } states[] = {
        {health, std::max(hurt,1-condition.maxHealth/100)}, {energy,1-visStamina/100},
        {visHunger>=75 ? "Starving" : visHunger>=35 ? "Hungry" : "Sated",visHunger/100},
        {visThirst>=75 ? "Parched" : visThirst>=35 ? "Thirsty" : "Hydrated",visThirst/100},
        {visMalnutrition>=60 ? "Malnourished" : visMalnutrition>=25 ? "Poor diet" : "Nourished",visMalnutrition/100},
        {visTemperature<15 ? "Freezing" : visTemperature<35 ? "Cold" : visTemperature>85 ? "Overheating" : visTemperature>65 ? "Hot" : "Comfortable",thermal}
    };
    if (ImGui::BeginTable("condition",2,ImGuiTableFlags_SizingStretchSame)) {
        for (int i=0;i<6;++i) {
            ImGui::TableNextColumn();
            const auto& state=states[i];
            const ImVec4 color=state.concern>=.65f ? ImVec4(1,.44f,.35f,1) : state.concern>=.25f ? ImVec4(1,.78f,.4f,1) : ImVec4(.72f,.88f,.64f,1);
            ImGui::TextColored(color,"%s",state.label);
            if (ImGui::IsItemHovered()) {
                ImGui::BeginTooltip();
                switch(i) {
                case 0:
                    ImGui::Text("Health: %.0f / %.0f",std::max(0.f,condition.maxHealth-visDamage),condition.maxHealth);
                    ImGui::Text("Wound damage: %.0f",visDamage);
                    ImGui::TextUnformatted("Extreme heat or cold reduces health capacity.\nInspect wounds under body in your inventory."); break;
                case 1:
                    ImGui::Text("Stamina: %.0f / 100",visStamina);
                    ImGui::Text("Speed: %.2f m/s",currentSpeedKms*1000);
                    ImGui::TextUnformatted("Rest to recover stamina. Food, water and warmth help.");
                    if(swimming) {
                        ImGui::Text("Swimming efficiency: %.1fx",swimmingEfficiency(skills.swimming));
                        ImGui::TextUnformatted("Swim toward where you look. Space: rise. Ctrl: descend.\nRest at the surface. Stamina is your breath underwater.");
                    } break;
                case 2: ImGui::Text("Hunger: %.0f / 100",visHunger); ImGui::TextUnformatted("Eat to satisfy your hunger."); break;
                case 3: ImGui::Text("Thirst: %.0f / 100",visThirst); ImGui::TextUnformatted("Drink water to quench your thirst."); break;
                case 4: ImGui::Text("Malnutrition: %.0f / 100",visMalnutrition); ImGui::TextUnformatted("Nourishing food helps you recover."); break;
                case 5:
                    ImGui::Text("Body temperature: %.0f / 100",visTemperature);
                    ImGui::TextUnformatted("Comfortable range: 35-65.\nWet clothing loses insulation. Shelter and nearby fires help in the cold.\nInsulating clothing also traps heat in hot weather."); break;
                }
                ImGui::EndTooltip();
            }
        }
        ImGui::EndTable();
    }
    if(swimming) {
        if(diveDepth>.05f) ImGui::Text("Depth %.1f m",diveDepth);
        ImGui::ProgressBar(std::clamp(visStamina/100.f,0.f,1.f),ImVec2(-1,scaled(5)),"");
        if(diveDepth>.05f && visStamina<25) ImGui::TextColored(ImVec4(1,.55f,.3f,1),"Low stamina - swim up");
    }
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
        {"Repair", skills.repair},
        {"Rope making", skills.ropeMaking},
        {"Swimming", skills.swimming},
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

std::vector<EntityId> Hud::inventoryContextItems(EntityId clicked) const {
    if (std::find(selectedItems_.begin(), selectedItems_.end(), clicked) == selectedItems_.end())
        return {clicked};
    std::vector<EntityId> result;
    for (auto id : selectedItems_)
        if (inventory && std::any_of(inventory->begin(), inventory->end(), [id](const auto& item) { return item.id == id; }) &&
            id != combat.mainHand && id != combat.offHand &&
            std::none_of(equipment.worn.begin(), equipment.worn.end(), [id](const auto& item) { return item.id == id; }))
            result.push_back(id);
    return result;
}

std::vector<EntityId> Hud::containerContextItems(EntityId clicked) const {
    const auto selected=containerSelection();
    return std::find(selected.begin(),selected.end(),clicked)==selected.end() ? std::vector<EntityId>{clicked} : selected;
}

std::vector<EntityId> Hud::containerSelection() const {
    std::vector<EntityId> result;
    if (containerOpen && selectionContainer_==containerId && containerItems)
        for (auto id : selectedContainerItems_)
            if (std::any_of(containerItems->begin(),containerItems->end(),[&](const auto& item){return item.id==id && !isFluid(item.type);}))
                result.push_back(id);
    return result;
}

void Hud::clearInventorySelection() {
    selectedItems_.clear();
    selectionAnchor_ = 0;
    selectedContainerItems_.clear();
    containerSelectionAnchor_ = 0;
    selectionSource_ = 0;
    highlighted = 255;
}

void Hud::drawInventory(const HudCallbacks& cb) {
    const ImVec2 ds = ImGui::GetIO().DisplaySize;
    const float w = scaled(kInvW);
    const float h = scaled(kInvH);
    const ImVec2 pos(std::max(scaled(kPad), ds.x - w - scaled(kPad)), menuBarBottom());
    const ImVec2 size(w, h);
    setDefaultPosSize(pos, size);
    ImGui::PushStyleVar(ImGuiStyleVar_WindowPadding,ImVec2(scaled(3.f),scaled(2.f)));
    const bool visible=ImGui::Begin("Inventory", &invVisible);
    ImGui::PopStyleVar();
    if (!visible) {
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
    // Selection follows stable IDs; Shift ranges follow the visible bag order.
    const size_t carriedCount = inventory ? inventory->size() : 0;
    float kg = 0.f;
    std::vector<size_t> bagItems;
    for (size_t i = 0; i < carriedCount; ++i) {
        const auto& item = (*inventory)[i];
        if (item.id == combat.mainHand || item.id == combat.offHand || std::any_of(equipment.worn.begin(),equipment.worn.end(),[&](const auto& w){return w.id==item.id;})) continue;
        bagItems.push_back(i);
        kg += item.weight;
    }
    std::sort(bagItems.begin(),bagItems.end(),[&](size_t a,size_t b) {
        return std::find(inventoryOrder_.begin(),inventoryOrder_.end(),(*inventory)[a].id)<
               std::find(inventoryOrder_.begin(),inventoryOrder_.end(),(*inventory)[b].id);
    });
    std::vector<EntityId> bagIds;
    for (auto i : bagItems) bagIds.push_back((*inventory)[i].id);
    pruneSelection(bagIds,selectedItems_,selectionAnchor_);
    const auto isSelected = [&](EntityId id) { return std::find(selectedItems_.begin(),selectedItems_.end(),id)!=selectedItems_.end(); };
    const auto selectItem = [&](const InvItem& item,size_t index,uint8_t sourceCommand) {
        highlighted = uint8_t(index);
        selectionSource_=0;
        if (sourceCommand) { selectedItems_.clear(); selectionAnchor_=0; return; }
        selectInventoryItem(item.id,bagIds,selectedItems_,selectionAnchor_);
    };
    auto draggedItem = [&]() -> const ItemDrag* {
        const auto* payload = ImGui::GetDragDropPayload();
        return payload && payload->IsDataType(payloadType) && payload->DataSize == sizeof(ItemDrag)
            ? static_cast<const ItemDrag*>(payload->Data) : nullptr;
    };
    auto dragSource = [&](const InvItem& item, uint8_t sourceCommand) {
        if(isFluid(item.type)) {fluidSource(item.id,item.type);return;}
        if (ImGui::BeginDragDropSource(ImGuiDragDropFlags_SourceAllowNullID)) {
            const auto* payload=ImGui::GetDragDropPayload();
            const bool multiple = payload && payload->DataSize>0 ? payload->IsDataType("YONDER_INVENTORY_ITEMS") : !sourceCommand && isSelected(item.id) && selectedItems_.size()>1;
            if (multiple) {
                ImGui::SetDragDropPayload("YONDER_INVENTORY_ITEMS",selectedItems_.data(),selectedItems_.size()*sizeof(EntityId),ImGuiCond_Once);
                payload=ImGui::GetDragDropPayload();
                ImGui::Text("%zu selected items",size_t(payload->DataSize)/sizeof(EntityId));
                ImGui::TextDisabled("Drag between rows to reorder, or onto a container to store");
            } else {
                const ItemDrag drag{item.id, sourceCommand};
                ImGui::SetDragDropPayload(payloadType, &drag, sizeof(drag),ImGuiCond_Once);
                ImGui::TextUnformatted(itemDisplayName(item).c_str());
                ImGui::TextDisabled("Drag between rows to reorder, onto a container to store, or onto the body to equip");
            }
            ImGui::EndDragDropSource();
        }
    };
    auto bagTarget = [&](bool wholeWindow=false) {
        const auto* payload=ImGui::GetDragDropPayload();
        if (payload && (payload->IsDataType("YONDER_CONTAINED_ITEM") || payload->IsDataType("YONDER_CONTAINED_ITEMS"))) {
            containerTarget(0,*this,cb,wholeWindow);
            return;
        }
        const auto* drag = draggedItem();
        if (!drag || !drag->sourceCommand || !findItem(drag->id)) return;
        const EntityId held = drag->sourceCommand == 7 ? combat.mainHand : drag->sourceCommand == 8 ? combat.offHand : drag->sourceCommand>=9 && drag->sourceCommand<=18 ? equipment.worn[drag->sourceCommand-9].id : 0;
        if (held == drag->id && beginInventoryTarget(wholeWindow)) {
            if (ImGui::AcceptDragDropPayload(payloadType) && cb.combatCommand)
                cb.combatCommand(drag->sourceCommand, 0);
            ImGui::EndDragDropTarget();
        }
    };
    auto reorderTarget = [&](EntityId target,bool container=false) {
        const auto* payload=ImGui::GetDragDropPayload();
        if (!payload) return;
        std::vector<EntityId> dragged;
        if (payload->IsDataType(payloadType) && payload->DataSize==sizeof(ItemDrag)) {
            const auto& drag=*static_cast<const ItemDrag*>(payload->Data);
            if (!drag.sourceCommand) dragged.push_back(drag.id);
        } else if (payload->IsDataType("YONDER_INVENTORY_ITEMS") && payload->DataSize>0 && payload->DataSize%sizeof(EntityId)==0) {
            const auto* ids=static_cast<const EntityId*>(payload->Data);
            dragged.assign(ids,ids+payload->DataSize/sizeof(EntityId));
        }
        // Preserve visible order for a group, and discard removed/equipped IDs.
        std::vector<EntityId> moving;
        for (auto id:bagIds)
            if (std::find(dragged.begin(),dragged.end(),id)!=dragged.end()) moving.push_back(id);
        if (moving.empty() || std::find(moving.begin(),moving.end(),target)!=moving.end()) return;
        ImRect rect(ImGui::GetItemRectMin(),ImGui::GetItemRectMax());
        const bool after=target && ImGui::GetIO().MousePos.y>rect.GetCenter().y;
        const float lineY=after ? rect.Max.y : rect.Min.y;
        // The middle of a container row keeps its existing Store action.
        if (container) {
            if (after) rect.Min.y=rect.Max.y-scaled(4.f);
            else rect.Max.y=rect.Min.y+scaled(4.f);
        }
        // Selectable spans every column; custom targets must use the window's
        // clip rect too, so Weight/QL/Dmg cells accept the same row gesture.
        const auto clip=ImGui::GetCurrentWindow()->InnerClipRect;
        ImGui::PushClipRect(clip.Min,clip.Max,false);
        if (!ImGui::BeginDragDropTargetCustom(rect,ImGui::GetID("##reorder"))) {
            ImGui::PopClipRect();
            return;
        }
        const auto* accepted=ImGui::AcceptDragDropPayload(payload->DataType,
            ImGuiDragDropFlags_AcceptBeforeDelivery | ImGuiDragDropFlags_AcceptNoDrawDefaultRect);
        if (accepted && accepted->IsPreview())
            ImGui::GetWindowDrawList()->AddLine(ImVec2(rect.Min.x,lineY),ImVec2(rect.Max.x,lineY),ImGui::GetColorU32(ImGuiCol_DragDropTarget),scaled(2.f));
        if (accepted && accepted->IsDelivery()) {
            auto order=inventoryOrder_;
            order.erase(std::remove_if(order.begin(),order.end(),[&](EntityId id) {
                return std::find(moving.begin(),moving.end(),id)!=moving.end();
            }),order.end());
            auto at=std::find(order.begin(),order.end(),target);
            if (after && at!=order.end()) ++at;
            order.insert(at,moving.begin(),moving.end());
            inventoryOrder_=std::move(order);
            inventorySortReset_=true;
        }
        ImGui::EndDragDropTarget();
        ImGui::PopClipRect();
    };
    // The server's carried-item list includes body contents. Keep its original
    // indexes for activation/context actions, but display each item only once.
    if (highlighted >= carriedCount) highlighted = 255;
    if (inlineContainerId && !findItem(inlineContainerId)) {
        inlineContainerId = 0;
        inlineContainerExpanded = false;
        containerOpen = false;
    }
    auto drawItem = [&](size_t index, uint8_t sourceCommand,bool tableRow=false) {
        const auto& item = (*inventory)[index];
        if (tableRow) {
            ImGui::TableNextRow();
            ImGui::TableSetColumnIndex(0);
            ImGui::Indent(ImGui::GetStyle().IndentSpacing);
        }
        ImGui::PushID(std::to_string(item.id).c_str());
        if (isInventoryContainer(item.type)) {
            const bool expanded = inlineContainerId == item.id && inlineContainerExpanded;
            // Use the tree gutter for disclosure, keeping every item icon in
            // the same column whether or not its contents can be expanded.
            const ImVec2 rowStart=ImGui::GetCursorScreenPos();
            ImGui::SetCursorScreenPos(ImVec2(rowStart.x-ImGui::GetStyle().IndentSpacing,rowStart.y));
            const float gutter=ImGui::GetStyle().IndentSpacing;
            const bool toggle=ImGui::InvisibleButton("##contents",ImVec2(gutter,ImGui::GetTextLineHeight()));
            const ImVec2 center(rowStart.x-gutter*.5f,rowStart.y+ImGui::GetTextLineHeight()*.5f);
            const float r=scaled(4.f);
            auto* draw=ImGui::GetWindowDrawList();
            if (ImGui::IsItemHovered()) draw->AddRectFilled(ImGui::GetItemRectMin(),ImGui::GetItemRectMax(),ImGui::GetColorU32(ImGuiCol_HeaderHovered),scaled(2.f));
            if (expanded) draw->AddTriangleFilled(ImVec2(center.x-r,center.y-r*.5f),ImVec2(center.x+r,center.y-r*.5f),ImVec2(center.x,center.y+r),ImGui::GetColorU32(ImGuiCol_Text));
            else draw->AddTriangleFilled(ImVec2(center.x-r*.5f,center.y-r),ImVec2(center.x-r*.5f,center.y+r),ImVec2(center.x+r,center.y),ImGui::GetColorU32(ImGuiCol_Text));
            if (toggle) {
                inlineContainerId = item.id;
                inlineContainerExpanded = !expanded;
                if (!expanded && cb.openInvContainer) cb.openInvContainer(item.id);
                if (expanded) containerOpen = false;
            }
            if (ImGui::IsItemHovered()) ImGui::SetTooltip(expanded ? "Hide contents" : "Show contents");
            ImGui::SameLine(0,0);
            ImGui::SetCursorScreenPos(rowStart);
        }
        const float icon = scaled(18.f);
        if (drawItemIcon(item.type, icon)) {
            if (ImGui::IsItemHovered()) hoverTarget = {6, 0, 0, 0, item.id};
            if (ImGui::IsItemClicked(ImGuiMouseButton_Left)) selectItem(item,index,sourceCommand);
            dragSource(item, sourceCommand);
            if(isInventoryContainer(item.type)) containerTarget(item.id,*this,cb);
            if(isFluidContainer(item.type)) fluidTarget(item.id,cb);
            if (!sourceCommand) reorderTarget(item.id,isInventoryContainer(item.type));
            ImGui::SameLine();
        }
        // Keep a hot item's marker inside the name column, even for long names.
        if (tableRow && item.temperature>20.f) {
            ImGui::Dummy(ImVec2(0,0));
            drawItemHeat(item,scaled(12.f));
            ImGui::SameLine();
        }
        const bool active = selected == uint8_t(index);
        std::ostringstream row;
        row << itemDisplayName(item);
        if (!tableRow) row << "  QL " << std::fixed << std::setprecision(1) << item.quality
            << "  dmg " << int(item.damage)
            << "  " << std::setprecision(item.weight < 0.1f ? 3 : 2) << item.weight << "kg";
        if (!tableRow && !item.gems.empty()) {const char* names[]={"","diamond","ruby","sapphire","emerald","amethyst","topaz"};
            for(const auto& g:item.gems)row<<"  "<<names[g.species]<<" "<<std::setprecision(3)<<g.microkilograms/200.0<<"ct";}
        if (active) row << "  active";
        row << "###item";
        if (active) ImGui::PushStyleColor(ImGuiCol_Text, ImVec4(0.72f, 1.f, 0.58f, 1.f));
        const float rowWidth = !tableRow && item.temperature > 20.f ? ImGui::CalcTextSize(row.str().c_str(),nullptr,true).x : 0.f;
        ImGui::Selectable(row.str().c_str(), sourceCommand ? highlighted == uint8_t(index) : isSelected(item.id),
            ImGuiSelectableFlags_AllowDoubleClick | (tableRow ? ImGuiSelectableFlags_SpanAllColumns : 0),ImVec2(rowWidth,0));
        if (ImGui::IsItemHovered()) hoverTarget = {6, 0, 0, 0, item.id};
        if (active) ImGui::PopStyleColor();
        if (tableRow) itemDetailsTooltip(item);
        if (ImGui::IsItemClicked(ImGuiMouseButton_Left)) {
            selectItem(item,index,sourceCommand);
            if (!ImGui::GetIO().KeyShift && !ImGui::GetIO().KeyCtrl && !ImGui::GetIO().KeySuper && ImGui::IsMouseDoubleClicked(ImGuiMouseButton_Left) && cb.selectSlot)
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
        if (!sourceCommand && !isInventoryContainer(item.type)) bagTarget();
        dragSource(item, sourceCommand);
        if(isInventoryContainer(item.type)) containerTarget(item.id,*this,cb);
        if(isFluidContainer(item.type)) fluidTarget(item.id,cb);
        if (!sourceCommand) reorderTarget(item.id,isInventoryContainer(item.type));
        if (!tableRow) drawItemHeat(item,scaled(12.f));
        if (tableRow) {
            ImGui::Unindent(ImGui::GetStyle().IndentSpacing);
            itemTableValues(item);
        }
        if (inlineContainerId == item.id && inlineContainerExpanded) {
            if (tableRow) {
                if (containerOpen && containerId == item.id) drawContainerItems(cb,true);
                else {
                    ImGui::TableNextRow(); ImGui::TableSetColumnIndex(0);
                    ImGui::Indent(); ImGui::TextDisabled("Loading contents..."); ImGui::Unindent();
                }
            } else {
                ImGui::Indent();
                if (containerOpen && containerId == item.id) drawContainerItems(cb);
                else ImGui::TextDisabled("Loading contents...");
                ImGui::Unindent();
            }
        }
        ImGui::PopID();
    };
    if (!beginItemTable("inventory-items",inventorySortReset_)) {
        bagTarget(true);
        ImGui::End();
        return;
    }
    inventorySortReset_=false;
    ImGui::PushStyleVar(ImGuiStyleVar_IndentSpacing,ImGui::GetStyle().IndentSpacing*.5f);
    if (auto* specs=ImGui::TableGetSortSpecs(); specs && specs->SpecsDirty) {
        if (inventory && specs->SpecsCount) {
            sortItemRows(bagItems,*inventory);
            // Replace only bag positions, retaining the places of equipped items.
            size_t next=0;
            for (auto& id:inventoryOrder_)
                if (std::find(bagIds.begin(),bagIds.end(),id)!=bagIds.end()) id=(*inventory)[bagItems[next++]].id;
        }
        specs->SpecsDirty=false;
    }
    bagIds.clear();
    for (auto index:bagItems) bagIds.push_back((*inventory)[index].id);
    if (!inlineContainerId || !inlineContainerExpanded || !selectionSource_)
        selectAll(bagIds,selectedItems_,selectionAnchor_);
    ImGui::TableNextRow();
    ImGui::TableSetColumnIndex(0);
    float bodySum = 0.f;
    for (int i = 0; i < kBodyPartCount; ++i)
        bodySum += condition.damage[i];
    ImGui::PushStyleColor(ImGuiCol_Text, damageColor(bodySum));
    ImGui::SetNextItemOpen(false, ImGuiCond_Once);
    const bool bodyOpen = ImGui::TreeNodeEx("body-v2",ImGuiTreeNodeFlags_SpanAllColumns,"Body");
    ImGui::PopStyleColor();
    if (bodyOpen) {
        for (int i = 0; i < kBodyPartCount; ++i) {
            ImGui::TableNextRow();
            ImGui::TableSetColumnIndex(0);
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
            const auto flags = ImGuiTreeNodeFlags_SpanAllColumns | ImGuiTreeNodeFlags_NoTreePushOnOpen |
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
                if(worn) {
                    drawItem(size_t(worn-inventory->data()),uint8_t(9+i),true);
                    ImGui::TableNextRow(); ImGui::TableSetColumnIndex(0);
                    ImGui::TextDisabled("Protection %.0f%% | Condition %u%%",wearableProtection(*worn)*100,unsigned(100-worn->damage));
                }
                if (held) drawItem(size_t(held - inventory->data()), command,true);
                const auto& wounds = condition.wounds[i];
                for (size_t w = 0; w < wounds.size(); ++w) {
                    ImGui::TableNextRow(); ImGui::TableSetColumnIndex(0);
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

    ImGui::TableNextRow();
    ImGui::TableSetColumnIndex(0);
    const size_t n = bagItems.size();
    std::ostringstream title;
    title << "inventory";
    if (n > 0)
        title << "  (" << n << ")";
    if (selectedItems_.size()>1) title << "  |  " << selectedItems_.size() << " selected";
    ImGui::SetNextItemOpen(true, ImGuiCond_Once);
    const bool inventoryOpen = ImGui::TreeNodeEx("invroot",ImGuiTreeNodeFlags_SpanAllColumns,"%s",title.str().c_str());
    if (ImGui::IsItemHovered()) ImGui::SetTooltip("Shift-click selects a range. Ctrl/Cmd-click toggles an item. Ctrl/Cmd+A selects all.\nDrag between rows to reorder, or onto a container to store. Headers sort once; new items go last.");
    bagTarget();
    ImGui::TableSetColumnIndex(1);
    ImGui::Text("%.2f kg",kg);
    if (inventoryOpen) {
        ImGui::PushStyleColor(ImGuiCol_Header, ImVec4(0.28f, 0.32f, 0.40f, 0.90f));
        ImGui::PushStyleColor(ImGuiCol_HeaderHovered, ImVec4(0.34f, 0.38f, 0.46f, 0.95f));
        ImGui::PushStyleColor(ImGuiCol_HeaderActive, ImVec4(0.38f, 0.42f, 0.52f, 1.f));
        for (size_t index : bagItems) drawItem(index, 0,true);
        if (!n) {
            ImGui::TableNextRow(); ImGui::TableSetColumnIndex(0);
            ImGui::TextDisabled("Empty");
        }
        ImGui::PopStyleColor(3);
        ImGui::TreePop();
    }
    ImGui::EndTable();
    ImGui::PopStyleVar();
    if (inventoryOpen) {
        ImGui::InvisibleButton("bag-drop-area", ImVec2(-1.f, std::max(scaled(24.f), ImGui::GetContentRegionAvail().y)));
        if (ImGui::IsItemClicked(ImGuiMouseButton_Left) && !ImGui::GetDragDropPayload())
            clearInventorySelection();
        bagTarget();
        reorderTarget(0);
    }
    bagTarget(true);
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
    ImGui::PushStyleVar(ImGuiStyleVar_WindowPadding,ImVec2(scaled(3.f),scaled(2.f)));
    const bool visible=ImGui::Begin(title, &containerOpen);
    ImGui::PopStyleVar();
    if (!visible) {
        ImGui::End();
        return;
    }
    keepWindowOnScreen(pos, size);
    drawContainerItems(cb);
    containerTarget(containerId,*this,cb,true);
    fluidTarget(containerId,cb,true);
    ImGui::End();
}

void Hud::drawContainerItems(const HudCallbacks& cb,bool parentTable) {
    const size_t n = containerItems ? containerItems->size() : 0;
    if (selectionContainer_!=containerId) {
        selectedContainerItems_.clear();
        containerSelectionAnchor_=0;
        selectionContainer_=containerId;
    }
    if (!parentTable && !beginItemTable("container-items")) return;
    std::vector<size_t> rows;
    for (size_t i=0;i<n;++i) rows.push_back(i);
    if (containerItems) sortItemRows(rows,*containerItems);
    std::vector<EntityId> visible;
    for (auto i:rows) {
        const auto& item=(*containerItems)[i];
        if (item.id && !isFluid(item.type)) visible.push_back(item.id);
    }
    pruneSelection(visible,selectedContainerItems_,containerSelectionAnchor_);
    if (!inlineContainerId || selectionSource_==containerId)
        selectAll(visible,selectedContainerItems_,containerSelectionAnchor_);
    const auto selected=[&](EntityId id){return std::find(selectedContainerItems_.begin(),selectedContainerItems_.end(),id)!=selectedContainerItems_.end();};
    const auto selectItem=[&](const InvItem& item) {
        selectionSource_=containerId;
        if (isFluid(item.type)) {selectedContainerItems_.clear();containerSelectionAnchor_=0;return;}
        selectInventoryItem(item.id,visible,selectedContainerItems_,containerSelectionAnchor_);
    };
    for (auto i:rows) {
        const auto& it=(*containerItems)[i];
        ImGui::TableNextRow();
        ImGui::TableSetColumnIndex(0);
        const float indent=parentTable ? 2*ImGui::GetStyle().IndentSpacing : 0.f;
        if (indent) ImGui::Indent(indent);
        ImGui::PushID(std::to_string(it.id).c_str());
        const bool water=it.type==ItemType::Water;
        const bool active=activeWaterContainer==containerId && activeWaterItem==it.id;
        if (drawItemIcon(it.type,scaled(18.f))) {
            if (ImGui::IsItemHovered()) hoverTarget={9,0,0,0,it.id};
            if (ImGui::IsItemClicked(ImGuiMouseButton_Left)) selectItem(it);
            if (water && ImGui::IsItemHovered() && ImGui::IsMouseDoubleClicked(ImGuiMouseButton_Left) && cb.activateContainedWater)
                cb.activateContainedWater(it.id);
            if (isFluid(it.type)) fluidSource(containerId,it.type);
            else containedSource(it,containerId,selectedContainerItems_);
            containerTarget(containerId,*this,cb);
            fluidTarget(containerId,cb);
            ImGui::SameLine();
        }
        if (it.temperature>20.f) {
            ImGui::Dummy(ImVec2(0,0));
            drawItemHeat(it,scaled(12.f));
            ImGui::SameLine();
        }
        std::ostringstream row;
        row<<itemDisplayName(it);
        if (isFluid(it.type)) {
            const double ul=it.fluidMicrolitres ? it.fluidMicrolitres : it.weight*1000000.0;
            if (ul>=100000) row<<" ("<<std::fixed<<std::setprecision(2)<<ul/1000000.0<<" L)";
            else row<<" ("<<std::fixed<<std::setprecision(3)<<ul/1000.0<<" mL)";
        }
        if (active) row<<"  active";
        row<<"###contained-item";
        if (active) ImGui::PushStyleColor(ImGuiCol_Text,ImVec4(.72f,1.f,.58f,1.f));
        ImGui::Selectable(row.str().c_str(),active || selected(it.id),
            ImGuiSelectableFlags_AllowDoubleClick | ImGuiSelectableFlags_SpanAllColumns);
        if (active) ImGui::PopStyleColor();
        if (ImGui::IsItemHovered()) hoverTarget={9,0,0,0,it.id};
        itemDetailsTooltip(it);
        if (ImGui::IsItemClicked(ImGuiMouseButton_Left)) selectItem(it);
        if (water && ImGui::IsItemClicked(ImGuiMouseButton_Left) && ImGui::IsMouseDoubleClicked(ImGuiMouseButton_Left) && cb.activateContainedWater)
            cb.activateContainedWater(it.id);
        if (it.id && ImGui::IsItemClicked(ImGuiMouseButton_Right) && cb.queryContainedContext)
            cb.queryContainedContext(it.id);
        if (isFluid(it.type)) fluidSource(containerId,it.type);
        else containedSource(it,containerId,selectedContainerItems_);
        containerTarget(containerId,*this,cb);
        fluidTarget(containerId,cb);
        if (indent) ImGui::Unindent(indent);
        itemTableValues(it);
        ImGui::PopID();
    }
    if (!n) {
        ImGui::TableNextRow(); ImGui::TableSetColumnIndex(0);
        if (parentTable) ImGui::Indent(2*ImGui::GetStyle().IndentSpacing);
        const bool fluidContainer=inventory && std::any_of(inventory->begin(),inventory->end(),
            [&](const InvItem& item){return item.id==containerId && isFluidContainer(item.type);});
        ImGui::Selectable(fluidContainer ? "##container-empty" : "Empty##container-empty",false,ImGuiSelectableFlags_SpanAllColumns);
        containerTarget(containerId,*this,cb);
        fluidTarget(containerId,cb);
        if (parentTable) ImGui::Unindent(2*ImGui::GetStyle().IndentSpacing);
    }
    if (!parentTable) ImGui::EndTable();
    if (!inlineContainerId) {
        ImGui::InvisibleButton("container-drop-area",ImVec2(-1.f,std::max(scaled(24.f),ImGui::GetContentRegionAvail().y)));
        if (ImGui::IsItemClicked(ImGuiMouseButton_Left) && !ImGui::GetDragDropPayload()) {
            selectedContainerItems_.clear();
            containerSelectionAnchor_=0;
            selectionSource_=containerId;
        }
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
        ImGui::PushTextWrapPos(0.f);
        if (chatLines) {
            for (const auto& line : *chatLines) {
                ImVec4 col(0.92f, 0.9f, 0.8f, 1.f);
                if (line.kind == ChatKind::Say)
                    col = ImVec4(0.72f, 0.86f, 1.f, 1.f);
                else if (line.kind == ChatKind::Fail)
                    col = ImVec4(1.f, 0.48f, 0.38f, 1.f);
                else if (line.kind == ChatKind::Emote)
                    col = ImVec4(.83f, .72f, 1.f, 1.f);
                ImGui::PushStyleColor(ImGuiCol_Text, col);
                ImGui::TextUnformatted(line.text.c_str());
                ImGui::PopStyleColor();
            }
            if (ImGui::GetScrollY() >= ImGui::GetScrollMaxY() - 4.f)
                ImGui::SetScrollHereY(1.f);
        }
        ImGui::PopTextWrapPos();
    }
    ImGui::EndChild();
    ImGui::PopStyleVar(2);
    if (unfocusChat) {
        // A focus request before an invisible button can skip it and focus
        // the following text box again. Release the actual window instead.
        ImGui::SetWindowFocus(nullptr);
        ImGui::GetIO().WantTextInput = false;
        unfocusChat = requestChatFocus = chatFocus = false;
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
    // Chat submits and returns to gameplay even if other text fields are
    // configured to keep their selection active after Enter.
    auto& io = ImGui::GetIO();
    const bool keepActive = io.ConfigInputTextEnterKeepActive;
    io.ConfigInputTextEnterKeepActive = false;
    const bool submitted = ImGui::InputTextWithHint(
        "##chat", "Press Enter to chat", buf, sizeof(buf),
        ImGuiInputTextFlags_EnterReturnsTrue);
    io.ConfigInputTextEnterKeepActive = keepActive;
    if (chatDraft)
        *chatDraft = buf;
    chatFocus = ImGui::IsItemActive();
    if (submitted && !focusing) {
        if (cb.sendChat) cb.sendChat();
        ImGui::SetWindowFocus(nullptr);
        io.WantTextInput = false;
        chatFocus = requestChatFocus = unfocusChat = false;
    }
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

bool Hud::drawIdentityContext(uint16_t action) {
    if(action!=1400 && action!=1401)return false;
    if(ImGui::Selectable(action==1400?"Name":"Inscribe")) {
        identityDraftTarget=contextDocumentId;identityDraftAction=action;identityDraft[0]=0;
        identityVisible=true;identityFocus=true;
    }
    return true;
}

void Hud::drawIdentityEditor(const HudCallbacks& cb) {
    const float width=std::min(scaled(340),std::max(1.f,ImGui::GetIO().DisplaySize.x-2*ImGui::GetStyle().WindowPadding.x));
    ImGui::SetNextWindowSize(ImVec2(width,0),ImGuiCond_Always);
    if(identityFocus) ImGui::SetNextWindowFocus();
    if(ImGui::Begin(identityDraftAction==1400?"Name":"Inscribe",&identityVisible,ImGuiWindowFlags_AlwaysAutoResize)) {
        if(identityFocus) {ImGui::SetKeyboardFocusHere();identityFocus=false;}
        ImGui::SetNextItemWidth(-1);
        ImGui::InputText("##marking",identityDraft,sizeof(identityDraft));
        ImGui::TextWrapped("%s",identityDraftAction==1400?"Names can be changed later.":"Permanent once applied. Cannot be changed or erased.");
        if(ImGui::SmallButton("Finish") && cb.identityCommand && cb.identityCommand(uint8_t(identityDraftAction-1400),identityDraftTarget,identityDraft)) {
            identityDraft[0]=0;identityVisible=false;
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
        const char* groups[]={"", "Craft", "Create", "Build", "Pave", "", "Emote", "Rappel line"};
        if (menuAll) {
            for (const auto& a:*menuAll)
                if (a.group==0 || a.group==5) {
                    if(!drawIdentityContext(a.id) && !drawDocumentContext(a.id,cb) && !drawCivicContext(a,cb) && ImGui::Selectable(a.label.c_str())) pick(a.id);
                }
            for (uint8_t group=1;group<std::size(groups);++group) {
                if (group == 5) continue; // Special document/identity actions stay inline.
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

bool Hud::drawCivicContext(const ContextAction& action,const HudCallbacks& cb) {
    if(action.id!=2211 && action.id!=2213 && action.id!=2214) return false;
    if(ImGui::BeginMenu(action.label.c_str())) {
        if(civicInlineAction!=action.id) {
            civicInlineAction=action.id; civicInlineAmount=action.id==2211?5:action.id==2213?100:1;
        }
        ImGui::SetNextItemWidth(scaled(150));
        if(action.id==2211) ImGui::SliderInt("Tax (%)",&civicInlineAmount,0,10);
        else {
            ImGui::InputInt(action.id==2213?"Coins":"Price (coins)",&civicInlineAmount);
            civicInlineAmount=std::max(1,civicInlineAmount);
        }
        if(action.id==2211) ImGui::TextUnformatted("Takes effect after 24 hours.");
        if(ImGui::Button(action.id==2211?"Proclaim":action.id==2213?"Mint":"Offer") && cb.civicContext &&
            cb.civicContext(action.id,contextTarget,action.id==2214?0:uint64_t(civicInlineAmount),0,
                action.id==2214?std::to_string(civicInlineAmount):"")) ImGui::CloseCurrentPopup();
        ImGui::EndMenu();
    }
    return true;
}

bool Hud::openCivic(uint16_t action, const ContextTarget& target) {
    switch(action) {
    case 2200: case 2201: case 2212:
    case 2218: case 2219: case 2227: case 2230: case 2235: case 2236: case 2237: break;
    default: return false;
    }
    civicAction=action; civicTarget=target; civicVisible=true; civicFocus=true;
    civicPending=false; civicPendingAction=0; civicChoice=0; civicSuccessor=0; civicCase=0;
    civicAmount=action==2218?0:1;
    civicDays=1; claimSide=10; civicDraft[0]=0;
    civicSummary.clear(); civicRecords.clear();
    civicRefresh=civicReadRequest()!=0; civicReady=!civicRefresh;
    return true;
}

uint16_t Hud::civicReadRequest() const {
    switch(civicAction) {
    case 2235: case 2236: case 2237: return civicAction;
    case 2200: case 2201: case 2218: case 2219: case 2230: return 2200;
    default: return 0;
    }
}

void Hud::receiveCivic(const Incoming& message) {
    if(!civicVisible || !sameContextTarget(civicTarget,message.civicTarget)) return;
    if(message.kind==Incoming::Kind::CivicState && message.civicAction==civicReadRequest()) {
        civicSummary=message.text; civicRecords=message.civicRecords; civicReady=true;
        return;
    }
    if(!civicPending || message.civicAction!=civicPendingAction) return;
    if(message.kind==Incoming::Kind::CommandResult && message.commandStatus==0) return;
    civicPending=false; civicPendingAction=0;
    if(message.kind==Incoming::Kind::CommandResult && message.commandStatus!=1) return;
    if(civicAction==2235 || civicAction==2236) civicRefresh=true;
    else civicVisible=false;
}

void Hud::drawCivic(const HudCallbacks& cb) {
    const auto find=[&](uint8_t kind,EntityId id)->const CivicRecord* {
        for(const auto& record:civicRecords) if(record.kind==kind && record.id==id) return &record;
        return nullptr;
    };
    const auto first=[&](uint8_t kind)->const CivicRecord* {
        for(const auto& record:civicRecords) if(record.kind==kind) return &record;
        return nullptr;
    };
    const auto refresh=[&] {
        civicRefresh=false;
        if(cb.civicContext && civicReadRequest()) {
            cb.civicContext(civicReadRequest(),civicTarget,0,0,"");
        }
    };
    if(civicRefresh) refresh();
    const auto submit=[&](uint16_t action,uint64_t arg=0,uint64_t aux=0,const std::string& text="") {
        if(cb.civicContext && cb.civicContext(action,civicTarget,arg,aux,text)) {
            civicPending=true; civicPendingAction=action;
        }
    };
    const auto choose=[&](const char* label,uint8_t kind,EntityId& choice) {
        const auto* current=find(kind,choice);
        if(!current) choice=0;
        ImGui::SetNextItemWidth(-1);
        if(ImGui::BeginCombo(label,current?current->label.c_str():"Choose...")) {
            for(const auto& record:civicRecords) if(record.kind==kind) {
                ImGui::PushID(reinterpret_cast<const void*>(uintptr_t(record.id)));
                if(ImGui::Selectable(record.label.c_str(),choice==record.id)) choice=record.id;
                ImGui::PopID();
            }
            ImGui::EndCombo();
        }
    };
    const char* title="Charter";
    switch(civicAction) {
    case 2201: title="Found settlement"; break;
    case 2212: title="Proclaim kingdom name"; break;
    case 2218: title="Allocate treasury grant"; break;
    case 2219: title="Hold court"; break;
    case 2227: title="Write proclamation"; break;
    case 2230: title="Fund guard replacements"; break;
    case 2235: title="Membership applications"; break;
    case 2236: title="Goods for sale"; break;
    case 2237: title="Court docket"; break;
    }
    const float width=std::min(scaled(civicAction==2200?440.f:380.f),ImGui::GetIO().DisplaySize.x-2*ImGui::GetStyle().WindowPadding.x);
    ImGui::SetNextWindowSize(ImVec2(std::max(180.f,width),0),ImGuiCond_Always);
    ImGui::SetNextWindowSizeConstraints(ImVec2(180,0),ImVec2(std::max(180.f,width),std::max(180.f,ImGui::GetIO().DisplaySize.y-scaled(60))));
    if(civicFocus) ImGui::SetNextWindowFocus();
    const std::string windowTitle=std::string(title)+"###civic-context";
    if(!ImGui::Begin(windowTitle.c_str(),&civicVisible,ImGuiWindowFlags_AlwaysAutoResize)) { ImGui::End(); return; }
    if(civicFocus) {ImGui::SetKeyboardFocusHere();civicFocus=false;}
    const auto map=[&](bool founding) {
        static float span=160;
        if(!founding) ImGui::SliderFloat("View width (tiles)",&span,64,1024,"%.0f");
        const float view=founding?std::max(64.f,float(claimSide+20)):span;
        const auto* settlement=first(1);
        const float cx=founding?float(civicTarget.x)+(claimSide%2)/2.f:settlement?settlement->x:civicX;
        const float cy=founding?float(civicTarget.y)+(claimSide%2)/2.f:settlement?settlement->y:civicY;
        const auto origin=ImGui::GetCursorScreenPos();
        const float edge=std::min(scaled(founding?240.f:360.f),ImGui::GetContentRegionAvail().x);
        ImGui::InvisibleButton("Territory map",ImVec2(edge,edge));
        auto* draw=ImGui::GetWindowDrawList();
        draw->AddRectFilled(origin,ImVec2(origin.x+edge,origin.y+edge),IM_COL32(21,31,27,255));
        draw->PushClipRect(origin,ImVec2(origin.x+edge,origin.y+edge),true);
        const auto point=[&](float x,float y) { return ImVec2(origin.x+edge*(.5f+(x-cx)/view),origin.y+edge*(.5f-(y-cy)/view)); };
        const auto square=[&](float x,float y,float radius,ImU32 color,bool filled) {
            const auto a=point(x-radius,y+radius),b=point(x+radius,y-radius);
            if(filled) draw->AddRectFilled(a,b,color); else draw->AddRect(a,b,color,0,0,1.5f);
        };
        for(const auto& record:civicRecords) if(record.kind==2)
            square(record.x,record.y,record.radius,record.flags==1?IM_COL32(180,55,45,70):record.flags==2?IM_COL32(100,100,100,35):IM_COL32(55,145,185,65),true);
        for(const auto& record:civicRecords) if(record.kind==1 && record.radius>0) {
            square(record.x,record.y,record.radius+5,IM_COL32(220,165,85,150),false);
            square(record.x,record.y,record.radius,IM_COL32(215,225,200,255),false);
            draw->AddText(point(record.x-record.radius,record.y),IM_COL32_WHITE,record.label.c_str());
        }
        if(founding) {
            square(cx,cy,claimSide/2.f,IM_COL32(110,235,125,220),false);
            square(cx,cy,claimSide/2.f+5,IM_COL32(110,235,125,100),false);
            draw->AddCircleFilled(point(cx,cy),3,IM_COL32(110,235,125,255));
        }
        draw->AddCircleFilled(point(civicX,civicY),3,IM_COL32_WHITE);
        draw->PopClipRect();
        ImGui::TextWrapped("Blue: tower coverage. White: claims. Amber: five-tile buffer. Red: outlaw coverage. North is up.");
        if(founding) ImGui::TextWrapped("Green: proposed claim at the selected tile (%u, %u).",unsigned(civicTarget.x),unsigned(civicTarget.y));
    };
    if(!civicReady) ImGui::TextDisabled("Reading local records...");
    if(civicPending) ImGui::TextDisabled("Submitting...");
    ImGui::BeginDisabled(civicPending);
    if(civicAction==2200) {
        if(const auto* settlement=first(1)) {
            ImGui::TextWrapped("%s",settlement->label.c_str());
            ImGui::Separator();
            ImGui::TextWrapped("%s",settlement->detail.c_str());
            if(const auto* kingdom=find(3,settlement->parent)) {
                ImGui::SeparatorText(kingdom->label.c_str());
                ImGui::TextWrapped("%s",kingdom->detail.c_str());
            }
        } else if(civicReady) ImGui::TextWrapped("%s",civicSummary.c_str());
        if(ImGui::CollapsingHeader("Your standing")) {
            if(const auto* person=find(4,equipment.actor);person && !person->detail.empty()) ImGui::TextWrapped("%s",person->detail.c_str());
            else ImGui::TextWrapped("%s",civicSummary.c_str());
        }
        if(ImGui::CollapsingHeader("Territory")) map(false);
        if(ImGui::SmallButton("Read again")) refresh();
    } else if(civicAction==2201) {
        ImGui::InputText("Name",settlementName,sizeof(settlementName));
        ImGui::InputInt("Claim side (tiles)",&claimSide); claimSide=std::clamp(claimSide,10,128);
        ImGui::Text("%d x %d tiles | %d silver",claimSide,claimSide,claimSide*claimSide-100);
        ImGui::TextWrapped("10 x 10 is free. Each additional tile of area costs 1 silver.");
        map(true);
        ImGui::BeginDisabled(!settlementName[0]);
        if(ImGui::Button("Found settlement")) submit(2201,uint64_t(claimSide),0,settlementName);
        ImGui::EndDisabled();
    } else if(civicAction==2235 || civicAction==2236) {
        if(civicReady && !civicSummary.empty()) ImGui::TextWrapped("%s",civicSummary.c_str());
        const uint8_t kind=civicAction==2235?4:9;
        bool any=false;
        ImGui::BeginChild("Local records",ImVec2(0,scaled(220)),ImGuiChildFlags_Borders);
        for(const auto& record:civicRecords) if(record.kind==kind && (kind!=9 || record.parent==civicTarget.id)) {
            any=true;
            ImGui::PushID(reinterpret_cast<const void*>(uintptr_t(record.id)));
            if(ImGui::Selectable(record.label.c_str(),civicChoice==record.id)) civicChoice=record.id;
            if(civicChoice==record.id) ImGui::TextWrapped("%s",record.detail.c_str());
            ImGui::PopID();
        }
        if(!any && civicReady) ImGui::TextWrapped("%s",kind==4?"No pending applications at this token.":"Nothing is offered at this stall.");
        ImGui::EndChild();
        ImGui::BeginDisabled(!civicReady || !find(kind,civicChoice));
        if(ImGui::Button(kind==4?"Accept applicant":"Buy / reclaim selected goods")) submit(kind==4?2206:2215,civicChoice);
        ImGui::EndDisabled();
        ImGui::SameLine(); if(ImGui::SmallButton("Read again")) refresh();
    } else if(civicAction==2237) {
        bool any=false;
        for(const auto& record:civicRecords) if(record.kind==5) {
            any=true; ImGui::TextWrapped("%s",record.label.c_str());
            ImGui::Separator(); ImGui::TextWrapped("%s",record.detail.c_str());
        }
        if(!any && civicReady) ImGui::TextWrapped("%s",civicSummary.c_str());
        ImGui::TextWrapped("Activate a pen and right-click this docket to support or oppose the proceeding.");
        if(ImGui::SmallButton("Read again")) refresh();
    } else if(civicAction==2218) {
        if(civicReady && !civicSummary.empty()) ImGui::TextWrapped("%s",civicSummary.c_str());
        choose("##recipient",1,civicChoice);
        ImGui::InputInt("Grant (coins)",&civicAmount); civicAmount=std::max(0,civicAmount);
        ImGui::TextWrapped("Zero allocates all available treasury coins. The recipient's leader collects them here.");
        ImGui::BeginDisabled(!civicChoice);
        if(ImGui::Button("Allocate grant")) submit(2218,civicChoice,uint64_t(civicAmount));
        ImGui::EndDisabled();
    } else if(civicAction==2230) {
        ImGui::InputInt("Guard slot",&civicAmount); civicAmount=std::clamp(civicAmount,1,10);
        if(const auto* slot=find(12,EntityId(civicAmount))) ImGui::TextWrapped("%s",slot->detail.c_str());
        ImGui::InputInt("Days of replacements",&civicDays); civicDays=std::clamp(civicDays,1,30);
        ImGui::TextWrapped("Payment uses the activated coins. Surviving guards stay when replacement service expires.");
        if(ImGui::Button("Fund replacements")) submit(2230,uint64_t(civicAmount),uint64_t(civicDays));
    } else if(civicAction==2219) {
        const char* proceedings[]={"Pardon player","Pardon settlement","Replace settlement leader","Expel resident","Change kingdom name"};
        if(ImGui::Combo("Proceeding",&civicCase,proceedings,5)) {civicChoice=0;civicSuccessor=0;civicDraft[0]=0;}
        ImGui::TextUnformatted("Subject");
        choose("##subject",civicCase==0 || civicCase==3?4:civicCase==4?3:1,civicChoice);
        if(civicCase==2) {ImGui::TextUnformatted("Proposed successor");choose("##successor",4,civicSuccessor);}
        if(civicCase==4) ImGui::InputText("Proposed name",civicDraft,49);
        ImGui::TextWrapped("A docket will be filed at this table. The proceeding remains open for 72 hours; witnesses sign the docket with a pen.");
        ImGui::BeginDisabled(!civicChoice || (civicCase==2 && !civicSuccessor) || (civicCase==4 && !civicDraft[0]));
        if(ImGui::Button("File proceeding")) submit(2219,uint64_t(civicCase),civicChoice,civicCase==2?std::to_string(civicSuccessor):civicDraft);
        ImGui::EndDisabled();
    } else if(civicAction==2212 || civicAction==2227) {
        if(civicAction==2212) ImGui::InputText("Kingdom name",civicDraft,49);
        else {ImGui::TextWrapped("Write the proclamation with your activated pen.");ImGui::InputTextMultiline("##announcement",civicDraft,193,ImVec2(-1,scaled(110)));}
        ImGui::BeginDisabled(!civicDraft[0]);
        if(ImGui::Button("Proclaim")) submit(civicAction,0,0,civicDraft);
        ImGui::EndDisabled();
    }
    ImGui::EndDisabled();
    ImGui::End();
}

} // namespace yonder
