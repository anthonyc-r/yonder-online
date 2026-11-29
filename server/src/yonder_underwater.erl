%% Deterministic seabed ecology. No background workers or persistent spawned
%% entities: only successful gathering creates an item and a durable cooldown.
-module(yonder_underwater).
-export([hash/2,node/3,actions/3,plan/7,resource/1,resources/0,description/1,describe/4]).
-define(MASK,16#ffffffff).
-define(ACTION,2100).

hash(X,Y) ->
    A=((X*73856093) bxor (Y*19349663) bxor 16#59f13a21) band ?MASK,
    B=((A bxor (A bsr 16))*16#7feb352d) band ?MASK,
    (B bxor (B bsr 15)) band ?MASK.

%% Stable IDs are shared with UnderwaterLife.h. All arithmetic is uint32, so
%% decorative nodes and the authoritative server always identify the same find.
node(X,Y,Depth) when X>=0,Y>=0,Depth>=1.5 ->
    H=hash(X,Y),
    case H rem 3 of
        0->R=(H div 3) rem 1000,
            case R of
                _ when R<640->513+((H bsr 12) rem 10);
                _ when R<850->523+((H bsr 12) rem 4);
                _ when R<940,Depth>=5->527;
                _ when R<975,Depth>=12->528;
                _ when R<995,Depth>=7->529;
                _ when Depth>=18->530;
                _->513+((H bsr 12) rem 10)
            end;
        _->0
    end;
node(_,_,_)->0.
resources()->lists:seq(513,530).
resource(Id) when Id>=513,Id=<530->yonder_catalogue:from_id(Id).
description(513)-><<"Ribbon kelp sways in the current. Its long fibres can be cut and woven.">>;
description(514)-><<"Tender sea lettuce makes rich garden compost.">>;
description(515)-><<"Crimson algae holds a rich red pigment.">>;
description(516)-><<"A golden sea sponge grows slowly among the rocks.">>;
description(517)-><<"Pearl oysters shelter against the seabed. A knife can open their shells.">>;
description(518)-><<"A cluster of blue mussels clings to submerged stone.">>;
description(519)-><<"Long razor clams hide in the sand.">>;
description(520)-><<"A scallop rests with its ridged shell slightly open.">>;
description(521)-><<"An abalone's shell shimmers with mother of pearl.">>;
description(522)-><<"A violet sea urchin shelters between the rocks.">>;
description(523)-><<"A fallen branch of red coral could become a fine pendant.">>;
description(524)-><<"A delicate sea fan stretches into the current.">>;
description(525)-><<"A broken shell gleams with mother of pearl.">>;
description(526)-><<"Sea glass, worn smooth by years of rolling waves.">>;
description(527)-><<"Golden amber lies half buried in the deeper sand.">>;
description(528)-><<"A rare black pearl gleams in the deep.">>;
description(529)-><<"A white pearl rests among fragments of old shell.">>;
description(530)-><<"An ancient coin lies where the sunlight barely reaches.">>;
description(_)-><<>>.

describe(W,P,{tile,_,_}=T,Now)->
    case check(W,P,T,Now) of
        {ok,Id,_,_}-> <<" ",(description(Id))/binary>>;
        {error,<<"This seabed is recovering. Explore a little farther.">>=E}-> <<" ",E/binary>>;
        _-> <<>>
    end;
describe(_W,P,{inv,Id},_Now)->
    case yonder_player:item_by_id(P,Id) of {ok,I}->describe_item(I);_-> <<>> end;
describe(W,_P,{item,Id},_Now)->describe_item(maps:get(Id,maps:get(items,W,#{}),#{}));
describe(_,_,_,_)-> <<>>.
describe_item(#{type:=Type})->
    case maps:get(id,yonder_catalogue:item(Type),0) of Id when Id>=513,Id=<530-> <<" ",(description(Id))/binary>>;_-> <<>> end;
describe_item(_)-> <<>>.

actions(W,P,{tile,_,_}=T)->
    case check(W,P,T,erlang:system_time(millisecond)) of
        {ok,Id,_,_}->[{?ACTION,<<"Gather ",(yonder:item_name(resource(Id)))/binary>>}];
        _->[]
    end;
actions(_,_,_)->[].

check(W,P,{tile,X,Y},Now)->
    try
        Width=maps:get(width,W),Height=maps:get(height,W),
        ensure(X>=0 andalso Y>=0 andalso X<Width andalso Y<Height,<<"No seabed here">>),
        ensure(maps:get(mine_cell,P,0)=:=0 andalso maps:get(ship_id,P,0)=:=0,<<"Dive to gather seabed resources">>),
        L=maps:get(locomotion,P,#{}),
        ensure(maps:get(mode,L,walking)=:=diving andalso maps:get(z,L,0) < -0.65,<<"Dive below the surface first">>),
        %% The centre of a 4 m tile is the rendered resource position. Horizontal
        %% and vertical reach both matter; surface players cannot loot deep water.
        DX=(maps:get(x,P)-X-0.5)*4,DY=(maps:get(y,P)-Y-0.5)*4,
        ensure(DX*DX+DY*DY=<12.25,<<"Swim closer to the seabed resource">>),
        ensure(not mine_entrance(W,X,Y,Now),<<"There are no seabed resources inside a mine entrance">>),
        Ground=yonder_map:height_at(maps:get(corners,W),X+0.5,Y+0.5,Width,Height),
        Depth=yonder_map:height_to_m(yonder_map:water_height())-Ground,
        Id=node(X,Y,Depth),ensure(Id=/=0,<<"Nothing to gather on this seabed">>),
        ensure(abs(maps:get(z,L)-Ground)=<2.5,<<"Swim down closer to the seabed">>),
        ensure(maps:get(ice,yonder_environment_cache:cell(X,Y))<20,<<"The water is frozen here">>),
        Old=maps:get({X,Y},maps:get(forage_until,W,#{}),none),
        ensure(Old=:=none orelse Old=<Now,<<"This seabed is recovering. Explore a little farther.">>),
        {ok,Id,Depth,Old}
    catch throw:{underwater,E}->{error,E} end;
check(_,_,_,_)->{error,<<"Choose a resource on the seabed">>}.
ensure(true,_)->ok;
ensure(false,E)->throw({underwater,E}).

%% Match the client's open/rubble entrance exclusion. Live worlds supply the
%% tile index, so gathering never scans the resident item population.
mine_entrance(W,X,Y,Now)->
    Items=maps:get(items,W,#{}),
    Candidates=case maps:find(mine_tiles,W) of
        {ok,Index}->[maps:get(Id,Items,#{})||Id<-maps:keys(maps:get({X,Y},Index,#{}))];
        error->[I||I<-yonder_mining:sections(W),maps:get(tile_x,I)=:=X,maps:get(tile_y,I)=:=Y]
    end,
    lists:any(fun
        (#{mining:=#{entrance:=true}}=I)->yonder_mining:status(I,Now)=/=solid;
        (_)->false
    end,Candidates).

plan(W,P,?ACTION,{tile,X,Y}=T,Now,Alloc,Roll)->
    case check(W,P,T,Now) of
        {error,E}->{error,E};
        {ok,Id,Depth,Old}->
            case Roll of
                validate->{ok,yonder_economy:plan(P,P,[])};
                _->
                    Ss=maps:get(skills,P,#{}),Skill=maps:get(swimming,Ss,1.0),
                    Quality=min(100.0,8.0+Skill*0.6+min(20.0,Depth*0.6)+(hash(X,Y) rem 120)/10),
                    I=(yonder_item:new(Alloc(),resource(Id),Quality))#{last_decay_ms=>Now},
                    P1=yonder_player:add_item(P#{skills=>Ss#{swimming=>yonder_craft:tick_skill(Skill)}},I),
                    Text = <<"You gather ",(yonder:item_name(resource(Id)))/binary," from the seabed.">>,
                    Recovery=case Id of N when N>=527->6*3600000;N when N>=523->2*3600000;_->30*60000 end,
                    %% Do not set expansion=>true: the ordinary economy projection
                    %% commits inventory AND the optimistic cooldown in one write.
                    {ok,(yonder_economy:plan(P,P1,[{inventory,P1},{skills,P1},{log,Text}]))#{
                        cooldowns=>[{{X,Y},Old,Now+Recovery}]}}
            end
    end;
plan(_,_,_,_,_,_,_)->{error,<<"Unknown diving action">>}.
