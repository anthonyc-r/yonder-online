-module(yonder_surface).
-export([actions/3,plan/7,can_examine/3,examine/3,parent_id/1,occupied/1,fits_budget/2,
         render_entries/2,light_interval/2,light_deadline/1,items/1,age/3,released/4,
         consume_start/5,consume_step/5,rotation_start/4,rotation_plan/6,displayable_type/1]).

%% Displayed props are bounded owned children, not independent world roots.
%% Slots and footprints are authored in metres against the shipped meshes.
support(table)->{1.40,0.80,0.728028};
support(rough_table)->{1.08,0.59,0.715};
support(trestle_table)->{1.68,0.74,0.7952};
support(storage_crate)->{0.80,0.55,0.6435};
support(stone_plinth)->{0.60,0.60,1.10};
support(_)->none.

footprint(blackberry)->{0.07,0.06};
footprint(bread)->{0.25,0.25};
footprint(cooked_meat)->{0.22,0.22};
footprint(stew)->{0.20,0.20};
footprint(cooked_fish)->{0.09,0.30};
footprint(cooked_shellfish)->{0.10,0.07};
footprint(cooked_mushroom)->{0.11,0.10};
footprint(berry_nut_ration)->{0.18,0.14};
footprint(date_nut_ration)->{0.20,0.15};
footprint(mushroom_salad)->{0.24,0.20};
footprint(vegetable_salad)->{0.24,0.20};
footprint(herbed_fish)->{0.30,0.14};
footprint(travel_ration)->{0.25,0.18};
footprint(wooden_bowl)->{0.24,0.24};
footprint(wooden_cup)->{0.12,0.12};
footprint(clay_jar)->{0.40,0.40};
footprint(clay_pitcher)->{0.30,0.24};
footprint(serving_tray)->{0.60,0.40};
footprint(ceramic_vase)->{0.40,0.40};
footprint(wooden_plate)->{0.28,0.28};
footprint(carved_hare)->{0.10,0.08};
footprint(carved_deer)->{0.20,0.10};
footprint(model_rowboat)->{0.42,0.18};
footprint(heather_bundle)->{0.17,0.12};
footprint(wreath)->{0.50,0.50};
footprint(pressed_flower_frame)->{0.36,0.36};
footprint(carved_game_board)->{0.75,0.55};
footprint(carved_die)->{0.045,0.045};
footprint(stone_owl)->{0.42,0.36};
footprint(candle)->{0.08,0.08};
footprint(candleholder)->{0.18,0.18};
footprint(rushlight)->{0.05,0.05};
footprint(clay_lamp)->{0.18,0.14};
footprint(metal_lantern)->{0.24,0.24};
footprint(wooden_spoon)->{0.04,0.20};
footprint(reed_table_basket)->{0.32,0.24};
footprint(clay_salt_cellar)->{0.10,0.10};
footprint(ceramic_mug)->{0.13,0.10};
footprint(folded_napkin)->{0.16,0.12};
footprint(berry_bread)->{0.23,0.18};
footprint(mushroom_bread)->{0.24,0.18};
footprint(metal_tankard)->{0.15,0.12};
footprint(metal_bell)->{0.35,0.35};
footprint(_)->none.

displayable_type(T)->footprint(T)=/=none.
%% Bound the actual rotated rectangle, including diagonal headings and legacy
%% tabletop turns. Rendering and placement use the same saved orientation.
oriented_footprint(C)->case footprint(maps:get(type,C,none)) of
    {W,D}->case lists:member(maps:get(type,C),[wooden_bowl,wooden_cup,clay_jar,
            ceramic_vase,wooden_plate,wreath,candle,candleholder,metal_bell,stew]) of
        true->{W,D}; %% Circular props occupy the same space at every heading.
        false->A=yonder_furniture:yaw(C),Cos=abs(math:cos(A)),Sin=abs(math:sin(A)),
            {W*Cos+D*Sin,D*Cos+W*Sin} end;
    none->none end.

parent_id({surface_item,Id,_,_})->Id;
parent_id(_)->none.
items(I)->[C||{_,C}<-lists:sort(maps:to_list(maps:get(surface_items,I,#{})))].
occupied(I)->map_size(maps:get(surface_items,I,#{}))>0.
fits_budget(I,C)->descendants(I)+1+descendants(C)=<48.
selected(P)->case yonder_player:selected_item(P) of {ok,I}->I;_->#{type=>hand} end.

root(W,P,Id)->
    I=maps:get(Id,maps:get(items,W,#{}),none),
    ensure(is_map(I),<<"That furniture is no longer there">>),
    ensure(support(maps:get(type,I))=/=none andalso maps:get(ship_id,I,0)=:=0,
           <<"Choose a flat furniture surface">>),
    ensure(yonder_context:item_in_reach(W,P,I),<<"Too far away">>),
    ensure(yonder_lock:source_allowed(W,P,I),<<"You need a matching key">>),I.
resolve(W,P,{surface_item,Id,Slot,Expected}) when is_integer(Slot),Slot>=0,Slot<8->
    I=root(W,P,Id),C=maps:get(Slot,maps:get(surface_items,I,#{}),none),
    ensure(is_map(C) andalso maps:get(id,C,none)=:=Expected,<<"That surface item has changed">>),{I,C};
resolve(_,_,_)->fail(<<"That surface item has changed">>).
can_examine(W,P,T)->try resolve(W,P,T),true catch throw:{expansion,_}->false end.
examine(W,P,T)->try
    {I,C}=resolve(W,P,T),{VW,VC}=virtual(W,I,C),
    Details=yonder_expansion:describe(VW,P,{item,maps:get(id,VC)},erlang:system_time(millisecond)),
    iolist_to_binary(io_lib:format("You examine ~s on the furniture, QL ~.1f, damage ~B, ~.2f kg.~s~s",
        [yonder_item:display_name(C),float(maps:get(quality,C)),yonder_item:damage(C),
         yonder_item:weight(C),yonder_item_identity:describe(C),[yonder_history:describe(C),Details]]))
    catch throw:{expansion,E}->E end.

actions(W,P,{item,Id})->try
    _=root(W,P,Id),C=selected(P),ensure(eligible(C),<<"Activate a small item to place here">>),
    ensure(maps:get(id,C,none)=/=Id,<<"Choose a different item">>),
    [{1940,<<"Place on surface">>}]
    catch throw:{expansion,_}->[] end;
actions(W,P,{surface_item,_,_,_}=T)->try
    {I,C}=resolve(W,P,T),{VW,VC}=virtual(W,I,C),
    Extra=[{A,L}||{A,L}<-yonder_expansion:actions(VW,P,{item,maps:get(id,VC)}),lists:member(A,[402,403,1920,1944,1947])],
    Rotation=case eligible(C) of true->[{1942,<<"Rotate left">>},{1943,<<"Rotate right">>}];false->[] end,
    [{1,<<"Examine">>},{1941,<<"Take">>}]++Rotation++consume_actions(C)++Extra++yonder_serving:draw_actions(W,P,T)++yonder_vase:actions(W,P,T)++yonder_surface_container:actions(W,P,T)++yonder_bell:actions(W,P,T)
    catch throw:{expansion,_}->[] end;
actions(_,_,_)->[].

eligible(C)->footprint(maps:get(type,C,none))=/=none andalso not occupied(C) andalso
    (yonder_lock:attachments(C)=:=[] orelse yonder_vase:displayable(C)) andalso
    %% Fluid vessels keep their contents; no nested furniture or containers.
    lists:all(fun(I)->yonder_lock:children(I)=:=[] end,yonder_item:contents(C)).
settled(I,Now,Claims)->case yonder_item:advance(I,Now,Claims) of {ok,N}->N;_->fail(<<"The item has decayed">>) end.

%% Pin the exact support pose and prop orientation when the timer starts.
%% Contents, condition and fuel are deliberately read again at completion.
rotation_start(W,P,A,T) when A=:=1942;A=:=1943->try
    {_,I,C,Slot}=rotation_current(W,P,T,erlang:system_time(millisecond)),
    _=rotation_candidate(I,C,Slot,A),{ok,rotation_signature(I,C,T)}
    catch throw:{expansion,E}->{error,E} end.
rotation_plan(W,P,A,T,Signature,Now) when A=:=1942;A=:=1943->try
    {Old,I,C,Slot}=rotation_current(W,P,T,Now),
    ensure(rotation_signature(I,C,T)=:=Signature,<<"The surface item moved or was turned">>),
    {ok,rotate(W,P,A,Old,I,C,Slot,Now)}
    catch throw:{expansion,E}->{error,E} end.
rotation_current(W,P,{surface_item,_,Slot,_}=T,Now)->
    {Old,_}=resolve(W,P,T),I=settled(Old,Now,yonder_decay:claims(Old)),
    {_,C}=resolve(W#{items=>(maps:get(items,W))#{maps:get(id,I)=>I}},P,T),
    ensure(eligible(C),<<"That item cannot be turned on a surface">>),{Old,I,C,Slot};
rotation_current(_,_,_,_)->fail(<<"Choose an item on a furniture surface">>).
rotation_signature(I,C,T)->{T,maps:get(type,I),
    maps:with([tile_x,tile_y,ox,oy,mine_cell,floor_z,ship_id],I),
    yonder_furniture:yaw(I),maps:get(type,C),yonder_furniture:yaw(C)}.
rotation_candidate(I,C,Slot,A)->
    Next=yonder_furniture:turn(C,case A of 1942->-1;1943->1 end),
    ensure(fits_slot(I,Next,Slot),<<"There is not enough clear space to turn that item">>),Next.
rotate(W,P,A,Old,I,C,Slot,Now)->
    Next=rotation_candidate(I,C,Slot,A),
    N=I#{surface_items=>(maps:get(surface_items,I))#{Slot=>Next}},
    finish(W,P,P,Old,N,Now,<<"You turn the item on the furniture.">>).

plan(W,P,A,T,Now,Alloc,Roll)->try
    case {A,T} of
        {1940,{item,Id}}->
            Old=root(W,P,Id),I=settled(Old,Now,yonder_decay:claims(Old)),
            C0=selected(P),ensure(eligible(C0),<<"Activate a small item to place here">>),
            C=settled(C0,Now,carried),ensure(eligible(C),<<"That item cannot be placed here">>),
            ensure(maps:get(id,C)=/=Id,<<"Choose a different item">>),
            ensure(fits_budget(I,C),<<"Clear some items from the furniture first">>),
            Slot=free_slot(I,C),{ok,_,After}=yonder_player:take_id(P,maps:get(id,C)),
            Props=maps:get(surface_items,I,#{}),N=I#{surface_items=>Props#{Slot=>yonder_item:strip_world(C)}},
            {ok,finish(W,P,After,Old,N,Now,<<"You place the item on the furniture.">>)};
        {_,{surface_item,_,Slot,_}}->
            {Old,_}=resolve(W,P,T),I=settled(Old,Now,yonder_decay:claims(Old)),
            SW=W#{items=>(maps:get(items,W))#{maps:get(id,I)=>I}},
            {_,C}=resolve(SW,P,T),
            case A of
                _ when A=:=1942;A=:=1943->
                    ensure(eligible(C),<<"That item cannot be turned on a surface">>),
                    {ok,rotate(W,P,A,Old,I,C,Slot,Now)};
                1941->ensure(yonder_player:item_by_id(P,maps:get(id,C))=:=none,<<"Item identity conflict">>),
                    N=without_slot(I,Slot),After=yonder_player:add_item(P,yonder_item:strip_world(C)),
                    {ok,finish(W,P,After,Old,N,Now,<<"You take the item from the furniture.">>)};
                _->ensure(lists:member(A,[402,403,1920,1944,1947,1948]),<<"That action is not available">>),
                    ensure(A=/=1948 orelse not yonder_trap:armed(yonder_trap:storage(I),Now),<<"Open the container first">>),
                    {VW,VC}=virtual(SW,I,C),
                    case yonder_expansion:plan(VW,P,A,{item,maps:get(id,VC)},Now,Alloc,Roll) of
                        {error,ChildError}->{error,ChildError};
                        {ok,ChildPlan}->
                            NC=case maps:get(ground,ChildPlan) of []->C;[{put,Changed}]->yonder_item:strip_world(Changed) end,
                            N=I#{surface_items=>(maps:get(surface_items,I))#{Slot=>NC}},
                            ensure(A=/=1947 orelse descendants(N)=<48,<<"Clear some items from the furniture first">>),
                            Plan=finish(W,P,maps:get(player,ChildPlan),Old,N,Now,maps:get(text,ChildPlan,<<"Work complete.">>)),
                            %% Only the committed social event crosses this adapter;
                            %% all ownership reads and writes belong to the parent.
                            {ok,maps:merge(Plan#{messages=>maps:get(messages,ChildPlan)},
                                maps:with([die_roll_event],ChildPlan))}
                    end
            end;
        _->fail(<<"Choose a furniture surface">>)
    end
    catch throw:{expansion,E}->{error,E} end.

finish(W,Before,After,Old,N,Now,Text)->finish(W,Before,After,Old,N,Now,Text,[]).
finish(W,Before,After,Old,N,Now,Text,Consumed)->
    Id=maps:get(id,Old),Expected=maps:get(Id,maps:get(stored_items,W,#{}),Old),
    %% Settlement may release props whose host decayed; persist those spills too.
    Spilled=[ground_at(C,Old)||C<-yonder_lock:released(Old,N,Now,yonder_decay:claims(Old)),
             not carried(After,maps:get(id,C)),not lists:member(maps:get(id,C),Consumed)],
    (yonder_economy:plan(Before,After,[]))#{expansion=>true,now=>Now,
        expected_ground=>[{Id,Expected}],read_ground=>[{Id,Expected}],
        ground=>[{put,N}]++[{put,C}||C<-Spilled],events=>[{spawn,N}]++[{spawn,C}||C<-Spilled],
        text=>Text,messages=>[{inventory,After},{log,Text}]}.
carried(P,Id)->yonder_player:item_by_id(P,Id)=/=none.
ground_at(C,I)->maps:merge(yonder_item:strip_world(C),maps:with([tile_x,tile_y,ox,oy,mine_cell,floor_z],I)).
virtual(W,I,C)->N=ground_at(C,I),{W#{items=>(maps:get(items,W,#{}))#{maps:get(id,C)=>N}},N}.
without_slot(I,Slot)->case maps:remove(Slot,maps:get(surface_items,I,#{})) of
    M when map_size(M)=:=0->maps:remove(surface_items,I);M->I#{surface_items=>M} end.
descendants(I)->lists:sum([1+descendants(C)||C<-yonder_lock:children(I)]).

%% Eight deterministic anchors, tested against every occupied rectangle. Large
%% props use the centre; small props first use the corners to keep space clear.
anchors({W,D,_})->[{0,0.0,0.0},{1,-W*0.33,-D*0.29},{2,W*0.33,-D*0.29},
    {3,-W*0.33,D*0.29},{4,W*0.33,D*0.29},{5,0.0,-D*0.29},{6,0.0,D*0.29},{7,W*0.33,0.0}].
free_slot(I,C)->
    S=support(maps:get(type,I)),{W,D,_}=S,{CW,CD}=oriented_footprint(C),
    ensure(CW=<W+1.0e-7 andalso CD=<D+1.0e-7,<<"That item is too large for this surface">>),
    As=anchors(S),Order=case CW>W*0.45 orelse CD>D*0.65 of true->As;false->tl(As)++[hd(As)] end,
    Available=[Slot||{Slot,_,_}<-Order,not maps:is_key(Slot,maps:get(surface_items,I,#{})),fits_slot(I,C,Slot)],
    ensure(Available=/=[],<<"There is no clear space on that surface">>),hd(Available).
fits_slot(I,C,Slot)->
    S=support(maps:get(type,I)),{W,D,_}=S,{CW,CD}=oriented_footprint(C),As=anchors(S),
    {_,X,Z}=lists:keyfind(Slot,1,As),
    abs(X)+CW/2=<W/2+1.0e-7 andalso abs(Z)+CD/2=<D/2+1.0e-7 andalso
        lists:all(fun({OS,OC})->case OS=:=Slot of true->true;false->
            {_,OX,OZ}=lists:keyfind(OS,1,As),{OW,OD}=oriented_footprint(OC),
            abs(X-OX)>=(CW+OW)/2+0.018 orelse abs(Z-OZ)>=(CD+OD)/2+0.018
        end end,maps:to_list(maps:get(surface_items,I,#{}))).

%% Slots remain in the support's local plane; rotate the complete assembly.
%% Protocol encoding also calls this function, so its parts are world-aligned.
render_entries(I,Now)->case support(maps:get(type,I,none)) of
    none->[];
    S->{_,_,H}=S,As=anchors(S),
        lists:flatmap(fun({Slot,C})->{_,X,Z}=lists:keyfind(Slot,1,As),
            Limit=case maps:get(type,C) of ceramic_vase->2;_->1 end,
            Parts=lists:sublist(yonder_expansion:render(C,Now),Limit),
            [begin [Part]=yonder_furniture:render(I,[{T,X+PX,H+PY,Z+PZ,
                    SX,SY,SZ,Yaw,R,G,B}]),
                {Part,Slot,maps:get(id,C),case Index of 1->yonder_mining:light_ms(C,Now);_->0 end}
            end||{{T,PX,PY,PZ,SX,SY,SZ,Yaw,R,G,B},Index}<-lists:zip(Parts,lists:seq(1,length(Parts)))]
         end,lists:sort(maps:to_list(maps:get(surface_items,I,#{}))))
    end.
%% Storage projections see reference-only payloads. The derived deadline lets
%% them schedule the root without reading or ticking each child separately.
light_deadline(I)->case [maps:get(heat_tick,C,0)+maps:get(fuel_ms,C,0)||C<-items(I),
                         maps:get(lit,C,false),maps:get(fuel_ms,C,0)>0] of
    []->0;Times->lists:min(Times) end.
light_interval(I,Now)->case maps:get(surface_light_until,I,light_deadline(I)) of
    0->0;Due->max(1,min(30000,Due-Now)) end.

age(I,Now,Claims)->case maps:find(surface_items,I) of
    error->I;
    {ok,Cs}->N=maps:filtermap(fun(_,C)->case yonder_item:advance(C,Now,Claims) of
        {ok,Live}->{true,Live};_->false end end,Cs),
        case map_size(N) of 0->maps:remove(surface_items,I);_->I#{surface_items=>N} end
    end.
released(Old,New,Now,Claims)->
    Kept=case New of gone->[];_->[maps:get(id,C)||C<-items(New)] end,
    lists:flatmap(fun(C)->case lists:member(maps:get(id,C),Kept) of true->[];false->spill(C,Now,Claims) end end,items(Old)).
spill(C,Now,Claims)->case yonder_item:advance(C,Now,Claims) of
    {ok,N}->[N]++yonder_lock:released(C,N,Now,Claims);
    {scrap,N}->[N]++spill_children(C,Now,Claims);
    gone->spill_children(C,Now,Claims)
    end.
spill_children(C,Now,Claims)->lists:flatmap(fun(I)->spill(I,Now,Claims) end,yonder_item:contents(C))++
    yonder_lock:released(C,gone,Now,Claims).
ensure(true,_)->ok;ensure(false,E)->fail(E).
fail(E)->throw({expansion,E}).

%% Table consumption uses the existing player consumption clock. A sip and its
%% condition delta commit together with the authoritative parent-owned source.
consume_actions(C)->case yonder_condition:is_food(maps:get(type,C)) of
    true->[{1945,<<"Eat">>}];
    false->case drinkable(C) of true->[{1946,<<"Drink">>}];false->[] end end.
drinkable(C)->yonder_fluids:type(C)=:=water andalso yonder_fluids:capacity(C)>0.
consume_start(W,P,A,T,Now)->try
    {Old,_}=resolve(W,P,T),I=settled(Old,Now,yonder_decay:claims(Old)),
    {_,C}=resolve(W#{items=>(maps:get(items,W))#{maps:get(id,I)=>I}},P,T),
    Source=case A of
        1945->ensure(yonder_condition:is_food(maps:get(type,C)) andalso maps:get(type,C)=/=water,<<"That is not edible">>),C;
        1946->ensure(drinkable(C),<<"There is no water to drink">>),
            [Water|_]=[X||#{type:=water}=X<-yonder_item:contents(C),yonder_item:weight(X)>0],Water
    end,
    Type=maps:get(type,Source),
    case yonder_condition:consume_plan(maps:get(condition,P),Type,yonder_item:weight(Source),yonder_craft:effective_ql(Source)) of
        {error,Reason}->{error,Reason};
        {ok,Cons,Ms}->{ok,Type,Cons#{surface_source=>#{target=>T,id=>maps:get(id,Source),type=>Type,action=>A}},Ms}
    end
    catch throw:{expansion,E}->{error,E} end.
consume_step(W,P,#{surface_source:=#{target:=T,id:=SourceId,type:=Type,action:=A}}=Cons,Dt,Now)->try
    {Old,_}=resolve(W,P,T),I=settled(Old,Now,yonder_decay:claims(Old)),
    {_,C}=resolve(W#{items=>(maps:get(items,W))#{maps:get(id,I)=>I}},P,T),
    Source=case A of
        1945->C;
        1946->ensure(drinkable(C),<<"There is no water to drink">>),
            case yonder_item:content_by_id(C,SourceId) of {ok,Water}->Water;_->fail(<<"That water has changed">>) end
    end,
    ensure(maps:get(id,Source)=:=SourceId andalso maps:get(type,Source)=:=Type andalso
        yonder_consumption:same_mass(Source,Cons),<<"That serving has changed">>),
    {AfterCondition,NextCons}=yonder_consumption:portion(maps:get(condition,P),Source,Cons,Dt),
    Left=maps:get(mass_left,NextCons),
    {surface_item,_,Slot,_}=T,
    N=case A of
        1945->case Left=<0.0 of
            true->without_slot(I,Slot);
            false->I#{surface_items=>(maps:get(surface_items,I))#{Slot=>C#{weight=>Left}}} end;
        1946->NC=yonder_consumption:replace_water(C,SourceId,Left),
            I#{surface_items=>(maps:get(surface_items,I))#{Slot=>NC}}
    end,
    %% Deliberate consumption is excluded from decay spill handling. In
    %% particular, eating the last bite must not recreate the original food.
    Plan=finish(W,P,P#{condition=>AfterCondition},Old,N,Now,<<>>,[SourceId]),
    {ok,Plan#{messages=>[]},NextCons}
    catch throw:{expansion,E}->{error,E} end.
