-module(yonder_documents).
-export([normalize/1,append/4,blank/1,read/4,requirement/1,limits/1,terms/2,
         contract/5,forge/5,forge_chance/2,capacity/1,refill/2,spend/2,train/2,
         is_document/1,coin_type/1,coin_count/1,ink_quality/1,age_ink/3]).

is_document(T)->lists:member(T,[paper,book,trade_contract,reference_copy,book_binding]).
coin_type(T)->lists:member(T,[copper_coin,silver_coin,gold_coin]).
coin_count(#{type:=T,coins:=N}) when is_integer(N),N>0->case coin_type(T) of true->N;false->0 end;
coin_count(_)->0.
normalize(B) when is_binary(B),byte_size(B)=<8192->
    try unicode:characters_to_nfc_binary(B) of
        N when is_binary(N)->Cs=unicode:characters_to_list(N),
            ensure(length(Cs)=<2000 andalso byte_size(N)=<8192,<<"A page holds 2,000 characters">>),
            ensure(lists:all(fun(C)->C>=32 orelse C=:=10 orelse C=:=9 end,Cs),<<"Unsupported control character">>),N;
        _->throw(<<"Invalid UTF-8">>)
    catch error:_->throw(<<"Invalid UTF-8">>) end;
normalize(_)->throw(<<"A page holds at most 8 KiB">>).
blank(Seed)->#{text=><<>>,runs=>[],seed=>Seed,revision=>0}.
append(Page,Text,PaperQl,InkQl)->
    ensure(not maps:is_key(contract,Page),<<"Signed contracts cannot be edited">>),
    Added=normalize(Text),ensure(byte_size(Added)>0,<<"Write some text first">>),
    Old=maps:get(text,Page),New=normalize(<<Old/binary,Added/binary>>),
    %% Normalize at the boundary too, without changing committed characters.
    ensure(binary:part(New,0,min(byte_size(New),byte_size(Old)))=:=Old,
           <<"New text must not alter the last committed character">>),
    Count=length(unicode:characters_to_list(Added)),
    Runs=maps:get(runs,Page),Q=min(PaperQl,InkQl),
    Merged=case lists:reverse(Runs) of [{N,Q}|Tail]->lists:reverse([{N+Count,Q}|Tail]);_->Runs++[{Count,Q}] end,
    InkRuns=maps:get(ink_runs,Page,[]),
    InkMerged=case lists:reverse(InkRuns) of [{InkN,InkQl}|InkTail]->lists:reverse([{InkN+Count,InkQl}|InkTail]);_->InkRuns++[{Count,InkQl}] end,
    {Page#{text=>New,runs=>Merged,paper_quality=>PaperQl,ink_runs=>InkMerged,revision=>maps:get(revision,Page)+1},Count}.
%% A beginner can leave a brief useful note with the cheapest materials.
%% Count the whole manuscript, so appending or binding cannot reset this allowance.
requirement(N) when N=<50->1.0;
requirement(N) when N<200->1.0+9.0*(N-50)/150;
requirement(N)->10.0+40.0*max(0.0,min(1.0,math:log(N/200)/math:log(100))).
read(Page,Length,Damage,Reader)->
    Text=maps:get(text,Page),Legal=maps:is_key(contract,Page),
    Runs=case Legal of true->[{length(unicode:characters_to_list(Text)),100.0}];false->maps:get(runs,Page) end,
    Required=case Legal of true->100.0;false->requirement(Length) end,
    {Out,_,_}=lists:foldl(fun({N,Q},{Acc,Cs,Offset})->
        {Part,Rest}=lists:split(N,Cs),Ratio=min(1.0,max(0.0,Q*(1-Damage/100)/Required)),
        Masked=[case C=:=10 orelse C=:=9 orelse C=:=32 orelse
            stable(maps:get(seed,Page),Offset+K)<Ratio of true->C;false->16#25A0 end||{C,K}<-lists:zip(Part,lists:seq(1,N))],
        {Acc++Masked,Rest,Offset+N}
    end,{[],unicode:characters_to_list(Text),0},Runs),
    Clue=case maps:get(contract,Page,none) of
        #{issuer:=Reader,flaw:=F}->F;_-><<>> end,
    {unicode:characters_to_binary(Out),Clue}.
stable(Seed,N)-><<V:32,_/binary>>=crypto:hash(sha256,term_to_binary({Seed,N})),V/4294967296.
limits(Q)->maps:from_list([{K,case K of copper->floor(V);silver->floor(V);gold->floor(V);_->V end}||{K,Vs}<-[
    {copper,[100,1000,5000,10000,100000,1000000]},
    {silver,[1,10,50,100,1000,10000]},{gold,[0,0,0,1,10,1000]},
    {weight,[20,40,80,160,1000,10000]},{quality,[10,20,40,50,70,100]}],
    V<-[curve(max(1,min(100,Q)),[1,10,20,40,50,100],Vs)]]).
curve(Q,[A,B|_Xs],[V,W|_Ys]) when Q=<B->
    T=(Q-A)/(B-A),V+(W-V)*case A>=50 of true->T*T;false->T end;
curve(Q,[_|Xs],[_|Ys])->curve(Q,Xs,Ys);
curve(_,[_],[V])->V.
terms(Q,T)->
    try checked_terms(Q,T)
    catch throw:E when is_binary(E)->
        L=limits(Q),
        Summary=case T of
            #{kind:=coins}->io_lib:format(" Your paper, ink and Lawkeeper limit this contract to QL ~.2f: at most ~B copper, ~B silver or ~B gold. Mixed metals share one allowance.",
                [float(Q),maps:get(copper,L),maps:get(silver,L),maps:get(gold,L)]);
            #{kind:=item}->io_lib:format(" Your paper, ink and Lawkeeper limit this contract to QL ~.2f: at most ~.3f kg, with a promised minimum quality no higher than ~.2f.",
                [float(Q),float(maps:get(weight,L)),float(maps:get(quality,L))]);
            _->[] end,
        throw(iolist_to_binary([E,<<".">>,Summary]))
    end.
checked_terms(Q,#{kind:=coins}=T)->
    L=limits(Q),Ns=[maps:get(K,T,0)||K<-[copper,silver,gold]],
    ensure(lists:all(fun(N)->is_integer(N) andalso N>=0 end,Ns) andalso lists:sum(Ns)>0,<<"Enter positive whole coin counts">>),
    Budget=lists:sum([begin N=maps:get(K,T,0),Cap=maps:get(K,L),
        ensure(N=:=0 orelse Cap>0,<<"Document quality is too low for that metal">>),case N of 0->0;_->N/Cap end end||K<-[copper,silver,gold]]),
    ensure(Budget=<1.0+1.0e-12,<<"The promise exceeds this document's allowance">>),
    maps:with([kind,copper,silver,gold],T);
checked_terms(Q,#{kind:=item,type:=Type,material:=Mat,quality:=Min,weight:=Kg}=T)->
    L=limits(Q),ensure(is_atom(Type) andalso is_atom(Mat) andalso is_number(Min) andalso is_number(Kg)
        andalso Min>=1 andalso Min=<maps:get(quality,L) andalso Kg>0 andalso Kg=<maps:get(weight,L),<<"Item promise exceeds document quality limits">>),
    maps:with([kind,type,material,quality,weight],T);
checked_terms(_,_) ->throw(<<"Choose an item or coin promise">>).
contract(Page,Issuer,Name,Q,T0)->
    ensure(maps:get(text,Page)=:= <<>>,<<"Use blank paper">>),T=terms(Q,T0),
    Promise=case T of
        #{kind:=coins}->io_lib:format("~B copper coins, ~B silver coins and ~B gold coins",[maps:get(copper,T,0),maps:get(silver,T,0),maps:get(gold,T,0)]);
        #{type:=Ty,material:=M,quality:=MQ,weight:=Kg}->io_lib:format("~.3f kg of ~s ~s of quality ~.2f",[float(Kg),M,Ty,float(MQ)]) end,
    Text=normalize(iolist_to_binary([<<"I, ">>,Name,<<", promise to give the holder of this note no less than ">>,Promise,<<".">>])),
    Page#{text=>Text,runs=>[{length(unicode:characters_to_list(Text)),Q}],revision=>1,
        contract=>#{issuer=>Issuer,name=>Name,quality=>Q,terms=>T}}.
forge_chance(S,Q)->max(0.005,min(0.95,0.5*math:pow(S/50,2)*math:pow(40,-(Q-10)/90))).
forge(Source,Seed,Skill,Roll,FlawIndex)->
    C=maps:get(contract,Source),Q=maps:get(quality,C),
    Clean=maps:remove(flaw,C),
    Next=case Roll<forge_chance(Skill,Q) of true->Clean;false->
        Flaws=[<<"The signature has an unfamiliar final stroke.">>,<<"A letter in the promise has an unfamiliar flourish.">>,<<"The spacing beneath the signature is unfamiliar.">>],
        Clean#{flaw=>lists:nth(1+(FlawIndex rem length(Flaws)),Flaws)} end,
    Source#{seed=>Seed,revision=>1,contract=>Next}.
capacity(ink_bottle)->100000;capacity(fountain_pen)->2000;capacity(_)->0.
refill(From,To)->
    ensure(yonder_water:volume(From)=<0 andalso yonder_water:volume(To)=<0,<<"Different fluids cannot be mixed">>),
    Cap=capacity(maps:get(type,To)),A=maps:get(ink_ul,From,0),B=maps:get(ink_ul,To,0),
    N=min(A,Cap-B),ensure(N>0,<<"No ink or no remaining capacity">>),
    Q=(N*ink_quality(From)+B*ink_quality(To))/(N+B),
    {From#{ink_ul=>A-N},maps:remove(ink_decay_state,To#{ink_ul=>B+N,ink_ql=>Q,ink_damage=>0,ink_last_decay_ms=>erlang:system_time(millisecond)})}.
spend(Pen,N)->ensure(maps:get(type,Pen)=:=fountain_pen andalso yonder_fluids:type(Pen)=:=ink andalso maps:get(ink_ul,Pen,0)>=N,yonder_craft:material_error(<<"ink in your pen">>,N/1000,maps:get(ink_ul,Pen,0)/1000,<<"mL">>)),
    Pen#{ink_ul=>maps:get(ink_ul,Pen)-N}.
train(P,Characters)->
    Skills=maps:get(skills,P),S=maps:get(writing,Skills,1.0),
    %% Closed-form progression makes gains independent of submission splitting.
    Next=min(100.0,106.6666666667-(106.6666666667-S)*math:exp(-0.0015*Characters/2000)),
    P#{skills=>Skills#{writing=>Next}}.
ensure(true,_)->ok;ensure(false,E)->throw(E).

ink_quality(I)->max(1.0,maps:get(ink_ql,I,1.0)*(1-maps:get(ink_damage,I,0)/100)).
age_ink(#{ink_ul:=N}=I,Now,Claims) when N>0->
    Ink=#{quality=>maps:get(ink_ql,I,1.0),damage=>maps:get(ink_damage,I,0),
        last_decay_ms=>maps:get(ink_last_decay_ms,I,maps:get(last_decay_ms,I,Now)),
        decay_state=>maps:get(ink_decay_state,I,none)},
    Aged=yonder_decay:age(Ink,Now,1209600000,Claims),D=maps:get(damage,Aged),
    I#{ink_ul=>case D>=100 of true->0;false->N end,ink_damage=>D,
        ink_last_decay_ms=>Now,ink_decay_state=>maps:get(decay_state,Aged,none)};
age_ink(I,_,_)->I.
