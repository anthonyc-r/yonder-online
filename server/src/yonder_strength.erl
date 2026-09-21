-module(yonder_strength).
-export([cfg/1,skill/1,refresh/1,speed/1,load/1,limits/1,init/2,decay/2,travel/3,training/2,fields/0]).
-define(DAY,86400000).
fields()->[strength_trained_at,strength_decay_at].
cfg(K)->D=case K of comfortable_kg->15.0;maximum_kg->60.0;training_metres->100.0;grace_days->7.0;decay_per_day->0.1;decay_floor->20.0 end,
    V=maps:get(K,application:get_env(yonder,strength,#{}),D),
    case is_number(V) andalso V>0 andalso V<100000 of true->V;false->error({invalid_strength_config,K,V}) end.
skill(P)->max(1.0,min(100.0,maps:get(strength,maps:get(skills,P,#{}),1.0))).
limits(P)->F=1+(skill(P)-1)/99,{cfg(comfortable_kg)*F,cfg(maximum_kg)*F}.
refresh(P)->
    Kg=lists:sum([yonder_item:weight(I)||I<-maps:get(inventory,P,[])]),{Low,High}=limits(P),
    true=High>Low,Factor=max(0.0,min(1.0,(High-Kg)/(High-Low))),
    P#{burden=>#{kg=>Kg,comfortable=>Low,maximum=>High,speed=>Factor,intensity=>1-Factor}}.
speed(P)->maps:get(speed,maps:get(burden,P,#{speed=>1.0})).
load(P)->maps:get(burden,P,#{kg=>0.0,comfortable=>15.0,maximum=>60.0,speed=>1.0,intensity=>0.0}).
init(P,Now)->P#{strength_trained_at=>case maps:get(strength_trained_at,P,0) of 0->Now;V->V end,
    strength_decay_at=>case maps:get(strength_decay_at,P,0) of 0->Now;D->D end,strength_effort=>maps:get(strength_effort,P,0.0)}.
decay(P0,Now)->
    P=init(P0,Now),S=skill(P),Last=maps:get(strength_decay_at,P),
    Start=max(Last,maps:get(strength_trained_at,P)+cfg(grace_days)*?DAY),
    Next=max(min(S,cfg(decay_floor)),S-cfg(decay_per_day)*max(0,Now-Start)/?DAY),
    Skills=maps:get(skills,P,#{}),P#{skills=>Skills#{strength=>Next},strength_decay_at=>max(Now,Last)}.
%% Called with actual voluntary metres, never world displacement on a vessel.
travel(P,Metres,Eligible) when Eligible,Metres>0->
    Effort=Metres*maps:get(intensity,load(P)),P#{strength_effort=>maps:get(strength_effort,P,0.0)+Effort};
travel(P,_,_)->P.
training(P0,Now)->
    P=decay(P0,Now),Period=cfg(training_metres),Count=min(1000,trunc(maps:get(strength_effort,P,0.0)/Period)),
    case Count of 0->{P,0.0};_->
        S=lists:foldl(fun(_,V)->yonder_craft:tick_skill(V) end,skill(P),lists:seq(1,Count)),
        Skills=maps:get(skills,P),Spent=Count*Period,
        {P#{skills=>Skills#{strength=>S},strength_effort=>maps:get(strength_effort,P)-Spent,
            strength_trained_at=>max(Now,maps:get(strength_trained_at,P))},Spent}
    end.
