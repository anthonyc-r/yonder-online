#include "Generate.hpp"
#include "Height.hpp"
#include "MapFile.hpp"
#include "FishingHabitat.hpp"

#include "imgui.h"
#include "imgui_impl_sdl2.h"
#include "imgui_impl_sdlrenderer2.h"

#include <SDL.h>

#include <algorithm>
#include <cmath>
#include <cstdint>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <deque>
#include <string>
#include <unordered_set>
#include <vector>

namespace {

constexpr int kUndoLimit = 16;
constexpr int kRamWarn = 2048 * 2048;

enum class Tool {
    Raise,
    Lower,
    SetHeight,
    Smooth,
    Flatten,
    Paint,
    Spawn,
    Habitat
};

const char *kMatNames[] = {"grass", "dirt", "sand", "peat", "rock", "clay"};

struct Rgb {
    uint8_t r, g, b;
};

Rgb kMatColor[] = {
    {70, 140, 50},
    {120, 80, 40},
    {210, 190, 110},
    {70, 50, 30},
    {140, 140, 145},
    {158, 115, 77},
};

struct Snapshot {
    std::vector<Corner> corners;
    float spawnX = 0;
    float spawnY = 0;
    float spawnYaw = 0;
};

struct Editor {
    YMap map;
    GenParams gen;
    Tool tool = Tool::Raise;
    float radius = 4.0f;
    float strength = 0.6f;
    int targetHeight = 200;
    int paintMat = 0;
    bool showMaterial = true;
    bool showWater = true;
    bool showHabitat = false;
    int paintHabitat = 1;
    float zoom = 1.5f;
    ImVec2 pan{0, 0};
    std::deque<Snapshot> undo;
    std::deque<Snapshot> redo;
    bool strokeActive = false;
    int32_t flattenH = 600;
    char path[1024] = "";
    char status[512] = "New map. Generate or paint, then save.";
    int newW = 512;
    int newH = 512;
    SDL_Texture *tex = nullptr;
    int texW = 0;
    int texH = 0;
    bool dirtyTex = true;
    bool dirty = false;
    bool fitPending = true;
};

Rgb heightColor(int32_t h) {
    const float m = heightToM(h);
    float t = 0.0f;
    if (m < 0.0f) {
        t = 0.0f;
    } else if (m < 80.0f) {
        t = 0.15f + 0.25f * (m / 80.0f);
    } else if (m < 600.0f) {
        t = 0.40f + 0.25f * ((m - 80.0f) / 520.0f);
    } else if (m < 2000.0f) {
        t = 0.65f + 0.20f * ((m - 600.0f) / 1400.0f);
    } else {
        t = 0.85f + 0.15f * std::clamp((m - 2000.0f) / 4000.0f, 0.0f, 1.0f);
    }
    Rgb c;
    if (t < 0.35f) {
        const float u = t / 0.35f;
        c.r = uint8_t(20 + 40 * u);
        c.g = uint8_t(80 + 80 * u);
        c.b = uint8_t(40 + 20 * u);
    } else if (t < 0.7f) {
        const float u = (t - 0.35f) / 0.35f;
        c.r = uint8_t(60 + 100 * u);
        c.g = uint8_t(160 - 70 * u);
        c.b = uint8_t(60 - 20 * u);
    } else {
        const float u = (t - 0.7f) / 0.3f;
        c.r = uint8_t(160 + 70 * u);
        c.g = uint8_t(90 + 130 * u);
        c.b = uint8_t(40 + 180 * u);
    }
    return c;
}

Rgb mix(Rgb a, Rgb b, float t) {
    return Rgb{
        uint8_t(a.r + (int(b.r) - int(a.r)) * t),
        uint8_t(a.g + (int(b.g) - int(a.g)) * t),
        uint8_t(a.b + (int(b.b) - int(a.b)) * t),
    };
}

std::string findDefaultPath() {
    const char *cands[] = {
        "server/priv/maps/default.ymap",
        "../server/priv/maps/default.ymap",
        "../../server/priv/maps/default.ymap",
        "../priv/maps/default.ymap",
    };
    for (const char *c : cands) {
        SDL_RWops *rw = SDL_RWFromFile(c, "rb");
        if (rw) {
            SDL_RWclose(rw);
            return c;
        }
    }
    return "server/priv/maps/default.ymap";
}

void setStatus(Editor &ed, const char *msg) {
    std::snprintf(ed.status, sizeof(ed.status), "%s", msg);
}

void fitMap(Editor &ed, ImVec2 avail) {
    if (ed.texW < 1 || ed.texH < 1 || avail.x < 1.0f || avail.y < 1.0f) {
        return;
    }
    const float zx = avail.x / float(ed.texW);
    const float zy = avail.y / float(ed.texH);
    ed.zoom = std::max(0.05f, std::min(zx, zy) * 0.96f);
    ed.pan.x = (avail.x - float(ed.texW) * ed.zoom) * 0.5f;
    ed.pan.y = (avail.y - float(ed.texH) * ed.zoom) * 0.5f;
    ed.fitPending = false;
}

void pushUndo(Editor &ed) {
    Snapshot s;
    s.corners = ed.map.corners;
    s.spawnX = ed.map.spawnX;
    s.spawnY = ed.map.spawnY;
    s.spawnYaw = ed.map.spawnYaw;
    ed.undo.push_back(std::move(s));
    if (int(ed.undo.size()) > kUndoLimit) {
        ed.undo.pop_front();
    }
    ed.redo.clear();
}

void restore(Editor &ed, const Snapshot &s) {
    ed.map.corners = s.corners;
    ed.map.spawnX = s.spawnX;
    ed.map.spawnY = s.spawnY;
    ed.map.spawnYaw = s.spawnYaw;
    ed.dirtyTex = true;
    ed.dirty = true;
}

void doUndo(Editor &ed) {
    if (ed.undo.empty()) {
        return;
    }
    Snapshot cur;
    cur.corners = ed.map.corners;
    cur.spawnX = ed.map.spawnX;
    cur.spawnY = ed.map.spawnY;
    cur.spawnYaw = ed.map.spawnYaw;
    ed.redo.push_back(std::move(cur));
    restore(ed, ed.undo.back());
    ed.undo.pop_back();
}

void doRedo(Editor &ed) {
    if (ed.redo.empty()) {
        return;
    }
    Snapshot cur;
    cur.corners = ed.map.corners;
    cur.spawnX = ed.map.spawnX;
    cur.spawnY = ed.map.spawnY;
    cur.spawnYaw = ed.map.spawnYaw;
    ed.undo.push_back(std::move(cur));
    restore(ed, ed.redo.back());
    ed.redo.pop_back();
}

void constrain(Corner &c) {
    if (c.material == 4) {
        c.rock = c.height;
    } else if (c.rock > c.height) {
        c.rock = c.height;
    }
    c.height = clampH(c.height);
    c.rock = clampH(c.rock);
}

void applyBrush(Editor &ed, int cx, int cy) {
    const int r = int(std::ceil(ed.radius));
    const int cw = ed.map.cornerW();
    const int ch = ed.map.cornerH();
    for (int y = std::max(0, cy - r); y <= std::min(ch - 1, cy + r); ++y) {
        for (int x = std::max(0, cx - r); x <= std::min(cw - 1, cx + r); ++x) {
            const float dx = float(x - cx);
            const float dy = float(y - cy);
            const float dist = std::sqrt(dx * dx + dy * dy);
            if (dist > ed.radius) {
                continue;
            }
            float w = 1.0f - dist / std::max(0.001f, ed.radius);
            w = w * w * (3.0f - 2.0f * w);
            w *= ed.strength;
            Corner &c = ed.map.at(x, y);
            switch (ed.tool) {
            case Tool::Raise: {
                const int dh = std::max(0, int(std::lround(w)));
                c.height = clampH(int(c.height) + dh);
                constrain(c);
                break;
            }
            case Tool::Lower: {
                const int dh = std::max(0, int(std::lround(w)));
                c.height = clampH(std::max(int(c.rock), int(c.height) - dh));
                constrain(c);
                break;
            }
            case Tool::SetHeight: {
                c.height = int32_t(std::lround(float(c.height) + (float(ed.targetHeight) - float(c.height)) * w));
                if (c.height < c.rock) {
                    c.height = c.rock;
                }
                constrain(c);
                break;
            }
            case Tool::Flatten: {
                c.height = int32_t(std::lround(float(c.height) + (float(ed.flattenH) - float(c.height)) * w));
                if (c.height < c.rock) {
                    c.height = c.rock;
                }
                constrain(c);
                break;
            }
            case Tool::Smooth: {
                int sum = 0, n = 0;
                for (int oy = -1; oy <= 1; ++oy) {
                    for (int ox = -1; ox <= 1; ++ox) {
                        const int nx = x + ox, ny = y + oy;
                        if (nx >= 0 && ny >= 0 && nx < cw && ny < ch) {
                            sum += ed.map.at(nx, ny).height;
                            ++n;
                        }
                    }
                }
                const int avg = sum / std::max(1, n);
                c.height = int32_t(std::lround(float(c.height) + (float(avg) - float(c.height)) * w));
                if (c.height < c.rock) {
                    c.height = c.rock;
                }
                constrain(c);
                break;
            }
            case Tool::Paint: {
                if (w > 0.15f) {
                    c.material = uint8_t(ed.paintMat);
                    if (ed.paintMat == 4) {
                        c.rock = c.height;
                    }
                    constrain(c);
                }
                break;
            }
            case Tool::Habitat:
                if(x<ed.map.width && y<ed.map.height && w>.15f){
                    if(ed.map.fishingHabitat.empty())ed.map.fishingHabitat.resize(size_t(ed.map.width)*ed.map.height);
                    ed.map.fishingHabitat[size_t(y)*ed.map.width+x]=uint8_t(ed.paintHabitat);
                }
                break;
            case Tool::Spawn:
                break;
            }
        }
    }
    ed.dirtyTex = true;
    ed.dirty = true;
}

void rebuildTexture(Editor &ed, SDL_Renderer *ren) {
    const int w = ed.map.cornerW();
    const int h = ed.map.cornerH();
    if (!ed.tex || ed.texW != w || ed.texH != h) {
        if (ed.tex) {
            SDL_DestroyTexture(ed.tex);
        }
        ed.tex = SDL_CreateTexture(ren, SDL_PIXELFORMAT_RGBA32, SDL_TEXTUREACCESS_STREAMING, w, h);
        ed.texW = w;
        ed.texH = h;
    }
    void *pixels = nullptr;
    int pitch = 0;
    if (SDL_LockTexture(ed.tex, nullptr, &pixels, &pitch) != 0) {
        return;
    }
    auto *dst = static_cast<uint8_t *>(pixels);
    for (int y = 0; y < h; ++y) {
        const int srcY = h - 1 - y;
        auto *row = reinterpret_cast<uint32_t *>(dst + y * pitch);
        for (int x = 0; x < w; ++x) {
            const Corner &c = ed.map.at(x, srcY);
            Rgb col = heightColor(c.height);
            if (ed.showMaterial) {
                col = mix(col, kMatColor[c.material], 0.45f);
            }
            if (ed.showWater && c.height < kWaterH) {
                col = mix(col, Rgb{30, 90, 180}, 0.45f);
            }
            if(ed.showHabitat && !ed.map.fishingHabitat.empty() && x<ed.map.width && srcY<ed.map.height){
                const Rgb colors[]={{90,90,90},{40,210,150},{70,140,240},{50,65,150}};
                col=mix(col,colors[ed.map.fishingHabitat[size_t(srcY)*ed.map.width+x]],.65f);
            }
            row[x] = uint32_t(col.r) | (uint32_t(col.g) << 8) | (uint32_t(col.b) << 16) | 0xff000000u;
        }
    }
    SDL_UnlockTexture(ed.tex);
    ed.dirtyTex = false;
}

void newMap(Editor &ed, int w, int h) {
    w = std::clamp(w, 1, 65535);
    h = std::clamp(h, 1, 65535);
    pushUndo(ed);
    ed.map.resize(uint16_t(w), uint16_t(h));
    ed.map.spawnX = float(w) * 0.5f;
    ed.map.spawnY = float(h) * 0.5f;
    ed.map.spawnYaw = 0;
    generateMap(ed.map, ed.gen);
    ed.dirtyTex = true;
    ed.dirty = true;
    ed.fitPending = true;
    setStatus(ed, "Created map.");
}

void loadPath(Editor &ed) {
    YMap loaded;
    const std::string err = ymapLoad(ed.path, loaded);
    if (!err.empty()) {
        setStatus(ed, err.c_str());
        return;
    }
    pushUndo(ed);
    ed.map = std::move(loaded);
    ed.dirtyTex = true;
    ed.dirty = false;
    ed.fitPending = true;
    setStatus(ed, "Loaded.");
}

void savePath(Editor &ed) {
    ymapClampSpawn(ed.map);
    const std::string err = ymapSave(ed.path, ed.map);
    if (!err.empty()) {
        setStatus(ed, err.c_str());
        return;
    }
    ed.dirty = false;
    setStatus(ed, "Saved.");
}

void drawUi(Editor &ed, SDL_Renderer *ren) {
    if (ed.dirtyTex) {
        rebuildTexture(ed, ren);
    }

    ImGui::SetNextWindowPos(ImVec2(8, 8), ImGuiCond_FirstUseEver);
    ImGui::SetNextWindowSize(ImVec2(340, 520), ImGuiCond_FirstUseEver);
    ImGui::Begin("Tools");
    ImGui::InputText("Path", ed.path, sizeof(ed.path));
    if (ImGui::Button("Open")) {
        loadPath(ed);
    }
    ImGui::SameLine();
    if (ImGui::Button("Save")) {
        savePath(ed);
    }
    ImGui::SameLine();
    if (ImGui::Button("Undo")) {
        doUndo(ed);
    }
    ImGui::SameLine();
    if (ImGui::Button("Redo")) {
        doRedo(ed);
    }
    ImGui::Separator();
    ImGui::InputInt("Width", &ed.newW);
    ImGui::InputInt("Height", &ed.newH);
    if (ed.newW * ed.newH > kRamWarn) {
        ImGui::TextColored(ImVec4(1, 0.6f, 0.2f, 1), "Large maps use a lot of RAM on the server.");
    }
    if (ImGui::Button("New map")) {
        newMap(ed, ed.newW, ed.newH);
    }
    ImGui::Separator();
    const char *tools[] = {"Raise", "Lower", "Set height", "Smooth", "Flatten", "Paint material", "Set spawn", "Paint fishing habitat"};
    int t = int(ed.tool);
    if (ImGui::Combo("Tool", &t, tools, IM_ARRAYSIZE(tools))) {
        ed.tool = Tool(t);
    }
    ImGui::SliderFloat("Radius", &ed.radius, 1.0f, 40.0f);
    ImGui::SliderFloat("Strength", &ed.strength, 0.05f, 1.0f);
    float targetM = heightToM(int32_t(ed.targetHeight));
    if (ImGui::SliderFloat("Target height m", &targetM, heightToM(kMinH), heightToM(kMaxH))) {
        ed.targetHeight = heightFromM(targetM);
    }
    ImGui::Combo("Material", &ed.paintMat, kMatNames, 6);
    ImGui::Checkbox("Material overlay", &ed.showMaterial);
    ImGui::Checkbox("Water tint", &ed.showWater);
    const char* habitats[]={"Unclassified","River","Lake","Sea"};
    ImGui::Combo("Fishing habitat",&ed.paintHabitat,habitats,4);
    if(ImGui::Checkbox("Habitat overlay",&ed.showHabitat))ed.dirtyTex=true;
    if(ImGui::Button("Classify fishing water")){classifyFishingMap(ed.map);ed.dirty=ed.dirtyTex=true;}
    ImGui::SliderFloat("Zoom", &ed.zoom, 0.1f, 16.0f);
    ImGui::SameLine();
    if (ImGui::Button("Fit")) {
        ed.fitPending = true;
    }
    ImGui::Text("Size %u x %u  spawn (%.1f, %.1f)", ed.map.width, ed.map.height, ed.map.spawnX, ed.map.spawnY);
    ImGui::TextWrapped("%s", ed.status);
    ImGui::End();

    ImGui::SetNextWindowPos(ImVec2(8, 536), ImGuiCond_FirstUseEver);
    ImGui::SetNextWindowSize(ImVec2(340, 420), ImGuiCond_FirstUseEver);
    ImGui::Begin("Generate");
    int seed = int(ed.gen.seed);
    if (ImGui::InputInt("Seed", &seed)) {
        ed.gen.seed = uint32_t(std::max(0, seed));
    }
    ImGui::SeparatorText("Land");
    ImGui::SliderFloat("Plains height m", &ed.gen.landHeight, 2.0f, 80.0f);
    ImGui::SliderFloat("Mountains m", &ed.gen.mountainAmp, 0.0f, 8000.0f);
    ImGui::SliderFloat("Hills m", &ed.gen.hillAmp, 0.0f, 600.0f);
    ImGui::SliderFloat("Roughness", &ed.gen.roughness, 0.0f, 1.0f);
    ImGui::SliderFloat("Feature scale", &ed.gen.featureScale, 0.4f, 2.4f);
    ImGui::SliderFloat("Coast", &ed.gen.coast, 0.0f, 1.0f);
    ImGui::SliderFloat("Warp", &ed.gen.warp, 0.0f, 0.8f);
    ImGui::SeparatorText("Water");
    ImGui::SliderInt("Rivers", &ed.gen.riverCount, 0, 24);
    if (ImGui::IsItemHovered()) ImGui::SetTooltip("Adds connected lowland rivers; available routes depend on terrain.");
    ImGui::SliderInt("Lakes", &ed.gen.lakeCount, 0, 16);
    ImGui::SeparatorText("Climate");
    ImGui::SliderFloat("Desert", &ed.gen.desert, 0.0f, 1.0f);
    ImGui::SliderInt("Soil min steps", &ed.gen.soilMin, 0, 40);
    ImGui::SliderInt("Soil max steps", &ed.gen.soilMax, 0, 40);
    if (ed.gen.soilMax < ed.gen.soilMin) {
        ed.gen.soilMax = ed.gen.soilMin;
    }
    if (ImGui::Button("Fill from generate")) {
        pushUndo(ed);
        generateMap(ed.map, ed.gen);
        int wet = 0;
        for (const Corner &c : ed.map.corners) {
            if (c.height < kWaterH) {
                ++wet;
            }
        }
        const float pct = ed.map.corners.empty() ? 0.0f : 100.0f * float(wet) / float(ed.map.corners.size());
        std::snprintf(ed.status, sizeof(ed.status), "Generated. %.0f%% water, spawn (%.0f, %.0f).", pct,
                      ed.map.spawnX, ed.map.spawnY);
        ed.dirtyTex = true;
        ed.dirty = true;
        ed.fitPending = true;
    }
    ImGui::End();

    ImGui::SetNextWindowPos(ImVec2(356, 8), ImGuiCond_FirstUseEver);
    ImGui::SetNextWindowSize(ImVec2(1036, 884), ImGuiCond_FirstUseEver);
    ImGui::SetNextWindowSizeConstraints(ImVec2(480, 360), ImVec2(FLT_MAX, FLT_MAX));
    ImGui::SetNextWindowCollapsed(false, ImGuiCond_Appearing);
    ImGui::Begin("Map");
    ImVec2 avail = ImGui::GetContentRegionAvail();
    if (avail.x < 64.0f) {
        avail.x = 800.0f;
    }
    if (avail.y < 64.0f) {
        avail.y = 600.0f;
    }
    if (ed.fitPending) {
        fitMap(ed, avail);
    }
    ImGui::InvisibleButton("canvas", avail);
    const ImVec2 origin = ImGui::GetItemRectMin();
    ImDrawList *dl = ImGui::GetWindowDrawList();
    if (ed.tex) {
        const ImVec2 img0(origin.x + ed.pan.x, origin.y + ed.pan.y);
        const ImVec2 img1(img0.x + float(ed.texW) * ed.zoom, img0.y + float(ed.texH) * ed.zoom);
        dl->AddImage((ImTextureID)(intptr_t)ed.tex, img0, img1);
        const float sx = origin.x + ed.pan.x + ed.map.spawnX * ed.zoom;
        const float sy = origin.y + ed.pan.y + (float(ed.texH - 1) - ed.map.spawnY) * ed.zoom;
        dl->AddCircle(ImVec2(sx, sy), 6.0f, IM_COL32(255, 40, 40, 255), 16, 2.0f);
        dl->AddCircleFilled(ImVec2(sx, sy), 3.0f, IM_COL32(255, 80, 80, 220));
    }
    ImGuiIO &io = ImGui::GetIO();
    if (ImGui::IsItemHovered()) {
        if (io.MouseWheel != 0.0f) {
            const float old = ed.zoom;
            ed.zoom = std::clamp(ed.zoom * (io.MouseWheel > 0 ? 1.15f : 1.0f / 1.15f), 0.1f, 32.0f);
            const ImVec2 m = io.MousePos;
            ed.pan.x = m.x - origin.x - (m.x - origin.x - ed.pan.x) * (ed.zoom / old);
            ed.pan.y = m.y - origin.y - (m.y - origin.y - ed.pan.y) * (ed.zoom / old);
        }
        if (ImGui::IsMouseDown(ImGuiMouseButton_Middle) || (ImGui::IsMouseDown(ImGuiMouseButton_Left) && io.KeyAlt)) {
            ed.pan.x += io.MouseDelta.x;
            ed.pan.y += io.MouseDelta.y;
        }
        const float mx = (io.MousePos.x - origin.x - ed.pan.x) / ed.zoom;
        const float myImg = (io.MousePos.y - origin.y - ed.pan.y) / ed.zoom;
        const int cx = int(std::floor(mx + 0.5f));
        const int cy = int(std::floor(float(ed.texH - 1) - myImg + 0.5f));
        if (cx >= 0 && cy >= 0 && cx < ed.map.cornerW() && cy < ed.map.cornerH()) {
            const Corner &c = ed.map.at(cx, cy);
            ImGui::SetTooltip("(%d, %d) %.1f m  rock %.1f m  %s", cx, cy, heightToM(c.height),
                              heightToM(c.rock), kMatNames[c.material]);
            if (ImGui::IsMouseDown(ImGuiMouseButton_Left) && !io.KeyAlt) {
                if (ed.tool == Tool::Spawn) {
                    if (ImGui::IsMouseClicked(ImGuiMouseButton_Left)) {
                        pushUndo(ed);
                    }
                    ed.map.spawnX = std::clamp(mx, 0.05f, float(ed.map.width) - 0.05f);
                    ed.map.spawnY = std::clamp(float(ed.texH - 1) - myImg, 0.05f, float(ed.map.height) - 0.05f);
                    ed.dirty = true;
                } else {
                    if (!ed.strokeActive) {
                        pushUndo(ed);
                        ed.strokeActive = true;
                        ed.flattenH = c.height;
                    }
                    applyBrush(ed, cx, cy);
                }
            }
        }
    }
    if (!ImGui::IsMouseDown(ImGuiMouseButton_Left)) {
        ed.strokeActive = false;
    }
    ImGui::End();
}

} // namespace

int main(int argc, char **argv) {
    auto printStats = [](const YMap &m) {
        int wet = 0;
        int matN[6] = {};
        int32_t mn = kMaxH;
        int32_t mx = kMinH;
        for (const Corner &c : m.corners) {
            mn = std::min(mn, c.height);
            mx = std::max(mx, c.height);
            if (c.height < kWaterH) {
                ++wet;
            }
            if (c.material < 6) {
                ++matN[c.material];
            }
        }
        const float n = std::max(1.0f, float(m.corners.size()));
        const int sx = std::clamp(int(m.spawnX), 0, int(m.cornerW()) - 1);
        const int sy = std::clamp(int(m.spawnY), 0, int(m.cornerH()) - 1);
        std::printf("%u x %u  height %.0f..%.0f m  water %.1f%%  spawn %.1f %.1f (%.1f m)\n", m.width, m.height,
                    heightToM(mn), heightToM(mx), 100.0f * float(wet) / n, m.spawnX, m.spawnY,
                    heightToM(m.at(sx, sy).height));
        std::printf("  grass %.1f%% dirt %.1f%% sand %.1f%% peat %.1f%% rock %.1f%% clay %.1f%%  trees %zu\n",
                    100.0f * float(matN[0]) / n, 100.0f * float(matN[1]) / n, 100.0f * float(matN[2]) / n,
                    100.0f * float(matN[3]) / n, 100.0f * float(matN[4]) / n, 100.0f * float(matN[5]) / n, m.trees.size());
    };

    if (argc >= 3 && std::strcmp(argv[1], "--check") == 0) {
        YMap m;
        const std::string err = ymapLoad(argv[2], m);
        if (!err.empty()) {
            std::fprintf(stderr, "%s\n", err.c_str());
            return 1;
        }
        printStats(m);
        return 0;
    }

    if (argc >= 2 && std::strcmp(argv[1], "--generate-check") == 0) {
        YMap m;
        m.resize(128, 128);
        GenParams p;
        p.seed = argc > 2 ? uint32_t(std::max(0, std::atoi(argv[2]))) : 1u;
        generateMap(m, p);
        int32_t mn = kMaxH;
        int32_t mx = kMinH;
        for (const Corner &c : m.corners) {
            if (c.height < kMinH || c.height > kMaxH || c.rock < kMinH || c.rock > kMaxH || c.rock > c.height ||
                c.material > 5) {
                std::fprintf(stderr, "invalid corner\n");
                return 1;
            }
            mn = std::min(mn, c.height);
            mx = std::max(mx, c.height);
        }
        if (mx - mn < 80) {
            std::fprintf(stderr, "too flat (%.0f..%.0f m)\n", heightToM(mn), heightToM(mx));
            return 1;
        }
        const Corner &spawn = m.at(int(m.spawnX), int(m.spawnY));
        if (spawn.height < kWaterH) {
            std::fprintf(stderr, "spawn in water\n");
            return 1;
        }
        const int cw = m.cornerW();
        const int ch = m.cornerH();
        for (int x = 0; x < cw; ++x) {
            if (m.at(x, 0).height >= kWaterH || m.at(x, ch - 1).height >= kWaterH) {
                std::fprintf(stderr, "dry map edge\n");
                return 1;
            }
        }
        for (int y = 0; y < ch; ++y) {
            if (m.at(0, y).height >= kWaterH || m.at(cw - 1, y).height >= kWaterH) {
                std::fprintf(stderr, "dry map edge\n");
                return 1;
            }
        }
        if (m.trees.empty()) {
            std::fprintf(stderr, "no trees\n");
            return 1;
        }
        std::unordered_set<uint32_t> treeTiles;
        treeTiles.reserve(m.trees.size());
        for (const MapTree &t : m.trees) {
            const uint32_t key = (uint32_t(t.tileX) << 16) | uint32_t(t.tileY);
            if (!treeTiles.insert(key).second) {
                std::fprintf(stderr, "two trees on one tile\n");
                return 1;
            }
        }
        printStats(m);
        return 0;
    }

    if (argc >= 3 && std::strcmp(argv[1], "--generate") == 0) {
        int w = 512;
        int h = 512;
        uint32_t seed = 1;
        if (argc > 3) {
            w = std::max(1, std::atoi(argv[3]));
        }
        if (argc > 4) {
            h = std::max(1, std::atoi(argv[4]));
        }
        if (argc > 5) {
            seed = uint32_t(std::max(0, std::atoi(argv[5])));
        }
        YMap m;
        m.resize(uint16_t(std::min(65535, w)), uint16_t(std::min(65535, h)));
        GenParams p;
        p.seed = seed;
        generateMap(m, p);
        const std::string err = ymapSave(argv[2], m);
        if (!err.empty()) {
            std::fprintf(stderr, "%s\n", err.c_str());
            return 1;
        }
        printStats(m);
        return 0;
    }

    if (SDL_Init(SDL_INIT_VIDEO | SDL_INIT_TIMER) != 0) {
        std::fprintf(stderr, "SDL_Init: %s\n", SDL_GetError());
        return 1;
    }
    SDL_Window *win = SDL_CreateWindow(
        "Yonder Map Editor",
        SDL_WINDOWPOS_CENTERED, SDL_WINDOWPOS_CENTERED,
        1400, 900,
        SDL_WINDOW_RESIZABLE | SDL_WINDOW_ALLOW_HIGHDPI
    );
    SDL_Renderer *ren = SDL_CreateRenderer(win, -1, SDL_RENDERER_ACCELERATED | SDL_RENDERER_PRESENTVSYNC);
    if (!win || !ren) {
        std::fprintf(stderr, "SDL window: %s\n", SDL_GetError());
        return 1;
    }

    IMGUI_CHECKVERSION();
    ImGui::CreateContext();
    ImGui::GetIO().IniFilename = "yonder_map_editor.ini";
    ImGui::StyleColorsDark();
    ImGui_ImplSDL2_InitForSDLRenderer(win, ren);
    ImGui_ImplSDLRenderer2_Init(ren);

    Editor ed;
    const std::string def = findDefaultPath();
    std::snprintf(ed.path, sizeof(ed.path), "%s", def.c_str());
    if (argc > 1) {
        std::snprintf(ed.path, sizeof(ed.path), "%s", argv[1]);
        loadPath(ed);
        ed.undo.clear();
    } else {
        YMap loaded;
        if (ymapLoad(ed.path, loaded).empty()) {
            ed.map = std::move(loaded);
            ed.dirtyTex = true;
            ed.fitPending = true;
            setStatus(ed, "Opened default map.");
        } else {
            ed.map.resize(512, 512);
            generateMap(ed.map, ed.gen);
            ed.dirtyTex = true;
            ed.fitPending = true;
            setStatus(ed, "Generated a 512x512 starting map.");
        }
    }

    bool running = true;
    while (running) {
        SDL_Event e;
        while (SDL_PollEvent(&e)) {
            ImGui_ImplSDL2_ProcessEvent(&e);
            if (e.type == SDL_QUIT) {
                running = false;
            }
        }
        ImGui_ImplSDLRenderer2_NewFrame();
        ImGui_ImplSDL2_NewFrame();
        ImGui::NewFrame();
        drawUi(ed, ren);
        ImGui::Render();
        const ImGuiIO &io = ImGui::GetIO();
        SDL_RenderSetScale(ren, io.DisplayFramebufferScale.x, io.DisplayFramebufferScale.y);
        SDL_SetRenderDrawColor(ren, 20, 22, 28, 255);
        SDL_RenderClear(ren);
        ImGui_ImplSDLRenderer2_RenderDrawData(ImGui::GetDrawData(), ren);
        SDL_RenderPresent(ren);
    }

    if (ed.tex) {
        SDL_DestroyTexture(ed.tex);
    }
    ImGui_ImplSDLRenderer2_Shutdown();
    ImGui_ImplSDL2_Shutdown();
    ImGui::DestroyContext();
    SDL_DestroyRenderer(ren);
    SDL_DestroyWindow(win);
    SDL_Quit();
    return 0;
}
