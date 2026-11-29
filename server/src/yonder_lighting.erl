-module(yonder_lighting).
-export([actions/3,plan/5]).

%% Portable lights stay cold and retain their remaining finite fuel when put
%% out. Cooking fires keep their separate heat and contents rules.
portable(T)->T=:=candle orelse yonder_hearths:light(T).

actions(W,P,T)->try
    current(W,P,T,erlang:system_time(millisecond)),
    [{1944,<<"Extinguish">>}]
    catch throw:{expansion,_}->[] end.

plan(W,P,1944,T,Now)->try
    {Old,Live}=current(W,P,T,Now),
    %% Settle first: moving the clock before accounting for elapsed burning
    %% would restore spent fuel. An unlit item no longer consumes this balance.
    Out=Live#{lit=>false,heat_tick=>Now},
    Text = <<"You extinguish the light.">>,
    Base=(yonder_economy:plan(P,P,[]))#{expansion=>true,read_ground=>[],now=>Now,text=>Text},
    Plan=case T of
        {inv,Id}->{ok,After}=yonder_player:replace_id(P,Id,Out),Base#{player=>After};
        {item,Id}->Expected=maps:get(Id,maps:get(stored_items,W,#{}),Old),
            Base#{expected_ground=>[{Id,Expected}],read_ground=>[{Id,Expected}],
                ground=>[{put,Out}],events=>[{spawn,Out}]}
    end,
    {ok,Plan#{messages=>[{inventory,maps:get(player,Plan)},{log,Text}]}}
    catch throw:{expansion,E}->{error,E} end;
plan(_,_,_,_,_)->{error,<<"Choose a burning portable light">>}.

current(W,P,T,Now)->
    Old=case T of
        {inv,Id}->case yonder_player:item_by_id(P,Id) of
            {ok,I}->I;none->fail(<<"That light is no longer in your inventory">>) end;
        {item,Id}->I=maps:get(Id,maps:get(items,W,#{}),none),
            ensure(is_map(I),<<"That light is no longer there">>),
            ensure(yonder_context:item_in_reach(W,P,I),<<"Move closer on the same floor">>),
            ensure(yonder_lock:source_allowed(W,P,I),<<"You need a matching key">>),I;
        _->fail(<<"Choose a carried or placed portable light">>)
    end,
    Type=maps:get(type,Old),
    ensure(portable(Type),<<"Choose a candle, rushlight, clay lamp or metal lantern">>),
    Live=case yonder_item:settle(Old,Now) of
        {ok,#{type:=Type}=I0}->I0;
        _->fail(<<"That light has deteriorated">>)
    end,
    ensure(maps:get(lit,Live,false) andalso maps:get(fuel_ms,Live,0)>0,
        <<"That light is already out">>),
    {Old,Live}.

ensure(true,_)->ok;
ensure(false,E)->fail(E).
fail(E)->throw({expansion,E}).
