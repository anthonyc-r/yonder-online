-module(yonder_civic_construction).
-export([actions/3,plan/7,label/1,duration/1,recipes/0]).

%% Civic structures use the same small, timed contributions as walls. Existing
%% foundations retain their remaining materials and can be continued in-world.
recipes()->[{2150,watchtower,100},{2151,market_stall,10},{2152,mint,10}].
label(2153)-><<"Continue">>;
label(A)->{A,Type,_}=lists:keyfind(A,1,recipes()),yonder:item_name(Type).
duration(P)->
    Q=case yonder_player:selected_item(P) of {ok,I}->yonder_craft:effective_ql(I);_->1.0 end,
    Power=(maps:get(construction,maps:get(skills,P,#{}),1.0)+Q)/2,
    max(2000,round(8000/(1+max(0,Power-1)/50))).
actions(W,P,T)->
    try
        tool(P),ensure(maps:get(mine_cell,P,0)=:=0,<<"Build on the surface">>),
        ensure(yonder_context:can_examine(W,P,T),<<"Move within reach">>),
        case T of
            {tile,X,Y}->placement(W,X,Y),[{A,label(A)}||{A,_,_}<-recipes()];
            {item,Id}->I=maps:get(Id,maps:get(items,W),#{}),
                ensure(lists:keymember(maps:get(type,I,none),2,recipes()) andalso
                    not yonder_civic_actions:project_complete(I),<<"Choose unfinished construction">>),
                [{2153,label(2153)}];
            _->[]
        end
    catch throw:{expansion,_}->[] end.
plan(W,P,A,T,Now,Alloc,Roll)->
    try
        ensure(lists:keymember(A,1,actions(W,P,T)),<<"That construction action is not available">>),
        Tool=tool(P),ensure(alive(Tool,Now),<<"The selected tool has decayed">>),
        {Old,I,Op}=case T of
            {tile,X,Y}->{A,Type,_}=lists:keyfind(A,1,recipes()),
                Project=#{remaining=>maps:from_list(yonder_civic_actions:costs(Type)),mass=>0.0,quality_mass=>0.0,complete=>false},
                New=(yonder_item:new(Alloc(),Type,1.0))#{fixed=>true,tile_x=>X,tile_y=>Y,ox=>0.5,oy=>0.5,
                    last_decay_ms=>Now,contents=>[],civic=>#{listings=>#{},tax_remainder=>0,royal_remainder=>0,project=>Project}},
                {absent,New,A-2148};
            {item,Id}->Existing=maps:get(Id,maps:get(items,W)),ensure(alive(Existing,Now),<<"The structure has decayed">>),{Existing,Existing,31}
        end,
        {_,_,Steps}=lists:keyfind(maps:get(type,I),2,recipes()),
        Meta=maps:get(civic,I),Project0=maps:get(project,Meta),Remaining=maps:get(remaining,Project0),
        Materials=[{Ty,min(Kg/Steps,maps:get(Ty,Remaining,0.0))}||{Ty,Kg}<-yonder_civic_actions:costs(maps:get(type,I)),maps:get(Ty,Remaining,0.0)>0.000001],
        Consumed=lists:foldl(fun({Ty,Kg},Acc)->yonder_expansion:consume_type(Acc,Ty,Kg) end,P,Materials),
        Q=material_quality(P,Consumed),Skills=maps:get(skills,P),Skill=maps:get(construction,Skills,1.0),
        Chance=yonder_craft:success_chance((Skill+yonder_craft:effective_ql(Tool))/2,20,Q),
        Success=case Roll of validate->true;success->true;fail->false;roll->rand:uniform()*100=<Chance end,
        Used=case Success of true->Consumed;false->yonder_expansion:damage_attempted_materials(P,Consumed) end,
        Worn=yonder_expansion:wear(Used,Tool),
        After=case Roll of validate->Worn;_->yonder_mind:gain(Worn#{skills=>Skills#{construction=>yonder_craft:tick_skill(construction,Skill)}}) end,
        Base=(yonder_economy:plan(P,After,[]))#{expansion=>true,read_ground=>[],now=>Now},
        Plan=case Success of
            false->Base#{text=><<"Construction failed; the materials were damaged.">>};
            true->
                R=lists:foldl(fun({Ty,Kg},Acc)->Acc#{Ty=>max(0.0,maps:get(Ty,Acc)-Kg)} end,Remaining,Materials),
                Mass=lists:sum([Kg||{_,Kg}<-Materials]),Total=maps:get(mass,Project0)+Mass,
                AddedQ=case Roll of validate->min(Skill,Q);_->yonder_craft:roll_quality(Skill,Q) end,
                QM=maps:get(quality_mass,Project0)+AddedQ*Mass,
                Done=lists:all(fun(Kg)->Kg<0.000001 end,maps:values(R)),
                Project1=Project0#{remaining=>R,mass=>Total,quality_mass=>QM,complete=>Done},
                Next=I#{quality=>QM/Total,civic=>Meta#{project=>Project1}},Id1=maps:get(id,I),
                Assets=#{site=>Id1,project=>Project1,quality=>QM/Total},
                Base#{expected_ground=>[{Id1,Old}],ground=>[{put,Next}],events=>[{spawn,Next}],
                    civic=>[{command,Op,Id1,0,<<>>,{maps:get(tile_x,I),maps:get(tile_y,I)},Assets}],
                    text=>case Done of true-><<"Construction complete.">>;false-><<"You continue construction.">> end}
        end,
        {ok,Plan#{messages=>[{inventory,After},{skills,After},{log,maps:get(text,Plan)}]}}
    catch throw:{expansion,E}->{error,E} end.
material_quality(P,Consumed)->
    Left=maps:from_list([{maps:get(id,I),yonder_item:weight(I)}||I<-maps:get(inventory,Consumed)]),
    Used=[{yonder_item:weight(I)-maps:get(maps:get(id,I),Left,0.0),yonder_craft:effective_ql(I)}||I<-maps:get(inventory,P)],
    Mass=lists:sum([K||{K,_}<-Used]),
    lists:sum([K*Q||{K,Q}<-Used])/max(0.000001,Mass).
tool(P)->
    case yonder_player:selected_item(P) of
        {ok,#{type:=Ty}=I} when Ty=:=mallet;Ty=:=metal_hammer->I;
        _->throw({expansion,<<"Activate a mallet or metal hammer">>}) end.
placement(W,X,Y)->
    ensure(yonder_map:tile_in_map(X,Y,maps:get(width,W),maps:get(height,W)) andalso
        yonder_map:height_at(maps:get(corners,W),X+0.5,Y+0.5,maps:get(width,W),maps:get(height,W))>=0,<<"Choose dry ground">>),
    ensure(lists:all(fun(I)->not maps:get(fixed,I,false) orelse maps:is_key(animal,I) orelse maps:get(type,I)=:=court_docket orelse
        abs(maps:get(tile_x,I,-100)-X)>1 orelse abs(maps:get(tile_y,I,-100)-Y)>1 end,maps:values(maps:get(items,W))),<<"Choose an unoccupied site">>).
alive(I,Now)->case yonder_item:settle(I,Now) of {ok,Next}->maps:get(type,Next)=:=maps:get(type,I);_->false end.
ensure(true,_)->ok;ensure(false,E)->throw({expansion,E}).
