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
    const float inventoryIndent = style.IndentSpacing * .5f;
    const float line = ImGui::GetFontSize() + style.ItemSpacing.y;
    auto inventoryTable=[&]() {
        auto* table=ImGui::TableFindByID(window->GetID("inventory-items"));
        require(table && table->ColumnsCount==4,"Fixed inventory columns missing");
        return table;
    };
    const auto firstTableRow=[&](const ImGuiTable* table) {
        return table->OuterRect.Min.y+table->InstanceDataFirst.LastTopHeadersRowHeight+
            table->RowCellPaddingY+ImGui::GetFontSize()/2;
    };
    const float x = inventoryTable()->Columns[0].WorkMinX + inventoryIndent + 40;
    const float bodyY = firstTableRow(inventoryTable());
    capture=true;frame(ImVec2(0,0),false);capture=false;
    require(rendered.find("Name")<rendered.find("Body") && rendered.find("Ql")<rendered.find("Body"),
            "Inventory headers are below Body");
    require(inventoryTable()->OuterRect.Min.x-window->Pos.x<=4 &&
            inventoryTable()->OuterRect.Min.y-window->Pos.y-window->TitleBarHeight<=3,
            "Inventory has excessive outer padding");
    require(rendered.find("left hand")==std::string::npos,"Body did not start contracted");
    require(rendered.find("Shift-click selects")==std::string::npos && rendered.find("Effective load")==std::string::npos,
            "Inventory still begins with instructional fluff");
    frame(ImVec2(x,bodyY),false);frame(ImVec2(x,bodyY),true);frame(ImVec2(x,bodyY),false);
    const ImVec2 head(x, bodyY + line), left(x, bodyY + 5 * line);
    auto right = [&]() { return ImVec2(x, bodyY + (6 + (hud.combat.offHand ? 1 : 0)) * line); };
    auto bag = [&]() { return ImVec2(x, bodyY + (11 + (hud.combat.offHand ? 1 : 0) + (hud.combat.mainHand ? 1 : 0)) * line); };
    auto first = [&]() {
        auto* table=inventoryTable();
        return ImVec2(table->Columns[0].WorkMinX+2*inventoryIndent+40,bag().y+line);
    };
    auto child = [&](ImVec2 part) { return ImVec2(part.x + inventoryIndent, part.y + line); };
    auto checkContents = [&](bool held, size_t count, const char* weight) {
        capture = true;
        frame(ImVec2(0, 0), false);
        capture = false;
        const auto root = rendered.find("inventory  (" + std::to_string(count) + ")");
        const auto weightCell = rendered.find('|',root);
        const auto cellEnd = rendered.find('|',weightCell+1);
        const auto total = rendered.find(std::string(weight)+" kg",weightCell);
        const auto item = rendered.find("stick");
        require(root != std::string::npos, "Inventory count includes body contents");
        require(weightCell != std::string::npos && total < cellEnd &&
                rendered.substr(root,weightCell-root).find("kg")==std::string::npos,
                "Inventory total weight is not in the Weight column or includes body contents");
        require(item != std::string::npos && ((item < root) == held), "Item is in the wrong container");
        require(rendered.find("stick", item + 1) >= rendered.find("Chat"), "Item appears in both body and inventory");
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
    const float heatOffset = style.ItemSpacing.x + 6;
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
    items.erase(std::find_if(items.begin(),items.end(),[](const auto& item){return item.id==101;}));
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
    const auto glove=rendered.find("leather left hand");
    require(glove!=std::string::npos && rendered.find("leather left hand",glove+1)==std::string::npos,"Wearable duplicated in bag");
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
    const auto* lootTable=ImGui::TableFindByID(container->GetID("container-items"));
    require(lootTable && lootTable->ColumnsCount==4,"Container columns missing");
    const ImVec2 loot(lootTable->Columns[0].WorkMinX+40,firstTableRow(lootTable));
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
    struct BatchTransfer { yonder::EntityId source,target; std::vector<yonder::EntityId> items; };
    std::vector<BatchTransfer> batches;
    cb.containerTransfer=[&](yonder::EntityId source,yonder::EntityId target,const std::vector<yonder::EntityId>& ids){
        batches.push_back({source,target,ids});
    };
    cb.containerCommand = [&](uint8_t op,yonder::EntityId cid,yonder::EntityId id) { transfers.push_back({op,cid,id}); };
    frame(ImVec2(0,0),false);
    const ImVec2 storageSpace(loot.x,loot.y+3*line);
    start(first());drop(storageSpace);
    require(transfers.size()==1 && transfers[0].op==1 && transfers[0].container==900 && transfers[0].item==101,
            "Empty container did not accept the dragged item");
    require(stored.empty() && items.size()==1,"Storage changed before server confirmation");
    // The whole window accepts items, including the title, padding and headers.
    const auto* storageTable=ImGui::TableFindByID(container->GetID("container-items"));
    require(storageTable && storageTable->ColumnsCount==4,"Container columns missing");
    const std::vector<ImVec2> storageTargets={
        {container->Pos.x+80,container->Pos.y+container->TitleBarHeight*.5f},
        {container->Pos.x+2,loot.y},
        {storageTable->Columns[2].WorkMinX+12,storageTable->OuterRect.Min.y+6},
        {container->Pos.x+container->Size.x-5,container->Pos.y+container->Size.y-5}
    };
    for (auto target:storageTargets) {
        transfers.clear();start(first());drop(target);
        require(transfers.size()==1 && transfers[0].op==1 && transfers[0].container==900 && transfers[0].item==101,
                "Window title, header or padding did not accept a stored item exactly once");
    }
    transfers.clear();stored={{707,yonder::ItemType::Rock}};
    frame(ImVec2(0,0),false);
    start(loot);drop(bag());
    require(transfers.size()==1 && transfers[0].op==2 && transfers[0].container==900 && transfers[0].item==707,
            "Contained item did not drag back into inventory");
    const auto* bagTable=inventoryTable();
    const std::vector<ImVec2> inventoryTargets={
        {window->Pos.x+80,window->Pos.y+window->TitleBarHeight*.5f},
        {window->Pos.x+2,first().y},
        {bagTable->Columns[2].WorkMinX+12,bagTable->OuterRect.Min.y+6},
        {bagTable->Columns[1].WorkMinX+12,first().y},
        {window->Pos.x+window->Size.x-5,window->Pos.y+window->Size.y-5},
        head
    };
    for (auto target:inventoryTargets) {
        transfers.clear();start(loot);drop(target);
        require(transfers.size()==1 && transfers[0].op==2 && transfers[0].container==900 && transfers[0].item==707,
                "Inventory window padding, header or number column did not accept a taken item exactly once");
    }
    transfers.clear();
    start(loot);stored.clear();drop(bag());
    require(transfers.empty(),"Removed content accepted during a drag");
    start(first());items.clear();drop(storageSpace);
    require(transfers.empty(),"Removed inventory item accepted during a storage drag");
    items={{101,yonder::ItemType::Stick}};
    hud.containerId=101;
    start(first());drop(storageSpace);
    require(transfers.empty(),"A container accepted itself");
    // Shift ranges drag as a group directly onto a closed carried container.
    items={{101,yonder::ItemType::Stick},{202,yonder::ItemType::Rock},
           {303,yonder::ItemType::Stick},{404,yonder::ItemType(352)}};
    hud.containerId=900;
    const auto rowAt=[&](int index){return ImVec2(first().x,first().y+index*line);};
    const auto selectRow=[&](int index,bool shift=false,bool control=false){
        const auto multiKey=io.ConfigMacOSXBehaviors ? ImGuiMod_Super : ImGuiMod_Ctrl;
        io.AddKeyEvent(ImGuiMod_Shift,shift); io.AddKeyEvent(multiKey,control);
        frame(rowAt(index),false); frame(rowAt(index),true); frame(rowAt(index),false);
        io.AddKeyEvent(ImGuiMod_Shift,false); io.AddKeyEvent(multiKey,false);
        frame(rowAt(index),false);
    };
    selectRow(0);selectRow(2,true);
    require(hud.inventoryContextItems(202) == std::vector<yonder::EntityId>({101,202,303}),
            "Context Drop lost the selected range");
    require(hud.inventoryContextItems(404) == std::vector<yonder::EntityId>({404}),
            "Context Drop included a range when clicking an unselected item");
    start(rowAt(0));
    require(ImGui::GetDragDropPayload()->IsDataType("YONDER_INVENTORY_ITEMS"),"Shift range did not create a multiple-item drag");
    drop(rowAt(3));
    require(transfers.empty() && batches.size()==1 && batches[0].source==0 && batches[0].target==404 &&
            batches[0].items==std::vector<yonder::EntityId>({101,202,303}),"Closed carried basket did not receive one selected transfer batch");
    batches.clear();
    require(items.size()==4 && !hud.inlineContainerExpanded,"Group drop changed inventory or opened a container before server confirmation");
    transfers.clear();
    // The frozen drag keeps the same identities across deletion/reordering.
    start(rowAt(0));
    items.erase(items.begin()+1);
    items.push_back({505,yonder::ItemType::Rock});
    drop(rowAt(2));
    require(transfers.empty() && batches.size()==1 && batches[0].items==std::vector<yonder::EntityId>({101,303}),
            "Group drop redirected a removed selection to a new item");
    batches.clear();
    transfers.clear();
    // A range containing its target skips the target itself.
    selectRow(3);selectRow(0,true);
    start(rowAt(0));drop(rowAt(2));
    require(transfers.empty() && batches.size()==1 && batches[0].items.size()==3 &&
            std::find(batches[0].items.begin(),batches[0].items.end(),404)==batches[0].items.end(),
            "A multi-selection attempted to store the target container inside itself");
    batches.clear();
    transfers.clear();
    // Ctrl-click removes a row from the group; equipment targets accept one item.
    selectRow(2,false,true);selectRow(1,false,true);
    start(rowAt(0));drop(right());
    require(commands.empty(),"A body part accepted a group of items");
    start(rowAt(0));drop(storageSpace);
    require(transfers.empty() && batches.size()==1 && batches[0].source==0 && batches[0].target==900 &&
            batches[0].items==std::vector<yonder::EntityId>({101,505}),"Ctrl-click did not remove items from the selected range");
    batches.clear();
    transfers.clear();
    // Clicking empty inventory or world space clears the full range without
    // deactivating the tool used for normal context actions.
    int selectionActivations = 0;
    cb.selectSlot = [&](uint8_t) { ++selectionActivations; };
    hud.selected = 0;
    selectRow(0); selectRow(3,true);
    require(hud.inventorySelection().size()==4,"Selection fixture did not highlight the entire bag");
    const ImVec2 emptyBag(first().x,first().y+5*line);
    frame(emptyBag,false); frame(emptyBag,true); frame(emptyBag,false);
    require(hud.inventorySelection().empty() && hud.highlighted==255,"Empty bag click did not clear all highlights");
    require(hud.selected==0 && selectionActivations==0,"Blank click deactivated the active item");
    selectRow(2,true);
    require(hud.inventorySelection()==std::vector<yonder::EntityId>({404}),"Blank click retained the old Shift range anchor");
    selectRow(0);selectRow(3,true);
    const ImVec2 worldSpace(640,620);
    frame(worldSpace,false);frame(worldSpace,true);frame(worldSpace,false);
    require(hud.inventorySelection().empty() && hud.highlighted==255,"World click did not clear the inventory range");
    require(hud.selected==0 && selectionActivations==0,"World click changed item activation");
    cb.selectSlot = {};
    hud.selected = 255;
    // A single item also drops directly onto a closed basket row.
    items={{101,yonder::ItemType::Stick},{404,yonder::ItemType(352)}};
    selectRow(0);start(rowAt(0));drop(rowAt(1));
    require(transfers.size()==1 && transfers[0].container==404 && transfers[0].item==101,
            "Closed basket row did not accept a single item");
    transfers.clear();
    // External inventories support the same range/toggle/all selection gestures,
    // and each direction sends one batch with an explicit, frozen source.
    stored={{707,yonder::ItemType::Rock},{708,yonder::ItemType::Stick},{709,yonder::ItemType::Rock}};
    hud.containerId=900;
    const auto storedRow=[&](int index){return ImVec2(loot.x,loot.y+index*line);};
    const auto selectStored=[&](int index,bool shift=false,bool control=false){
        const auto multiKey=io.ConfigMacOSXBehaviors ? ImGuiMod_Super : ImGuiMod_Ctrl;
        io.AddKeyEvent(ImGuiMod_Shift,shift);io.AddKeyEvent(multiKey,control);
        frame(storedRow(index),false);frame(storedRow(index),true);frame(storedRow(index),false);
        io.AddKeyEvent(ImGuiMod_Shift,false);io.AddKeyEvent(multiKey,false);frame(storedRow(index),false);
    };
    selectStored(0);selectStored(2,true);
    require(hud.containerContextItems(708)==std::vector<yonder::EntityId>({707,708,709}),"External context selection lost its range");
    require(hud.inventorySelection()==std::vector<yonder::EntityId>({101}),"External selection changed the player selection");
    start(storedRow(1));
    require(ImGui::GetDragDropPayload()->IsDataType("YONDER_CONTAINED_ITEMS"),"External range did not create a group drag");
    drop(bag());
    require(transfers.empty() && batches.size()==1 && batches[0].source==900 && batches[0].target==0 &&
            batches[0].items==std::vector<yonder::EntityId>({707,708,709}),"External group Take did not use one batch");
    batches.clear();
    selectStored(1,false,true);
    start(storedRow(0));drop(rowAt(1));
    require(transfers.empty() && batches.size()==1 && batches[0].source==900 && batches[0].target==404 &&
            batches[0].items==std::vector<yonder::EntityId>({707,709}),"External group did not transfer directly into a closed carried basket");
    batches.clear();
    const auto multiKey=io.ConfigMacOSXBehaviors ? ImGuiMod_Super : ImGuiMod_Ctrl;
    io.AddKeyEvent(multiKey,true);io.AddKeyEvent(ImGuiKey_A,true);frame(storedRow(0),false);
    io.AddKeyEvent(ImGuiKey_A,false);io.AddKeyEvent(multiKey,false);frame(storedRow(0),false);
    require(hud.containerSelection()==std::vector<yonder::EntityId>({707,708,709}),"External Ctrl/Cmd+A did not select all rows");
    require(hud.inventorySelection()==std::vector<yonder::EntityId>({101}),"External Select All changed player selection");
    // Focusing a window through its title must direct Select All to that
    // window, even when the last clicked item belongs to the other inventory.
    const auto focusTitle=[&](ImGuiWindow* focused){
        const ImVec2 title(focused->Pos.x+80,focused->Pos.y+focused->TitleBarHeight*.5f);
        frame(title,false);frame(title,true);frame(title,false);
        io.AddKeyEvent(multiKey,true);io.AddKeyEvent(ImGuiKey_A,true);frame(title,false);
        io.AddKeyEvent(ImGuiKey_A,false);io.AddKeyEvent(multiKey,false);frame(title,false);
    };
    focusTitle(window);
    require(hud.inventorySelection()==std::vector<yonder::EntityId>({101,404}),"Inventory title focus did not retarget Select All from the external container");
    require(hud.containerSelection()==std::vector<yonder::EntityId>({707,708,709}),"Inventory Select All changed external selection");
    selectRow(1,false,true); // Return player selection to one item, making it the last clicked source.
    focusTitle(container);
    require(hud.containerSelection()==std::vector<yonder::EntityId>({707,708,709}) &&
            hud.inventorySelection()==std::vector<yonder::EntityId>({101}),"External title focus did not retarget Select All from the player inventory");
    start(storedRow(0));
    stored.erase(stored.begin()+1);std::reverse(stored.begin(),stored.end());
    stored.push_back({710,yonder::ItemType::Stick});
    drop(first());
    require(transfers.empty() && batches.size()==1 && batches[0].target==0 &&
            batches[0].items==std::vector<yonder::EntityId>({707,709}),"External drag did not preserve identities across reorder/removal");
    batches.clear();
    start(storedRow(0));hud.containerId=901;drop(bag());
    require(transfers.empty() && batches.empty() && hud.containerSelection().empty(),"Changed external source reused the old drag or selection");
    hud.containerId=900;selectStored(0);selectStored(2,true);
    start(storedRow(0));hud.containerOpen=false;drop(bag());
    require(transfers.empty() && batches.empty(),"Closed source still transferred its selected items");
    hud.containerOpen=true;selectStored(0);selectStored(2,true);
    frame(storageSpace,false);frame(storageSpace,true);frame(storageSpace,false);
    require(hud.containerSelection().empty(),"External blank click did not clear the selected range");
    // Contents rows belong to their open parent. Nested containers are not
    // separate destinations until opened through an authorized interaction.
    stored={{707,yonder::ItemType::Rock},{708,yonder::ItemType::Stick},{711,yonder::ItemType(352)}};
    selectStored(0);selectStored(1,true);start(storedRow(0));drop(storedRow(2));
    require(transfers.empty() && batches.empty(),"Contents row allowed a transfer into an unopened nested container");
    selectRow(0);start(first());drop(storedRow(2));
    require(transfers.size()==1 && transfers[0].op==1 && transfers[0].container==900 && transfers[0].item==101,
            "Drop over a contained basket did not target its open parent");
    transfers.clear();
    // A displayed basket is not in the inventory list. Its returned container
    // ID, including the high entity bits, still owns every content gesture.
    const yonder::EntityId displayedBasket=(4ULL<<56)|900,displayedCellar=(4ULL<<56)|901;
    const yonder::EntityId servedBread=(4ULL<<56)|707;
    hud.containerId=displayedBasket;items={{101,yonder::ItemType(505)}};
    stored={{servedBread,yonder::ItemType(506)}};transfers.clear();
    yonder::EntityId displayedContext=0;
    cb.queryContainedContext=[&](yonder::EntityId id){displayedContext=id;};
    frame(loot,false);
    require(hud.hoverTarget.kind==9&&hud.hoverTarget.id==servedBread,"Displayed bread lost its contained hover identity");
    io.AddMouseButtonEvent(1,true);frame(loot,false);
    io.AddMouseButtonEvent(1,false);frame(loot,false);
    require(displayedContext==servedBread,"Displayed bread context targeted its basket instead of the row");
    start(loot);drop(bag());
    require(transfers.size()==1&&transfers.back().op==2&&transfers.back().container==displayedBasket&&transfers.back().item==servedBread,
            "Displayed basket Take drag lost the exact container or row identity");
    transfers.clear();start(first());drop(storageSpace);
    require(transfers.size()==1&&transfers.back().op==1&&transfers.back().container==displayedBasket&&transfers.back().item==101,
            "Displayed basket rejected storage because it was absent from inventory");
    transfers.clear();start(loot);hud.containerId=displayedCellar;stored={{708,yonder::ItemType(351)}};drop(bag());
    require(transfers.empty(),"Switching displayed containers redirected an in-flight content drag");
    hud.containerId=displayedBasket;stored={{servedBread,yonder::ItemType(506)}};
    start(loot);hud.containerOpen=false;drop(bag());
    require(transfers.empty(),"Closed tabletop contents remained a valid drag source");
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
    const ImVec2 toggle(first().x - 40 - inventoryIndent/2, first().y);
    frame(toggle, false); frame(toggle, true); frame(toggle, false);
    require(opens == 1 && activations == 0 && hud.inlineContainerExpanded, "Chevron did not expand without activating");
    capture = true; frame(ImVec2(0, 0), false); capture = false;
    require(rendered.find("Loading contents...") != std::string::npos, "Missing loading state");
    hud.containerId = 303; hud.containerOpen = true;
    hud.containerTitle = "Watering can"; hud.containerItems = &water;
    capture = true; frame(ImVec2(0, 0), false); capture = false;
    require(rendered.find("water (1.00 L)") != std::string::npos && rendered.find("72.0") != std::string::npos && rendered.find("1.00 kg") != std::string::npos,
            "Expanded water lacks quality, weight or volume");
    require(ImGui::FindWindowByName("Watering can") == nullptr, "Inline contents also opened a separate window");
    const ImVec2 waterRow(first().x + inventoryIndent, first().y + line);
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
    require(rendered.find("0.90 L)") != std::string::npos && rendered.find("0.90 kg") != std::string::npos, "Inline contents did not refresh");
    frame(toggle, false); frame(toggle, true); frame(toggle, false);
    capture = true; frame(ImVec2(0, 0), false); capture = false;
    require(!hud.inlineContainerExpanded && rendered.find("water (") == std::string::npos,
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
    // Cups, pottery, basins and trail containers use the existing fluid drag.
    for(int type:{444,445,451,452,460,474,475,491,503,507}) {
        items[0].type=yonder::ItemType(type);
        const auto count=pours.size();
        frame(ImVec2(0,0),false);
        start(ImVec2(waterRow.x,first().y+2*line));drop(first());
        require(pours.size()==count+1 && pours.back().source==606 && pours.back().target==303,
                "Crafted fluid container rejected a poured content row");
    }
    for(int type:{442,449,450,456,458,459,471,472,473,485,486,489,493,501,502}) {
        items[0].type=yonder::ItemType(type);
        const auto count=pours.size();
        frame(ImVec2(0,0),false);
        start(ImVec2(waterRow.x,first().y+2*line));drop(first());
        require(pours.size()==count,"Dry storage or decorative vase accepted fluid dragging");
    }
    items[0].type=yonder::ItemType(228);
    items.pop_back();hud.inlineContainerId=303;hud.containerId=303;
    water.clear();
    capture = true; frame(ImVec2(0, 0), false); capture = false;
    require(rendered.find("Empty") == std::string::npos, "Empty fluid container shows an unnecessary prompt");
    items.clear(); frame(ImVec2(0, 0), false);
    require(hud.inlineContainerId == 0 && !hud.containerOpen, "Removed container left contents open");
    for(int type:{442,444,445,449,450,451,452,456,458,460,471,472,473,474,475,485,486,489,491,493,501,502,503,507}) {
        items={{303,yonder::ItemType(type)}};
        frame(ImVec2(0,0),false);
        const int previousOpens=opens;
        frame(toggle,false);frame(toggle,true);frame(toggle,false);
        require(opens==previousOpens+1 && hud.inlineContainerId==303 && hud.inlineContainerExpanded,
                "Crafted container has no working inventory disclosure");
        items.clear();frame(ImVec2(0,0),false);
    }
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
    // Name and Inscribe are single options opening the same compact editor.
    struct Marking {uint8_t op;yonder::EntityId target;std::string text;};
    std::vector<Marking> markings;
    cb.identityCommand=[&](uint8_t op,yonder::EntityId target,const std::string& text) {
        markings.push_back({op,target,text});return true;
    };
    std::vector<yonder::ContextAction> markingActions;
    hud.menuAll=&markingActions;hud.contextDocumentId=505;hud.menuX=20;hud.menuY=30;
    for(uint8_t op=0;op<2;++op) {
        hud.contextDocumentId=505;
        markingActions={{uint16_t(1400+op),0,op==0?"Name":"Inscribe"}};
        hud.openMenuPopup=true;
        frame(ImVec2(30,40),false);frame(ImVec2(30,40),false);
        auto* context=ImGui::GetCurrentContext()->OpenPopupStack[0].Window;
        const ImVec2 entry(context->Pos.x+30,context->Pos.y+style.WindowPadding.y+ImGui::GetFontSize()/2);
        click(entry);for(int f=0;f<40;++f)frame(entry,false);
        require(ImGui::GetCurrentContext()->OpenPopupStack.Size==0,"Marking option left a context submenu open");
        auto* marking=ImGui::FindWindowByName(op==0?"Name":"Inscribe");
        require(marking && marking->Size.y<150 && marking->Size.x<500,"Marking editor is not compact");
        const ImVec2 field(marking->Pos.x+30,marking->Pos.y+marking->TitleBarHeight+style.WindowPadding.y+ImGui::GetFrameHeight()/2);
        hud.contextDocumentId=999; // Later context changes cannot retarget the editor.
        click(field);io.AddInputCharactersUTF8(op==0?"Dawn Standard":"Recovered from the wreck");
        capture=true;frame(field,false);capture=false;
        require((rendered.find("Permanent once applied")!=std::string::npos)==(op==1),"Incorrect permanence notice");
        if(op==0)require(rendered.find("Names can be changed later.")!=std::string::npos,"Naming panel does not explain editable names");
        const ImVec2 done(marking->Pos.x+style.WindowPadding.x+20,marking->Pos.y+marking->Size.y-style.WindowPadding.y-ImGui::GetFontSize()/2);
        click(done);
        require(markings.size()==size_t(op+1) && markings.back().op==op && markings.back().target==505 &&
                markings.back().text==(op==0?"Dawn Standard":"Recovered from the wreck"),"Finish sent incorrect marking");
        require(hud.identityDraft[0]==0,"Submitted marking left a stale draft");
        require(!hud.identityVisible,"Submitted marking left its editor open");
        frame(ImVec2(700,800),false);click(ImVec2(700,800));
    }
    hud.menuAll=nullptr;
    // Player emotes form one submenu; group-five special actions remain inline.
    const char* emoteLabels[] = {"Smile", "Laugh", "Wave", "Cheer", "Clap", "Bow", "Shrug", "Sigh",
        "Gasp", "Cry", "Grumble", "Yawn", "Cough", "Burp", "Fart", "Whack"};
    std::vector<yonder::ContextAction> emoteActions{{1, 0, "Examine"}, {999, 5, "Inline special"}};
    for (uint16_t n = 0; n < 16; ++n) emoteActions.push_back({uint16_t(1960 + n), 6, emoteLabels[n]});
    hud.menuAll = &emoteActions; hud.menuX = 20; hud.menuY = 30;
    uint16_t chosenEmote = 0;
    cb.runMenu = [&](uint16_t action) { chosenEmote = action; };
    hud.openMenuPopup = true;
    frame(ImVec2(30,40),false); frame(ImVec2(30,40),false);
    capture = true; frame(ImVec2(30,40),false); capture = false;
    require(rendered.find("Emote") != std::string::npos && rendered.find("Inline special") != std::string::npos &&
        rendered.find("Fart") == std::string::npos, "Emotes spilled into the root menu or hid inline special actions");
    auto* emoteRoot = ImGui::GetCurrentContext()->OpenPopupStack[0].Window;
    const ImVec2 submenuEntry(emoteRoot->Pos.x + 30,
        emoteRoot->Pos.y + style.WindowPadding.y + ImGui::GetFontSize() / 2 + 2 * line);
    click(submenuEntry);
    for (int f = 0; f < 30; ++f) frame(submenuEntry, false);
    require(ImGui::GetCurrentContext()->OpenPopupStack.Size == 2, "Emote submenu did not open");
    capture = true; frame(submenuEntry, false); capture = false;
    for (const auto* label : emoteLabels)
        require(rendered.find(label) != std::string::npos, "An emote is missing from the rendered submenu");
    auto* emoteMenu = ImGui::GetCurrentContext()->OpenPopupStack[1].Window;
    const ImVec2 fartEntry(emoteMenu->Pos.x + 30,
        emoteMenu->Pos.y + style.WindowPadding.y + ImGui::GetFontSize() / 2 + 14 * line);
    click(fartEntry);
    require(chosenEmote == 1974, "Fart selection dispatched the wrong emote action");
    require(ImGui::GetCurrentContext()->OpenPopupStack.Size == 0, "Selecting an emote left the submenu open");
    // Rope placement uses a compact cardinal submenu and traversal stays inline.
    std::vector<yonder::ContextAction> ropeActions{{1,0,"Examine"}, {1980,7,"North"},
        {1981,7,"East"}, {1982,7,"South"}, {1983,7,"West"}};
    hud.menuAll = &ropeActions;
    uint16_t chosenRopeAction = 0;
    cb.runMenu = [&](uint16_t action) { chosenRopeAction = action; };
    hud.openMenuPopup = true;
    frame(ImVec2(30,40),false); frame(ImVec2(30,40),false);
    capture = true; frame(ImVec2(30,40),false); capture = false;
    require(rendered.find("Rappel line") != std::string::npos && rendered.find("North") == std::string::npos,
        "Rappel directions did not stay inside their submenu");
    auto* ropeRoot = ImGui::GetCurrentContext()->OpenPopupStack[0].Window;
    const ImVec2 ropeEntry(ropeRoot->Pos.x + 30,
        ropeRoot->Pos.y + style.WindowPadding.y + ImGui::GetFontSize() / 2 + line);
    click(ropeEntry);
    for (int f = 0; f < 30; ++f) frame(ropeEntry, false);
    require(ImGui::GetCurrentContext()->OpenPopupStack.Size == 2, "Rappel line submenu did not open");
    capture = true; frame(ropeEntry, false); capture = false;
    for (const auto* label : {"North", "East", "South", "West"})
        require(rendered.find(label) != std::string::npos, "A rappel direction is missing");
    auto* ropeMenu = ImGui::GetCurrentContext()->OpenPopupStack[1].Window;
    click({ropeMenu->Pos.x + 30,ropeMenu->Pos.y + style.WindowPadding.y + ImGui::GetFontSize() / 2 + line});
    require(chosenRopeAction == 1981 && ImGui::GetCurrentContext()->OpenPopupStack.Size == 0,
        "Rappel direction did not dispatch and close the context menu");
    ropeActions = {{1984,0,"Climb up"},{1985,0,"Climb down"}};
    hud.openMenuPopup = true;
    frame(ImVec2(30,40),false); frame(ImVec2(30,40),false);
    capture = true; frame(ImVec2(30,40),false); capture = false;
    require(rendered.find("Climb up") != std::string::npos && rendered.find("Climb down") != std::string::npos &&
        rendered.find("Rappel line") == std::string::npos,"Rope traversal actions were not inline");
    auto* climbMenu = ImGui::GetCurrentContext()->OpenPopupStack[0].Window;
    click({climbMenu->Pos.x + 30,climbMenu->Pos.y + style.WindowPadding.y + ImGui::GetFontSize() / 2 + line});
    require(chosenRopeAction == 1985,"Climb down dispatched the wrong context action");
    hud.menuAll = nullptr; cb.runMenu = {};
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
    items.clear();frame(ImVec2(0,0),false);
    items={{606,yonder::ItemType(312)},{505,yonder::ItemType(307)}};
    const ImVec2 penIcon(first().x-40+9,first().y);
    frame(penIcon,false);
    require(hud.hoverTarget.kind==6 && hud.hoverTarget.id==606,"Container chevron shifted the pen icon right");
    frame(ImVec2(penIcon.x,penIcon.y+18+style.ItemSpacing.y),false);
    require(hud.hoverTarget.kind==6 && hud.hoverTarget.id==505,"Container and ordinary item icons do not align");
    // Header clicks sort only the view. Activation indexes and selections keep
    // their server identities, and Shift selection follows the visible order.
    hud.inlineContainerId=0;hud.inlineContainerExpanded=false;hud.containerOpen=false;
    items={{901,yonder::ItemType::Stick},{902,yonder::ItemType::Rock},{903,yonder::ItemType::Stick}};
    items[0].displayName="Willow";items[0].weight=3;items[0].quality=20;
    items[1].displayName="Amber";items[1].weight=1;items[1].quality=90;
    items[2].displayName="Copper";items[2].weight=2;items[2].quality=50;
    frame(ImVec2(0,0),false);
    const auto sortHeader=[&](ImGuiTable* sorted,int column) {
        click(ImVec2(sorted->Columns[column].WorkMinX+12,sorted->OuterRect.Min.y+style.CellPadding.y+6));
        frame(ImVec2(0,0),false);
    };
    const auto expectFirst=[&](yonder::EntityId id) {
        frame(first(),false);
        require(hud.hoverTarget.kind==6 && hud.hoverTarget.id==id,"Inventory header sorted the wrong row first");
        require(items[0].id==901 && items[1].id==902 && items[2].id==903,"Sorting reordered authoritative inventory indexes");
    };
    sortHeader(inventoryTable(),0);expectFirst(902);
    sortHeader(inventoryTable(),0);expectFirst(901);
    sortHeader(inventoryTable(),1);expectFirst(902);
    sortHeader(inventoryTable(),1);expectFirst(901);
    sortHeader(inventoryTable(),2);expectFirst(901);
    sortHeader(inventoryTable(),2);expectFirst(902);
    const ImVec2 blankSorted(first().x,first().y+5*line);
    click(blankSorted);selectRow(0);selectRow(1,true);
    require(hud.inventorySelection()==std::vector<yonder::EntityId>({902,903}),"Sorted Shift range used the server order");
    // Clicking the weight or quality cells uses the same item row identity.
    click(blankSorted);
    click(ImVec2(inventoryTable()->Columns[1].WorkMinX+12,first().y));
    require(hud.inventorySelection()==std::vector<yonder::EntityId>({902}),"Weight cell did not select its item row");
    click(blankSorted);
    click(ImVec2(inventoryTable()->Columns[2].WorkMinX+12,first().y+line));
    require(hud.inventorySelection()==std::vector<yonder::EntityId>({903}),"Quality cell did not select its item row");
    // Open storage has independent sortable columns.
    stored=items;hud.containerId=999;hud.containerOpen=true;hud.containerTitle="Loot";hud.containerItems=&stored;
    frame(ImVec2(0,0),false);
    auto* sortedStorage=ImGui::TableFindByID(container->GetID("container-items"));
    sortHeader(sortedStorage,1);
    frame(loot,false);
    require(hud.hoverTarget.kind==9 && hud.hoverTarget.id==902,"Storage weight header did not sort contents");
    sortHeader(sortedStorage,2);
    frame(loot,false);
    require(hud.hoverTarget.kind==9 && hud.hoverTarget.id==901,"Storage quality header did not sort contents");
    hud.containerOpen=false;
    // Manual ordering and one-shot sorts survive authoritative snapshots.
    const auto expectOrder=[&](std::vector<yonder::EntityId> ids) {
        frame(ImVec2(0,0),false);
        for (size_t i=0;i<ids.size();++i) {
            frame(rowAt(int(i)),false);
            if (hud.hoverTarget.kind!=6 || hud.hoverTarget.id!=ids[i])
                throw std::runtime_error("Inventory row "+std::to_string(i)+" expected "+std::to_string(ids[i])+" but got "+std::to_string(hud.hoverTarget.id));
        }
    };
    const auto beforeRow=[&](int row){auto p=rowAt(row);p.y-=ImGui::GetFontSize()/2-1;return p;};
    const auto afterRow=[&](int row){auto p=rowAt(row);p.y+=ImGui::GetFontSize()/2-1;return p;};
    click(blankSorted);
    start(rowAt(2));drop(beforeRow(0));
    expectOrder({901,902,903});
    require(items[0].id==901 && items[1].id==902 && items[2].id==903,"Manual order changed server slots");
    require(inventoryTable()->SortSpecs.SpecsCount==0,"Manual reorder left a sort indicator active");
    start(rowAt(0));drop(afterRow(2));
    expectOrder({902,903,901});
    start(rowAt(2));drop(ImVec2(inventoryTable()->Columns[2].WorkMinX+12,beforeRow(0).y));
    expectOrder({901,902,903});
    start(rowAt(0));drop(afterRow(2));
    expectOrder({902,903,901});
    click(blankSorted);selectRow(2);selectRow(0,false,true);
    start(rowAt(0));drop(beforeRow(1));
    expectOrder({902,901,903}); // Group follows visible order, not click order.
    click(blankSorted);
    start(rowAt(0));drop(blankSorted);
    expectOrder({901,903,902});
    std::reverse(items.begin(),items.end());
    expectOrder({901,903,902});
    items.insert(items.begin(),{900,yonder::ItemType::Rock});items[0].displayName="Aardvark";
    expectOrder({901,903,902,900});
    sortHeader(inventoryTable(),0);
    expectOrder({900,902,903,901});
    items[0].displayName="Zebra";items[0].quality=100;
    expectOrder({900,902,903,901}); // Property updates do not continuously sort.
    hud.invVisible=false;
    items.insert(items.begin(),{895,yonder::ItemType::Stick});frame(ImVec2(0,0),false);
    items.insert(items.begin(),{896,yonder::ItemType::Rock});frame(ImVec2(0,0),false);
    hud.invVisible=true;
    expectOrder({900,902,903,901,895,896});
    sortHeader(inventoryTable(),0); // The same method can be reactivated after arrivals.
    expectOrder({902,903,901,900,896,895});
    click(ImVec2(blankSorted.x,first().y+7*line));
    start(rowAt(0));
    items.erase(std::find_if(items.begin(),items.end(),[](const auto& item){return item.id==902;}));
    drop(afterRow(3));
    expectOrder({903,901,900,896,895});
    require(commands.empty() && transfers.empty() && batches.empty(),"Reordering sent a gameplay command");
    // Insertion at a container's edge reorders; its center still stores items.
    items={{1001,yonder::ItemType::Stick},{1002,yonder::ItemType(352)},{1003,yonder::ItemType::Rock}};
    frame(ImVec2(0,0),false);click(blankSorted);
    start(rowAt(2));drop(beforeRow(1));
    expectOrder({1001,1003,1002});
    require(transfers.empty() && batches.empty(),"Container insertion edge stored the item");
    start(rowAt(2));drop(beforeRow(0));
    expectOrder({1002,1001,1003});
    start(rowAt(1));drop(rowAt(0));
    require(transfers.size()==1 && transfers[0].container==1002 && transfers[0].item==1001,
            "Container center no longer stores after reordering");
    transfers.clear();
    std::deque<yonder::ChatLine> chat={{yonder::ChatKind::Say,
        "A long message should remain readable inside the chat window, wrapping naturally onto further lines rather than disappearing beyond the right edge. The player should be able to read every word."}};
    hud.chatLines=&chat;
    frame(ImVec2(0,0),false);frame(ImVec2(0,0),false);
    ImGuiWindow* chatLog=nullptr;
    for (auto* candidate:ImGui::GetCurrentContext()->Windows)
        if (candidate->ParentWindow && std::string(candidate->ParentWindow->Name)=="Chat") chatLog=candidate;
    require(chatLog && chatLog->ContentSize.y>2*ImGui::GetTextLineHeight() && chatLog->ScrollMax.x==0,
            "Long chat messages did not wrap within the chat window");
    std::string draft;
    hud.chatDraft=&draft;
    int sentChats=0;
    cb.sendChat=[&]() { ++sentChats; draft.clear(); hud.unfocusChat=true; };
    // Enter must release both the widget and deferred focus; a second frame
    // catches the old invisible-defocus-button reactivation bug.
    io.ConfigInputTextEnterKeepActive=true;
    hud.requestChatFocus=true;
    frame(ImVec2(0,0),false);frame(ImVec2(0,0),false);
    require(hud.chatFocus,"Requested chat did not receive text focus");
    io.AddInputCharactersUTF8("Hello reef");frame(ImVec2(0,0),false);
    io.AddKeyEvent(ImGuiKey_Enter,true);frame(ImVec2(0,0),false);
    require(sentChats==1 && draft.empty() && !hud.chatFocus && !hud.unfocusChat && !io.WantTextInput,
            "Submitting chat did not immediately release text focus");
    io.AddKeyEvent(ImGuiKey_Enter,false);frame(ImVec2(0,0),false);frame(ImVec2(0,0),false);
    require(!hud.chatFocus && !io.WantTextInput && ImGui::GetActiveID()==0,"Chat focus returned after submission");
    require(io.ConfigInputTextEnterKeepActive,"Chat changed other editors' Enter preference");
    hud.requestChatFocus=true;frame(ImVec2(0,0),false);frame(ImVec2(0,0),false);
    hud.unfocusChat=true;frame(ImVec2(0,0),false);frame(ImVec2(0,0),false);
    require(!hud.chatFocus && !io.WantTextInput && sentChats==1,"Escape-style defocus reopened or sent chat");
    io.ConfigInputTextEnterKeepActive=false;
    std::vector<bool> confirmations;
    cb.respawn = [&](bool atBody) { confirmations.push_back(atBody); hud.respawnPending = true; hud.respawnAtBody=atBody; };
    hud.death = {0,false,"You drowned.","Swim to shore before your stamina runs out.",""};
    hud.deathVisible = true;
    frame(ImVec2(0, 0), false);
    frame(ImVec2(0, 0), false);
    auto* death = ImGui::FindWindowByName("You died");
    require(death && (death->Flags & ImGuiWindowFlags_Modal), "Death window is not modal");
    require((ImGui::GetTopMostPopupModal() != nullptr), "Death popup missing");
    capture=true;frame(ImVec2(0,0),false);capture=false;
    require(rendered.find("You drowned.")!=std::string::npos && rendered.find("Swim to shore")!=std::string::npos &&
        rendered.find("Respawn at body")==std::string::npos,"Veteran death lost its explanation or offered protected body respawn");
    const ImVec2 ok(death->Pos.x + death->Size.x / 2,
                    death->Pos.y + death->Size.y - style.WindowPadding.y - ImGui::GetFrameHeight() / 2);
    frame(ok, false); frame(ok, true); frame(ok, false);
    require(confirmations.size() == 1 && !confirmations.back() && hud.respawnPending, "Spawn button did not confirm respawn");
    frame(ok, true); frame(ok, false);
    require(confirmations.size() == 1, "Pending spawn allowed double confirmation");
    hud.deathVisible = hud.respawnPending = false;
    frame(ImVec2(0, 0), false);
    require(!(ImGui::GetTopMostPopupModal() != nullptr), "Respawn did not close the modal");
    hud.deathVisible = true;
    hud.death = {3661,true,"The fall was fatal.","Use a rope to descend safely.",""};
    frame(ImVec2(0,0),false);frame(ImVec2(0,0),false);
    capture=true;frame(ImVec2(0,0),false);capture=false;
    require(rendered.find("1h 2m")!=std::string::npos && rendered.find("Respawn at body")!=std::string::npos &&
        rendered.find("Your belongings stay on your corpse")!=std::string::npos &&
        rendered.find("right-click the corpse and open it to collect your things")!=std::string::npos &&
        rendered.find("24 hours of playtime")!=std::string::npos,"Protected death lost its choices, time or corpse rules");
    death=ImGui::FindWindowByName("You died");
    const auto bodyButton=[&]() {return ImVec2(death->Pos.x+death->Size.x/2,
        death->Pos.y+death->Size.y-style.WindowPadding.y-ImGui::GetFrameHeight()*1.5f-style.ItemSpacing.y);};
    click(bodyButton());
    require(confirmations.size()==2 && confirmations.back() && hud.respawnAtBody,"Body respawn sent the wrong choice");
    capture=true;frame(ImVec2(0,0),false);capture=false;
    require(rendered.find("Respawning at your body")!=std::string::npos,"Body respawn showed spawn progress text");
    // A server refusal refreshes the modal and leaves spawn available.
    hud.respawnPending=false;hud.death.canReviveAtBody=false;
    hud.death.unavailableReason="There is no safe footing near your body.";
    frame(ImVec2(0,0),false);frame(ImVec2(0,0),false);
    capture=true;frame(ImVec2(0,0),false);capture=false;
    require(rendered.find(hud.death.unavailableReason)!=std::string::npos,"Unavailable revival omitted its reason");
    const float reasonHeight=ImGui::CalcTextSize(hud.death.unavailableReason.c_str(),nullptr,false,
        death->Size.x-2*style.WindowPadding.x).y;
    auto unavailableButton=bodyButton();unavailableButton.y-=reasonHeight+style.ItemSpacing.y;
    click(unavailableButton);
    require(confirmations.size()==2,"Disabled body revival remained clickable");
    const ImVec2 spawnButton(death->Pos.x+death->Size.x/2,
        death->Pos.y+death->Size.y-style.WindowPadding.y-ImGui::GetFrameHeight()/2);
    click(spawnButton);
    require(confirmations.size()==3 && !confirmations.back(),"Protected spawn alternative was unavailable");
    hud.respawnPending=false;
    frame(ImVec2(0, 0), false);
    require((ImGui::GetTopMostPopupModal() != nullptr), "Subsequent death did not reopen the modal");
    std::string user, pass; hud.user = &user; hud.pass = &pass;
    hud.deathVisible = false; hud.loginVisible = true;
    frame(ImVec2(0, 0), false);
    require(!(ImGui::GetTopMostPopupModal() != nullptr), "Login left a blocking death modal");
    int quits=0;
    cb.quit=[&](){++quits;};
    auto* menu=ImGui::FindWindowByName("##MainMenuBar");
    require(menu,"Main menu bar missing");
    const float quitWidth=ImGui::CalcTextSize("Quit").x+2*style.FramePadding.x;
    const ImVec2 quit(menu->Pos.x+menu->Size.x-style.WindowPadding.x-quitWidth*.5f,menu->Pos.y+menu->Size.y*.5f);
    click(quit);frame(ImVec2(0,0),false);
    require(hud.quitConfirmationOpen && quits==0,"Top bar Quit bypassed confirmation");
    io.AddKeyEvent(ImGuiKey_Escape,true);frame(ImVec2(0,0),false);
    io.AddKeyEvent(ImGuiKey_Escape,false);frame(ImVec2(0,0),false);
    require(!hud.quitConfirmationOpen && quits==0,"Escape did not dismiss the quit confirmation safely");
    hud.loginVisible=false;hud.loading=true;
    click(quit);frame(ImVec2(0,0),false);
    auto* quitDialog=ImGui::FindWindowByName("Quit Yonder?");
    require(quitDialog && hud.quitConfirmationOpen,"Quit unavailable while loading");
    const float keepWidth=ImGui::CalcTextSize("Keep playing").x+2*style.FramePadding.x;
    const float confirmWidth=ImGui::CalcTextSize("Quit game").x+2*style.FramePadding.x;
    const ImVec2 confirmQuit(quitDialog->Pos.x+style.WindowPadding.x+keepWidth+style.ItemSpacing.x+confirmWidth*.5f,
                            quitDialog->Pos.y+quitDialog->Size.y-style.WindowPadding.y-ImGui::GetFrameHeight()*.5f);
    click(confirmQuit);
    require(quits==1 && !hud.quitConfirmationOpen,"Quit confirmation did not invoke the quit callback exactly once");
    ImGui::DestroyContext();
    std::cout << "PASS inventory drag/drop, hand movement, put away, invalid drops, stable IDs, wound context and trade confirmation gates\n";
}
