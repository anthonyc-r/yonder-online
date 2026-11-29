-module(yonder_simulation_interest).
-export([scope/2,active/3,with_scope/3]).

%% Simulation follows current subscriptions, never the set of visited chunks.
%% Each consumer rotates through one player's bounded view. Its cursor lives
%% with the router, so changing DB workers cannot restart the rotation. The
%% extra chunk covers interactions across the edge of a subscribed view.
scope(World,Consumer) when is_atom(Consumer)->
    case mode(World) of
        {override,Keys}->Keys;
        all->all;
        none->[];
        {live,Identity,Width,Height}->
            try sample(World,Consumer,Identity,Width,Height)
            catch error:badarg->
                %% A router/table restart can invalidate an ETS continuation.
                %% Discard only the cursor from that incarnation.
                try ets:select_delete(yonder_region_routes,
                    [{{{?MODULE,cursor,Consumer},{Identity,'_'}},[],[true]}])
                catch error:badarg->ok end,[]
            end
    end.

active(World,X,Y) when is_integer(X),is_integer(Y),X>=0,Y>=0,X<2048,Y<2048->
    case mode(World) of
        {override,Keys}->lists:member({X,Y},Keys);
        all->true;
        none->false;
        {live,_,Width,Height} when X*32<Width,Y*32<Height->
            try lists:any(fun(K)->
                lists:any(fun({_,Id,Pid})->subscribed(Id,Pid,K) end,
                    ets:lookup(yonder_chunk_subscribers,K))
            end,neighbors(X,Y,Width,Height))
            catch error:badarg->false end;
        _->false
    end;
active(_,_,_)->false.

%% Explicit, bounded scope for offline maintenance and deterministic tests.
%% Preserve the caller's priority order while discarding duplicate keys.
with_scope(World,Keys,Fun) when is_list(Keys),is_function(Fun,0),length(Keys)=<256->
    true=lists:all(fun({X,Y}) when is_integer(X),is_integer(Y),
        X>=0,Y>=0,X<2048,Y<2048->true; (_)->false end,Keys),
    Key={?MODULE,override,World},Old=get(Key),put(Key,lists:uniq(Keys)),
    try Fun() after case Old of undefined->erase(Key); _->put(Key,Old) end end.

mode(World)->
    case get({?MODULE,override,World}) of
        Keys when is_list(Keys)->{override,Keys};
        undefined->live_mode(World)
    end.

live_mode(World)->
    Runtime=get({yonder_pg,runtime_epoch}),
    case whereis(yonder_router) of
        undefined when Runtime=:=undefined->all;
        undefined->none;
        _->case persistent_term:get({yonder_router,boot},undefined) of
            #{context:=#{world:=World,runtime_epoch:=Epoch},width:=Width,height:=Height}
                    when Runtime=:=undefined; Runtime=:=Epoch->
                case ets:whereis(yonder_player_replicas) of
                    undefined->none;
                    Table->{live,{Table,World,Epoch},Width,Height}
                end;
            _->none
        end
    end.

sample(World,Consumer,Identity,Width,Height)->
    CursorKey={?MODULE,cursor,Consumer},
    First=fun()->ets:select(yonder_player_replicas,[{'_',[],['$_']}],1) end,
    %% Each scheduler has one in-flight job, but successive jobs can run on
    %% different pool workers. Keep only one cursor for each fixed consumer;
    %% storing one per worker delays the last players by the pool size.
    Page=case ets:lookup(yonder_region_routes,CursorKey) of
        [{CursorKey,{Identity,Cursor}}]->case ets:select(Cursor) of '$end_of_table'->First(); P->P end;
        _->First()
    end,
    case Page of
        '$end_of_table'->ets:delete(yonder_region_routes,CursorKey),[];
        {[{Id,_}],Next}->
            case Next of '$end_of_table'->ets:delete(yonder_region_routes,CursorKey);
                _->ets:insert(yonder_region_routes,{CursorKey,{Identity,Next}}) end,
            case current(Id) of
                #{owner:=Pid}=Pose->case ets:lookup(yonder_player_subscriptions,{Id,Pid}) of
                    [{_,Chunks}]->
                        %% The normal view has 81 chunks. Reject corrupt or
                        %% unbounded subscriptions rather than growing a job.
                        case sets:size(Chunks)=<256 andalso current(Id)=:=Pose of
                            true->Keys=lists:usort(lists:append([neighbors(X,Y,Width,Height)
                                || {X,Y}<-sets:to_list(Chunks),is_integer(X),is_integer(Y)])),
                                case mode(World) of
                                    {live,Identity,_,_}->lists:sublist(prioritise(Keys,Consumer,Pose),256);
                                    _->[]
                                end;
                            false->[]
                        end;
                    []->[] end;
                _->[]
            end
    end.

%% Cold views contain many equally due habitat pages. Preserve the sampled
%% player's location through the SQL work order so exploration replenishes
%% nearby habitat before the distant corner of the view. Other consumers retain
%% their stable spatial order, and the footprint and player rotation are unchanged.
prioritise(Keys,animal_habitat,#{x:=X,y:=Y})->
    [K||{_,K}<-lists:sort([{(Cx*32+16-X)*(Cx*32+16-X)+
        (Cy*32+16-Y)*(Cy*32+16-Y),{Cx,Cy}}||{Cx,Cy}<-Keys])];
prioritise(Keys,_,_)->Keys.

current(Id)->
    case yonder_router:public(Id) of
        #{owner:=Pid}=Pose when is_pid(Pid)->
            case is_process_alive(Pid) of true->Pose; false->none end;
        _->none
    end.

subscribed(Id,Pid,K)->
    case current(Id) of
        #{owner:=Pid}->case ets:lookup(yonder_player_subscriptions,{Id,Pid}) of
            [{_,Chunks}]->sets:is_element(K,Chunks);
            []->false end;
        _->false
    end.

neighbors(X,Y,Width,Height)->
    [{A,B} || A<-[X-1,X,X+1],B<-[Y-1,Y,Y+1],
        A>=0,B>=0,A<2048,B<2048,A*32<Width,B*32<Height].
