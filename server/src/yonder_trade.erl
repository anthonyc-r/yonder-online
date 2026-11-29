-module(yonder_trade).
-behaviour(gen_server).
-export([start_link/0,command/6,cancel/1,finished/2,guard/1,offered/2,exchange/4,near/2,valid_budget/1]).
-export([init/1,handle_call/3,handle_cast/2,handle_info/2]).
start_link()->gen_server:start_link({local,?MODULE},?MODULE,[],[]).
command(P,Op,Tid,Revision,Item,Quantity)->gen_server:call(?MODULE,{command,P,Op,Tid,Revision,Item,Quantity}).
cancel(Id)->case whereis(?MODULE) of undefined->ok;_->gen_server:cast(?MODULE,{cancel,Id}) end.
finished(Tid,Result)->gen_server:cast(?MODULE,{finished,Tid,Result}).
init([])->ets:new(?MODULE,[named_table,protected,set]),erlang:send_after(500,self(),tick),{ok,#{}}.
entry(Id)->try ets:lookup(?MODULE,Id) of [{_,E}]->E;_->none catch error:badarg->none end.
offered(Reader,Id)->case entry(Reader) of #{trade:=T}->[A,B]=maps:keys(maps:get(sides,T)),case near(yonder_router:public(A),yonder_router:public(B)) of false->none;true->case [I||Side<-maps:values(maps:get(sides,T)),{_,I,_}<-maps:get(offer,Side),maps:get(id,I)=:=Id] of [I|_]->{ok,I};_->none end end;_->none end.
guard(#{trade_exchange:=_})->true;
guard(#{before:=Before,player:=After})->
    Id=maps:get(id,Before,maps:get(entity_id,Before,0)),
    case entry(Id) of
        none->true;
        #{trade:=T}->
            Side=maps:get(Id,maps:get(sides,T)),
            maps:get(equipment,Before,#{})=:=maps:get(equipment,After,#{}) andalso
            lists:all(fun({ItemId,I,_})->case yonder_player:item_by_id(After,ItemId) of
                {ok,N}->signature(I)=:=signature(N);_->false end end,maps:get(offer,Side))
    end;
guard(_)->true.
near(A,B)->is_map(A) andalso is_map(B) andalso maps:get(id,A)=/=maps:get(id,B) andalso
    abs(floor(maps:get(x,A))-floor(maps:get(x,B)))=<1 andalso abs(floor(maps:get(y,A))-floor(maps:get(y,B)))=<1 andalso
    abs(height(A)-height(B))=<2.0 andalso
    maps:get(mine_cell,A,0)=:=maps:get(mine_cell,B,0) andalso maps:get(ship_id,A,0)=:=maps:get(ship_id,B,0) andalso
    not maps:get(pending_death,A,false) andalso not maps:get(pending_death,B,false) andalso
    not maps:get(awaiting_respawn,A,false) andalso not maps:get(awaiting_respawn,B,false) andalso
    not maps:get(leaving,A,false) andalso not maps:get(leaving,B,false).
handle_call({command,P,0,Peer,_,_,_},_,S)->
    Id=maps:get(id,P),V=yonder_router:public(Peer),
    case near(P,V) andalso entry(Id)=:=none andalso entry(Peer)=:=none andalso map_size(S)<256 of
        false->{reply,{error,<<"Player unavailable or already trading">>},S};
        true->Tid=new_id(S),Side=fun(R)->#{name=>maps:get(username,R),session=>maps:get(session,R),owner=>maps:get(owner,R),offer=>[],final=>false,accepted=>false} end,
            Me=yonder_router:public(Id),T=#{id=>Tid,revision=>1,phase=>editing,sides=>#{Id=>Side(Me),Peer=>Side(V)}},
            publish(T),{reply,{ok,[]},S#{Tid=>T}} end;
handle_call({command,P,Op,Tid,Rev,Item,Qty},_,S)->
    try
        T=maps:get(Tid,S),Id=maps:get(id,P),Sides=maps:get(sides,T),Side=maps:get(Id,Sides),
        true=maps:get(session,Side)=:=maps:get(session,P),true=Rev=:=maps:get(revision,T),
        true=maps:get(phase,T)=:=editing,
        [Peer]=maps:keys(maps:remove(Id,Sides)),true=near(P,yonder_router:public(Peer)),
        Locked=lists:all(fun(V)->maps:get(final,V) end,maps:values(Sides)),
        Next=case Op of
            1->true=not Locked,{ok,I}=yonder_player:item_by_id(P,Item),
                true=not maps:get(fixed,I,false),true=maps:get(type,I)=/=water,true=maps:get(type,I)=/=handcart,true=not maps:is_key(print_job,I),
                N=yonder_documents:coin_count(I),true=(Qty=:=0 orelse (N>0 andalso Qty>0 andalso Qty=<N)),
                Offer=lists:keystore(Item,1,maps:get(offer,Side),{Item,I,Qty}),
                Edited=Sides#{Id=>Side#{offer=>Offer}},
                true=lists:sum([length(maps:get(offer,V))||V<-maps:values(Edited)])=<60,
                true=lists:sum([item_size(I0)+case N0>0 andalso N0<yonder_documents:coin_count(I0) of true->1;false->0 end||V<-maps:values(Edited),{_,I0,N0}<-maps:get(offer,V)])=<254,
                reset(T,Edited);
            2->true=not Locked,reset(T,Sides#{Id=>Side#{offer=>lists:keydelete(Item,1,maps:get(offer,Side))}});
            3->Final=T#{sides=>Sides#{Id=>Side#{final=>true,player_bytes=>byte_size(yonder_transfer_pg:player_snapshot_payload(P))}}},
                true=valid_budget(Final),Final;
            4->true=Locked,T#{sides=>Sides#{Id=>Side#{accepted=>true}}};
            5->T#{phase=>cancelled}
        end,
        case maps:get(phase,Next) of
            cancelled->clear(Next,<<"Trade cancelled.">>),{reply,{ok,[]},maps:remove(Tid,S)};
            _->case lists:all(fun(V)->maps:get(accepted,V) end,maps:values(maps:get(sides,Next))) of
                true->Preparing=Next#{phase=>preparing},publish(Preparing),
                    First=lists:min(maps:keys(Sides)),Owner=maps:get(owner,maps:get(First,Sides)),Owner!{trade_prepare,Preparing,First},
                    {reply,{ok,[]},S#{Tid=>Preparing}};
                false->publish(Next),{reply,{ok,[]},S#{Tid=>Next}} end end
    catch _:_->{reply,{error,<<"Trade changed or offer is invalid; review the current window">>},S} end;
handle_call(_,_,S)->{reply,{error,<<"Invalid trade">>},S}.
reset(T,Sides)->T#{revision=>maps:get(revision,T)+1,sides=>maps:map(fun(_,V)->V#{final=>false,accepted=>false} end,Sides)}.
handle_cast({cancel,Id},S)->case entry(Id) of
    #{trade:=#{phase:=editing}=T}->clear(T,<<"Trade cancelled.">>),{noreply,maps:remove(maps:get(id,T),S)};
    _->{noreply,S} end;
handle_cast({finished,Tid,Result},S)->case maps:take(Tid,S) of
    {T,Rest}->clear(T,case Result of ok-> <<"Trade completed.">>;_-> <<"Trade cancelled; no exchange was made.">> end),{noreply,Rest};error->{noreply,S} end.
handle_info(tick,S)->
    Next=maps:filter(fun(_,T)->
        case maps:get(phase,T) of
            preparing->case lists:all(fun(V)->is_process_alive(maps:get(owner,V)) end,maps:values(maps:get(sides,T))) of
                true->true;false->clear(T,<<"Trade interrupted; reconnect to check your inventory.">>),false end;
            _->[A,B]=maps:keys(maps:get(sides,T)),PA=yonder_router:public(A),PB=yonder_router:public(B),
                Valid=near(PA,PB) andalso lists:all(fun({Id,Side})->R=yonder_router:public(Id),maps:get(owner,R)=:=maps:get(owner,Side) andalso maps:get(session,R)=:=maps:get(session,Side) andalso is_process_alive(maps:get(session,Side)) end,maps:to_list(maps:get(sides,T))),
                case Valid of true->true;false->clear(T,<<"Trade cancelled: player moved or disconnected.">>),false end end
    end,S),erlang:send_after(500,self(),tick),{noreply,Next};
handle_info(_,S)->{noreply,S}.
publish(T)->maps:foreach(fun(Id,Side)->ets:insert(?MODULE,{Id,#{trade=>T}}),
    [Peer]=maps:keys(maps:remove(Id,maps:get(sides,T))),Other=maps:get(Peer,maps:get(sides,T)),
    yonder_session:push(maps:get(session,Side),{trade_state,maps:get(id,T),maps:get(revision,T),maps:get(phase,T),maps:get(name,Other),Side,Other}) end,maps:get(sides,T)).
clear(T,Message)->maps:foreach(fun(Id,Side)->ets:delete(?MODULE,Id),yonder_session:push(maps:get(session,Side),{trade_closed,Message}) end,maps:get(sides,T)).
exchange(A,B,T,Alloc)->
    Sides=maps:get(sides,T),OA=maps:get(offer,maps:get(maps:get(id,A),Sides)),OB=maps:get(offer,maps:get(maps:get(id,B),Sides)),
    {A1,IA}=extract(A,OA,Alloc),{B1,IB}=extract(B,OB,Alloc),
    {lists:foldl(fun(I,P)->yonder_player:add_item(P,I) end,A1,IB),lists:foldl(fun(I,P)->yonder_player:add_item(P,I) end,B1,IA)}.
extract(P,Offer,Alloc)->lists:foldl(fun({Id,Expected,N},{Acc,Out})->
    {ok,I}=yonder_player:item_by_id(Acc,Id),true=signature(I)=:=signature(Expected),
    Count=yonder_documents:coin_count(I),
    case N>0 andalso N<Count of
        true->{ok,Next}=yonder_player:replace_id(Acc,Id,I#{coins=>Count-N,weight=>(Count-N)*0.01}),
            {Next,[I#{id=>Alloc(),coins=>N,weight=>N*0.01,beneficiary=>0,fund=>normal,kingdom=>0}|Out]};
        false->{ok,_,Next}=yonder_player:take_id(Acc,Id),
            Taken=case Count>0 of true->I#{beneficiary=>0,fund=>normal,kingdom=>0};false->I end,{Next,[Taken|Out]} end
end,{P,[]},Offer).

signature(I)->yonder_lock:map_attachments(fun signature/1,(maps:without([last_decay_ms,decay_state,ink_last_decay_ms,ink_decay_state],I))#{contents=>[signature(C)||C<-yonder_item:contents(I)]}).

item_size(I)->1+lists:sum([item_size(C)||C<-yonder_lock:children(I)]).

%% Conservative admission bound, including both copies of every offered row and
%% both player snapshots. The SQL projector checks the exact request again.
valid_budget(T)->
    Sides=maps:values(maps:get(sides,T)),
    8192+lists:sum([maps:get(player_bytes,S,8192)+lists:sum([512*item_size(I)+2*erlang:external_size(I)||{_,I,_}<-maps:get(offer,S)])||S<-Sides])=<131072.

new_id(S)-><<Id:63,_:1>>=crypto:strong_rand_bytes(8),
    case Id>0 andalso not maps:is_key(Id,S) of true->Id;false->new_id(S) end.

height(#{z:=Z})->Z;
height(P)->case try yonder_router:public(maps:get(id,P)) catch error:badarg->none end of
    #{z:=Z}->Z;_->maps:get(floor_z,P,0) end.
