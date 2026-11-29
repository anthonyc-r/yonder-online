-module(yonder_preservation).
-export([actions/3,plan/7,label/1,salt/2,saltable/1]).

label(1415)-><<"Salt food">>;label(1416)-><<"Make herb stew">>.
saltable(T)->lists:member(T,[cooked_meat,cooked_fish,cooked_shellfish]).
ingredients(P,Id)->
 case {yonder_player:selected_item(P),yonder_player:item_by_id(P,Id)} of
  {{ok,#{id:=Sid}=A},{ok,B}} when Sid=/=Id->
   case lists:member(maps:get(type,B),[salt,culinary_herbs]) of true->{B,A};false->{A,B} end;
  _->none end.
actions(_W,P,{inv,Id})->
 case ingredients(P,Id) of
  {#{type:=salt},#{type:=T}=Food}->
   case saltable(T) andalso not maps:get(salted,Food,false) of true->[{1415,label(1415)}];false->[] end;
  {#{type:=culinary_herbs},#{type:=T}}->
   case saltable(T) orelse T=:=cooked_mushroom of true->[{1416,label(1416)}];false->[] end;
  _->[] end;
actions(_,_,_)->[].

%% Settle at the original rate first. Keeping exact fractional deterioration
%% and changing only the future rate multiplies remaining lifetime by seven.
salt(Food,Now)->
 case saltable(maps:get(type,Food)) andalso not maps:get(salted,Food,false) of
  false->{error,<<"Choose unsalted cooked meat, fish or shellfish">>};
  true->case yonder_item:settle(Food,Now) of
   {ok,#{type:=T}=Current}->case saltable(T) of
    true->{ok,Current#{salted=>true}};false->{error,<<"The food has spoiled">>} end;
   _->{error,<<"The food has spoiled">>} end end.
plan(W,P,1416,{inv,Id}=Target,Now,Alloc,_Roll)->
 try
  ensure(lists:keymember(1416,1,actions(W,P,Target)),<<"Activate culinary herbs and choose cooked food">>),
  {RawHerbs,RawFood}=ingredients(P,Id),
  Food=settled(RawFood,Now),Herbs=settled(RawHerbs,Now),Mass=yonder_item:body_weight(Food),
  P1=take_mass(P,Herbs,Mass*0.05),
  {P2,Need}=lists:foldl(fun(C,{Acc,Left})->
   Take=min(Left,yonder_water:volume(C)),case Take>0 of
    false->{Acc,Left};true->Fresh=settled(C,Now),
     ensure(yonder_water:volume(Fresh)+0.000001>=Take,<<"The water has spoiled">>),
     {ok,N}=yonder_water:consume(Fresh,Take,Alloc,Now),
     {ok,Updated}=yonder_player:replace_id(Acc,maps:get(id,C),N),{Updated,Left-Take} end
  end,{P1,Mass*0.2},maps:get(inventory,P1)),
  ensure(Need<0.000001,yonder_craft:material_error(water,Mass*0.2,Mass*0.2-Need)),
  %% Keep the cooked food's exact aging state and identity; dilution must never
  %% manufacture a fresh meal from deteriorated ingredients.
  Stew=(maps:remove(salted,Food))#{type=>stew,weight=>Mass*1.25},
  {ok,Next}=yonder_player:replace_id(P2,maps:get(id,Food),Stew),
  {ok,(yonder_economy:plan(P,Next,[{inventory,Next},{log,<<"You prepare herb stew.">>}]))#{expansion=>true,now=>Now}}
 catch throw:{preservation,E}->{error,E} end;
plan(W,P,1415,{inv,Id}=Target,Now,_Alloc,_Roll)->
 case actions(W,P,Target) of
  []->{error,<<"Activate salt and choose unsalted cooked food">>};
  _->{Salt,Food}=ingredients(P,Id),
   case {yonder_item:settle(Salt,Now),salt(Food,Now)} of
    {{ok,#{type:=salt}=S},{ok,Preserved}}->
     Need=yonder_item:body_weight(Food)*0.1,Have=yonder_item:body_weight(S),
     case Have+0.000001>=Need of
      false->{error,yonder_craft:material_error(salt,Need,Have)};
      true->Left=Have-Need,
       P1=case Left<yonder_item:min_weight(S) of
        true->{ok,_,Removed}=yonder_player:take_id(P,maps:get(id,S)),Removed;
        false->{ok,Reduced}=yonder_player:replace_id(P,maps:get(id,S),S#{weight=>Left}),Reduced end,
       {ok,Next}=yonder_player:replace_id(P1,maps:get(id,Food),Preserved),
       {ok,(yonder_economy:plan(P,Next,[{inventory,Next},{log,<<"You salt the food.">>}]))#{expansion=>true,now=>Now}}
     end;
    {_,{error,E}}->{error,E};_->{error,<<"The salt has deteriorated">>}
   end end;
plan(_,_,_,_,_,_,_)->{error,<<"That action is not available">>}.

settled(I,Now)->case yonder_item:settle(I,Now) of
 {ok,N}->ensure(maps:get(type,N)=:=maps:get(type,I),<<"An ingredient has spoiled">>),N;
 _->throw({preservation,<<"An ingredient has spoiled">>}) end.
take_mass(P,I,Kg)->W=yonder_item:body_weight(I),ensure(W+0.000001>=Kg,yonder_craft:material_error(I,Kg,W)),
 case W-Kg<yonder_item:min_weight(I) of
 true->{ok,_,N}=yonder_player:take_id(P,maps:get(id,I)),N;
 false->{ok,N}=yonder_player:replace_id(P,maps:get(id,I),I#{weight=>W-Kg}),N end.
ensure(true,_)->ok;ensure(false,E)->throw({preservation,E}).
