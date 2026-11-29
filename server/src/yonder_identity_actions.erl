-module(yonder_identity_actions).
-export([actions/3,validate/6,plan/7,label/1,duration/2,repair_timing/3]).

label(1400)-><<"Name">>;label(1401)-><<"Inscribe">>;label(1402)-><<"Repair">>.
duration(1400,_)->0;
duration(_,P)->round(5000*yonder_condition:stamina_duration_scale(P)).
%% Freeze the rate at admission so one bar represents the whole repair.
%% Body mass (not cargo) and repair skill set time per damage point.
repair_timing(W,P,Id)->
    case check(W,P,1402,Id) of
        {ok,I,_}->
            Level=maps:get(repair,maps:get(skills,P,#{}),1.0),
            Interval=round(max(500,min(10000,1000*(1+math:sqrt(yonder_item:body_weight(I)))*
                yonder_condition:stamina_duration_scale(P)/(1+(max(1,min(100,Level))-1)/100)))),
            Points=yonder_item:damage(I),
            case Points>0 of true->{ok,#{interval=>Interval,remaining=>Points,total_ms=>Interval*Points}};
                false->{error,<<"This item needs no repairs">>} end;
        Error->Error end.
actions(W,P,{K,Id}) when K=:=inv;K=:=item;K=:=contained->
    lists:filtermap(fun(A)->case check(W,P,A,Id) of
        {ok,I,_}->D=maps:get(identity,I,#{}),Allowed=case A of
            1400->true;1401->maps:get(inscriptions,D,[])=:=[];1402->yonder_item:damage(I)>0 end,
            case Allowed of true->{true,{A,label(A)}};false->false end;
        _->false end end,[1400,1401,1402]);
actions(_,_,_)->[].
validate(W,P,A,Id,Text,ToolId)->
    case check(W,P,A,Id) of
        {ok,I,direct}->case yonder_item:damage(I)>0 of true->ok;false->{error,<<"This item needs no repairs">>} end;
        {ok,I,none}->case yonder_item_identity:mark(I,P,name,Text,0) of {ok,_}->ok;E->E end;
        {ok,I,Tool}->case maps:get(id,Tool)=:=ToolId of
            false->{error,<<"The activated tool changed">>};
            true when A=:=1402->case yonder_item:damage(I)>0 of true->ok;false->{error,<<"This item needs no repairs">>} end;
            true->case yonder_item_identity:mark(I,P,op(A),Text,0) of {ok,_}->ok;E->E end end;
        E->E end.
op(1400)->name;op(1401)->inscribe.
check(W,P,A,Id)->check(W,P,A,Id,erlang:system_time(millisecond)).
check(W,P,A,Id,Now)->try
    ensure(lists:member(A,[1400,1401,1402]),<<"Unknown marking action">>),
    Stored=case yonder_player:item_by_id(P,Id) of
        {ok,V}->ensure(not maps:is_key(vessel,V),<<"Place the ship first">>),V;
        _->case maps:find(Id,maps:get(items,W,#{})) of
            {ok,V}->ground_target(W,P,A,V,Now);
            error when A=:=1400->{_,_,V}=contained_basket(W,P,Id,Now),V;
            error->ground_target(W,P,A,#{},Now) end end,
    I=settled(Stored,Now),Direct=A=:=1402 andalso yonder_item_identity:tool_repair_skill(I)=/=none,
    ensure(Direct orelse yonder_item_identity:eligible(I)
        orelse (A=:=1400 andalso yonder_item_identity:nameable(I)),<<"This item cannot be marked or repaired">>),
    case A of
        1402 when Direct->{ok,I,direct};
        1400->{ok,I,none};
        _->Tool=case yonder_player:selected_item(P) of {ok,S}->settled(S,Now);_->throw({identity,<<"Activate a suitable tool first">>}) end,
            ensure(maps:get(id,Tool)=/=Id andalso yonder_item:damage(Tool)<100,<<"Use a separate intact tool">>),
            Types=case A of 1402->{Ts,_}=yonder_item_identity:repair_spec(I),Ts;_->[yonder_item_identity:mark_tool(I)] end,
            ensure(lists:member(maps:get(type,Tool),Types),iolist_to_binary([<<"Activate a ">>,yonder:item_name(hd(Types))])),
            {ok,I,Tool} end
catch throw:{identity,E}->{error,E} end.
ground_target(_W,P,_A,#{vessel:=Ship}=V,_Now)->
    ensure(maps:get(launched,Ship,false),<<"Finish construction first">>),
    ensure(abs(maps:get(speed,Ship,0.0))<0.05,<<"Stop the ship first">>),
    Helm=maps:get(helm,Ship,0),ensure(Helm=:=0 orelse Helm=:=maps:get(id,P,none),<<"Someone else holds the helm">>),
    ensure(yonder_vessel_actions:in_reach(P,V) andalso yonder_lock:allowed(P,V),<<"You need nearby access to this ship">>),
    V;
ground_target(W,P,1400,V,Now)->
    ensure(basket(V)
        andalso maps:is_key(tile_x,V) andalso maps:is_key(tile_y,V),
        <<"Choose a basket on the ground">>),
    ensure(maps:get(ship_id,V,0)=:=0 andalso not maps:get(fixed,V,false),
        <<"Choose a free-standing container">>),
    ensure(yonder_context:item_in_reach(W,P,V),<<"Move closer on the same floor">>),
    ensure(yonder_lock:source_allowed(W,P,V),<<"You need a matching key">>),
    ensure(not yonder_trap:armed(yonder_trap:storage(V),Now),<<"Open the container first">>),V;
ground_target(W,P,1402,V,Now)->
    ensure((yonder_furniture:repairable(V) orelse yonder_item_identity:tool_repair_skill(V)=/=none)
        andalso maps:is_key(tile_x,V) andalso maps:is_key(tile_y,V),
        <<"Choose a repairable tool or furniture placed on the ground">>),
    ensure(maps:get(ship_id,V,0)=:=0 andalso not maps:get(fixed,V,false),
        <<"Choose a free-standing tool or furniture placed on the ground">>),
    ensure(yonder_context:item_in_reach(W,P,V),<<"Move closer on the same floor">>),
    ensure(yonder_lock:source_allowed(W,P,V),<<"You need a matching key">>),
    ensure(not yonder_trap:armed(yonder_trap:storage(V),Now),<<"Open the container first">>),
    %% Condition repairs do not move the support or invalidate other rests.
    ensure(yonder_item:damage(V)<100,<<"This item has been destroyed">>),V;
ground_target(_,_,_,_,_)->throw({identity,<<"Take the item into your inventory first">>}).
basket(#{type:=T})->lists:member(T,[reed_basket,twig_basket,reed_table_basket]);
basket(_)->false.
contained_basket(W,P,Id,Now)->
    Cid=maps:get(open_container,P,none),
    case yonder_water:source(W,P,Cid) of
        {ok,Where,C} when Where=:=carried;Where=:=ground->
            ensure(yonder_item:is_container(C) andalso not maps:is_key(vessel,C)
                andalso maps:get(ship_id,C,0)=:=0 andalso yonder_item:damage(C)<100,
                <<"Open a nearby container first">>),
            ensure(not yonder_trap:armed(yonder_trap:storage(C),Now),<<"Open the container first">>),
            case yonder_item:content_by_id(C,Id) of
                {ok,I}->ensure(basket(I),<<"Choose a basket in the open container">>),
                    ensure(yonder_lock:allowed(P,I),<<"You need a matching key">>),
                    ensure(not yonder_trap:armed(yonder_trap:storage(I),Now),<<"Open the basket first">>),
                    {Where,C,I};
                _->throw({identity,<<"The basket is no longer in the open container">>}) end;
        _->throw({identity,<<"Open a reachable container with a matching key first">>})
    end.
settled(I,Now)->case yonder_item:advance(I,Now) of
    {ok,N}->N;_->throw({identity,<<"This item has been destroyed">>}) end.
ensure(true,_)->ok;ensure(false,E)->throw({identity,E}).

plan(W,P,A,Id,Text,Now,Roll)->
    case check(W,P,A,Id,Now) of
        {error,_}=E->E;
        {ok,I,none}->case yonder_item_identity:mark(I,P,name,Text,Now) of
            {ok,Named}->finish_plan(W,P,P,Id,Named,Now,<<"Name set.">>);
            Error->Error end;
        {ok,I,Tool}->
            %% Material skills still govern inscriptions; every condition
            %% repair trains Repair and uses it for quality retention.
            Skill=case A of 1402->repair;_->{_,MarkSkill}=yonder_item_identity:repair_spec(I),MarkSkill end,
            Skills=maps:get(skills,P),S=maps:get(Skill,Skills,1.0),
            Success=case A of
                1402->true;
                _->Chance=yonder_craft:success_chance((S+yonder_craft:effective_ql(Tool))/2,10,maps:get(quality,I)),
                    case Roll of success->true;validate->true;fail->false;roll->rand:uniform()*100=<Chance end end,
            Result=case A of
                1402->case yonder_item:damage(I)>0 of
                    false->{error,<<"This item needs no repairs">>};
                    true->Loss=0.10-0.08*(max(1,min(100,S))-1)/99,
                        {ok,maps:remove(decay_state,I#{damage=>max(0,yonder_item:damage(I)-1),
                            quality=>max(1.0,maps:get(quality,I)-Loss),last_decay_ms=>Now})} end;
                _->case yonder_item_identity:mark(I,P,op(A),Text,Now) of {ok,N}->{ok,case Success of true->N;false->I end};E->E end end,
            case Result of
                {error,_}=Error->Error;
                {ok,Out}->After0=case Tool of direct->P;_->
                        {ok,WithTool}=yonder_player:replace_id(P,maps:get(id,Tool),Tool),yonder_expansion:wear(WithTool,Tool) end,
                    After=After0#{skills=>Skills#{Skill=>yonder_craft:tick_skill(S)}},
                    Msg=case Success of true-><<"Work complete.">>;
                        false-><<"The attempt failed; the markings and condition are unchanged.">> end,
                    finish_plan(W,P,After,Id,Out,Now,Msg)
            end
    end.

finish_plan(W,P,After,Id,Out,Now,Msg)->
    Base=(yonder_economy:plan(P,After,[]))#{expansion=>true,read_ground=>[],now=>Now},
    Plan=case yonder_player:item_by_id(P,Id) of
        {ok,_}->{ok,Next}=yonder_player:replace_id(After,Id,Out),Base#{player=>Next};
        _->case maps:find(Id,maps:get(items,W,#{})) of
          error->{Where,Container,_}=contained_basket(W,P,Id,Now),
            Named=Container#{contents=>[case maps:get(id,I)=:=Id of true->Out;false->I end
                ||I<-yonder_item:contents(Container)]},
            Updated=yonder_water:update_source(W,Base,Where,Container,Named),
            Expected=[{Cid,maps:get(Cid,maps:get(stored_items,W,#{}),OldRoot)}
                ||{Cid,OldRoot}<-maps:get(expected_ground,Updated)],
            Updated#{expected_ground=>Expected,read_ground=>Expected};
          {ok,Current}->Old=maps:get(Id,maps:get(stored_items,W,#{}),Current),
            Ground=Base#{expected_ground=>[{Id,Old}],read_ground=>[{Id,Old}],
                ground=>[{put,Out}],events=>[{spawn,Out}]},
            case maps:is_key(vessel,Out) of
                true->Ground#{vessel_action=>true};
                false->Spilled=[maps:merge(yonder_item:strip_world(C),
                        maps:with([tile_x,tile_y,ox,oy,mine_cell,floor_z],Out))
                    ||C<-yonder_lock:released(Old,Out,Now,yonder_decay:claims(Current))],
                    Ground#{ground=>[{put,Out}]++[{put,C}||C<-Spilled],
                        events=>[{spawn,Out}]++[{spawn,C}||C<-Spilled]}
            end end end,
    Final=maps:get(player,Plan),
    {ok,Plan#{messages=>[{inventory,Final},{skills,Final},{log,Msg}]}}.
