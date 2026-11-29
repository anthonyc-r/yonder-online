-module(yonder_road_traffic).
-export([init/0,admit/1,remove/1,pending/1,observe/3,take/2,ack/1]).

%% One fixed-size pair of 1024-bit masks per admitted ecological page. Its
%% memory is included in that page's cache charge. An unowned page stays charged
%% until its observations commit. Movement only does bounded ETS operations.
init()->case ets:info(?MODULE,owner) of
    undefined->ets:new(?MODULE,[named_table,public,ordered_set,{write_concurrency,true}]);
    P when P=:=self()->ets:delete_all_objects(?MODULE) end.
admit(Key)->ets:insert_new(?MODULE,{Key,0,0,0,none}),ok.
remove(Key)->ets:delete(?MODULE,Key),ok.
pending(Key)->case ets:lookup(?MODULE,Key) of [{_,0,_,_,none}]->false;[]->false;_->true end.
observe(X,Y,Now)->
    try mark({X div 32,Y div 32},1 bsl ((Y rem 32)*32+X rem 32),Now,2)
    catch error:badarg->ok end.
mark(_,_,_,0)->yonder_metrics:add(ecology_traffic_contention),ok;
mark(Key,Bit,Now,N)->case ets:lookup(?MODULE,Key) of
    [{Key,Mask,At,Last,Flight}=Old]->
        New={Key,Mask bor Bit,max(At,Now),Last,Flight},
        case New=:=Old orelse replace(Old,New) of true->ok;false->mark(Key,Bit,Now,N-1) end;
    []->ok end.
replace(Old,New)->ets:select_replace(?MODULE,[{Old,[],[{const,New}]}])=:=1.

%% Round-robin search is bounded to 16 pages; no full cache/world scan. A page
%% is flushed at most once per minute, and a job carries at most 64 tile times.
take(Cursor,Now)->try take(Cursor,Now,16) catch error:badarg->{none,Cursor} end.
take(Cursor,_,0)->{none,Cursor};
take(Cursor,Now,N)->
    Key=case Cursor of none->ets:first(?MODULE);_->ets:next(?MODULE,Cursor) end,
    case Key of
        '$end_of_table'->{none,none};
        _->case ets:lookup(?MODULE,Key) of
            [{Key,_,_,_,{Mask,At,Started}}]->{{Key,Mask,At,Started},Key};
            [{Key,Mask,At,Last,none}=Old] when Mask=/=0,Last<Now->
                Selected=first(Mask,0,0,64),Flight={Selected,At,Now},
                case replace(Old,{Key,Mask bxor Selected,At,Now,Flight}) of
                    true->{{Key,Selected,At,Now},Key};false->take(Key,Now,N-1) end;
            _->take(Key,Now,N-1) end
    end.
first(_,_,Out,0)->Out;
first(0,_,Out,_)->Out;
first(Mask,I,Out,N)->case Mask band 1 of
    1->first(Mask bsr 1,I+1,Out bor (1 bsl I),N-1);
    0->first(Mask bsr 1,I+1,Out,N) end.
ack(Flight)->ack(Flight,3).
ack(_,0)->busy;
ack({Key,Mask,At,Started}=Flight,N)->
    case ets:lookup(?MODULE,Key) of
        [{Key,Pending,Latest,Last,{Mask,At,Started}}=Old]->
            case replace(Old,{Key,Pending,Latest,Last,none}) of true->
                case whereis(yonder_ecology_cache) of undefined->ok;Pid->Pid!{traffic_drained,Key} end,ok;
                false->ack(Flight,N-1) end;
        _->ok end.
