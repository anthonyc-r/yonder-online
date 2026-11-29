-module(yonder_animal_actions).
-export([actions/3,plan/8,info/4,near/3,environment/3,weapon/1]).

weapon(T)->yonder_combat:weapon(T).
selected(P)->case yonder_player:selected_item(P) of {ok,I}->I;_->#{id=>0,type=>hand} end.
actions(W,P,{contained,Id})->actions(W,P,{item,Id});
actions(W,P,{item,Id})->
    case maps:get(Id,maps:get(items,W),none) of
        #{animal:=A}=I->
            (case yonder_animal:food(maps:get(type,I),maps:get(type,selected(P))) of
                true->[{740,<<"Feed / tame">>}];false->[] end)++[{743,<<"Attack">>}]++case maps:get(owner,A)=:=maps:get(entity_id,P) andalso maps:get(leader,A,0)=:=0 andalso maps:get(rider,A,0)=:=0 of
                true->[{741,<<"Follow me">>},{742,<<"Stay here">>}];false->[] end++
                yonder_animal_handling:actions(W,P,I)++yonder_animal_care:actions(W,P,I);
        _->[]
    end;
actions(_,_,_)->[].
%% A bounded local index, shared by mate selection and active animal AI.
near(W,{X,Y},Radius)->
    Index=maps:get(items_by_chunk,W,#{}),Items=maps:get(items,W),
    Chunks=[{Cx,Cy}||Cx<-lists:seq(max(0,floor(X-Radius) div 32),max(0,floor(X+Radius) div 32)),
        Cy<-lists:seq(max(0,floor(Y-Radius) div 32),max(0,floor(Y+Radius) div 32))],
    Ids=lists:append([maps:keys(maps:get(K,Index,#{}))||K<-Chunks]),
    [I||Id<-lists:sublist(Ids,512),{ok,I}<-[maps:find(Id,Items)],yonder_map:in_range({X,Y},yonder_animal:position(I),Radius)].
info(W,P,Id,Now)->
    I=maps:get(Id,maps:get(items,W)),A=maps:get(animal,I),
    Own=maps:get(owner,A)=:=maps:get(entity_id,P),
    Skill=maps:get(animal_husbandry,maps:get(skills,P,#{}),1.0),
    Mates=case Own of false->[];true->lists:sublist([{maps:get(id,M),mate_label(M)}||M<-near(W,yonder_animal:position(I),2.0),
        maps:get(id,M)=/=Id,maps:is_key(animal,M),maps:get(type,M)=:=maps:get(type,I),
        maps:get(owner,maps:get(animal,M))=:=maps:get(entity_id,P),
        maps:get(sex,maps:get(animal,M))=/=maps:get(sex,A),(Skill<20 orelse yonder_animal:ready(M,Now))],32) end,
    {animal_info,Id,Own,yonder_animal:inspect(I,Now,Skill),Mates}.
mate_label(#{animal:=A}=I)->iolist_to_binary(io_lib:format("~s ~s (~B)",[maps:get(name,A),maps:get(type,I),maps:get(id,I)])).
plan(W,P,Act,Id,_Mate,_Name,Now,_Alloc) when Act>=744,Act=<747;Act>=770,Act=<777->
    case maps:get(Id,maps:get(items,W),none) of
        #{animal:=_}=I when Act>=770->yonder_animal_care:plan(W,P,Act,I,Now);
        #{animal:=_}=I->yonder_animal_handling:plan(W,P,Act,I,Now);
        _->{error,<<"No animal there">>}
    end;
plan(W,P,Act,Id,Mate,Name,Now,Alloc)->
    try
        I=case maps:get(Id,maps:get(items,W),none) of #{animal:=_}=Animal->Animal;_->fail(<<"No animal there">>) end,
        ensure(maps:get(type,I)=/=guard,<<"Guards cannot be tamed or commanded">>),
        ensure(yonder_context:item_in_reach(W,P,I),<<"Too far away or on another floor">>),
        ensure(yonder_animal:alive(I),<<"The animal has died">>),
        %% Due pregnancies/deaths must be applied by the durable lifecycle job.
        ensure(yonder_animal:next_due(I)>Now,<<"Animal lifecycle is settling; try again shortly">>),
        {Settled,[]}=yonder_animal:advance(I,Now),A=maps:get(animal,Settled),Owner=maps:get(entity_id,P),
        B=(yonder_economy:plan(P,P,[]))#{expansion=>true,read_ground=>[]},
        Plan=case Act of
            740->
                Food=selected(P),ensure(yonder_animal:food(maps:get(type,I),maps:get(type,Food)),<<"Activate suitable food first">>),
                ensure(Now>=maps:get(feed_at,A)+yonder_animal:cfg(feed_interval_ms),<<"Wait before feeding this animal again">>),
                ensure(maps:get(owner,A)=:=0 orelse maps:get(owner,A)=:=Owner,<<"This animal belongs to someone else">>),
                ensure(yonder_item:weight(Food)>=0.2,<<"At least 0.2 kg of food is needed">>),
                P1=consume_food(P,Food,Now),
                Fed=yonder_animal:feed(Settled,Now,1.0),FA=maps:get(animal,Fed),
                Progress=maps:get(taming,A,#{}),N=maps:get(Owner,Progress,0)+1,
                Needed=ceil(maps:get(taming_feeds,yonder_animal:spec(maps:get(type,I)))*(2.0-yonder_animal:modifier(I,taming))),
                NewOwner=case N>=Needed of true->Owner;false->maps:get(owner,A) end,
                %% Bound competing tamers; preserve this player's progress.
                Small=case map_size(Progress)>=8 andalso not maps:is_key(Owner,Progress) of true->#{};false->Progress end,
                New=Fed#{animal=>FA#{feed_at=>Now,owner=>NewOwner,taming=>case NewOwner>0 of true->#{};false->Small#{Owner=>N} end}},
                %% Every completed feeding trains care; finishing a tame adds a bonus.
                Trained=train(P1),
                P2=case maps:get(owner,A)=:=0 andalso NewOwner=:=Owner of true->train(Trained);false->Trained end,
                put(B#{player=>P2},I,New);
            741->owned(A,Owner),ensure(maps:get(leader,A,0)=:=0 andalso maps:get(rider,A,0)=:=0,<<"Stop leading or dismount first">>),put(B,I,Settled#{animal=>A#{command=>follow}});
            742->owned(A,Owner),ensure(maps:get(leader,A,0)=:=0 andalso maps:get(rider,A,0)=:=0,<<"Stop leading or dismount first">>),put(B,I,Settled#{animal=>A#{command=>stay}});
            743->fail(<<"Use combat engagement">>);
            1->
                owned(A,Owner),ensure(is_binary(Name) andalso byte_size(Name)>0 andalso byte_size(Name)=<48
                    andalso lists:all(fun(C)->C>=32 andalso C=<126 end,binary_to_list(Name)),<<"Use a name of 1 to 48 printable characters">>),
                put(B,I,Settled#{animal=>A#{name=>Name}});
            2->
                ensure(maps:get(ship_id,I,0)=:=0,<<"Animals cannot breed aboard ships">>),
                owned(A,Owner),Other=case maps:get(Mate,maps:get(items,W),none) of #{animal:=_}=M->M;_->fail(<<"Mate is no longer nearby">>) end,
                ensure(yonder_context:can_examine(W,P,{item,Mate}) andalso yonder_map:in_range(yonder_animal:position(I),yonder_animal:position(Other),2.0)
                    andalso clear(W,yonder_animal:position(I),yonder_animal:position(Other)),<<"Bring both parents together without a barrier">>),
                ensure(yonder_animal:next_due(Other)>Now,<<"Mate lifecycle is settling">>),
                {O,[]}=yonder_animal:advance(Other,Now),
                {Male,Female}=case maps:get(sex,A) of male->{Settled,O};female->{O,Settled} end,
                case yonder_animal:breed(Male,Female,Alloc(animal),Now,crypto:strong_rand_bytes(16)) of
                    {ok,NM,NF}->put(put(B#{player=>train(P)},maps:get(maps:get(id,NM),maps:get(items,W)),NM),maps:get(maps:get(id,NF),maps:get(items,W)),NF);
                    {error,E}->fail(E) end;
            _->fail(<<"Unknown animal action">>)
        end,
        After=maps:get(player,Plan),
        {ok,yonder_vessel_animals:adapt(W,Plan#{messages=>[{inventory,After},{skills,After},{log,<<"Animal action complete.">>}]})}
    catch throw:{animal,E0}->{error,E0} end.
train(P)->
    Skills=maps:get(skills,P,#{}),
    P#{skills=>Skills#{animal_husbandry=>yonder_craft:tick_skill(maps:get(animal_husbandry,Skills,1.0))}}.
owned(A,Owner)->ensure(maps:get(owner,A)=:=Owner,<<"Only the owner can do that">>).
ensure(true,_)->ok;ensure(false,E)->fail(E).
fail(E)->throw({animal,E}).
put(B,Old,New)->B#{expected_ground=>[{maps:get(id,Old),Old}|maps:get(expected_ground,B)],
    ground=>[{put,New}|maps:get(ground,B)],events=>[{spawn,New}|maps:get(events,B)]}.
clear(W,From,To)->
    Walls=maps:merge(maps:get(walls,W),maps:get(expansion_walls,W,#{})),
    yonder_map:in_range(yonder_collision:move(Walls,From,To),To,0.01).
environment(_,#{type:=guard}=I,_)->I;
environment(W,#{animal:=A}=I,Now)->
    {X,Y}=yonder_animal:position(I),
    Percent=yonder_grazing:percent(yonder_ecology_cache:footing(floor(X),floor(Y),maps:get(corners,W))),
    Feeders=[F||F<-near(W,{X,Y},1.0),maps:get(type,F)=:=animal_feeder,clear(W,{X,Y},yonder_animal:position(F))],
    Fid=case Feeders of []->0;[F|_]->maps:get(id,F) end,
    yonder_grazing:pasture(I#{animal=>A#{feeder=>Fid}},Percent,Now).

consume_food(P,Food,Now)->
    Fresh=case yonder_item:settle(Food,Now) of
        {ok,#{type:=T}=F} when T=:=map_get(type,Food)->F;
        _->fail(<<"This food has spoiled">>) end,
    ensure(yonder_item:weight(Fresh)>=0.2,<<"At least 0.2 kg of fresh food is needed">>),
    Left=yonder_item:weight(Fresh)-0.2,
    case Left<yonder_item:min_weight(Fresh) of
        true->{ok,_,Next}=yonder_player:take_id(P,maps:get(id,Food)),Next;
        false->{ok,Next}=yonder_player:replace_id(P,maps:get(id,Food),Fresh#{weight=>Left}),Next end.
