#include "Hud.h"
#include "Paths.h"

#include <OgreImage.h>
#include <OgreOverlayManager.h>
#include <OgreResourceGroupManager.h>
#include <OgreTextureManager.h>
#include <imgui.h>

#include <algorithm>
#include <cmath>
#include <cstdio>
#include <iomanip>
#include <sstream>

namespace yonder {
namespace {

constexpr const char* kSkillNames[] = {"Foraging", "Carpentry", "Digging", "Woodcutting", "Blacksmithing", "Masonry", "Farming", "Hunting", "Pottery", "Rope making", "Mind", "Mining", "Prospecting", "Construction", "Paving", "Animal Husbandry"};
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
constexpr float kInvH = 420.f;
constexpr float kChatW = 460.f;
constexpr float kChatH = 168.f;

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

void paintIcon(Ogre::Image& img, const Ogre::ColourValue& col) {
    const uint32_t w = uint32_t(img.getWidth());
    const uint32_t h = uint32_t(img.getHeight());
    const Ogre::ColourValue border(col.r * 0.35f, col.g * 0.35f, col.b * 0.35f, 1.f);
    const Ogre::ColourValue hi(
        std::min(1.f, col.r * 1.35f + 0.08f),
        std::min(1.f, col.g * 1.35f + 0.08f),
        std::min(1.f, col.b * 1.35f + 0.08f),
        1.f);
    for (uint32_t y = 0; y < h; ++y) {
        for (uint32_t x = 0; x < w; ++x) {
            Ogre::ColourValue c = col;
            if (x == 0 || y == 0 || x + 1 == w || y + 1 == h)
                c = border;
            else if (x == 1 || y == 1)
                c = hi;
            img.setColourAt(c, x, y, 0);
        }
    }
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

void Hud::setup() {
    loadItemIcons();
}

void Hud::shutdown() {
    if (ImGui::GetCurrentContext())
        ImGui::GetIO().IniFilename = nullptr;
    for (auto& tex : itemIcons_)
        tex.reset();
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
    float vp = 1.f;
    if (Ogre::OverlayManager::getSingletonPtr())
        vp = Ogre::OverlayManager::getSingleton().getPixelRatio();
    st.ScaleAllSizes(std::max(0.5f, vp * uiScale * displayScale_));
    ImGui::GetIO().FontGlobalScale = uiScale * displayScale_ / fontRasterScale_;
    if (!iniPath_.empty())
        ImGui::GetIO().IniFilename = iniPath_.c_str();
}

void Hud::loadItemIcons() {
    auto& rgm = Ogre::ResourceGroupManager::getSingleton();
    if (!rgm.resourceLocationExists(assetDir(), Ogre::RGN_DEFAULT))
        rgm.addResourceLocation(assetDir(), "FileSystem", Ogre::RGN_DEFAULT);
    for (int i = 0; i < kItemTypeCount; ++i) {
        auto t = ItemType(i);
        const std::string texName = "YonderItemIcon_" + std::to_string(i) + "Tex";
        if (Ogre::TextureManager::getSingleton().resourceExists(texName, Ogre::RGN_DEFAULT)) {
            itemIcons_[i] = Ogre::TextureManager::getSingleton().getByName(texName, Ogre::RGN_DEFAULT);
            continue;
        }
        const char* sprite = nullptr;
        if (t == ItemType::Stick || t == ItemType::Shaft || t == ItemType::Handle)
            sprite = "stick.png";
        else if (t == ItemType::Rock || t == ItemType::ShovelHead || t == ItemType::HatchetHead)
            sprite = "rock.png";
        if (sprite && rgm.resourceExistsInAnyGroup(sprite)) {
            Ogre::Image img;
            img.load(sprite, Ogre::RGN_DEFAULT);
            itemIcons_[i] = Ogre::TextureManager::getSingleton().loadImage(texName, Ogre::RGN_DEFAULT, img);
        } else {
            float r, g, b;
            itemRgb(t, r, g, b);
            Ogre::Image img;
            img.create(Ogre::PF_BYTE_RGBA, 24, 24);
            paintIcon(img, Ogre::ColourValue(r, g, b));
            itemIcons_[i] = Ogre::TextureManager::getSingleton().loadImage(texName, Ogre::RGN_DEFAULT, img);
        }
    }
}

ImTextureID Hud::itemIcon(ItemType t) const {
    const int i = int(t);
    if (i < 0 || i >= kItemTypeCount || !itemIcons_[i])
        return 0;
    return ImTextureID(itemIcons_[i]->getHandle());
}

bool Hud::wantCaptureMouse() {
    return ImGui::GetCurrentContext() && ImGui::GetIO().WantCaptureMouse;
}

bool Hud::wantCaptureKeyboard() {
    return ImGui::GetCurrentContext() && ImGui::GetIO().WantCaptureKeyboard;
}

void Hud::draw(const HudCallbacks& cb) {
    if (!ImGui::GetCurrentContext())
        return;
    if (loginVisible) {
        drawLogin(cb);
        drawFps();
        return;
    }
    drawBar();
    if (!displayReady())
        return;
    drawVitals();
    if (skillsVisible)
        drawSkills();
    if (invVisible)
        drawInventory(cb);
    if (containerOpen)
        drawContainer(cb);
    drawChat(cb);
    if (actionActive || queuedActions > 0)
        drawAction();
    if (animalVisible) drawAnimal(cb);
    drawContextMenu(cb);
    drawHover();
    drawFps();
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
        char overlay[16];
        std::snprintf(overlay, sizeof(overlay), "%.0f", vals[i]);
        ImGui::ProgressBar(std::clamp(vals[i] / 100.f, 0.f, 1.f), ImVec2(barW, barH), overlay);
        ImGui::PopStyleColor();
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
    const float values[] = {skills.foraging, skills.carpentry, skills.digging, skills.woodcutting, skills.blacksmithing, skills.masonry, skills.farming, skills.hunting, skills.pottery, skills.ropeMaking, skills.mind, skills.mining, skills.prospecting, skills.construction, skills.paving, skills.animalHusbandry};
    if (ImGui::BeginTable("skills", 2, ImGuiTableFlags_SizingStretchProp)) {
        for (int i = 0; i < int(sizeof(kSkillNames) / sizeof(kSkillNames[0])); ++i) {
            ImGui::TableNextRow();
            ImGui::TableNextColumn();
            ImGui::TextUnformatted(kSkillNames[i]);
            ImGui::TableNextColumn();
            ImGui::Text("%.1f", values[i]);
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
    float bodySum = 0.f;
    for (int i = 0; i < kBodyPartCount; ++i)
        bodySum += condition.damage[i];
    ImGui::PushStyleColor(ImGuiCol_Text, damageColor(bodySum));
    const bool bodyOpen = ImGui::TreeNode("body");
    ImGui::PopStyleColor();
    if (bodyOpen) {
        for (int i = 0; i < kBodyPartCount; ++i) {
            const float dmg = condition.damage[i];
            const ImVec4 col = damageColor(dmg);
            ImGui::PushID(i);
            ImGui::PushStyleColor(ImGuiCol_Text, col);
            if (dmg <= 0.f) {
                ImGui::TreeNodeEx(kBodyPartNames[i],
                                  ImGuiTreeNodeFlags_Leaf | ImGuiTreeNodeFlags_NoTreePushOnOpen |
                                      ImGuiTreeNodeFlags_SpanAvailWidth);
                ImGui::PopStyleColor();
            } else {
                const bool open = ImGui::TreeNode("part", "%s", kBodyPartNames[i]);
                ImGui::PopStyleColor();
                if (open) {
                    const auto& wounds = condition.wounds[i];
                    for (size_t w = 0; w < wounds.size(); ++w) {
                        ImGui::PushID(int(w));
                        ImGui::PushStyleColor(ImGuiCol_Text, damageColor(wounds[w].damage));
                        char label[64];
                        std::snprintf(label, sizeof(label), "%s  %.0f",
                                      woundTypeName(wounds[w].type), wounds[w].damage);
                        ImGui::Selectable(label, false);
                        ImGui::PopStyleColor();
                        if (ImGui::IsItemClicked(ImGuiMouseButton_Right) && cb.queryWoundContext)
                            cb.queryWoundContext(uint8_t(i), uint32_t(w));
                        ImGui::PopID();
                    }
                    ImGui::TreePop();
                }
            }
            ImGui::PopID();
        }
        ImGui::TreePop();
    }

    float kg = 0.f;
    const size_t n = inventory ? inventory->size() : 0;
    if (inventory) {
        for (const auto& it : *inventory)
            kg += it.weight;
    }
    std::ostringstream title;
    title << "inventory";
    if (n > 0)
        title << "  (" << n << ")  " << std::fixed << std::setprecision(2) << kg << " kg";
    ImGui::SetNextItemOpen(true, ImGuiCond_Once);
    if (ImGui::TreeNode("invroot", "%s", title.str().c_str())) {
        if (n == 0) {
            ImGui::TextDisabled("Empty");
        } else {
            if (highlighted >= n)
                highlighted = 255;
            const float icon = scaled(18.f);
            ImGui::PushStyleColor(ImGuiCol_Header, ImVec4(0.28f, 0.32f, 0.40f, 0.90f));
            ImGui::PushStyleColor(ImGuiCol_HeaderHovered, ImVec4(0.34f, 0.38f, 0.46f, 0.95f));
            ImGui::PushStyleColor(ImGuiCol_HeaderActive, ImVec4(0.38f, 0.42f, 0.52f, 1.f));
            for (size_t i = 0; i < n; ++i) {
                const auto& it = (*inventory)[i];
                ImGui::PushID(std::to_string(it.id).c_str());
                const ImTextureID tex = itemIcon(it.type);
                if (tex) {
                    ImGui::Image(tex, ImVec2(icon, icon));
                    ImGui::SameLine();
                }
                const bool active = selected == uint8_t(i);
                const bool lit = highlighted == uint8_t(i);
                std::ostringstream row;
                row << itemDisplayName(it.type, it.material)
                    << "  QL " << std::fixed << std::setprecision(1) << it.quality
                    << "  dmg " << int(it.damage)
                    << "  " << std::setprecision(2) << it.weight << "kg";
                if (active)
                    row << "  active";
                if (active)
                    ImGui::PushStyleColor(ImGuiCol_Text, ImVec4(0.72f, 1.f, 0.58f, 1.f));
                ImGui::Selectable(row.str().c_str(), lit, ImGuiSelectableFlags_AllowDoubleClick);
                if (active)
                    ImGui::PopStyleColor();
                if (ImGui::IsItemClicked(ImGuiMouseButton_Left)) {
                    highlighted = uint8_t(i);
                    if (ImGui::IsMouseDoubleClicked(ImGuiMouseButton_Left) && cb.selectSlot)
                        cb.selectSlot(active ? uint8_t(255) : uint8_t(i));
                }
                if (active) {
                    const ImVec2 rmin = ImGui::GetItemRectMin();
                    const ImVec2 rmax = ImGui::GetItemRectMax();
                    ImGui::GetWindowDrawList()->AddRectFilled(
                        rmin, ImVec2(rmin.x + 3.f, rmax.y), IM_COL32(90, 200, 80, 255));
                }
                if (ImGui::IsItemClicked(ImGuiMouseButton_Right) && cb.queryInvContext) {
                    highlighted = uint8_t(i);
                    cb.queryInvContext(it.id);
                }
                ImGui::PopID();
            }
            ImGui::PopStyleColor(3);
        }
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
    const size_t n = containerItems ? containerItems->size() : 0;
    if (n == 0) {
        ImGui::TextDisabled("Empty");
    } else {
        const float icon = scaled(18.f);
        for (size_t i = 0; i < n; ++i) {
            const auto& it = (*containerItems)[i];
            ImGui::PushID(std::to_string(it.id).c_str());
            const ImTextureID tex = itemIcon(it.type);
            if (tex) {
                ImGui::Image(tex, ImVec2(icon, icon));
                ImGui::SameLine();
            }
            std::ostringstream row;
            row << itemDisplayName(it.type, it.material)
                << "  QL " << std::fixed << std::setprecision(1) << it.quality
                << "  dmg " << int(it.damage)
                << "  " << std::setprecision(2) << it.weight << "kg";
            ImGui::Selectable(row.str().c_str(), false);
            if (ImGui::IsItemClicked(ImGuiMouseButton_Right) && cb.queryContainedContext)
                cb.queryContainedContext(it.id);
            ImGui::PopID();
        }
    }
    ImGui::End();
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
        const char* groups[]={"", "Craft", "Create", "Build", "Pave", "Plant"};
        if (menuAll) {
            for (const auto& a:*menuAll)
                if (a.group==0 && ImGui::Selectable(a.label.c_str())) pick(a.id);
            for (uint8_t group=1;group<6;++group) {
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
    if (fps <= 0.f)
        return;
    ImVec2 ds = ImGui::GetIO().DisplaySize;
    ImGui::SetNextWindowPos(ImVec2(ds.x - scaled(8.f), scaled(8.f)), ImGuiCond_Always,
                            ImVec2(1.f, 0.f));
    ImGui::SetNextWindowBgAlpha(0.45f);
    ImGui::Begin("##fps", nullptr,
                 ImGuiWindowFlags_NoDecoration | ImGuiWindowFlags_NoInputs |
                     ImGuiWindowFlags_AlwaysAutoResize | ImGuiWindowFlags_NoNav |
                     ImGuiWindowFlags_NoSavedSettings | ImGuiWindowFlags_NoFocusOnAppearing);
    char buf[32];
    std::snprintf(buf, sizeof(buf), "%.0f fps  %.1f ms", fps, fps > 0.f ? 1000.f / fps : 0.f);
    ImGui::TextUnformatted(buf);
    ImGui::End();
}

} // namespace yonder
