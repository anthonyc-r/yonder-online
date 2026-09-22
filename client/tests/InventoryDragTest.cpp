#include "Hud.h"
#include <imgui_internal.h>
#include <algorithm>
#include <iostream>
#include <stdexcept>
#include <utility>

static void require(bool value, const char* message) {
    if (!value) throw std::runtime_error(message);
}

// Exercise actual ImGui mouse gestures without a GPU, network or saved layout.
int main() {
    ImGui::CreateContext();
    auto& io = ImGui::GetIO();
    io.IniFilename = nullptr;
    io.DisplaySize = ImVec2(1280, 900);
    unsigned char* pixels; int width, height;
    io.Fonts->GetTexDataAsRGBA32(&pixels, &width, &height);
    yonder::Hud hud;
    std::vector<yonder::InvItem> items = {
        {101, yonder::ItemType::Stick}, {202, yonder::ItemType::Rock}
    };
    hud.inventory = &items;
    std::vector<std::pair<uint8_t, yonder::EntityId>> commands;
    yonder::HudCallbacks cb;
    cb.combatCommand = [&](uint8_t op, yonder::EntityId id) { commands.emplace_back(op, id); };
    uint8_t woundPart = 255; uint32_t woundIndex = 999;
    cb.queryWoundContext = [&](uint8_t part, uint32_t wound) { woundPart = part; woundIndex = wound; };
    bool capture = false;
    std::string rendered;
    auto frame = [&](ImVec2 mouse, bool down) {
        io.DeltaTime = 1.f / 60.f;
        io.AddMousePosEvent(mouse.x, mouse.y);
        io.AddMouseButtonEvent(0, down);
        ImGui::NewFrame();
        if (capture) ImGui::LogToBuffer(0);
        hud.draw(cb);
        if (capture) {
            rendered = ImGui::GetCurrentContext()->LogBuffer.c_str();
            ImGui::LogFinish();
        }
        ImGui::Render();
    };
    frame(ImVec2(0, 0), false);
    frame(ImVec2(0, 0), false);
    auto* window = ImGui::FindWindowByName("Inventory");
    require(window != nullptr, "Inventory window missing");
    const auto& style = ImGui::GetStyle();
    const float line = ImGui::GetFontSize() + style.ItemSpacing.y;
    const float x = window->Pos.x + style.WindowPadding.x + style.IndentSpacing + 40;
    const float contentY = window->Pos.y + window->TitleBarHeight + style.WindowPadding.y;
    const float instructionHeight = ImGui::CalcTextSize(
        "Drag equipment onto its body part. Drag back to inventory to put away.",
        nullptr, false, window->Size.x - 2 * style.WindowPadding.x).y;
    const float bodyY = contentY + instructionHeight + style.ItemSpacing.y + 2*line + ImGui::GetFontSize() / 2;
    const ImVec2 head(x, bodyY + line), left(x, bodyY + 5 * line);
    auto right = [&]() { return ImVec2(x, bodyY + (6 + (hud.combat.offHand ? 1 : 0)) * line); };
    auto bag = [&]() { return ImVec2(x, bodyY + (11 + (hud.combat.offHand ? 1 : 0) + (hud.combat.mainHand ? 1 : 0)) * line); };
    auto first = [&]() { return ImVec2(x, bag().y + line); };
    auto child = [&](ImVec2 part) { return ImVec2(part.x + style.IndentSpacing, part.y + line); };
    auto checkContents = [&](bool held, size_t count, const char* weight) {
        capture = true;
        frame(ImVec2(0, 0), false);
        capture = false;
        const auto root = rendered.find("inventory  (" + std::to_string(count) + ")  " + weight + " kg");
        const auto item = rendered.find("stick  QL");
        require(root != std::string::npos, "Inventory count/weight includes body contents");
        require(item != std::string::npos && ((item < root) == held), "Item is in the wrong container");
        require(rendered.find("stick  QL", item + 1) == std::string::npos, "Item appears in both body and inventory");
    };
    auto start = [&](ImVec2 source) {
        frame(source, false);
        frame(source, true);
        frame(ImVec2(source.x + 12, source.y), true);
        require(ImGui::GetDragDropPayload() != nullptr, "Item did not start dragging");
    };
    auto drop = [&](ImVec2 target) {
        frame(target, true);
        frame(target, true);
        frame(target, false);
        frame(target, false);
    };
    auto expect = [&](uint8_t op, yonder::EntityId id) {
        require(commands.size() == 1 && commands.back() == std::make_pair(op, id), "Unexpected equipment command");
        commands.clear();
    };
    frame(first(), false);
    require(hud.hoverTarget.kind == 6 && hud.hoverTarget.id == 101, "Inventory hover target missing");
    frame(ImVec2(0, 0), false);
    require(hud.hoverTarget.kind == 0, "Inventory hover target remained after leaving item");
    start(first()); drop(right()); expect(7, 101);
    require(hud.combat.mainHand == 0, "Equipment changed before server confirmation");
    hud.combat.mainHand = 101;
    frame(first(), false);
    checkContents(true, 1, "0.20");
    start(first()); drop(right()); expect(7, 202); // The first visible bag item is still server index 1.
    start(child(right())); drop(left); expect(8, 101);
    hud.combat.mainHand = 0; hud.combat.offHand = 101;
    frame(first(), false);
    checkContents(true, 1, "0.20");
    start(child(left)); drop(bag()); expect(8, 0);
    hud.combat.offHand = 0;
    frame(first(), false);
    checkContents(false, 2, "0.40");
    start(first()); drop(head);
    require(commands.empty(), "Invalid body part accepted an ordinary item");
    start(first());
    std::reverse(items.begin(), items.end());
    drop(left); expect(8, 101);
    start(first());
    items.erase(items.begin());
    drop(right());
    require(commands.empty(), "Removed item accepted during a drag");
    items[0].damage = 100;
    start(first()); drop(right());
    require(commands.empty(), "Broken item accepted during a drag");
    items[0].damage = 0;
    items = {{303,yonder::ItemType(266)},{404,yonder::ItemType::Stick}};
    start(first());drop(left);expect(13,303);
    require(hud.equipment.worn[4].id==0,"Wearable changed before commit");
    hud.equipment.worn[4]=items[0];hud.combat.offHand=404;
    capture=true;frame(ImVec2(0,0),false);capture=false;
    require(rendered.find("left hand  (2)")!=std::string::npos,"Glove and held tool cannot coexist");
    const auto glove=rendered.find("leather left hand  QL");
    require(glove!=std::string::npos && rendered.find("leather left hand  QL",glove+1)==std::string::npos,"Wearable duplicated in bag");
    // A worn child adds an item row and a protection row, before the held tool.
    const ImVec2 dressedBag(x,bodyY+14*line);
    start(child(left));drop(dressedBag);expect(13,0);
    hud.equipment={};hud.combat.offHand=0;items={{101,yonder::ItemType::Stick}};
    frame(ImVec2(0,0),false);
    hud.condition.damage[0] = 4;
    hud.condition.wounds[0].push_back({yonder::WoundType::Bite, 4});
    frame(head, false);
    frame(head, true); frame(head, false);
    const ImVec2 wound = child(head);
    frame(wound, false);
    require(hud.hoverTarget.kind == 8 && hud.hoverTarget.x == 0 && hud.hoverTarget.id == 0,
            "Wound hover target missing");
    io.AddMouseButtonEvent(1, true); frame(wound, false);
    io.AddMouseButtonEvent(1, false); frame(wound, false);
    require(woundPart == 0 && woundIndex == 0, "Wound context no longer works");
    hud.containerOpen = true;
    hud.containerTitle = "Loot";
    hud.containerItems = &items;
    frame(ImVec2(0, 0), false);
    auto* container = ImGui::FindWindowByName("Loot");
    require(container != nullptr, "Container window missing");
    const ImVec2 loot(container->Pos.x + style.WindowPadding.x + 40,
                      container->Pos.y + container->TitleBarHeight + style.WindowPadding.y + ImGui::GetFontSize() / 2);
    frame(loot, false);
    require(hud.hoverTarget.kind == 9 && hud.hoverTarget.id == items[0].id, "Container hover target missing");
    hud.containerOpen = false;
    hud.condition = {};
    items = {{303, yonder::ItemType(228)}};
    items[0].weight = 3.f;
    std::vector<yonder::InvItem> water = {{404, yonder::ItemType::Water}};
    water[0].weight = 1.f; water[0].quality = 72.f;
    int opens = 0, activations = 0;
    cb.openInvContainer = [&](yonder::EntityId id) { require(id == 303, "Wrong container opened"); ++opens; };
    cb.selectSlot = [&](uint8_t) { ++activations; };
    frame(ImVec2(0, 0), false);
    const ImVec2 toggle(first().x - 40 + ImGui::CalcTextSize("+").x / 2 + style.FramePadding.x, first().y);
    frame(toggle, false); frame(toggle, true); frame(toggle, false);
    require(opens == 1 && activations == 0 && hud.inlineContainerExpanded, "Plus did not expand without activating");
    capture = true; frame(ImVec2(0, 0), false); capture = false;
    require(rendered.find("Loading contents...") != std::string::npos, "Missing loading state");
    hud.containerId = 303; hud.containerOpen = true;
    hud.containerTitle = "Watering can"; hud.containerItems = &water;
    capture = true; frame(ImVec2(0, 0), false); capture = false;
    require(rendered.find("water  QL 72.0  dmg 0  1.00kg  (1.00 L)") != std::string::npos,
            "Expanded water lacks quality, weight or volume");
    require(ImGui::FindWindowByName("Watering can") == nullptr, "Inline contents also opened a separate window");
    const ImVec2 waterRow(first().x + style.IndentSpacing, first().y + line);
    frame(waterRow, false);
    require(hud.hoverTarget.kind == 9 && hud.hoverTarget.id == 404, "Inline water hover target missing");
    int waterActivations = 0;
    cb.activateContainedWater = [&](yonder::EntityId id) { require(id == 404, "Activated wrong water"); ++waterActivations; };
    frame(waterRow, true); frame(waterRow, false);
    frame(waterRow, true); frame(waterRow, false);
    require(waterActivations == 1, "Double-click did not activate contained water");
    require(hud.activeWaterItem == 0, "Water activated before server confirmation");
    hud.activeWaterContainer = 303; hud.activeWaterItem = 404;
    capture = true; frame(ImVec2(0, 0), false); capture = false;
    require(rendered.find("1.00 L)  active") != std::string::npos, "Active contained water not marked");
    yonder::EntityId contextItem = 0;
    cb.queryContainedContext = [&](yonder::EntityId id) { contextItem = id; };
    frame(waterRow, false);
    io.AddMouseButtonEvent(1, true); frame(waterRow, false);
    io.AddMouseButtonEvent(1, false); frame(waterRow, false);
    require(contextItem == 404, "Inline water context missing");
    water[0].weight = .9f;
    capture = true; frame(ImVec2(0, 0), false); capture = false;
    require(rendered.find("0.90kg  (0.90 L)") != std::string::npos, "Inline contents did not refresh");
    frame(toggle, false); frame(toggle, true); frame(toggle, false);
    capture = true; frame(ImVec2(0, 0), false); capture = false;
    require(!hud.inlineContainerExpanded && rendered.find("water  QL") == std::string::npos,
            "Minus did not collapse contents");
    frame(toggle, false); frame(toggle, true); frame(toggle, false);
    require(opens == 2, "Reopening did not refresh contents");
    water.clear();
    capture = true; frame(ImVec2(0, 0), false); capture = false;
    require(rendered.find("Empty") != std::string::npos, "Empty expanded container missing");
    items.clear(); frame(ImVec2(0, 0), false);
    require(hud.inlineContainerId == 0 && !hud.containerOpen, "Removed container left contents open");
    // Real gestures into the two-party offer, plus both confirmation gates.
    items={{505,yonder::ItemType(307)}};
    hud.tradeVisible=true;hud.trade.id=77;hud.trade.revision=3;hud.trade.peer="Reader";
    struct TradeCommand {uint8_t op;yonder::EntityId id;uint32_t revision;yonder::EntityId item;};
    std::vector<TradeCommand> trades;
    cb.tradeCommand=[&](uint8_t op,yonder::EntityId id,uint32_t rev,yonder::EntityId item,uint32_t){trades.push_back({op,id,rev,item});};
    frame(ImVec2(0,0),false);
    ImGui::SetWindowPos("Trade",ImVec2(20,30));frame(ImVec2(0,0),false);
    auto* tradeWindow=ImGui::FindWindowByName("Trade");
    const float tradeY=tradeWindow->Pos.y+tradeWindow->TitleBarHeight+style.WindowPadding.y;
    const ImVec2 offer(tradeWindow->Pos.x+90,tradeY+line+ImGui::GetFrameHeightWithSpacing()+ImGui::GetFontSize()+3*style.CellPadding.y+20);
    start(first());drop(offer);
    require(trades.size()==1 && trades[0].op==1 && trades[0].item==505 && trades[0].revision==3,"Trade drop did not retain item identity/revision");
    trades.clear();
    auto* table=ImGui::TableFindByID(tradeWindow->GetID("offers"));
    require(table!=nullptr,"Trade offers table missing");
    const float controlsY=table->OuterRect.Max.y+style.ItemSpacing.y+ImGui::GetFrameHeight()/2;
    const ImVec2 finalize(tradeWindow->Pos.x+style.WindowPadding.x+8,controlsY);
    const ImVec2 accept(tradeWindow->Pos.x+style.WindowPadding.x+ImGui::GetFrameHeight()+style.ItemInnerSpacing.x+ImGui::CalcTextSize("Finalize").x+style.ItemSpacing.x+18,controlsY);
    auto click=[&](ImVec2 p){frame(p,false);frame(p,true);frame(p,false);};
    click(accept);require(trades.empty(),"Accept enabled before both finalize checks");
    click(finalize);require(trades.size()==1 && trades[0].op==3,"Finalize checkbox did not send command");trades.clear();
    hud.trade.own.finalized=true;frame(ImVec2(0,0),false);
    click(accept);require(trades.empty(),"One player's finalize enabled Accept");
    hud.trade.other.finalized=true;frame(ImVec2(0,0),false);
    start(first());drop(offer);require(trades.empty(),"Frozen offer accepted a dragged item");
    click(accept);require(trades.size()==1 && trades[0].op==4,"Both finalize checks did not enable Accept");trades.clear();
    hud.trade.own.accepted=true;frame(ImVec2(0,0),false);
    click(accept);require(trades.empty(),"Repeated acceptance was enabled");
    hud.tradeVisible=false;
    int confirmations = 0;
    cb.respawn = [&]() { ++confirmations; hud.respawnPending = true; };
    hud.deathVisible = true;
    frame(ImVec2(0, 0), false);
    frame(ImVec2(0, 0), false);
    auto* death = ImGui::FindWindowByName("You died");
    require(death && (death->Flags & ImGuiWindowFlags_Modal), "Death window is not modal");
    require((ImGui::GetTopMostPopupModal() != nullptr), "Death popup missing");
    const ImVec2 ok(death->Pos.x + death->Size.x / 2,
                    death->Pos.y + death->Size.y - style.WindowPadding.y - ImGui::GetFrameHeight() / 2);
    frame(ok, false); frame(ok, true); frame(ok, false);
    require(confirmations == 1 && hud.respawnPending, "OK did not confirm respawn");
    frame(ok, true); frame(ok, false);
    require(confirmations == 1, "Pending OK allowed double confirmation");
    hud.deathVisible = hud.respawnPending = false;
    frame(ImVec2(0, 0), false);
    require(!(ImGui::GetTopMostPopupModal() != nullptr), "Respawn did not close the modal");
    hud.deathVisible = true;
    frame(ImVec2(0, 0), false);
    require((ImGui::GetTopMostPopupModal() != nullptr), "Subsequent death did not reopen the modal");
    std::string user, pass; hud.user = &user; hud.pass = &pass;
    hud.deathVisible = false; hud.loginVisible = true;
    frame(ImVec2(0, 0), false);
    require(!(ImGui::GetTopMostPopupModal() != nullptr), "Login left a blocking death modal");
    ImGui::DestroyContext();
    std::cout << "PASS inventory drag/drop, hand movement, put away, invalid drops, stable IDs, wound context and trade confirmation gates\n";
}
