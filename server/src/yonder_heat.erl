-module(yonder_heat).
-export([expose/4,cool/2,ignition/1]).

%% Temperatures are gameplay thresholds. A full-condition flammable item takes
%% one minute above its ignition temperature to burn away. Temperature curves
%% and a persisted cursor make lazy/offline settlement and retries deterministic.
ignition(I)->
    T=yonder_item:intended_type(I),
    case T of
        garment_cloth->250.0;
        paper->230.0;trade_contract->230.0;reference_copy->230.0;
        book->230.0;book_binding->230.0;
        %% Keep log -> charcoal at 500 C useful. Charcoal in the charge is
        %% a reducing ingredient: reserve it for steel even while ore retries.
        %% Add fuel consumes charcoal through the ordinary fuel reservoir.
        log->900.0;peat->900.0;charcoal->infinity;
        _->case yonder_item:material(I) of
            pine->300.0;oak->300.0;birch->300.0;willow->300.0;date_palm->300.0;kapok->300.0;
            leather->400.0;cloth->250.0;
            _->case lists:member(T,[stick,shaft,handle,wooden_wall,felled_tree]) of
                true->300.0;
                false->case lists:member(T,[fibre,thread,rope,wick,cloth,sailcloth,sail]) of
                    true->250.0;
                    false->case lists:member(T,[animal_pelt,scraped_hide,wet_leather,leather_sheet,pelt_rug]) of
                        true->400.0;
                        false->case maps:get(id,yonder_catalogue:item(T),0) of
                            Id when Id>=371,Id=<390->250.0;
                            Id when Id>=242,Id=<261->250.0;
                            Id when Id>=262,Id=<271->400.0;
                            _->infinity end end end end end end.

%% Segments are {start_ms,end_ms,start_temperature,end_temperature}; a heating
%% ramp, plateau and cooling ramp are integrated separately, never sampled.
expose(I,Segments,Now,Final)->
    Since=max(maps:get(burn_at,I,maps:get(loaded_at,I,first_time(Segments,Now))),maps:get(loaded_at,I,0)),
    Hot=case ignition(I) of infinity->0.0;Threshold->
        lists:sum([above(S,Since,Threshold)||S<-Segments]) end,
    Damaged=yonder_item:add_damage(I,Hot/600.0),
    Damaged#{burn_at=>max(Since,Now),render_temperature=>Final}.
first_time([{Start,_,_,_}|_],_)->Start;
first_time([],Now)->Now.
above({Start,End,_,_},_,_) when End=<Start->0.0;
above({Start,End,T0,T1},Since,Q)->
    A=max(Start,Since),
    case A>=End of true->0.0;false->
        TA=T0+(T1-T0)*(A-Start)/(End-Start),
        case {TA>=Q,T1>=Q} of
            {true,true}->End-A;
            {false,false}->0.0;
            {false,true}->(End-A)*(T1-Q)/(T1-TA);
            {true,false}->(End-A)*(TA-Q)/(TA-T1)
        end end.

%% Removed items cool from their original stamped temperature. Moving an item
%% must not restart its cooling or charge the same hot interval a second time.
cool(#{temperature:=T,heat_at:=Start}=I,Now)->
    Last=max(Start,maps:get(burn_at,I,Start)),End=min(Now,Start+600000),
    At=fun(Time)->max(20.0,T-(T-20)*max(0,Time-Start)/600000) end,
    N=expose(I,[{Last,End,At(Last),At(End)}],Now,At(Now)),
    N#{thermal_tick=>max(Last,Now)};
cool(I,_)->I.
