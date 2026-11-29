-module(yonder_consumption).
-export([portion/4,same_mass/2,replace_water/3]).

%% Owned food and water use the existing nutrition rules, with one finite
%% debit shared by their source update and the player's condition delta.
portion(Condition,Source,Cons,Dt)->
    Fresh=case yonder_condition:consume_plan(Condition,maps:get(type,Source),
            yonder_item:weight(Source),yonder_craft:effective_ql(Source)) of
        {ok,Next,_}->maps:merge(Cons,Next);
        {error,_}->Cons end,
    {_,Estimate}=yonder_condition:sip(Condition,Fresh,Dt),
    %% Item mass is stored at 1 milligram precision (1 microlitre of water).
    %% Debit whole units and compute benefits from that same finite portion.
    Weight=yonder_item:weight(Source),Units=max(0,floor((Weight-maps:get(mass_left,Estimate))*1000000+0.000001)),
    Used=Units/1000000,
    {After,Consumed}=case Units of
        0->{Condition,Fresh};
        _->yonder_condition:sip(Condition,Fresh#{mass_rate=>Used},1.0) end,
    Left=round(maps:get(mass_left,Consumed)*1000000)/1000000,
    {After,Consumed#{mass_left=>Left,mass_rate=>maps:get(mass_rate,Fresh)}}.

same_mass(Source,Cons)->round(yonder_item:weight(Source)*1000000)=:=round(maps:get(mass_left,Cons)*1000000).

%% Only the selected identity changes. Other rows, including tiny ones, keep
%% their mass and quality; the vessel survives the final sip.
replace_water(C,SourceId,Left)->C#{contents=>lists:flatmap(fun(X)->
    case maps:get(id,X)=:=SourceId of
        false->[X];true when Left>0.0->[X#{weight=>Left}];true->[] end
    end,yonder_item:contents(C))}.
