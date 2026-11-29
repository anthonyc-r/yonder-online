-module(yonder_progression_pacing).
-export([advance/3,wait/2]).

%% A reproducible stationary, dry, comfortable-environment pacing model. The
%% production condition functions advance in one-second slices; no wall clock
%% sleeps, travel, user input latency, food/water or weather are fabricated.
%% Policy: rest to full before an action only when stamina has fallen below 20.
advance(P,A,BaseMs)->
    {Rested,RestMs}=rest(P,0),
    Ms=case BaseMs of
        default->yonder_context:duration_ms(A,Rested);
        Base when is_number(Base)->round(Base*yonder_condition:stamina_duration_scale(Rested))
    end,
    C=maps:get(condition,Rested),
    AfterC=case Ms>0 of
        true->Blocked=yonder_condition:set_blocked(C,true,yonder_condition:stamina_drain_rate(A)),
            yonder_condition:set_blocked(elapse(Blocked,Ms),false);
        false->yonder_condition:consume_stamina(C,yonder_condition:stamina_cost(A))
    end,
    Next=clock(Rested#{condition=>AfterC},Ms),
    {Next,metrics(Next,Ms,RestMs,min(maps:get(stamina,C),maps:get(stamina,AfterC)))}.

wait(P,Ms) when is_number(Ms),Ms>=0->
    C=yonder_condition:set_blocked(maps:get(condition,P),false),
    Next=clock(P#{condition=>elapse(C,Ms)},Ms),
    {Next,metrics(Next,Ms,0,min(maps:get(stamina,C),maps:get(stamina,maps:get(condition,Next))))}.

rest(P,0)->case maps:get(stamina,maps:get(condition,P))<20.0 of
    true->rest_second(P,0);false->{P,0} end.
rest_second(_,Ms) when Ms>=300000->error(journey_could_not_recover_stamina);
rest_second(P,Ms)->
    C=yonder_condition:set_blocked(maps:get(condition,P),false),
    case maps:get(stamina,C)>=99.999999 of
        true->{P,Ms};
        false->rest_second(clock(P#{condition=>yonder_condition:advance(C,1.0)},1000),Ms+1000)
    end.

elapse(C,Ms) when Ms=<0->C;
elapse(C,Ms)->Step=min(1000,Ms),elapse(yonder_condition:advance(C,Step/1000),Ms-Step).
clock(P,Ms)->P#{journey_now=>maps:get(journey_now,P,erlang:system_time(millisecond))+Ms}.
metrics(P,Ms,RestMs,Minimum)->
    C=maps:get(condition,P),
    #{ms=>Ms,rest_ms=>RestMs,min_stamina=>Minimum,
        stamina=>maps:get(stamina,C),hunger=>maps:get(hunger,C),
        thirst=>maps:get(thirst,C),malnutrition=>maps:get(malnutrition,C)}.
