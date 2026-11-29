-module(yonder_alloy).
-export([next/5,react/3,charge/1]).

%% Each contents list is a separate melt. Never search inside another vessel.
%% Charcoal is a reducing ingredient, not extra output mass (1 iron + .1 charcoal).
recipes() -> [{bronze,copper,0.9,tin,0.1,1085.0},{steel,iron,1.0,charcoal,0.1,1400.0}].
charge(#{type:=T}) -> lists:member(T,[metal,iron_ore,copper_ore,tin_ore,silver_ore,gold_ore,lead_ore,charcoal]).
kind(#{type:=metal}=I) -> yonder_item:material(I);
kind(#{type:=charcoal}) -> charcoal;
kind(_) -> none.
%% Older smelted ingots lost loaded_at; they are already hot in the source.
ready(I,Default) -> maps:get(loaded_at,I,Default-60000)+60000.
alive(I) -> yonder_item:damage(I)<100.
next(Cs,Last,T,Rate,Max) ->
 lists:min([infinity|[begin
  At=available_at(Cs,A,AKg*0.000001,Last),
  Bt=available_at(Cs,B,BKg*0.000001,Last),
  case At=/=infinity andalso Bt=/=infinity andalso Max>=Threshold of
   true->max(Last+ceil(max(0.0,Threshold-T)/Rate),max(At,Bt));
   false->infinity end
 end||{_,A,AKg,B,BKg,Threshold}<-recipes()]]).
available_at(Cs,Kind,Need,Last) ->
 available_at(lists:sort([{ready(I,Last),yonder_item:weight(I)}||I<-Cs,kind(I)=:=Kind,alive(I)]),Need).
available_at([],_) -> infinity;
available_at([{At,W}|_],Need) when W>=Need -> At;
available_at([{_,W}|Rest],Need) -> available_at(Rest,Need-W).
react(Cs,T,Now) -> lists:foldl(fun(R,Items)->alloy(Items,R,T,Now) end,Cs,recipes()).
alloy(Cs,{Metal,A,AKg,B,BKg,Threshold},T,Now) when T>=Threshold ->
 Eligible=fun(I,K)->kind(I)=:=K andalso alive(I) andalso ready(I,Now)=<Now end,
 Mass=fun(K)->lists:sum([yonder_item:weight(I)||I<-Cs,Eligible(I,K)]) end,
 Amount=min(Mass(A)/AKg,Mass(B)/BKg),
 case Amount>=0.000001 of
  false->Cs;
  true->
   {LeftA,UsedA}=take(Cs,A,Amount*AKg,Eligible),
   {Left,UsedB}=take(LeftA,B,Amount*BKg,Eligible),Used=UsedA++UsedB,
   %% At least one reagent is exhausted. Reuse its identity, so settlement is
   %% pure and replay never allocates a second copy of an alloy batch.
   [Template|_]=[I||{I,_}<-Used,not lists:any(fun(L)->maps:get(id,L)=:=maps:get(id,I) end,Left)],
   Total=lists:sum([K||{_,K}<-Used]),
   Q=lists:sum([K*maps:get(quality,I)*(1.0-yonder_item:damage(I)/100.0)||{I,K}<-Used])/Total,
   Out=yonder_metal:stamp((yonder_item:new(maps:get(id,Template),metal,max(1.0,Q),Amount,Metal))#{last_decay_ms=>Now,burn_at=>Now},T,Now),
   Left++[Out]
 end;
alloy(Cs,_,_,_) -> Cs.
take(Cs,Kind,Need,Eligible) ->
 {Remaining,Used,_}=lists:foldl(fun(I,{Left,Acc,N})->
  case N>0.000000001 andalso Eligible(I,Kind) of
   false->{[I|Left],Acc,N};
   true->W=yonder_item:weight(I),K=min(W,N),Rest=W-K,
    {[I#{weight=>Rest}||Rest>0.000000001]++Left,[{I,K}|Acc],max(0.0,N-K)}
  end
 end,{[],[],Need},Cs),
 {lists:reverse(Remaining),lists:reverse(Used)}.
