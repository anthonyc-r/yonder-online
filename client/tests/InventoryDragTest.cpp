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
    // The heat marker has its own tooltip and respects the material's threshold.
    const float heatOffset = ImGui::CalcTextSize("stick  QL 1.0  dmg 0  0.20kg").x + style.ItemSpacing.x + 6;
    const ImVec2 heatDot(first().x-40+heatOffset,first().y);
    items[0].temperature=699.5f; items[0].workingTemperature=700;
    frame(heatDot,false);
    capture=true; frame(heatDot,false); capture=false;
    require(rendered.find("Heat: 699 C")!=std::string::npos && rendered.find("Too cool to work (needs 700 C)")!=std::string::npos,
            "Heated inventory item does not explain its working threshold");
    items[0].temperature=700;
    capture=true; frame(heatDot,false); capture=false;
    require(rendered.find("Hot enough to work (needs 700 C)")!=std::string::npos,"Metal is not ready at its working threshold");
    items[0].temperature=20;
    capture=true; frame(heatDot,false); capture=false;
    require(rendered.find("Heat:")==std::string::npos,"Ambient item still displays a heat tooltip");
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
    items[0].temperature=500; items[0].workingTemperature=500;
    const ImVec2 containerHeat(loot.x-40+heatOffset,loot.y);
    frame(containerHeat,false);
    capture=true; frame(containerHeat,false); capture=false;
    require(rendered.find("Heat: 500 C")!=std::string::npos && rendered.find("Hot enough to work (needs 500 C)")!=std::string::npos,
            "Container heat tooltip missing");
    items[0].temperature=20; items[0].workingTemperature=0;
    // Ordinary storage uses real drag gestures, independent of activation.
    hud.condition = {};
    hud.containerId = 900;
    std::vector<yonder::InvItem> stored;
    hud.containerItems = &stored;
    struct Transfer { uint8_t op; yonder::EntityId container,item; };
    std::vector<Transfer> transfers;
    cb.containerCommand = [&](uint8_t op,yonder::EntityId cid,yonder::EntityId id) { transfers.push_back({op,cid,id}); };
    frame(ImVec2(0,0),false);
    const ImVec2 storageSpace(loot.x,loot.y+3*line);
    start(first());drop(storageSpace);
    require(transfers.size()==1 && transfers[0].op==1 && transfers[0].container==900 && transfers[0].item==101,
            "Empty container did not accept the dragged item");
    require(stored.empty() && items.size()==1,"Storage changed before server confirmation");
    transfers.clear();stored={{707,yonder::ItemType::Rock}};
    frame(ImVec2(0,0),false);
    start(loot);drop(bag());
    require(transfers.size()==1 && transfers[0].op==2 && transfers[0].container==900 && transfers[0].item==707,
            "Contained item did not drag back into inventory");
    transfers.clear();
    start(loot);stored.clear();drop(bag());
    require(transfers.empty(),"Removed content accepted during a drag");
    start(first());items.clear();drop(storageSpace);
    require(transfers.empty(),"Removed inventory item accepted during a storage drag");
    items={{101,yonder::ItemType::Stick}};
    hud.containerId=101;
    start(first());drop(storageSpace);
    require(transfers.empty(),"A container accepted itself");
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
    const ImVec2 toggle(first().x - 40 - style.IndentSpacing + style.FramePadding.x + ImGui::GetFontSize()/2, first().y);
    frame(toggle, false); frame(toggle, true); frame(toggle, false);
    require(opens == 1 && activations == 0 && hud.inlineContainerExpanded, "Chevron did not expand without activating");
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
            "Chevron did not collapse contents");
    frame(toggle, false); frame(toggle, true); frame(toggle, false);
    require(opens == 2, "Reopening did not refresh contents");
    hud.containerOpen = true; // Server confirms the reopened view.
    // Drag actual contained fluid onto a closed pen, without taking it out first.
    struct Pour {yonder::EntityId source,target;yonder::ItemType fluid;};
    std::vector<Pour> pours;
    cb.pourFluid=[&](yonder::EntityId source,yonder::EntityId target,yonder::ItemType fluid){pours.push_back({source,target,fluid});};
    items.push_back({606,yonder::ItemType(312)});
    frame(ImVec2(0,0),false);
    start(waterRow);drop(ImVec2(first().x,first().y+2*line));
    require(pours.size()==1 && pours[0].source==303 && pours[0].target==606 && pours[0].fluid==yonder::ItemType::Water,"Fluid drag did not pour into closed pen");
    // Pen ink is itself a draggable content row, including the last microlitre.
    hud.inlineContainerId=606;hud.containerId=606;hud.containerTitle="Fountain pen";
    hud.activeWaterContainer=0;hud.activeWaterItem=0;
    water={{0,yonder::ItemType(308)}};water[0].weight=.000001f;water[0].fluidMicrolitres=1;
    capture=true;frame(ImVec2(0,0),false);capture=false;
    require(rendered.find("0.001 mL")!=std::string::npos,"Last microlitre of pen ink rounded away");
    start(ImVec2(waterRow.x,first().y+2*line));drop(first());
    require(pours.size()==2 && pours[1].source==606 && pours[1].target==303 && uint16_t(pours[1].fluid)==308,"Pen ink did not drag back to a fluid container");
    items.pop_back();hud.inlineContainerId=303;hud.containerId=303;
    water.clear();
    capture = true; frame(ImVec2(0, 0), false); capture = false;
    require(rendered.find("Empty") == std::string::npos, "Empty fluid container shows an unnecessary prompt");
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
    // Minimal writing editor: actual text entry and one Finish command.
    struct DocumentCommand {uint8_t op;yonder::EntityId id,aux;std::string text;};
    std::vector<DocumentCommand> documents;
    cb.documentCommand=[&](uint8_t op,yonder::EntityId id,yonder::EntityId aux,const std::string& text){
        documents.push_back({op,id,aux,text});if(op>=1 && op<=3)hud.documentPending=true;
    };
    hud.documentVisible=true;hud.documentReady=true;hud.documentMode=yonder::Hud::DocumentMode::Write;
    hud.documentId=505;hud.documentPen=506;
    frame(ImVec2(0,0),false);ImGui::SetWindowPos("Write",ImVec2(20,30));frame(ImVec2(0,0),false);
    auto* writing=ImGui::FindWindowByName("Write");
    require(writing && writing->Size.x<500,"Writing editor is not compact");
    require(ImGui::FindWindowByName("Writing desk")==nullptr,"Crafting desk still exists");
    const ImVec2 editor(writing->Pos.x+35,writing->Pos.y+writing->TitleBarHeight+style.WindowPadding.y+20);
    click(editor);io.AddInputCharactersUTF8("A short note.");frame(editor,false);
    require(std::string(hud.documentDraft)=="A short note.","Writing editor did not accept typed text");
    io.AddKeyEvent(ImGuiKey_Enter,true);frame(editor,false);
    io.AddKeyEvent(ImGuiKey_Enter,false);frame(editor,false);
    io.AddInputCharactersUTF8("A second line.");frame(editor,false);
    require(std::string(hud.documentDraft)=="A short note.\nA second line.","Enter did not insert a newline in the paper editor");
    require(!hud.chatFocus && documents.empty(),"Enter focused chat or submitted unfinished writing");
    const ImVec2 finish(writing->Pos.x+style.WindowPadding.x+20,writing->Pos.y+writing->Size.y-style.WindowPadding.y-ImGui::GetFontSize()/2);
    click(finish);
    require(documents.size()==1 && documents[0].op==1 && documents[0].id==505 && documents[0].aux==506 && documents[0].text=="A short note.\nA second line.","Finish did not commit the editor's paper/pen/text");
    click(finish);require(documents.size()==1,"Pending writing allowed duplicate submission");
    hud.documentVisible=false;hud.documentPending=false;documents.clear();
    // A modeless context drop slot stays available while the inventory is used.
    hud.documentDropMode=17;hud.copySource=707;hud.copyPage=2;hud.documentDropPosition=ImVec2(20,30);
    frame(ImVec2(0,0),false);frame(ImVec2(0,0),false);
    auto* copy=ImGui::FindWindowByName("##documentDrop");
    require(copy && copy->Size.x<300 && copy->Size.y<150,"Copy drop slot grew into a crafting window");
    const ImVec2 blankSlot(copy->Pos.x+90,copy->Pos.y+copy->Size.y-style.WindowPadding.y-16);
    start(first());drop(blankSlot);
    require(documents.size()==1 && documents[0].op==17 && documents[0].id==707 && documents[0].aux==505 && documents[0].text=="2","Copy drop did not retain source, blank paper and page");
    require(hud.documentDropMode==-1 && !hud.documentVisible,"Copying opened a document editor or left the slot open");
    documents.clear();
    hud.documentVisible=true;hud.documentReady=true;hud.documentMode=yonder::Hud::DocumentMode::Read;hud.documentText="Previously written text";
    capture=true;frame(ImVec2(0,0),false);capture=false;
    require(rendered.find("Previously written text")!=std::string::npos && rendered.find("Make pulp")==std::string::npos && rendered.find("Finish")==std::string::npos,"Read view exposes crafting controls");
    // Auto-resizing must not progressively collapse a fill-width page into a strip.
    for(const char* text:{"Meet me by the gate.","I, Rowan, promise to give the holder of this note no less than 0 copper coins, 1 silver coins and 0 gold coins."}) {
        hud.documentText=text;
        for(int i=0;i<30;++i)frame(ImVec2(0,0),false);
        const auto* reader=ImGui::FindWindowByName("Read");
        require(reader && reader->Size.x>=420*ImGui::GetFontSize()/13.f-1,"Reading a letter or contract collapsed the paper width");
    }
    const auto inventoryPosition=window->Pos;
    io.DisplaySize.x=320;frame(ImVec2(0,0),false);frame(ImVec2(0,0),false);
    require(ImGui::FindWindowByName("Read")->Size.x<=320,"Paper width exceeds a narrow display");
    io.DisplaySize.x=1280;
    ImGui::SetWindowPos("Inventory",inventoryPosition);
    hud.documentMode=yonder::Hud::DocumentMode::Contract;hud.documentPending=false;
    hud.contractKind=0;hud.contractCopper=0;hud.contractSilver=1;hud.contractGold=1001;
    frame(ImVec2(0,0),false);ImGui::SetWindowPos("Form contract",ImVec2(20,30));
    for(int i=0;i<30;++i)frame(ImVec2(0,0),false);
    capture=true;frame(ImVec2(0,0),false);capture=false;
    require(documents.empty(),"Contract editor sent validation before Finish");
    const auto promise=rendered.find("promise to give");
    require(promise!=std::string::npos && rendered.find("promise to give",promise+1)==std::string::npos && rendered.find("Maximum allowance")==std::string::npos,"Contract editor repeats its promise or shows allowance details");
    auto contractFinish=[&](){auto* w=ImGui::FindWindowByName("Form contract");return ImVec2(w->Pos.x+style.WindowPadding.x+20,w->Pos.y+w->Size.y-style.WindowPadding.y-ImGui::GetFontSize()/2);};
    click(contractFinish());
    require(documents.size()==1 && documents[0].op==2 && documents[0].text=="0,1,1001","Client blocked an excessive coin promise instead of submitting it to the server");
    click(contractFinish());require(documents.size()==1,"Pending contract allowed duplicate submission");
    documents.clear();hud.documentPending=false;hud.contractKind=1;hud.documentSample=505;
    hud.contractMinimumQuality=101;hud.contractWeight=10001;
    frame(ImVec2(0,0),false);frame(ImVec2(0,0),false);click(contractFinish());
    require(documents.size()==1 && documents[0].op==3 && documents[0].text=="505,101,10001","Client blocked an excessive item promise instead of submitting it to the server");
    documents.clear();hud.documentPending=false;
    hud.documentVisible=false;
    // Expandable pen and ordinary paper icons share the same inventory column.
    items={{606,yonder::ItemType(312)},{505,yonder::ItemType(307)}};
    const ImVec2 penIcon(first().x-40+9,first().y);
    frame(penIcon,false);
    require(hud.hoverTarget.kind==6 && hud.hoverTarget.id==606,"Container chevron shifted the pen icon right");
    frame(ImVec2(penIcon.x,penIcon.y+18+style.ItemSpacing.y),false);
    require(hud.hoverTarget.kind==6 && hud.hoverTarget.id==505,"Container and ordinary item icons do not align");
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
