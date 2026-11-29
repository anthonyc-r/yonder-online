-module(yonder_dye_tests).
-include_lib("eunit/include/eunit.hrl").
now()->4102444800000.
i(Id,T,Kg)->(yonder_item:new(Id,T,80.0,Kg))#{last_decay_ms=>now()}.
p(Is)->(yonder_player:new(<<"dyer">>,{10.5,10.5}))#{inventory=>Is,selected=>0}.

plants_to_cakes_to_redye_test()->
 lists:foreach(fun({Plant,Cake,C})->
  Water=(i(2,barrel,3.0))#{contents=>[i(3,water,0.5)]},P=p([i(1,Plant,0.1),Water]),
  {ok,B}=yonder_dye:plan(#{},P,1430,{inv,2},now(),fun()->4 end,success),N=maps:get(player,B),
  {ok,D}=yonder_player:item_by_id(N,4),?assertEqual(Cake,maps:get(type,D)),
  {ok,Empty}=yonder_player:item_by_id(N,2),?assertEqual(0.0,yonder_water:volume(Empty)),
  Cloth=(i(5,garment_cloth,1.0))#{damage=>24,dye=>3,identity=>#{name=><<"Keepsake">>}},
  {ok,B2}=yonder_dye:plan(#{},p([D,Cloth]),1431,{inv,5},now(),fun()->error(no_new_item) end,success),
  {ok,Dyed}=yonder_player:item_by_id(maps:get(player,B2),5),
  ?assertEqual(Cloth#{dye=>C},Dyed),
  ?assertNot(yonder_item:can_combine(Dyed,(i(6,garment_cloth,1.0))#{dye=>case C of 1->2;_->1 end})),
  {ok,[{container,8,<<"basket">>,[Row]}],<<>>}=yonder_proto:decode_frames(yonder_proto:encode({container,8,<<"basket">>,[Dyed]})),
  ?assertEqual(C,maps:get(dye,Row)),?assertEqual(5,maps:get(id,Row)),
  ?assertEqual(yonder_item:display_name(Dyed),maps:get(display_name,Row))
 end,[{woad,blue_dye,1},{weld,yellow_dye,2},{madder,red_dye,3}]).

equipment_colour_roundtrip_test()->
 I=(i(1,clothing_torso,1.0))#{dye=>2},P=(p([I]))#{id=>1,owner_epoch=>2,appearance_revision=>3,equipment=>#{torso=>1}},
 {ok,[{equipment,1,2,3,Rows,[],0,0}],<<>>}=yonder_proto:decode_frames(yonder_proto:encode(yonder_equipment:message(P))),
 {torso,Out}=lists:keyfind(torso,1,Rows),?assertEqual(2,maps:get(dye,Out)),
 ?assertNotEqual(yonder_equipment:render_key(P),yonder_equipment:render_key(P#{inventory=>[I#{dye=>3}]})).

crafting_inherits_cloth_colour_test()->
 Now=now(),Cloth=(i(2,garment_cloth,2.0))#{dye=>1},P=p([i(1,sewing_needle,0.1),Cloth,i(3,thread,1.0),i(4,metal_shears,0.4)]),
 [A]=[Id||#{action:=Id,product:=clothing_torso}<-yonder_catalogue:recipes()],
 {ok,B}=yonder_expansion:plan(#{items=>#{},walls=>#{}},P,A,{inv,2},Now,fun()->10 end,success),
 {ok,Garment}=yonder_player:item_by_id(maps:get(player,B),10),
 ?assertEqual(1,maps:get(dye,Garment)),?assert(maps:is_key(identity,Garment)),
 ?assertEqual(Cloth#{type=>clothing_torso},yonder_dye:inherit(Cloth#{type=>clothing_torso},Cloth)).
