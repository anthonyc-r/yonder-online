-module(yonder_durability_tests).
-include_lib("eunit/include/eunit.hrl").
item(T,Q)->(yonder_item:new(1,T,Q))#{last_decay_ms=>4102444800000}.
exact(I)->case maps:get(decay_state,I,none) of {_,D}->D;_->yonder_item:damage(I)*1.0 end.
use(I,0)->I;
use(I,N)->{ok,Next}=yonder_item:apply_wear(I,1.0),use(Next,N-1).

low_quality_tools_survive_hundreds_of_normal_uses_test()->
 [begin Tool=item(T,1.0),Worn=use(Tool,100),
   ?assert(exact(Worn)>0),?assert(exact(Worn)=<10.00001),?assertEqual(T,maps:get(type,Worn))
 end||T<-[crude_knife,crafting_knife,wooden_rake,metal_rake,shovel,metal_shovel,metal_pickaxe,mallet,metal_hammer,fishing_rod]].

quality_and_material_keep_meaningful_durability_test()->
 Low=item(metal_hammer,1.0),High=item(metal_hammer,100.0),
 ?assert(abs(exact(use(Low,100))-2*exact(use(High,100)))<0.00001),
 ?assert(yonder_item:wear_amount(Low#{material=>steel},1)<yonder_item:wear_amount(Low,1)),
 ?assert(yonder_item:wear_amount(Low#{material=>lead},1)>yonder_item:wear_amount(Low,1)),
 ?assert(yonder_item:wear_amount(Low,8.0)<1.0).

fractional_wear_survives_normalization_and_expansion_path_test()->
 P=(yonder_player:new(<<"wear">>))#{inventory=>[item(wooden_rake,1.0)]},
 After=lists:foldl(fun(_,Acc)->{ok,I}=yonder_player:item_by_id(Acc,1),yonder_expansion:wear(Acc,I) end,P,lists:seq(1,100)),
 {ok,Worn}=yonder_player:item_by_id(After,1),?assert(abs(exact(Worn)-10.0)<0.00001),
 {ok,<<>>,Legacy}=yonder_player:apply_wear_id(P,1,8),
 {ok,Used}=yonder_player:item_by_id(Legacy,1),?assert(abs(exact(Used)-0.8)<0.00001).

intentional_damage_is_not_scaled_test()->
 {ok,I}=yonder_item:apply_damage(item(wooden_rake,1.0),15),?assertEqual(15,yonder_item:damage(I)).
