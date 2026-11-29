-module(yonder_starter).
-export([inventory/1,attach/3,rows/1,valid/1,documents/1,item_count/0,first_login/1]).

item_count()->11.

%% Allocate once when preparing a first-join request. Identity creation stores
%% the character and every item in one transaction; retries reuse these IDs.
inventory(Alloc) ->
    Tools=[starter_item(Alloc(),Type) || Type <-
        [metal_axe,metal_pickaxe,metal_shovel,candle,candle,candle,
         fire_drill,crafting_knife,compass,rope]],
    Tools++[guide(Alloc())].

starter_item(Id,candle)->
    %% Three real-world days of continuous light per starter candle. Keep this
    %% finite balance on the item so lighting, storage and relighting preserve it.
    (yonder_item:new(Id,candle,10.0))#{fuel_ms=>3*86400000,lit=>false};
starter_item(Id,rope)->yonder_item:new(Id,rope,10.0,1.0);
starter_item(Id,Type)->yonder_item:new(Id,Type,10.0).

%% The guide follows the ordinary book/read/copy path. Text lives in private
%% document rows and is committed in the same first-join transaction as its item.
guide(Id)->
    Page=guide_page(Id),
    (yonder_item:new(Id,book,100.0))#{
        identity=>#{name=><<"The Wayfarer's First Lessons">>,maker_name=><<"Edrin of the Old Road">>,inscriptions=>[]},
        document=>#{pages=>1,characters=>byte_size(maps:get(text,Page)),revision=>1}}.

documents(Entity)->
    [{save,maps:get(id,I),0,guide_page(maps:get(id,I))} || I<-maps:get(initial_items,Entity,[]),maps:get(type,I)=:=book].

guide_page(Id)->
    Text = <<"THE WAYFARER'S FIRST LESSONS\nEdrin of the Old Road\n\n"
        "Traveller, move with WASD; hold the left mouse button to look. Press X to auto-walk; X or WASD stops thee. Right-click this book to Read.\n\n"
        "Double-click an inventory tool to activate it, then right-click its target. Choose a Craft or Create deed and let the progress bar finish.\n\n"
        "Right-click grass, woodland floor or meadow to Forage for sticks, stones, berries and fibre; seek fresh patches as they recover. "
        "Activate thine axe to Chop a tree, then its fallen trunk; Take a log.\n\n"
        "To make a mallet, activate thy crafting knife, right-click a log and choose Craft > mallet head (1 kg wood). "
        "With the knife active, right-click a stick for Craft > Handle (0.1 kg). "
        "Activate the mallet head, right-click the handle and choose Create > mallet.\n\n"
        "To build, activate a mallet or metal hammer. Carry sticks and fibre; right-click a tile edge for Build > brush fence. "
        "Each step uses 0.6 kg sticks and 0.05 kg fibre. Keep the mallet active, right-click the fence and choose Continue until four steps succeed. "
        "This trains Construction.\n\n"
        "To construct buildings, reach Construction 5 for a one-tile home. Right-click level, dry ground and choose Plan, then Finish building on the plan. "
        "Use Build on each boundary frame for wattle walls and a doorway; Continue each to completion. "
        "Finish all sides, then Build > brush roof on the tile and Continue. Each section takes four stick-and-fibre steps.\n\n"
        "With a metal pickaxe active, choose Open mine on exposed rock. Many swings open a passage. Inside, Prospect for iron ore and mine toward its bearing. "
        "Take fallen ore; carry light and support tunnels.\n\n"
        "Right-click food to Eat; Drink at water or from a vessel. Cooked fare nourishes better. Rest when weary.\n\n"
        "Press R over a target to repeat thy last deed. Stay near with the same tool active. Mind grants ten queued deeds at first, fifty at Mind fifty.\n\n"
        "Drag goods onto a basket to store them; its arrow shows contents. Shift-click selects several. Travel lightly.">>,
    {Page,_}=yonder_documents:append(yonder_documents:blank(Id),Text,100.0,100.0),Page.

attach(Player,Entity,Alloc) ->
    []=maps:get(inventory,Player),
    Items=inventory(Alloc),
    [Book]=[I||I<-Items,maps:get(type,I)=:=book],
    Entity#{initial_items=>Items,
        payload=>yonder_transfer_pg:player_snapshot_payload(Player#{inventory=>Items,starter_guide=>maps:get(id,Book)})}.

%% Only newly created characters carry this checkpointed first-login marker.
%% Return the private read view to the joining session, never to nearby players.
first_login(P)->
    case maps:get(starter_guide,P,0) of
        0->{P,[]};
        Id->Next=P#{starter_guide=>0},
            case yonder_player:item_by_id(P,Id) of
                {ok,#{type:=book}}->Reader=P#{id=>maps:get(entity_id,P,maps:get(id,P,0))},
                    {Next,[yonder_document_actions:view(#{},Reader,Id,1,guide_page(Id),2)]};
                _->{Next,[]}
            end
    end.

%% Keep the request bounded and verify inventory references before admitting
%% any writes. Empty initial inventories remain valid for imported characters.
valid(Entity) ->
    try rows(Entity) of [_|_]->true catch _:_ -> false end.
rows(#{id:=Id,kind:=player,payload:=Payload}=Entity) ->
    Items=maps:get(initial_items,Entity,[]),
    true=is_list(Items) andalso length(Items)=<item_count(),
    #{version:=1,inventory_order:=Order,selected:=none}=binary_to_term(Payload,[safe]),
    Ids=[maps:get(id,I)||I<-Items],
    true=Order=:=Ids andalso length(Ids)=:=length(lists:usort(Ids)),
    Root=maps:remove(initial_items,Entity),
    Children=[begin
        true=yonder_identity:kind(maps:get(id,I))=:=item,
        []=yonder_item:contents(I),
        (maps:with([region_x,region_y,chunk_x,chunk_y],Root))#{
            id=>maps:get(id,I),kind=>item,owner_epoch=>1,container_id=>Id,
            payload_version=>1,payload=>yonder_transfer_pg:item_payload(I)}
    end || I<-Items],
    [Root|Children].
