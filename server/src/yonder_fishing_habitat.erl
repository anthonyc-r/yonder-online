-module(yonder_fishing_habitat).
-export([classify/3,backfill/2,import/3,pack/3]).

%% Administrative only. One wet byte per tile; terrain is read four chunks at a
%% time. Runtime reads only the cached 256-byte page installed with terrain.
classify(W,H,Wet) when W>0,H>0,byte_size(Wet)=:=W*H ->
    %% Three erosions leave wet tiles at least four tiles from dry land. Keep
    %% the large grids off the process heap: a 4096-square map needs 128 MiB
    %% for labels, rather than millions of map entries and queued core tiles.
    BinaryWet= << <<(min(1,V))>> || <<V>> <= Wet >>,
    Cores=erode(W,H,erode(W,H,erode(W,H,BinaryWet))),
    Labels=atomics:new(W*H,[{signed,false}]),
    install_cores(Cores,Labels,1),
    Boundary=lists:usort(lists:seq(0,W-1)++lists:seq((H-1)*W,H*W-1)++
        [Y*W || Y<-lists:seq(0,H-1)]++[Y*W+W-1 || Y<-lists:seq(0,H-1)]),
    Seeds=[I || I<-Boundary,atomics:get(Labels,I+1)>0],
    [atomics:put(Labels,I+1,atomics:get(Labels,I+1) bor 3) || I<-Seeds],
    sea(queue:from_list(Seeds),Labels,W,H),
    [fringe(BinaryWet,Labels,W,H,Step,0) || Step<-[1,2,3]],
    labels(BinaryWet,Labels,1,<<>>).

neighbours(I,W,H)->X=I rem W,Y=I div W,
    [B*W+A || {A,B}<-[{X-1,Y},{X+1,Y},{X,Y-1},{X,Y+1}],A>=0,B>=0,A<W,B<H].
erode(W,H,Wet)->
    Outside=binary:copy(<<1>>,W),
    iolist_to_binary([erode_row(binary:part(Wet,Y*W,W),
        case Y of 0->Outside;_->binary:part(Wet,(Y-1)*W,W) end,
        case Y of _ when Y=:=H-1->Outside;_->binary:part(Wet,(Y+1)*W,W) end,1,<<>>)
        || Y<-lists:seq(0,H-1)]).
erode_row(<<>>,_,_,_,Acc)->Acc;
erode_row(<<V,Rest/binary>>,<<Above,A/binary>>,<<Below,B/binary>>,Left,Acc)->
    Right=case Rest of <<R,_/binary>>->R;<<>>->1 end,
    Value=V band Above band Below band Left band Right,
    erode_row(Rest,A,B,V,<<Acc/binary,Value>>).

%% Each label carries its source tile and distance, preserving the original
%% row-major BFS tie break when two basin fringes meet at equal distance.
install_cores(<<>>,_,_)->ok;
install_cores(<<V,Rest/binary>>,A,I)->
    case V of 0->ok;_->atomics:put(A,I,(I bsl 4) bor 2) end,
    install_cores(Rest,A,I+1).
sea(Q,A,W,H)->case queue:out(Q) of
    {empty,_}->ok;
    {{value,I},Rest}->
        Next=lists:foldl(fun(J,Acc)->V=atomics:get(A,J+1),case V band 3 of
            2->atomics:put(A,J+1,V bor 3),queue:in(J,Acc);_->Acc end
        end,Rest,neighbours(I,W,H)),
        sea(Next,A,W,H) end.
fringe(<<>>,_,_,_,_,_)->ok;
fringe(<<Wet,Rest/binary>>,A,W,H,Step,I)->
    case Wet=/=0 andalso atomics:get(A,I+1)=:=0 of
        false->ok;
        true->Candidates=[V || J<-neighbours(I,W,H),V<-[atomics:get(A,J+1)],
            V>0,((V bsr 2) band 3)<Step],
            case Candidates of []->ok;_->
                Nearest=lists:min(Candidates),
                atomics:put(A,I+1,(Nearest band (bnot 12)) bor (Step bsl 2)) end
    end,
    fringe(Rest,A,W,H,Step,I+1).
labels(<<>>,_,_,Acc)->Acc;
labels(<<Wet,Rest/binary>>,A,I,Acc)->
    V=case Wet of 0->0;_->case atomics:get(A,I) of 0->1;L->L band 3 end end,
    labels(Rest,A,I+1,<<Acc/binary,V>>).
pack(Values,W,{Cx,Cy})->
    H=byte_size(Values) div W,
    list_to_binary([lists:foldl(fun(K,A)->X=Cx*32+(I+K) rem 32,Y=Cy*32+(I+K) div 32,
        V=case X<W andalso Y<H of true->binary:at(Values,Y*W+X);false->0 end,A bor (V bsl (2*K)) end,0,lists:seq(0,3)) || I<-lists:seq(0,1023,4)]).
backfill(C,World)->admin(C,World,fun(W,H)->classify(W,H,wet(C,World,W,H)) end).
import(C,World,Path)->admin(C,World,fun(W,H)->
    {ok,#{width:=W,height:=H},Rows}=yonder_ymap_stream:fold(Path,fun
        ({habitat_rows,Y,B},A)->[{Y,B}|A];(_,A)->A end,[]),
    case Rows of []->throw(missing_fishing_habitat);_->iolist_to_binary([B || {_,B}<-lists:sort(Rows)]) end end).
admin(C,World,Fun)->
    try epgsql:with_transaction(C,fun(_)->
        {ok,_,[{W,H}]}=epgsql:equery(C,"SELECT width,height FROM yonder_worlds WHERE id=$1 FOR UPDATE",[World]),
        %% Do not let an offline habitat update race any active region or its caches.
        {ok,_,[{Running}]}=epgsql:equery(C,"SELECT count(*) FROM pg_stat_activity WHERE datname=current_database() AND application_name='yonder-storage' AND EXISTS (SELECT 1 FROM yonder_worlds WHERE id=$1 AND active)",[World]),
        case Running of 0->ok;_->throw(stop_server_before_habitat_update) end,
        Values=Fun(W,H),true=byte_size(Values)=:=W*H,
        lists:foreach(fun({X,Y})->B=pack(Values,W,{X,Y}),
            {ok,1}=epgsql:equery(C,"UPDATE yonder_chunks SET fishing_habitat=$4,revision=revision+1 WHERE world_id=$1 AND x=$2 AND y=$3",[World,X,Y,B])
        end,[{X,Y} || Y<-lists:seq(0,(H-1) div 32),X<-lists:seq(0,(W-1) div 32)]),ok
    end,#{ensure_committed=>true,reraise=>true})
    catch throw:E->{error,E};error:_->{error,habitat_update_failed} end.
wet(C,World,W,H)->
    A=lists:foldl(fun({Cx,Cy},Acc)->
        Cs=lists:foldl(fun({X,Y},Terrain)->{ok,Chunk}=yonder_pg_terrain:get(C,World,X,Y),yonder_terrain:install(Terrain,X,Y,Chunk) end,
            yonder_terrain:new(W,H),[{X,Y} || Y<-[Cy,Cy+1],X<-[Cx,Cx+1],X*32<W,Y*32<H]),
        lists:foldl(fun({X,Y},A0)->V=case yonder_map:height_at(Cs,X+0.5,Y+0.5,W,H)<0 of true->1;false->0 end,array:set(Y*W+X,V,A0) end,Acc,
            [{X,Y} || Y<-lists:seq(Cy*32,min(H-1,Cy*32+31)),X<-lists:seq(Cx*32,min(W-1,Cx*32+31))])
    end,array:new(W*H,{default,0}),[{X,Y} || Y<-lists:seq(0,(H-1) div 32),X<-lists:seq(0,(W-1) div 32)]),
    list_to_binary(array:to_list(A)).
