-module(yonder_death_reason).
-export([record/3,classify/1,info/2,validate_info/1,message/1]).

%% Attribute the fatal change, never the last harmless hit. Callers attach this
%% to the result of damage; the first recorded fatal source wins.
record(P,Cause,Source)->
    case dead(P) of
        false->maps:remove(death_cause,P);
        true->case maps:get(death_cause,P,none) of
            #{cause:=_,source:=_}->P;
            _->P#{death_cause=>#{cause=>cause(Cause),source=>source(Source)}}
        end
    end.

classify(P)->
    case dead(P) of
        false->#{cause=>unknown,source=><<>>};
        true->case maps:get(death_cause,P,none) of
            #{cause:=Cause,source:=Source}->#{cause=>cause(Cause),source=>source(Source)};
            _->#{cause=>condition_cause(maps:get(condition,P)),source=><<>>}
        end
    end.

%% Now uses the same monotonic millisecond clock as yonder_playtime. Once the
%% death screen opens its explanation and eligibility duration are a snapshot.
info(#{death_info:=Saved},_)->validate_info(Saved);
info(P,Now)->
    #{cause:=Cause,source:=Source}=classify(P),
    {Explanation,Tip}=text(Cause,Source),
    #{remaining_ms=>max(0,86400000-yonder_playtime:total(P,Now)),explanation=>Explanation,tip=>Tip}.

message(P) ->
    Info=info(P,erlang:monotonic_time(millisecond)),Remaining=maps:get(remaining_ms,Info),
    {player_died,(Remaining+999) div 1000,Remaining>0,
        maps:get(explanation,Info),maps:get(tip,Info),<<>>}.

validate_info(#{remaining_ms:=Remaining,explanation:=Explanation,tip:=Tip}=Info)->
    true=is_integer(Remaining) andalso Remaining>=0 andalso Remaining=<86400000,
    true=is_binary(Explanation) andalso byte_size(Explanation)=<1024,
    true=is_binary(Tip) andalso byte_size(Tip)=<1024,
    maps:with([remaining_ms,explanation,tip],Info).

dead(P)->case maps:find(condition,P) of {ok,C}->yonder_condition:is_dead(C);error->false end.
condition_cause(#{lethal_cause:=drowning})->drowning;
condition_cause(C)->
    %% Temperature reduces wound capacity rather than dealing separate damage.
    %% Old water wounds alone are not evidence of a later drowning death.
    Damage=yonder_condition:total_damage(C),T=maps:get(temperature,C,50.0),
    case Damage<yonder_condition:cfg(death_damage_threshold) of
        true->case T<yonder_condition:cfg(temperature_comfort_min) of
            true->cold;
            false->case T>yonder_condition:cfg(temperature_comfort_max) of true->heat;false->unknown end
        end;
        false->unknown
    end.

cause(C) when C=:=fall;C=:=climbing_exhaustion;C=:=drowning;C=:=animal_attack;
              C=:=player_attack;C=:=trap;C=:=cold;C=:=heat->C;
cause(animal)->animal_attack;
cause(player)->player_attack;
cause(_)->unknown.
source(Text) when is_binary(Text)->
    case unicode:characters_to_list(Text) of
        Chars when is_list(Chars)->unicode:characters_to_binary(lists:sublist([C||C<-Chars,C>=32,C=/=127],128));
        _-><<>> end;
source(_)-><<>>.

text(fall,_)->{<<"You died from injuries caused by a fall.">>,
    <<"Use a rappel line to descend cliffs, and choose a route with safe footing.">>};
text(climbing_exhaustion,_)->{<<"You ran out of stamina while climbing, lost your grip, and died from the fall.">>,
    <<"Recover stamina on stable ground before climbing. Use a rappel line for steep routes.">>};
text(drowning,_)->{<<"You exhausted your stamina in the water and drowned.">>,
    <<"Watch your stamina while swimming. Reach shore or rest at the surface before it runs out.">>};
text(animal_attack,Source)->{by(<<"You were killed by ">>,Source,<<"an animal">>),
    <<"Keep your distance from dangerous wildlife. Recover from wounds before returning.">>};
text(player_attack,Source)->{by(<<"You were killed by ">>,Source,<<"another player">>),
    <<"Seek shelter or help, and recover from wounds before returning to combat.">>};
text(trap,Source)->{by(<<"You suffered fatal injuries from ">>,Source,<<"a trap">>),
    <<"Examine suspicious ground and objects, and approach possible traps carefully.">>};
text(cold,_)->{<<"Severe cold reduced how much injury your body could withstand, making your existing wounds fatal.">>,
    <<"Warm up, find shelter, and recover from wounds before travelling in the cold.">>};
text(heat,_)->{<<"Severe heat reduced how much injury your body could withstand, making your existing wounds fatal.">>,
    <<"Find a cooler place and recover from wounds before travelling in severe heat.">>};
text(_, _)->{<<"Your wounds became fatal.">>,
    <<"Recover from wounds and watch your condition before attempting another dangerous journey.">>}.
by(Prefix,<<>>,Fallback)-><<Prefix/binary,Fallback/binary,".">>;
by(Prefix,Source,_)-><<Prefix/binary,Source/binary,".">>.
