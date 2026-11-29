-module(yonder_road).
-export([actions/3,clear/7,apply/4,growth/2]).

growth(Cell,Now)->max(maps:get(density,Cell),min(2,max(0,Now-maps:get(maintained,Cell)) div 43200)).
road(T)->lists:member(T,[packed_dirt,cobblestone_paving,slab_paving,gravel_path,slate_paving]).
tool(T)->T=:=heather_broom orelse T=:=wooden_rake orelse T=:=metal_rake orelse T=:=iron_rake.
target(W,T)->case yonder_field:target(W,T) of
    none->none;
    XY->case [O||O<-maps:values(maps:get(items,W,#{})),maps:get(slot,O,none)=:={surface,XY},road(maps:get(type,O,none))] of
        [O|_]->O;_->none end end.
actions(W,P,T)->case {yonder_player:selected_item(P),target(W,T)} of
    {{ok,#{type:=Tool}},O} when is_map(O)->case tool(Tool) andalso yonder_context:can_examine(W,P,T) of
        true->[{1442,<<"Clear road growth">>}];false->[] end;
    _->[] end.
apply(Plan,W,Type,NowMs)->case maps:get(field_action,W,none) of
    #{chunk:={X,Y},index:=I,revision:=R,cell:=Old,protected:=false}->
        Cover=case Type of gravel_path->10;slate_paving->13;packed_dirt->1;_->4 end,Now=NowMs div 60000,
        Cell=Old#{cover=>Cover,use=>1,density=>0,maintained=>Now,harvest_due=>0,suitable_since=>0},
        Plan#{ecology=>[{X,Y,R,[{I,Cell}],Now,Now+43200}]};
    #{protected:=true}->throw({expansion,<<"A building protects this ground">>});
    _->Plan %% Context-menu validation precedes the completion-only soil read.
    end.
clear(W,P,1442,T,Now,_Alloc,Roll)->
    try
        case actions(W,P,T) of []->throw({expansion,<<"Use a heather broom or rake on a road">>});_->ok end,
        O=target(W,T),{ok,I}=yonder_player:selected_item(P),
        {ok,Live}=case yonder_item:settle(I,Now) of {ok,_}=Result->Result;_->throw({expansion,<<"The tool has deteriorated">>}) end,
        {ok,P0}=yonder_player:replace_id(P,maps:get(id,I),Live),
        case maps:get(field_action,W,none) of
            #{cell:=Cell}->case growth(Cell,Now div 60000)>=2 andalso maps:get(type,I)=:=heather_broom of
                true->throw({expansion,<<"Dense growth needs a rake">>});false->ok end;
            _->ok end,
        Next=case Roll of validate->P0;_->yonder_expansion:wear(P0,Live) end,
        Base=yonder_economy:plan(P,Next,[{inventory,Next},{log,<<"Road growth cleared.">>}]),
        {ok,(apply(Base,W,maps:get(type,O),Now))#{expansion=>true,now=>Now,
            read_ground=>[{maps:get(id,O),O}]}}
    catch throw:{expansion,E}->{error,E} end.
