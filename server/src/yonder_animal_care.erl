-module(yonder_animal_care).
-export([actions/3,plan/5,released/2,release_plan/3,release_pairs/2]).

-define(CARE_INTERVAL, 300000).

actions(W,P,#{animal:=_}=I)->
    case yonder_animal:alive(I) andalso maps:get(type,I)=/=guard andalso
            permitted(P,I) andalso yonder_context:item_in_reach(W,P,I) of
        false->[];
        true->
            Care=case maps:get(type,selected(P)) of
                grooming_brush->[{770,<<"Groom">>}];
                hoof_pick->case hooved(maps:get(type,I)) of true->[{771,<<"Clean hooves">>}];false->[] end;
                _->[] end,
            Care++case tack_allowed(P,I) of
                false->[];
                true->Tack=maps:get(horse_tack,I,#{}),Active=maps:get(type,selected(P)),
                    lists:append([case maps:is_key(Slot,Tack) of
                        true->[{Remove,label(Remove)}];
                        false when Active=:=Slot->[{Fit,label(Fit)}];
                        false->[] end||{Slot,Fit,Remove}<-slots()]) end
    end;
actions(_,_,_)->[].

plan(W,P,Act,#{animal:=_}=I,Now)->
    try
        ensure(maps:get(type,I)=/=guard,<<"Guards cannot be groomed or fitted with tack">>),
        ensure(yonder_context:item_in_reach(W,P,I),<<"Too far away or on another floor">>),
        ensure(yonder_animal:alive(I),<<"The animal has died">>),
        ensure(permitted(P,I),<<"This animal belongs to or is being handled by someone else">>),
        ensure(yonder_lock:source_allowed(W,P,I),<<"You need a matching boat key">>),
        ensure(yonder_animal:next_due(I)>Now,<<"Animal lifecycle is settling; try again shortly">>),
        {Settled,[]}=yonder_animal:advance(I,Now),
        {After,Next,Text}=case Act of
            770->care(P,Settled,Now,grooming_brush,groomed_at,0.05,<<"You groom the animal.">>);
            771->ensure(hooved(maps:get(type,I)),<<"This animal does not have hooves">>),
                care(P,Settled,Now,hoof_pick,hooves_cleaned_at,0.03,<<"You clean the animal's hooves.">>);
            _->ensure(tack_allowed(P,Settled),<<"Lead or tame this horse before fitting or removing tack">>),
                tack(P,Settled,Act,Now)
        end,
        Base=(yonder_economy:plan(P,After,[{inventory,After},{skills,After},{log,Text}]))#{
            expansion=>true,read_ground=>[],now=>Now,expected_ground=>[{maps:get(id,I),I}],
            ground=>[{put,Next}],events=>[{spawn,Next}]},
        {ok,yonder_vessel_animals:adapt(W,Base)}
    catch throw:{animal_care,E}->{error,E} end;
plan(_,_,_,_,_)->{error,<<"No living animal there">>}.

care(P,I,Now,Type,Field,Recovery,Text)->
    Tool=active(P,Type,Now),A=maps:get(animal,I),
    ensure(Now>=maps:get(Field,A,-?CARE_INTERVAL)+?CARE_INTERVAL,<<"This animal was cared for recently; wait five minutes">>),
    Max=maps:get(health,yonder_animal:spec(maps:get(type,I)))*yonder_animal:modifier(I,health),
    Fed=maps:get(fed_until,A)>Now orelse yonder_grazing:supply(I)>=1.0,
    Health=min(Max,maps:get(health,A)+case Fed of true->Max*Recovery;false->0.0 end),
    {ok,WearText,P1}=yonder_player:apply_wear_id(P,maps:get(id,Tool),0.25),
    Skills=maps:get(skills,P1),P2=P1#{skills=>Skills#{animal_husbandry=>yonder_craft:tick_skill(maps:get(animal_husbandry,Skills,1.0))}},
    {P2,I#{animal=>A#{Field=>Now,health=>Health}},join_text(Text,WearText)}.

tack(P,I,Act,Now)->
    case [{Slot,Fit,Remove}||{Slot,Fit,Remove}<-slots(),Act=:=Fit orelse Act=:=Remove] of
        [{Slot,Act,_}]->
            Tack=maps:get(horse_tack,I,#{}),
            ensure(not maps:is_key(Slot,Tack),<<"That tack is already fitted; remove it first">>),
            Tool=active(P,Slot,Now),{ok,_,After}=yonder_player:take_id(P,maps:get(id,Tool)),
            Fitted=yonder_item:strip_world(yonder_item:pause_decay(Tool,Now)),
            {After,I#{horse_tack=>Tack#{Slot=>Fitted}},<<"You fit the ",(yonder_catalogue:name(Slot))/binary,".">>};
        [{Slot,_,Act}]->
            Tack=maps:get(horse_tack,I,#{}),
            ensure(maps:is_key(Slot,Tack),<<"That tack is no longer fitted">>),
            {Tool,Rest}=maps:take(Slot,Tack),
            After=yonder_player:add_item(P,yonder_item:pause_decay(Tool,Now)),
            Next=case map_size(Rest) of 0->maps:remove(horse_tack,I);_->I#{horse_tack=>Rest} end,
            {After,Next,<<"You remove the ",(yonder_catalogue:name(Slot))/binary,".">>};
        _->fail(<<"Unknown animal-care action">>)
    end.

active(P,Type,Now)->
    Tool=selected(P),ensure(maps:get(type,Tool)=:=Type,<<"Activate a ",(yonder_catalogue:name(Type))/binary," first">>),
    case yonder_item:advance(Tool,Now,carried) of
        {ok,#{type:=Type}=Fresh}->ensure(yonder_item:damage(Fresh)<100,<<"The activated item is broken">>),Fresh;
        _->fail(<<"The activated item has decayed">>) end.
selected(P)->case yonder_player:selected_item(P) of {ok,I}->I;_->#{type=>hand} end.
permitted(P,#{animal:=A})->
    Owner=maps:get(entity_id,P),
    lists:all(fun(Id)->Id=:=0 orelse Id=:=Owner end,
        [maps:get(owner,A,0),leader(A),maps:get(rider,A,0)]).
leader(A)->maps:get(leader,A,0).
tack_allowed(P,#{type:=horse,animal:=A}=I)->
    Current=yonder_animal_handling:normalize(P),Id=maps:get(id,I),Owner=maps:get(entity_id,P),
    permitted(P,I) andalso (maps:get(owner,A,0)=:=Owner orelse
        (leader(A)=:=Owner andalso maps:get(animal,maps:get(animal_lead,Current,#{}),0)=:=Id) orelse
        (maps:get(rider,A,0)=:=Owner andalso yonder_animal_handling:mount_id(Current)=:=Id));
tack_allowed(_,_) -> false.
hooved(T)->lists:member(T,[horse,deer,reindeer,camel,tapir]).
slots()->[{saddle,772,773},{bridle,774,775},{saddle_blanket,776,777}].
label(772)-><<"Fit saddle">>;label(773)-><<"Remove saddle">>;
label(774)-><<"Fit bridle">>;label(775)-><<"Remove bridle">>;
label(776)-><<"Fit saddle blanket">>;label(777)-><<"Remove saddle blanket">>.
join_text(Text,<<>>)->Text;join_text(Text,Wear)-><<Text/binary," ",Wear/binary>>.
ensure(true,_)->ok;ensure(false,E)->fail(E).
fail(E)->throw({animal_care,E}).

%% Tack remains an independent durable item while fitted. A death drops those
%% same identities alongside the carcass, preserving quality, damage and labels.
released(I,Now)->
    [yonder_mining:locate(yonder_animal:locate(yonder_item:strip_world(yonder_item:pause_decay(T,Now)),
        yonder_animal:position(I)),I)||T<-maps:values(maps:get(horse_tack,I,#{}))].
release_plan(Plan,I,Now)->
    Dropped=released(I,Now),
    Plan#{ground=>maps:get(ground,Plan)++[{put,T}||T<-Dropped],
        expected_ground=>maps:get(expected_ground,Plan)++[{maps:get(id,T),absent}||T<-Dropped],
        events=>maps:get(events,Plan)++[{spawn,T}||T<-Dropped]}.
release_pairs(Pairs,Now)->
    Pairs++lists:append([[{maps:get(maps:get(type,T),maps:get(horse_tack,I)),T}||T<-released(I,Now)]
        ||{#{animal:=_}=I,gone}<-Pairs]).
