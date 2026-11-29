-module(yonder_field).
-export([action/1,target/2,yield/2,apply/4,compost_actions/3,compost/7]).

action(A)->(A>=420 andalso A=<426) orelse (A>=1440 andalso A=<1444) orelse (A>=500 andalso A<508).
target(_,{tile,X,Y})->{X,Y};
target(W,{item,Id})->case maps:get(Id,maps:get(items,W,#{}),none) of
    #{slot:={surface,XY}}->XY;_->none end;
target(_,_)->none.
context(W)->case maps:get(field_action,W,none) of #{cell:=_}=C->C;_->none end.

%% Fallow recovery is mathematical, including offline time. Growing crops
%% retain their fertility until tending/harvest; no daily crop timers are added.
fertility(#{cell:=Cell,at:=Now})->
    F=maps:get(fertility,Cell),
    case maps:get(use,Cell,0) of
        3->F;
        _->round(F*math:pow(0.5,max(0,Now-maps:get(maintained,Cell))/43200))
    end.
yield(W,Crop)->case context(W) of
    none->1.0;
    #{baseline:= <<_,_,_,_,_,Cover,_,Base>>,moisture:=Moisture}=C->
        Ratio=max(0.0,min(1.0,(Base+fertility(C))/max(1,Base))),
        Soil=0.8+0.2*Ratio,
        Silt=case Cover=:=17 andalso lists:member(Crop,[wheat,barley,flax,hemp]) of
            true->1.0+0.25*Ratio;false->1.0 end,
        Stress=max(0.0,max((51-Moisture)/51,(Moisture-230)/25)),
        Soil*Silt*(1.0-0.2*min(1.0,Stress))
    end.

apply(Plan,W,Kind,NowMs)->case context(W) of
    none->Plan;
    #{chunk:={X,Y},index:=I,revision:=R,cell:=Old,protected:=Protected}=C->
        case Protected of true->throw({expansion,<<"A building protects this soil">>});false->ok end,
        Now=NowMs div 60000,F=case Kind of harvest->max(-255,fertility(C)-5);
            compost->min(0,fertility(C)+25);_->fertility(C) end,
        Use=case Kind of plant->3;tend->3;harvest->2;till->2;compost->case maps:get(use,Old,0) of 3->3;_->2 end end,
        Cell=Old#{cover=>1,density=>0,use=>Use,fertility=>F,maintained=>Now,suitable_since=>0,harvest_due=>0},
        Plan#{ecology=>[{X,Y,R,[{I,Cell}],Now,Now+43200}]}
    end.

compost_actions(W,P,T)->case {yonder_player:selected_item(P),target(W,T)} of
    {{ok,#{type:=compost}},{X,Y}}->
        Fields=[O||O<-maps:values(maps:get(items,W,#{})),maps:get(slot,O,none)=:={surface,{X,Y}},
            maps:get(type,O,none)=:=tilled_field orelse maps:is_key(crop,O)],
        case Fields=/=[] andalso yonder_habitat:managed(X,Y) andalso yonder_context:can_examine(W,P,T) of
            true->[{1444,<<"Compost field">>}];false->[] end;
    _->[] end.
compost(W,P,1444,T,Now,_Alloc,_Roll)->
    try
        case compost_actions(W,P,T) of []->throw({expansion,<<"Activate compost on a field">>});_->ok end,
        {ok,I}=yonder_player:selected_item(P),
        {ok,Live}=case yonder_item:settle(I,Now) of
            {ok,#{type:=compost}}=Result->Result;_->throw({expansion,<<"The compost has deteriorated">>}) end,
        {ok,P0}=yonder_player:replace_id(P,maps:get(id,I),Live),
        Next=yonder_expansion:consume_type(P0,compost,1.0),
        Plan=yonder_economy:plan(P,Next,[{inventory,Next},{log,<<"Compost worked into the soil.">>}]),
        {ok,(apply(Plan,W,compost,Now))#{expansion=>true,now=>Now}}
    catch throw:{expansion,E}->{error,E} end.
