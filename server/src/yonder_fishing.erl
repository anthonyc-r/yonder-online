-module(yonder_fishing).
-export([actions/3,check/4,plan/6,plan/7,duration/2,label/1,bait/1,species/2,species_at/4,raw/1,habitat/3,describe/3]).

%% No fish entities or population tick: one authoritative inventory outcome per cast.
label(750)-><<"Fish">>;
label(751)-><<"Gather worms">>.
duration(751,P)->yonder_context:duration_ms(4,P);
duration(750,P)->
    Q=case rod(P) of {ok,I}->yonder_craft:effective_ql(I);_->1.0 end,
    S=maps:get(fishing,maps:get(skills,P,#{}),1.0),
    max(30000,min(60000,round(60000/(1+(S+Q-2)/100)*yonder_condition:stamina_duration_scale(P)))).
actions(W,P,{tile,_,_}=T)->[{A,label(A)} || A<-[750,751],check(W,P,A,T)=:=ok];
actions(_,_,_)->[].
check(W,P,A,T)->
    try validate(W,P,A,T),ok catch throw:{fishing,E}->{error,E};error:{badkey,_}->{error,<<"Terrain is not available">>} end.
validate(W,P,A,{tile,X,Y})->
    C=maps:get(corners,W),Width=maps:get(width,W),Height=maps:get(height,W),
    need(maps:get(mine_cell,P,0)=:=0,<<"Fish on the surface">>),
    need(yonder_map:tile_reach(maps:get(x,P),maps:get(y,P),X,Y,Width,Height),<<"Too far from the water">>),
    need(not yonder_map:swimming(C,maps:get(x,P),maps:get(y,P),Width,Height),<<"Stand on the bank to fish">>),
    case A of
        750->
            need(maps:get(ice,yonder_environment_cache:cell(X,Y))<1,<<"The water is frozen over">>),
            need(depth(W,X,Y)>=0.5,<<"The water is too shallow">>),
            need(habitat(W,X,Y)>0,<<"This water has no fishing habitat">>),
            need(rod(P)=/=none,<<"Activate a usable fishing rod">>),
            need(bait(P)=/=none,<<"You need worms, dough or raw meat for bait">>);
        751->
            need(depth(W,X,Y)=<0,<<"Gather worms on the bank">>),
            need(lists:member(yonder_map:face_material(C,X,Y),[grass,dirt,clay]),<<"No worms in this ground">>),
            need(lists:any(fun({Tx,Ty})->yonder_map:tile_in_map(Tx,Ty,Width,Height) andalso depth(W,Tx,Ty)>0 end,
                [{X+1,Y},{X-1,Y},{X,Y+1},{X,Y-1}]),<<"Look for worms beside water">>),
            need(not yonder_context:exhausted(W,X,Y),<<"This area is exhausted">>)
    end;
validate(_,_,_,_)->need(false,<<"Choose a water tile or bank">>).
need(true,_)->ok;need(false,E)->throw({fishing,E}).
rod(P)->case yonder_player:selected_item(P) of
    {ok,#{type:=fishing_rod}=I}->case usable(I) of true->{ok,I};false->none end;_->none end.
usable(I)->case yonder_item:settle(I) of {ok,S}->maps:get(type,S)=:=maps:get(type,I) andalso yonder_item:damage(S)<100;_->false end.
bait(P)->
    case lists:sort([{rank(maps:get(type,I)),maps:get(id,I),I} || I<-maps:get(inventory,P,[]),
        lists:member(maps:get(type,I),[worms,dough,raw_meat]),yonder_item:weight(I)+0.000001>=0.01,usable(I)]) of
        [{_,_,I}|_]->{ok,I};[]->none end.
rank(worms)->0;rank(dough)->1;rank(raw_meat)->2.
depth(W,X,Y)-> yonder_map:height_to_m(yonder_map:water_height())-
    yonder_map:height_at(maps:get(corners,W),X+0.5,Y+0.5,maps:get(width,W),maps:get(height,W)).
habitat(W,X,Y)->yonder_terrain:habitat(maps:get(corners,W),X,Y).
describe(W,X,Y)->case depth(W,X,Y)>0 of false-><<>>;true->case habitat(W,X,Y) of
    1-><<" River water.">>;2-><<" Lake water.">>;3-><<" Sea water.">>;_-><<" Unclassified water.">> end end.
species(1,N) when N<45->trout;species(1,N) when N<75->perch;species(1,N) when N<90->eel;species(1,_)->pike;
species(2,N) when N<45->carp;species(2,N) when N<75->perch;species(2,N) when N<90->pike;species(2,_)->eel;
species(3,N) when N<50->mackerel;species(3,N) when N<80->bass;species(3,_)->cod.
species_at(W,X,Y,N)->
    Habitat=habitat(W,X,Y),
    %% Fishing inspects a fixed five resident surface bytes. It does not load
    %% neighbours, advance ecology, or turn coastal water into freshwater.
    Reeds=Habitat=:=1 andalso lists:any(fun({Tx,Ty})->
        Tx>=0 andalso Ty>=0 andalso Tx<maps:get(width,W) andalso Ty<maps:get(height,W)
        andalso (yonder_ecology_cache:footing(Tx,Ty) band 31)=:=7
    end,[{X,Y},{X-1,Y},{X+1,Y},{X,Y-1},{X,Y+1}]),
    species(case Reeds of true->2;false->Habitat end,N).
raw(T)->lists:member(T,[trout,perch,eel,pike,carp,mackerel,bass,cod]).
plan(W,P,A,T,Now,Alloc)->plan(W,P,A,T,Now,Alloc,auto).
plan(W,P,A,{tile,X,Y}=T,Now,Alloc,BaitId)->
    try
        validate(W,P,A,T),
        Skill=case A of 750->fishing;751->foraging end,
        S=maps:get(Skill,maps:get(skills,P),1.0),
        {Type,After,Q}=case A of
            750->{ok,R}=rod(P),{ok,B}=cast_bait(P,BaitId),
                Left=round((yonder_item:weight(B)-0.01)*1000000)/1000000,
                P0=case Left<yonder_item:min_weight(B) of
                    true->{ok,_,V}=yonder_player:take_id(P,maps:get(id,B)),V;
                    false->{ok,V}=yonder_player:replace_id(P,maps:get(id,B),B#{weight=>Left}),V end,
                {species_at(W,X,Y,rand:uniform(100)-1),yonder_expansion:wear(P0,R),yonder_craft:roll_quality(S,yonder_craft:effective_ql(R))};
            751->{worms,P,yonder_craft:roll_quality(S)} end,
        Weight=yonder_item:roll_weight(Type),Item=(yonder_item:new(Alloc(),Type,Q,Weight))#{last_decay_ms=>Now},
        Skills=maps:get(skills,After),P1=yonder_player:add_item(After#{skills=>Skills#{Skill=>yonder_craft:tick_skill(S)}},Item),
        Text=iolist_to_binary(io_lib:format("You ~s ~s, ~.2f kg, QL ~.1f",[case A of 750->"catch";_->"gather" end,yonder_item:display_name(Item),Weight,Q])),
        Base=yonder_economy:plan(P,P1,[{inventory,P1},{skills,P1},{log,Text}]),
        Cool=case A=:=751 andalso yonder_context:exhaust_ms()>0 of true->[{{X,Y},maps:get({X,Y},maps:get(forage_until,W,#{}),none),Now+yonder_context:exhaust_ms()}];false->[] end,
        {ok,Base#{cooldowns=>Cool}}
    catch throw:{fishing,E}->{error,E};throw:{expansion,E}->{error,E} end.

%% Bind the bait named at action start. Inventory changes must not silently
%% substitute another item while this cast is in progress.
cast_bait(P,auto)->bait(P);
cast_bait(P,Id)->
    {ok,B}=case yonder_player:item_by_id(P,Id) of
        {ok,I}->case bait(P#{inventory=>[I]}) of none->need(false,<<"The chosen bait is no longer usable">>);Found->Found end;
        none->need(false,<<"The chosen bait is no longer available">>) end,
    {ok,B}.
