-module(yonder_dye).
-export([actions/3,plan/7,label/1,colour/1,rgb/1,dyeable/1,inherit/2]).

colour(blue_dye)->1;colour(yellow_dye)->2;colour(red_dye)->3;colour(_)->0.
rgb(1)->{0.22,0.38,0.85};rgb(2)->{0.95,0.78,0.15};rgb(3)->{0.8,0.18,0.14};rgb(_)->{1.0,1.0,1.0}.
plant(woad)->blue_dye;plant(weld)->yellow_dye;plant(madder)->red_dye;plant(_)->none.
dyeable(T) when T=:=embroidered_cushion;T=:=framed_tapestry;T=:=folded_napkin->true;
dyeable(banner)->true;
dyeable(garment_cloth)->true;
dyeable(T)->case yonder_equipment:spec(T) of #{family:=F} when F=:=clothing;F=:=padded;F=:=plant_clothing;F=:=fur_clothing->true;_->false end.
inherit(New,Source)->case dyeable(maps:get(type,New)) of
 true->case maps:get(dye,Source,0) of 0->New;C->New#{dye=>C} end;false->New end.
label(1430)-><<"Extract dye with water">>;label(1431)-><<"Dye cloth">>.
actions(_,P,{inv,Id})->
 case {yonder_player:selected_item(P),yonder_player:item_by_id(P,Id)} of
  {{ok,#{id:=Sid,type:=ST}},{ok,O}} when Sid=/=Id->
   Extract=case plant(ST)=/=none andalso yonder_water:volume(O)>=0.5 of true->[1430];false->[] end,
   Dye=case colour(ST)>0 andalso dyeable(maps:get(type,O)) of true->[1431];false->[] end,
   [{A,label(A)}||A<-Extract++Dye];
  _->[] end;
actions(_,_,_)->[].
plan(W,P,A,{inv,Id}=Target,Now,Alloc,Roll)->
 try
  ensure(lists:keymember(A,1,actions(W,P,Target)),<<"Activate a dye plant or dye cake, then choose water or cloth">>),
  {ok,I}=yonder_player:selected_item(P),{ok,O}=yonder_player:item_by_id(P,Id),
  S=settle(I,Now),T=settle(O,Now),
  Next=case A of
   1430->P1=consume(P,S,0.1),
    {ok,Water}=yonder_water:consume(T,0.5,Alloc,Now),
    {ok,P2}=yonder_player:replace_id(P1,Id,Water),
    Cake=(yonder_item:new(Alloc(),plant(maps:get(type,S)),maps:get(quality,S),0.02))#{last_decay_ms=>Now},
    yonder_player:add_item(P2,Cake);
   1431->P1=consume(P,S,max(0.001,yonder_item:body_weight(T)*0.02)),
    {ok,P2}=yonder_player:replace_id(P1,Id,T#{dye=>colour(maps:get(type,S))}),P2
  end,
  Trained=case Roll of validate->Next;_->Skills=maps:get(skills,Next),Next#{skills=>Skills#{clothmaking=>yonder_craft:tick_skill(maps:get(clothmaking,Skills,1.0))}} end,
  {ok,(yonder_economy:plan(P,Trained,[{inventory,Trained},{skills,Trained},{log,<<"Dye work complete.">>}]))#{expansion=>true,now=>Now}}
 catch throw:{dye,E}->{error,E} end;
plan(_,_,_,_,_,_,_)->{error,<<"Choose an inventory item">>}.
settle(I,Now)->case yonder_item:settle(I,Now) of
 {ok,N}->ensure(maps:get(type,N)=:=maps:get(type,I),<<"The material has deteriorated">>),N;
 _->throw({dye,<<"The material has deteriorated">>}) end.
consume(P,I,Kg)->
 W=yonder_item:body_weight(I),ensure(W+0.000001>=Kg,yonder_craft:material_error(I,Kg,W)),
 case W-Kg<yonder_item:min_weight(I) of
  true->{ok,_,N}=yonder_player:take_id(P,maps:get(id,I)),N;
  false->{ok,N}=yonder_player:replace_id(P,maps:get(id,I),I#{weight=>W-Kg}),N end.
ensure(true,_)->ok;ensure(false,E)->throw({dye,E}).
