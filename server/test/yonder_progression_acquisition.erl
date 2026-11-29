-module(yonder_progression_acquisition).
-export([acquire/4]).

%% Journey acquisition replays the public rules used by the private world
%% gathering orchestration. This is NOT a world/session or movement test.
%% Every forage uses a fresh patch of the requested habitat. Unwanted finds
%% are picked up and dropped, and are reported rather than silently omitted.
%% Timers/condition use the explicit stationary model in progression_pacing.
%% They exclude habitat search, travel and clicks. Stored raw items are stamped
%% on the caller's virtual clock; this helper does not run world ecology/decay.
%% The caller seeds rand and provides the real starter player, not boosted skills.
%% Kg is the desired total carried mass of Type, not an additional quantity.
acquire(P,Type,Kg,NextId) when is_number(Kg),Kg>=0 ->
    M=carry(P,#{attempts=>0,ms=>0,rest_ms=>0,min_stamina=>100.0,exhausted_ms=>0,raw_acquired=>#{},
        discarded=>#{},peak_carry_kg=>0.0,min_speed=>1.0,forage_tiles=>0,
        wood_swings=>0,pickup_actions=>0,tool_wear=>#{}}),
    gather(P,Type,Kg,NextId,M,100000).

gather(_,_,_,_,_,0)->error(acquisition_did_not_finish);
gather(P,Type,Kg,Id,M,Limit)->
    case mass(P,Type)+0.000001>=Kg of
        true->{P,Id,M};
        false when Type=:=log->
            {P1,Id1,M1}=log(P,Id,M),gather(P1,Type,Kg,Id1,M1,Limit-1);
        false->
            {P1,Id1,M1}=forage(P,Type,Id,M),gather(P1,Type,Kg,Id1,M1,Limit-1)
    end.

mass(P,Type)->lists:sum([yonder_item:weight(I)||I<-maps:get(inventory,P),maps:get(type,I)=:=Type]).
surface(stick)->grass;
surface(fibre)->grass;
surface(blackberry)->grass;
surface(iron_ore)->rock;
surface(rock)->rock;
surface(reeds)->reed_beds;
surface(mushroom)->forest_floor;
surface(Type)->error({unsupported_raw_acquisition,Type}).

forage(P,Type,Id,M)->
    Face=surface(Type),Skills=maps:get(skills,P),Skill=maps:get(foraging,Skills),
    Count=1+trunc(max(0.0,min(100.0,Skill))/10),
    {Timed,TimedM}=timer(P,4,M),
    {Finds,Next}=finds(Face,Skill,Skills,Count,Id,[],maps:get(journey_now,Timed)),
    WithFinds=lists:foldl(fun(I,Acc)->yonder_player:add_item(Acc,I) end,yonder_mind:gain(Timed),Finds),
    M1=carry(WithFinds,TimedM),
    M2=lists:foldl(fun(I,Acc)->record(raw_acquired,I,Acc) end,M1,Finds),
    %% A route may retain useful co-products up to explicit whole-find caps.
    %% This avoids pretending a builder drops all fibre while seeking sticks.
    Caps=maps:get(journey_keep_raw,P,#{}),
    {Discard,_}=lists:foldl(fun(I,{Ds,Held})->T=maps:get(type,I),Have=maps:get(T,Held,mass(P,T)),
        case T=:=Type orelse Have<maps:get(T,Caps,0.0) of
            true->{Ds,Held#{T=>Have+yonder_item:weight(I)}};
            false->{[I|Ds],Held}
        end
    end,{[],#{}},Finds),
    Dropped=lists:foldl(fun(I,Acc)->{ok,_,N}=yonder_player:take_id(Acc,maps:get(id,I)),yonder_mind:gain(N) end,WithFinds,Discard),
    M3=lists:foldl(fun(I,Acc)->record(discarded,I,Acc) end,M2,Discard),
    {Dropped#{skills=>(maps:get(skills,Dropped))#{foraging=>yonder_craft:tick_skill(Skill)}},Next,
        M3#{forage_tiles=>maps:get(forage_tiles,M3)+1}}.

finds(_,_,_,0,Id,Acc,_)->{lists:reverse(Acc),Id};
finds(Face,Skill,Skills,N,Id,Acc,Now)->
    %% Coordinate zero changes only regional dye species, none of the requested
    %% resources. Preserve production RNG calls even for discarded garden seeds.
    case yonder_habitat:regional_forage(yonder_expansion:forage(Face,Skill),0,0) of
        empty->finds(Face,Skill,Skills,N-1,Id,Acc,Now);
        Type->Q=yonder_craft:roll_quality(Skill),
            I=case Type of
                garden_seed->yonder_gardening:forage(Id,maps:get(gardening,Skills,1.0),Q,Now);
                _->yonder_item:new(Id,Type,Q,yonder_item:roll_weight(Type))
            end,
            finds(Face,Skill,Skills,N-1,Id+1,[I#{last_decay_ms=>Now}|Acc],Now)
    end.

log(P,Id,M)->
    [Axe|_]=[I||I<-maps:get(inventory,P),lists:member(maps:get(type,I),[metal_axe,metal_hatchet,hatchet]),yonder_item:damage(I)<100],
    AxeId=maps:get(id,Axe),{ok,Index}=yonder_player:item_index(P,AxeId),
    Active=yonder_player:select(P,Index),
    case maps:get(journey_trunk_remaining,P,0.0)>0.000001 of
        false->
            %% A mature, average-scale pine is an explicit fixture, not a claim
            %% about tree density or the actual nearest tree in a saved world.
            Tree=yonder_wood:ensure_stats(#{id=>1,stage=>3,scale=>128,type=>0,quality=>50.0,damage=>0}),
            {Felled,M1}=fell(Active,AxeId,Tree,M),log(Felled,Id,M1);
        true->
            S=maps:get(woodcutting,maps:get(skills,Active)),Q=yonder_craft:effective_ql(Axe),
            Remaining=maps:get(journey_trunk_remaining,Active),Kg=yonder_wood:log_kg(Remaining),
            Log0=yonder_item:new(Id,log,yonder_wood:log_quality(S,maps:get(journey_trunk_quality,Active),Q),Kg,pine),
            {Worked,M1}=swing(Active,AxeId,M),
            %% Ground Take is a transfer: it trains Mind but the authoritative
            %% world transfer path does not charge stamina_cost(5).
            Taken=yonder_mind:gain(Worked),M2=M1#{attempts=>maps:get(attempts,M1)+1},
            Log=Log0#{last_decay_ms=>maps:get(journey_now,Taken)},
            Added=yonder_player:add_item(Taken,Log),
            M3=M2#{pickup_actions=>maps:get(pickup_actions,M2)+1},
            {Added#{journey_trunk_remaining=>Remaining-Kg},Id+1,carry(Added,record(raw_acquired,Log,M3))}
    end.

fell(P,AxeId,Tree,M)->
    S=maps:get(woodcutting,maps:get(skills,P)),{ok,Axe}=yonder_player:item_by_id(P,AxeId),
    Q=yonder_craft:effective_ql(Axe),Next=yonder_wood:apply_chop_damage(Tree,yonder_wood:chop_damage(S,Q,tree)),
    {Worked,M1}=swing(P,AxeId,M),
    case yonder_wood:damage(Next)>=100 of
        true->{Worked#{journey_trunk_remaining=>yonder_wood:mass(Tree),
            journey_trunk_quality=>yonder_wood:fell_quality(S,yonder_wood:quality(Tree),Q)},M1};
        false->fell(Worked,AxeId,Next,M1)
    end.

swing(P,AxeId,M)->
    Skills=maps:get(skills,P),S=maps:get(woodcutting,Skills),
    {ok,Axe}=yonder_player:item_by_id(P,AxeId),Wear=yonder_item:wear_amount(Axe,1.0),
    {Timed,M1}=timer(P,13,M),
    {ok,_,Worn}=yonder_player:apply_wear_id(Timed,AxeId,1.0),
    Ws=maps:get(tool_wear,M1),
    {yonder_mind:gain(Worn#{skills=>Skills#{woodcutting=>yonder_craft:tick_skill(S)}}),
        M1#{wood_swings=>maps:get(wood_swings,M1)+1,tool_wear=>Ws#{AxeId=>maps:get(AxeId,Ws,0.0)+Wear}}}.

timer(P,A,M)->
    C=maps:get(condition,P),Exhausted=P#{condition=>C#{stamina=>0.0}},
    {Next,Pace}=yonder_progression_pacing:advance(P,A,default),
    {Next,M#{attempts=>maps:get(attempts,M)+1,ms=>maps:get(ms,M)+maps:get(ms,Pace),
        rest_ms=>maps:get(rest_ms,M)+maps:get(rest_ms,Pace),
        min_stamina=>min(maps:get(min_stamina,M),maps:get(min_stamina,Pace)),
        exhausted_ms=>maps:get(exhausted_ms,M)+yonder_context:duration_ms(A,Exhausted)}}.
carry(P,M)->
    R=yonder_strength:refresh(P),Load=yonder_strength:load(R),
    M#{peak_carry_kg=>max(maps:get(peak_carry_kg,M),maps:get(kg,Load)),
        min_speed=>min(maps:get(min_speed,M),yonder_strength:speed(R))}.
record(Key,I,M)->
    T=maps:get(type,I),Mass=maps:get(Key,M),M#{Key=>Mass#{T=>maps:get(T,Mass,0.0)+yonder_item:weight(I)}}.
