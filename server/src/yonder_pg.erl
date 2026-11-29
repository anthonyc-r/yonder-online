-module(yonder_pg).
-export([read_snapshot/2]).
-include_lib("epgsql/include/epgsql.hrl").
-export([valid_request/1, ecology_request/1, execute/2, migrate/1, ready/1, schema_path/0, animal_apply/5,animal_apply/6,ecology_trees_apply/6]).

%% This module deliberately exposes named, bounded queries, not arbitrary SQL
%% callbacks. The asynchronous pool is the runtime entry point.
valid_request({environment,W,G,X,Y,Now,Climate,Breaks})->valid_request({ecology_read,W,G,X,Y}) andalso
    is_integer(Now) andalso Now>0 andalso is_map(Climate) andalso is_list(Breaks) andalso length(Breaks)=<1024 andalso
    lists:all(fun(B)->case B of
        {I,T}->valid_environment_break(I,T,Now);
        {I,T,thin}->valid_environment_break(I,T,Now);
        _->false end end,Breaks);
valid_request({document_read,W,G,Id,N})->valid_request({get_entity_state,W,G,Id}) andalso is_integer(N) andalso N>=1 andalso N=<100;
valid_request({animal_ack,W,G,Rows})->valid_request({claim_runtime,W,G}) andalso is_list(Rows) andalso length(Rows)=<256 andalso
    lists:all(fun({B,R})->is_binary(B) andalso byte_size(B)=<256 andalso is_integer(R) andalso R>0;(_)->false end,Rows);
valid_request({animal_maintenance,W,G,Now})->valid_request({animal_work,W,G,Now});
valid_request({animal_work,W,G,Now})->valid_request({claim_runtime,W,G}) andalso is_integer(Now) andalso Now>=0;
valid_request({civic_page,W,G,K,After})->valid_request({claim_runtime,W,G}) andalso is_integer(K) andalso K>=1 andalso K=<11 andalso is_integer(After) andalso After>=0;
valid_request({civic_bootstrap,W,G})->valid_request({claim_runtime,W,G});
valid_request({civic_changes,W,G})->valid_request({claim_runtime,W,G});
valid_request({civic_work,W,G,Now})->valid_request({claim_runtime,W,G}) andalso is_integer(Now) andalso Now>=0;
valid_request(quality_decay_epoch) -> true;
valid_request(health) -> true;
valid_request({chunk_overview,W,G,X,Y})->valid_request({object_bundle,W,G,X,Y});
valid_request({recover_player,W,G,Id})->valid_request({get_entity_state,W,G,Id});
valid_request({region_owner,{{X,Y},Owner},Q}) ->
    is_integer(X) andalso X>=0 andalso X<256 andalso is_integer(Y) andalso Y>=0 andalso Y<256
    andalso valid_request({region_owner,Owner,Q});
valid_request({region_owner,Owner,Q}) -> is_binary(Owner) andalso byte_size(Owner)=:=32
    andalso yonder_regions:owned_request(Q) andalso valid_request(Q);
valid_request({claim_regions,W,G,Owner,Expected}) -> valid_request({claim_runtime,W,G})
    andalso is_binary(Owner) andalso byte_size(Owner)=:=32 andalso is_list(Expected)
    andalso length(Expected)>0 andalso length(Expected)=<64
    andalso lists:all(fun({X,Y,E})->is_integer(X) andalso X>=0 andalso X<256
        andalso is_integer(Y) andalso Y>=0 andalso Y<256 andalso is_integer(E) andalso E>=0;
        (_)->false end,Expected)
    andalso length(Expected)=:=length(lists:usort([{X,Y} || {X,Y,_}<-Expected]));
valid_request({region_page,W,G,X,Y,Limit}) -> valid_request({claim_runtime,W,G})
    andalso is_integer(X) andalso X>= -1 andalso X<256
    andalso is_integer(Y) andalso Y>= -1 andalso Y<256
    andalso is_integer(Limit) andalso Limit>0 andalso Limit=<128;
valid_request({object_bundle,W,G,X,Y})->valid_request({object_page,W,G,X,Y,surface,any,0,128,65536});
valid_request({tree_overview,W,G,After})->valid_request({world_roots,W,G,After,128,65536});
valid_request({maintain_terrain,Name})->valid_request({active_world,Name});
valid_request({ecology_weather,W,G,Origin,<<1,8,0:16,At:32/little,_:3072/binary>>})->
    valid_request({ecology_work,W,G,Origin}) andalso At>=Origin;
valid_request({ecology_weather_region,W,G,X,Y})->valid_request({ecology_read,W,G,X,Y});
valid_request({ecology_traffic,W,G,X,Y,Mask,At,Now})->valid_request({ecology_read,W,G,X,Y})
    andalso valid_request({ecology_work,W,G,At}) andalso valid_request({ecology_work,W,G,Now})
    andalso At=<Now andalso is_integer(Mask) andalso Mask>0 andalso Mask<(1 bsl 1024)
    andalso length([I||I<-lists:seq(0,1023),Mask band (1 bsl I)=/=0])=<64;
valid_request({ecology_action_cell,W,G,X,Y,I,Now})->valid_request({ecology_read,W,G,X,Y})
    andalso is_integer(I) andalso I>=0 andalso I<1024 andalso valid_request({ecology_work,W,G,Now});
valid_request({ecology_surface_context,W,G,X,Y})->valid_request({ecology_read,W,G,X,Y});
valid_request({ecology_surface,W,G,X,Y})->valid_request({ecology_read,W,G,X,Y});
valid_request({ecology_cycle,W,G,Now,Ack})->valid_request({ecology_work,W,G,Now}) andalso valid_ecology_ack(W,G,Ack);
valid_request({ecology_tree_read,W,G,Notices})->valid_request({claim_runtime,W,G}) andalso
    valid_tree_notices(W,G,Notices) andalso Notices=/=[];
valid_request({ecology_work,W,G,Now})->valid_request({claim_runtime,W,G}) andalso is_integer(Now)
    andalso Now>0 andalso Now<16#100000000;
valid_request({ecology_read,W,G,X,Y})->valid_request({claim_runtime,W,G}) andalso
    is_integer(X) andalso X>=0 andalso is_integer(Y) andalso Y>=0;
valid_request({ecology_mutate,W,G,X,Y,R,Edits,Now,Due})->
    valid_request({ecology_read,W,G,X,Y}) andalso valid_request({ecology_work,W,G,Now})
    andalso is_integer(R) andalso R>0 andalso is_integer(Due) andalso Due>=Now
    andalso Due<16#100000000 andalso is_list(Edits) andalso length(Edits)>0 andalso length(Edits)=<64
    andalso length(Edits)=:=length(lists:usort([I||{I,_}<-Edits]))
    andalso lists:all(fun({I,M})->is_integer(I) andalso I>=0 andalso I<1024 andalso is_map(M)
        andalso maps:keys(M)--[cover,density,use,fertility,established,harvest_due,maintained,suitable_since,event]=:=[]
        andalso lists:all(fun(V)->is_integer(V) andalso V>=-32768 andalso V<16#100000000 end,maps:values(M));
        (_)->false end,Edits);
valid_request({terrain_overview,W,G,Y,X}) -> valid_request({claim_runtime,W,G}) andalso is_integer(X) andalso is_integer(Y) andalso X>= -1 andalso Y>= -1;
valid_request({world_roots,W,G,After,Limit,Bytes}) -> valid_request({object_page,W,G,0,0,surface,any,After,Limit,Bytes});
valid_request({load_player,W,G,User,{X,Y},none}) ->
    valid_request({get_player_identity,W,G,User}) andalso is_number(X) andalso is_number(Y);
valid_request({load_player,W,G,User,{X,Y},Row}) ->
    valid_request({create_player_identity,W,G,User,Row}) andalso is_number(X) andalso is_number(Y);
valid_request({claim_command,W,G,Actor,Id,Hash,Revision}) ->
    valid_request({get_player_identity,W,G,<<"command">>}) andalso is_integer(Actor) andalso Actor>0
    andalso is_binary(Id) andalso byte_size(Id)=:=36 andalso is_binary(Hash) andalso byte_size(Hash)=:=32
    andalso is_integer(Revision) andalso Revision>=0;
valid_request({finish_command,W,G,Actor,Id,Hash,Status}) ->
    valid_request({claim_command,W,G,Actor,Id,Hash,0}) andalso (Status=:=1 orelse Status=:=2 orelse Status=:=3);
valid_request({command_mutate,#{actor:=Actor,id:=Id,hash:=Hash,final:=Final},Q}) ->
    is_boolean(Final) andalso is_integer(Actor) andalso is_binary(Id) andalso byte_size(Id)=:=36
    andalso is_binary(Hash) andalso byte_size(Hash)=:=32 andalso is_tuple(Q) andalso
    tuple_size(Q)=:=9 andalso element(1,Q)=:=mutate andalso element(3,Q)=:=Actor andalso valid_request(Q);
valid_request({interrupt_mutate,Q}) -> is_tuple(Q) andalso tuple_size(Q)=:=9 andalso
    element(1,Q)=:=mutate andalso valid_request(Q);
valid_request({combat_owner,Id,{{X,Y},Token}=Owner,{live_mutate,{mutate,_,Actor,_,_,_,Locks,Changes,_}=Q}}) ->
    is_integer(Id) andalso Id>0 andalso Id=/=Actor andalso
    valid_request({region_owner,Owner,Q}) andalso
    is_integer(X) andalso is_integer(Y) andalso is_binary(Token) andalso
    lists:keymember(Id,1,Locks) andalso
    lists:sort([I||{put,#{id:=I,kind:=player}}<-Changes])=:=lists:sort([Id,Actor]);
valid_request({live_mutate,Q}) -> is_tuple(Q) andalso tuple_size(Q)>0 andalso
    lists:member(element(1,Q),[mutate,command_mutate,interrupt_mutate]) andalso valid_request(Q);
valid_request({runtime,Epoch,Request}) -> is_integer(Epoch) andalso Epoch>0 andalso
    is_tuple(Request) andalso tuple_size(Request)>0 andalso element(1,Request)=/=runtime andalso element(1,Request)=/=claim_runtime
    andalso valid_request(Request);
valid_request({claim_runtime,W,G}) -> is_binary(W) andalso is_integer(G) andalso G>0;

valid_request({active_world,Name}) -> is_binary(Name) andalso byte_size(Name)>0 andalso byte_size(Name)=<256;
valid_request({cooldown_page,W,G,X,Y}) -> is_binary(W) andalso is_integer(G) andalso G>0 andalso
    is_integer(X) andalso is_integer(Y);

valid_request({get_account,U}) -> is_binary(U) andalso yonder_auth:valid_username(U);
valid_request({create_account,U,Salt,Hash}) -> is_binary(U) andalso yonder_auth:valid_username(U)
    andalso is_binary(Salt) andalso byte_size(Salt)=:=16 andalso is_binary(Hash) andalso byte_size(Hash)=:=32;
valid_request({get_player_location,W,G,U})->valid_request({get_player_identity,W,G,U});
valid_request({get_player_identity,W,G,U}) -> is_binary(W) andalso is_integer(G) andalso G>0
    andalso is_binary(U) andalso yonder_auth:valid_username(U);
valid_request({create_player_identity,W,G,U,#{id:=Id,kind:=player}=Entity}) ->
    valid_request({get_player_identity,W,G,U}) andalso is_integer(Id) andalso Id>0
    andalso maps:get(container_id,Entity,null)=:=null andalso yonder_starter:valid(Entity);
valid_request({probe,Ms}) -> is_integer(Ms) andalso Ms >= 0 andalso Ms =< 1000;
valid_request({allocate,Kind,Count}) -> lists:member(Kind,[player,item,wall,tree,animal])
    andalso is_integer(Count) andalso Count > 0 andalso Count =< 128;
valid_request({create_world,Name,W,H,Hash}) -> is_binary(Name) andalso byte_size(Name) =< 256
    andalso is_integer(W) andalso W > 0 andalso W =< 65535
    andalso is_integer(H) andalso H > 0 andalso H =< 65535
    andalso is_binary(Hash) andalso byte_size(Hash) =:= 32;
valid_request({get_cooldown,W,forage,X,Y}) -> is_binary(W) andalso is_integer(X) andalso X >= 0 andalso is_integer(Y) andalso Y >= 0;
valid_request({expire_cooldowns,W,G,Now,Limit}) -> is_binary(W) andalso is_integer(G) andalso G > 0
    andalso is_integer(Now) andalso Now >= 0 andalso is_integer(Limit) andalso Limit > 0 andalso Limit =< 128;
valid_request({expire_cooldown_keys,W,G,Now,Keys}) ->
    valid_request({expire_cooldowns,W,G,Now,128}) andalso is_list(Keys) andalso length(Keys)>0
    andalso length(Keys)=<128 andalso length(Keys)=:=length(lists:usort([{X,Y} || {X,Y,_,_}<-Keys]))
    andalso lists:all(fun({X,Y,R,U})->is_integer(X) andalso X>=0 andalso is_integer(Y) andalso Y>=0
        andalso is_integer(R) andalso R>0 andalso is_integer(U) andalso U>=0; (_)->false end,Keys);
valid_request({get_entity_state,W,G,Id}) -> is_binary(W) andalso is_integer(G) andalso G>0 andalso is_integer(Id);
valid_request({get_entity,W,Id}) -> is_binary(W) andalso is_integer(Id);
valid_request({get_chunk,W,X,Y}) -> is_binary(W) andalso is_integer(X) andalso is_integer(Y);
valid_request({consolidate_chunk,W,G,X,Y,R}) -> is_binary(W) andalso is_integer(G)
    andalso is_integer(X) andalso is_integer(Y) andalso is_integer(R);
valid_request({container_slice,W,G,Parent,Revision,After,Limit,Bytes}) ->
    is_integer(Parent) andalso Parent>0 andalso valid_request({object_page,W,G,0,0,surface,Revision,After,Limit,Bytes});
valid_request({object_page,W,G,X,Y,Location,Revision,After,Limit,Bytes}) ->
    is_binary(W) andalso is_integer(G) andalso G>0 andalso is_integer(X) andalso X>=0 andalso is_integer(Y) andalso Y>=0
    andalso (Location=:=surface orelse Location=:=buried) andalso (Revision=:=any orelse (is_integer(Revision) andalso Revision>=0))
    andalso is_integer(After) andalso After>=0 andalso is_integer(Limit) andalso Limit>0 andalso Limit=<128
    andalso is_integer(Bytes) andalso Bytes>=1024 andalso Bytes=<65536;
valid_request({buried_page,W,X,Y,After,Limit}) -> valid_request({entity_page,W,X,Y,After,Limit});
valid_request({entity_page,W,X,Y,After,Limit}) -> is_binary(W) andalso is_integer(X)
    andalso is_integer(Y) andalso is_integer(After) andalso page_limit(Limit);
valid_request({container_page,W,Id,Revision,After,Limit}) -> is_binary(W) andalso is_integer(Id)
    andalso is_integer(Revision) andalso is_integer(After) andalso page_limit(Limit);
valid_request({checkpoint,W,Generation,Rows}) -> is_binary(W) andalso is_integer(Generation)
    andalso is_list(Rows) andalso length(Rows) > 0 andalso length(Rows) =< 128;
valid_request({expansion_due,Name}) -> is_binary(Name) orelse is_list(Name);
valid_request({get_checkpoint,W,Id}) -> is_binary(W) andalso is_integer(Id);
valid_request({mutate,W,Actor,Operation,Generation,Hash,Expected,Changes,Result}) ->
    is_binary(W) andalso is_integer(Actor) andalso is_binary(Operation)
    andalso is_integer(Generation) andalso Generation > 0
    andalso is_binary(Hash) andalso byte_size(Hash) =:= 32
    andalso is_list(Expected) andalso is_list(Changes)
    andalso valid_mutation_budget(Actor,Expected,Changes,Result)
    andalso is_binary(Result) andalso byte_size(Result) =< 65536
    andalso valid_ecology_changes(W,Generation,Changes)
    andalso valid_quarry_changes(Changes);
valid_request(_) -> false.

%% Civic adjudication accompanies the mutation; its one bounded envelope is
%% not an extra entity write. Locks and all logical changes retain their limit.
valid_mutation_budget(Actor,Expected,Changes,Result)->
    {Civic,Logical}=lists:partition(fun(C)->is_tuple(C) andalso tuple_size(C)>0
        andalso element(1,C)=:=civic end,Changes),
    ValidCivic=case Civic of
        []->true;
        [{civic,Effects}]->is_list(Effects) andalso length(Effects)=<64;
        _->false end,
    Limit=mutation_row_limit(Actor,Logical,Result),
    ValidCivic andalso length(Expected)=<Limit andalso length(Logical)=<Limit.

valid_environment_break(I,T,Now)->is_integer(I) andalso I>=0 andalso I<1024 andalso
    is_integer(T) andalso T>0 andalso T=<Now andalso T<(1 bsl 63).
valid_quarry_changes(Changes)->
    Qs=[Q||Q<-Changes,is_tuple(Q),tuple_size(Q)>0,element(1,Q)=:=quarry],
    length(Qs)=<1 andalso lists:all(fun yonder_quarry_pg:valid/1,Qs).
valid_ecology_changes(W,G,Changes)->
    Es=[E||E<-Changes,is_tuple(E),tuple_size(E)>0,element(1,E)=:=ecology],
    length(Es)=<1 andalso lists:all(fun
        ({ecology,X,Y,{Kind,I,Cover},[],Now,Due}) when Kind=:=harvest;Kind=:=plant->
            valid_request({ecology_read,W,G,X,Y}) andalso valid_request({ecology_work,W,G,Now})
            andalso is_integer(I) andalso I>=0 andalso I<1024 andalso is_integer(Cover) andalso Cover>=0 andalso Cover<22
            andalso (Kind=:=harvest orelse Cover=:=7 orelse Cover=:=9)
            andalso is_integer(Due) andalso Due>=Now andalso Due<16#100000000;
        ({ecology,X,Y,R,Cells,Now,Due})->valid_request({ecology_mutate,W,G,X,Y,R,Cells,Now,Due});
        (_)->false end,Es).
%% Death reparents the inventory atomically. Permit a larger, still bounded
%% footprint only for this exact player/corpse/children shape; ordinary economic
%% commands retain their 64-row limit and every request retains its byte limit.
mutation_row_limit(Actor,[{put,#{id:=Actor,kind:=player}},{put,#{id:=Corpse,kind:=item}}|Children],Result) when is_binary(Result)->
    try binary_to_term(Result,[safe]) of
        #{action:=death,player:=Actor,corpse:=Corpse}=Death->
            Ship=maps:get(vessel,Death,0),
            ShipRows=[R||{put,#{id:=Id}=R}<-Children,Id=:=Ship,Ship>0],
            case length(ShipRows)=:=case Ship of 0->0;_->1 end andalso
                lists:all(fun
                    ({put,#{kind:=item,container_id:=Parent,id:=Id}})->
                        Parent=:=Corpse orelse (Ship>0 andalso Id=:=Ship andalso Parent=:=null);
                    (_)->false end,Children) of
                true->case Ship of 0->256;_->257 end;false->64 end;
        _->64
    catch _:_ ->64 end;
mutation_row_limit(_,Changes,Result)->
    try binary_to_term(Result,[safe]) of
        #{action:=document_binding}->case lists:all(fun({put,#{kind:=K}})->K=:=player orelse K=:=item;({delete,_})->true;({civic,_})->true;(_)->false end,Changes) of true->128;false->64 end;
        #{action:=player_trade,players:=Players} when length(Players)=:=2->
            case lists:sort([Id||{put,#{id:=Id,kind:=player}}<-Changes])=:=lists:sort(Players) andalso
                lists:all(fun({put,#{kind:=K}})->K=:=player orelse K=:=item;(_)->false end,Changes) of
                true->256;false->64 end;
        _->64
    catch _:_ ->64 end.

page_limit(N) -> is_integer(N) andalso N > 0 andalso N =< 256.
valid_ecology_ack(_,_,none)->true;
valid_ecology_ack(W,G,{X,Y,R})->valid_request({ecology_read,W,G,X,Y}) andalso is_integer(R) andalso R>0;
valid_ecology_ack(W,G,#{surface:=S,trees:=T}=Ack) when map_size(Ack)=:=2->
    (S=:=none orelse is_tuple(S)) andalso valid_ecology_ack(W,G,S) andalso valid_tree_notices(W,G,T);
valid_ecology_ack(_,_,_)->false.
valid_tree_notices(W,G,N)->is_list(N) andalso length(N)=<2 andalso
    lists:all(fun({Id,R,X,Y})->is_integer(Id) andalso Id>0 andalso is_integer(R) andalso R>0
        andalso valid_request({ecology_read,W,G,X,Y});(_)->false end,N) andalso
    length(N)=:=length(lists:usort([Id||{Id,_,_,_}<-N])).

%% Only this bounded operation may use the ecology admission lane. Wrappers do
%% not provide an escape hatch for ordinary writes or arbitrary SQL/probes.
ecology_request({runtime,_,{ecology_traffic,_,_,_,_,_,_,_}}=Q)->valid_request(Q);
ecology_request({ecology_traffic,_,_,_,_,_,_,_}=Q)->valid_request(Q);
ecology_request({runtime,_,{ecology_weather,_,_,_,_}}=Q)->valid_request(Q);
ecology_request({ecology_weather,_,_,_,_}=Q)->valid_request(Q);
ecology_request({runtime,_,{ecology_cycle,_,_,_,_}}=Q)->valid_request(Q);
ecology_request({ecology_cycle,_,_,_,_}=Q)->valid_request(Q);
ecology_request({runtime,_,{ecology_work,_,_,_}}=Q)->valid_request(Q);
ecology_request({ecology_work,_,_,_}=Q)->valid_request(Q);
ecology_request({runtime,_,{ecology_tree_read,_,_,_}}=Q)->valid_request(Q);
ecology_request({ecology_tree_read,_,_,_}=Q)->valid_request(Q);
ecology_request(_)->false.

execute(C,Request) ->
    case valid_request(Request) andalso erlang:external_size(Request) =< 131072 of
        true -> execute_valid(C,Request);
        false -> {error,invalid_request}
    end.
execute_valid(C,Request) ->
    try run(C,Request) catch
        throw:terrain_revision_conflict -> {error,revision_conflict};
        throw:Reason -> {error,Reason};
        error:{badmatch,{error,closed}} -> {error,outcome_unknown};
        error:{badmatch,{error,timeout}} -> {error,outcome_unknown};
        error:{badmatch,{error,#error{code= <<"55P03">>}}} -> storage_timeout(Request,lock_timeout);
        error:{badmatch,{error,#error{code= <<"57014">>}}} -> storage_timeout(Request,statement_timeout);
        error:{badmatch,{error,#error{code= <<"25P04">>}}} -> {error,transaction_timeout};
        error:{badmatch,{error,#error{code= <<"23505">>,extra=Extra}}} ->
            case proplists:get_value(constraint_name,Extra) of
                <<"yonder_entity_spatial_key">> -> {error,edge_occupied};
                _ -> {error,database_error}
            end;
        error:{badmatch,{error,_}} -> {error,database_error};
        error:Reason -> {error,{invalid_operation,Reason}};
        exit:_ -> {error,outcome_unknown}
    end.
storage_timeout(Request,Reason)->
    case ecology_request(Request) of true->{error,Reason};false->{error,database_error} end.
run(C,{environment,W,G,X,Y,Now,Climate,Breaks})->transaction(C,fun()->
    check_generation(C,W,G),
    %% Player view prefetch may precede this compact chunk's terrain stream.
    %% Activate only the requested chunk before creating its dependent weather
    %% row, retaining activation's lock order within the fenced transaction.
    ok=yonder_world_baseline:ensure(C,W,X,Y),
    yonder_environment_pg:settle(C,W,X,Y,Now,Climate,Breaks) end);
run(C,{civic_page,W,G,K,After})->transaction(C,fun()->check_generation(C,W,G),yonder_civic_pg:page(C,W,K,After) end);
run(C,{civic_bootstrap,W,G})->transaction(C,fun()->check_generation(C,W,G),
    put({?MODULE,region_owner},animal_background),try
      yonder_civic_pg:lock(C,W,civic),yonder_civic_refuge_pg:bootstrap(C,W,erlang:system_time(millisecond)),
      {ok,_,[{X,Y}]}=epgsql:equery(C,"SELECT spawn_x,spawn_y FROM yonder_world_imports WHERE world_id=$1",[W]),
      {ok,yonder_civic_refuge_pg:spawn(C,W,{X,Y})}
    after erase({?MODULE,region_owner}) end end);
run(C,{civic_changes,W,G})->transaction(C,fun()->check_generation(C,W,G),yonder_civic_pg:changes(C,W) end);
run(C,quality_decay_epoch)->{ok,_,[{At}]}=epgsql:equery(C,"SELECT activated_ms FROM yonder_rule_epochs WHERE rule='quality_decay'",[]),{ok,At};
run(C,{document_read,W,G,Id,N})->transaction(C,fun()->check_generation(C,W,G),yonder_documents_pg:read(C,W,Id,N) end);
run(C,{civic_work,W,G,Now})->transaction(C,fun()->check_generation(C,W,G),
    put({?MODULE,region_owner},animal_background),try yonder_civic_pg:work(C,W,G,Now) after erase({?MODULE,region_owner}) end end);
run(C,{combat_owner,Id,Owner,Q})->
    %% A second owner's explicit reservation grants access only to this player.
    {_,_}=get({?MODULE,region_owner}),
    put({?MODULE,combat_owner},{Id,Owner}),
    try run(C,Q) after erase({?MODULE,combat_owner}) end;
run(C,{region_owner,Owner,Q}) ->
    case get({?MODULE,runtime_epoch}) of R when is_integer(R),R>0->ok; _->throw(runtime_required) end,
    put({?MODULE,region_owner},Owner),
    try run(C,Q) after erase({?MODULE,region_owner}) end;
run(C,{recover_player,W,G,Id})->transaction(C,fun()->
    check_generation(C,W,G),
    {Region,Token}=get({?MODULE,region_owner}),
    {ok,_,[Raw]}=epgsql:equery(C,entity_select()++" WHERE world_id=$1 AND id=$2 AND kind=1 AND NOT deleted FOR UPDATE",[W,Id]),
    Row=(entity(Raw))#{vessel_location=>yonder_vessel_pg:location(C,W,Id)},
    CP=case run(C,{get_checkpoint,W,Id}) of {ok,V}->V; _->none end,
    {ok,Life}=yonder_checkpoints:restore(G,Row,CP),
    X=maps:get(x,Life),Y=maps:get(y,Life),Region=maps:get(ship_region,Life,yonder_regions:from_tile({X,Y})),
    {Rx,Ry}=yonder_regions:from_tile({X,Y}),
    yonder_pg_regions:guard(C,W,[Region,{maps:get(region_x,Row),maps:get(region_y,Row)}]),
    case maps:get(simulation_owner,Row,null)=:=Token andalso
            {maps:get(region_x,Row),maps:get(region_y,Row)}=:=Region of
        true->ok;
        false->
            Body=binary_to_term(maps:get(payload,Row),[safe]),
            Payload=term_to_binary(Body#{life_state=>Life},[deterministic]),
            {ok,1}=epgsql:equery(C,"UPDATE yonder_entities SET simulation_owner=$3,owner_epoch=owner_epoch+1,"
                " revision=revision+1,region_x=$4,region_y=$5,chunk_x=$6,chunk_y=$7,payload=$8 WHERE world_id=$1 AND id=$2",
                [W,Id,Token,Rx,Ry,trunc(X) div 32,trunc(Y) div 32,Payload]),ok
    end end);
run(C,{claim_regions,W,G,Owner,Expected}) ->
    transaction(C,fun()->check_generation(C,W,G),
        Runtime=get({?MODULE,runtime_epoch}),
        case is_integer(Runtime) andalso Runtime>0 of true->ok; false->throw(runtime_required) end,
        yonder_pg_regions:claim(C,W,G,Runtime,Owner,Expected) end);
run(C,{region_page,W,G,X,Y,Limit}) ->
    transaction(C,fun()->check_generation(C,W,G),yonder_pg_regions:page(C,W,X,Y,Limit) end);
run(C,{chunk_overview,W,G,X,Y})->transaction(C,fun()->
    check_generation(C,W,G),ok=yonder_world_baseline:ensure(C,W,X,Y),{ok,Chunk}=yonder_pg_terrain:get(C,W,X,Y),
    _=yonder_pg_objects:page(C,W,X,Y,surface,any,0,1,65536),
    case yonder_ecology_pg:tree_counts(C,W,X,Y) of
        {ok,Counts}->{ok,#{chunk=>Chunk,tree_counts=>Counts}};
        not_found->
    %% Trees are surface roots. Match the partial chunk index explicitly: without
    %% these predicates every overview request scans all worlds' entities.
    {ok,_,[{Count,Bytes}]}=epgsql:equery(C,"SELECT count(*),coalesce(sum(octet_length(payload)),0)::bigint FROM yonder_entities WHERE world_id=$1 AND chunk_x=$2 AND chunk_y=$3 AND kind=4 AND NOT deleted AND container_id IS NULL AND NOT buried",[W,X,Y]),
    case Count=<4096 andalso Bytes=<1048576 of true->ok; false->throw(overview_budget) end,
    {ok,_,Rows}=epgsql:equery(C,"SELECT payload FROM yonder_entities WHERE world_id=$1 AND chunk_x=$2 AND chunk_y=$3 AND kind=4 AND NOT deleted AND container_id IS NULL AND NOT buried LIMIT 4096",[W,X,Y]),
    {ok,#{chunk=>Chunk,trees=>[yonder_tree_payload:decode(P) || {P}<-Rows]}}
    end
end);
run(C,{object_bundle,W,G,X,Y})->
    transaction(C,fun()->check_generation(C,W,G),yonder_world_baseline:ensure(C,W,X,Y) end),
    read_snapshot(C,fun()->yonder_pg_load:objects(C,W,G,X,Y) end);
run(C,{tree_overview,W,G,After})->transaction(C,fun()->check_generation(C,W,G),
    {ok,_,Rows}=epgsql:equery(C,"SELECT id,payload FROM yonder_entities WHERE world_id=$1 AND kind=4 AND NOT deleted AND id>$2 ORDER BY id LIMIT 128",[W,After]),
    {ok,Rows} end);
run(C,{expansion_due,Name})->
    {ok,_,Worlds}=epgsql:equery(C,"SELECT id FROM yonder_worlds WHERE name=$1 AND active",[Name]),
    case Worlds of
        []->{ok,[]};
        [{W}]->case yonder_simulation_interest:scope(W,expansion) of
            []->{ok,[]};
            all->
                {ok,_,Rows}=epgsql:equery(C,"SELECT e.region_x,e.region_y,e.chunk_x,e.chunk_y,e.id FROM yonder_lifecycle_jobs j"
                    " JOIN yonder_entities e ON e.world_id=j.world_id AND e.id=j.entity_id"
                    " WHERE j.world_id=$1 AND j.kind=20 AND j.due_at<=clock_timestamp()"
                    " AND NOT e.deleted AND e.container_id IS NULL ORDER BY j.due_at,e.id LIMIT 8",[W]),{ok,Rows};
            Keys->
                %% Materialize roots from indexed active chunks before consulting
                %% deadlines. Dormant overdue jobs cannot dominate a global scan.
                {Xs,Ys}=lists:unzip(Keys),
                {ok,_,Rows}=epgsql:equery(C,"WITH keys AS MATERIALIZED (SELECT * FROM unnest($2::integer[],$3::integer[]) k(x,y)),"
                    " roots AS MATERIALIZED (SELECT e.id,e.region_x,e.region_y,e.chunk_x,e.chunk_y FROM keys k"
                    " CROSS JOIN LATERAL (SELECT id,region_x,region_y,chunk_x,chunk_y FROM yonder_entities"
                    " WHERE world_id=$1 AND chunk_x=k.x AND chunk_y=k.y AND kind IN (2,3)"
                    " AND container_id IS NULL AND NOT deleted AND NOT buried OFFSET 0) e)"
                    " SELECT r.region_x,r.region_y,r.chunk_x,r.chunk_y,r.id FROM roots r"
                    " CROSS JOIN LATERAL (SELECT due_at FROM yonder_lifecycle_jobs"
                    " WHERE world_id=$1 AND entity_id=r.id AND kind=20 AND due_at<=clock_timestamp() LIMIT 1) j"
                    " ORDER BY j.due_at,r.id LIMIT 8",[W,Xs,Ys]),{ok,Rows}
        end
    end;
run(C,{maintain_terrain,Name})->transaction(C,fun()->yonder_pg_terrain:maintain(C,Name) end);
run(C,{ecology_weather,W,G,Now,Rain})->ecology_transaction(C,fun()->
    check_generation(C,W,G),yonder_ecology_pg:weather(C,W,Now,Rain) end);
run(C,{ecology_weather_region,W,G,X,Y})->transaction(C,fun()->
    check_generation(C,W,G),yonder_ecology_pg:weather_region(C,W,X,Y) end);
run(C,{ecology_traffic,W,G,X,Y,Mask,At,Now})->ecology_transaction(C,fun()->
    check_generation(C,W,G),yonder_ecology_pg:traffic(C,W,X,Y,Mask,At,Now) end);
run(C,{ecology_action_cell,W,G,X,Y,I,Now})->transaction(C,fun()->
    check_generation(C,W,G),ok=yonder_world_baseline:ensure(C,W,X,Y),yonder_ecology_pg:action_cell(C,W,X,Y,I,Now) end);
run(C,{ecology_surface_context,W,G,X,Y})->transaction(C,fun()->check_generation(C,W,G),ok=yonder_world_baseline:ensure(C,W,X,Y),yonder_ecology_pg:surface_context(C,W,X,Y) end);
run(C,{ecology_surface,W,G,X,Y})->transaction(C,fun()->check_generation(C,W,G),ok=yonder_world_baseline:ensure(C,W,X,Y),yonder_ecology_pg:surface(C,W,X,Y) end);
run(C,{ecology_cycle,W,G,Now,Ack})->ecology_transaction(C,fun()->
    check_generation(C,W,G),put({?MODULE,region_owner},animal_background),
    try yonder_ecology_pg:cycle(C,W,G,Now,Ack) after erase({?MODULE,region_owner}) end end);
run(C,{ecology_tree_read,W,G,Notices})->ecology_transaction(C,fun()->
    check_generation(C,W,G),yonder_ecology_pg:tree_read(C,W,Notices) end);
run(C,{ecology_read,W,G,X,Y})->transaction(C,fun()->check_generation(C,W,G),ok=yonder_world_baseline:ensure(C,W,X,Y),yonder_ecology_pg:read(C,W,X,Y) end);
run(C,{ecology_mutate,W,G,X,Y,R,Edits,Now,Due})->transaction(C,fun()->
    check_generation(C,W,G),yonder_ecology_pg:mutate(C,W,X,Y,R,Edits,Now,Due) end);
run(C,{ecology_work,W,G,Now})->ecology_transaction(C,fun()->
    check_generation(C,W,G),put({?MODULE,region_owner},animal_background),
    try yonder_ecology_pg:work(C,W,G,Now) after erase({?MODULE,region_owner}) end end);
run(C,{terrain_overview,W,G,Y,X}) -> transaction(C,fun()->check_generation(C,W,G),yonder_pg_terrain:overview(C,W,Y,X) end);
run(C,{world_roots,W,G,After,Limit,Bytes}) ->
    transaction(C,fun()->check_generation(C,W,G),
        Page=yonder_pg_objects:world_page(C,W,After,Limit,Bytes),
        {ok,_,Rows}=epgsql:equery(C,entity_select()++" WHERE world_id=$1 AND id=ANY($2::bigint[]) ORDER BY id",[W,maps:get(ids,Page)]),
        {ok,(maps:remove(ids,Page))#{rows=>[entity(R) || R<-Rows]}}
    end);
run(C,{load_player,W,G,User,Spawn,Row}) -> yonder_pg_load:player(C,W,G,User,Spawn,Row);
run(C,{claim_command,W,G,Actor,Id,Hash,Revision}) ->
    transaction(C,fun()->check_generation(C,W,G),
        guard_actor(C,W,Actor),
        yonder_pg_commands:claim(C,W,Actor,Id,Hash,Revision,get({?MODULE,runtime_epoch})) end);
run(C,{finish_command,W,G,Actor,Id,Hash,Status}) ->
    transaction(C,fun()->check_generation(C,W,G),
        {ok,_,_}=epgsql:equery(C,"SELECT id FROM yonder_entities WHERE world_id=$1 AND id=$2 FOR UPDATE",[W,Actor]),
        guard_entities(C,W,[Actor],[]),
        yonder_pg_commands:finish(C,W,Actor,Id,Hash,Status) end);
run(C,{command_mutate,Command,Q}) ->
    put({?MODULE,command},Command),
    try run(C,Q) after erase({?MODULE,command}) end;
run(C,{interrupt_mutate,Q}) ->
    put({?MODULE,interrupt_commands},true),
    try run(C,Q) after erase({?MODULE,interrupt_commands}) end;
run(C,{live_mutate,{command_mutate,_,{mutate,W,_,_,_,_,_,Changes,_}}=Q}) -> live_mutate(C,Q,W,Changes);
run(C,{live_mutate,{interrupt_mutate,{mutate,W,_,_,_,_,_,Changes,_}}=Q}) -> live_mutate(C,Q,W,Changes);
run(C,{live_mutate,{mutate,W,_,_,_,_,_,Changes,_}=Q}) -> live_mutate(C,Q,W,Changes);
run(C,{runtime,Epoch,Request}) ->
    put({?MODULE,runtime_epoch},Epoch),
    try run(C,Request) after erase({?MODULE,runtime_epoch}) end;
run(C,{claim_runtime,W,G}) ->
    transaction(C,fun() ->
        check_generation(C,W,G),
        {ok,1,_,[{Epoch}]}=epgsql:equery(C,"UPDATE yonder_worlds SET runtime_epoch=runtime_epoch+1"
            " WHERE id=$1 RETURNING runtime_epoch",[W]),
        {ok,Epoch}
    end);
run(C,{active_world,Name}) ->
    {ok,_,Rows} = epgsql:equery(C,"SELECT w.id::text,w.generation,w.width,w.height,w.map_sha256,"
        "i.spawn_x,i.spawn_y,i.spawn_yaw,i.complete,"
        "EXISTS(SELECT 1 FROM yonder_ecology_worlds e WHERE e.world_id=w.id),"
        "coalesce((SELECT climate_seed FROM yonder_climate_worlds c WHERE c.world_id=w.id),"
        "(SELECT generation_seed FROM yonder_ecology_worlds e WHERE e.world_id=w.id),w.map_sha256) FROM yonder_worlds w"
        " LEFT JOIN yonder_world_imports i ON i.world_id=w.id WHERE w.name=$1 AND w.active",[Name]),
    case Rows of
        [] -> {error,world_not_prepared};
        [{W,G,Width,Height,Hash,X,Y,Yaw,true,Ecology,ClimateSeed}] ->
            {ok,#{world=>W,generation=>G,width=>Width,height=>Height,checksum=>Hash,spawn=>{X,Y,Yaw},ecology=>Ecology,climate_seed=>ClimateSeed}};
        [_] -> {error,world_not_prepared}
    end;
run(C,{cooldown_page,W,G,X,Y}) ->
    transaction(C,fun() ->
        check_generation(C,W,G),
        {ok,_,Rows} = epgsql:equery(C,"SELECT x,y,revision,until_ms FROM yonder_tile_cooldowns"
            " WHERE world_id=$1 AND kind='forage' AND (x,y)>($2,$3) ORDER BY x,y LIMIT 128",[W,X,Y]),
        {ok,[{{Tx,Ty},#{revision=>R,until_ms=>U}} || {Tx,Ty,R,U}<-Rows]}
    end);
run(C,{get_account,U}) ->
    {ok,_,Rows} = epgsql:equery(C,"SELECT salt,password_hash FROM yonder_accounts WHERE username=$1",[U]),
    case Rows of []->not_found; [{Salt,Hash}]->{ok,#{salt=>Salt,hash=>Hash}} end;
run(C,{create_account,U,Salt,Hash}) ->
    %% A concurrent first login must never replace another login's credentials.
    {ok,N} = epgsql:equery(C,"INSERT INTO yonder_accounts(username,salt,password_hash) VALUES($1,$2,$3) ON CONFLICT DO NOTHING",[U,Salt,Hash]),
    case N of 1->{ok,created}; 0->{error,account_exists} end;
%% Resolve identity and checkpoint-aware location in one admitted read. A
%% boundary handoff must not queue twice behind a simultaneous login burst.
run(C,{get_player_location,W,G,U})->
    transaction(C,fun()->
        check_generation(C,W,G),
        {ok,_,Rows}=epgsql:equery(C,entity_select()++
            " WHERE world_id=$1 AND id=(SELECT entity_id FROM yonder_player_identity"
            " WHERE world_id=$1 AND username=$2) AND NOT deleted FOR SHARE",[W,U]),
        case Rows of
            []->case player_identity(C,W,U) of
                not_found->not_found;{ok,_}->{error,player_unavailable} end;
            _->entity_state(C,W,G,Rows)
        end
    end);
run(C,{get_player_identity,W,G,U}) ->
    transaction(C,fun() -> check_generation(C,W,G),player_identity(C,W,U) end);
run(C,{create_player_identity,W,G,U,Entity}) ->
    transaction(C,fun() ->
        check_generation(C,W,G),
        %% Account locking serializes competing first joins before binding an
        %% identity. It is not on the movement or ordinary action path.
        {ok,_,Accounts} = epgsql:equery(C,"SELECT username FROM yonder_accounts WHERE username=$1 FOR UPDATE",[U]),
        case Accounts of []->throw(account_missing); [_]->ok end,
        case player_identity(C,W,U) of
            {ok,Existing} -> {ok,Existing,existing};
            not_found ->
                Id = maps:get(id,Entity),
                true = maps:get(owner_epoch,Entity)=:=1 andalso not maps:get(buried,Entity,false),
                #{version:=1,username:=U,selected:=none,life_state:=Life} =
                    binary_to_term(maps:get(payload,Entity),[safe]),
                %% Initial state must survive a crash before the first checkpoint.
                {ok,_} = yonder_checkpoints:restore(G,Entity#{revision=>1},none),
                {ok,_,[{Width,Height}]} = epgsql:equery(C,"SELECT width,height FROM yonder_worlds WHERE id=$1",[W]),
                X = maps:get(x,Life), Y = maps:get(y,Life),
                true = X>=0 andalso X<Width andalso Y>=0 andalso Y<Height,
                true = maps:get(chunk_x,Entity)=:=trunc(X) div 32 andalso maps:get(chunk_y,Entity)=:=trunc(Y) div 32,
                true = maps:get(region_x,Entity)=:=trunc(X) div 256 andalso maps:get(region_y,Entity)=:=trunc(Y) div 256,
                Rows=yonder_starter:rows(Entity),
                Locks = lock_entities(C,W,[{maps:get(id,R),0,0}||R<-Rows]),
                Changes=[{put,R}||R<-Rows],
                guard_entities(C,W,[],Changes),
                lists:foreach(fun(Change)->apply_change(C,W,Change,Locks) end,Changes),
                ok=yonder_documents_pg:apply(C,W,yonder_starter:documents(Entity)),
                {ok,1} = epgsql:equery(C,"INSERT INTO yonder_player_identity(world_id,username,entity_id) VALUES($1,$2,$3)",[W,U,Id]),
                {ok,Id,created}
        end
    end);
run(C,{animal_ack,W,G,Rows})->transaction(C,fun()->check_generation(C,W,G),
    [begin {ok,_}=epgsql:equery(C,"DELETE FROM yonder_animal_notices WHERE world_id=$1 AND resource=$2 AND revision=$3",[W,B,R]) end||{B,R}<-Rows],ok end);
run(C,{animal_maintenance,W,G,Now})->
    transaction(C,fun()->check_generation(C,W,G),put({?MODULE,region_owner},animal_background),
        try yonder_animal_pg:maintenance(C,W,G,Now) after erase({?MODULE,region_owner}) end end);
run(C,{animal_work,W,G,Now})->
    transaction(C,fun()->check_generation(C,W,G),
        put({?MODULE,region_owner},animal_background),
        try yonder_animal_pg:work(C,W,G,Now) after erase({?MODULE,region_owner}) end end);
run(C,health) ->
    {ok,_,[{1}]} = epgsql:equery(C,"SELECT 1",[]), ok;
run(C,{probe,Ms}) ->
    {ok,_,_} = epgsql:equery(C,"SELECT pg_sleep($1::double precision / 1000)",[Ms]), ok;
run(C,{allocate,Kind,Count}) ->
    {ok,_,Rows} = epgsql:equery(C,"SELECT nextval('yonder_entity_sequence') FROM generate_series(1,$1::integer)",[Count]),
    {ok,[yonder_identity:entity(Kind,N) || {N} <- Rows]};
run(C,{create_world,Name,W,H,Hash}) ->
    {ok,1,_,[{Id}]} = epgsql:equery(C,
        "INSERT INTO yonder_worlds(name,width,height,map_sha256) VALUES($1,$2,$3,$4) RETURNING id::text",
        [Name,W,H,Hash]), {ok,Id};
run(C,{get_cooldown,W,K,X,Y}) -> yonder_pg_cooldown:get(C,W,K,X,Y);
run(C,{expire_cooldowns,W,G,Now,Limit}) ->
    transaction(C,fun() -> check_generation(C,W,G),yonder_pg_cooldown:expire(C,W,Now,Limit) end);
run(C,{expire_cooldown_keys,W,G,Now,Keys}) ->
    transaction(C,fun() -> check_generation(C,W,G),
        yonder_pg_regions:guard(C,W,[yonder_regions:from_tile({X,Y}) || {X,Y,_,_}<-Keys]),
        yonder_pg_cooldown:expire_keys(C,W,Now,Keys) end);
run(C,{get_entity_state,W,G,Id}) ->
    transaction(C,fun() ->
        check_generation(C,W,G),
        {ok,_,Rows} = epgsql:equery(C,entity_select()++" WHERE world_id=$1 AND id=$2 AND NOT deleted FOR SHARE",[W,Id]),
        entity_state(C,W,G,Rows)
    end);
run(C,{get_entity,W,Id}) ->
    {ok,_,Rows} = epgsql:equery(C,entity_select()++" WHERE world_id=$1 AND id=$2",[W,Id]),
    case Rows of [] -> not_found; [Row] -> {ok,entity(Row)} end;
run(C,{get_chunk,W,X,Y}) ->
    transaction(C,fun() -> ok=yonder_world_baseline:ensure(C,W,X,Y),yonder_pg_terrain:get(C,W,X,Y) end);
run(C,{consolidate_chunk,W,G,X,Y,R}) ->
    transaction(C,fun() ->
        check_generation(C,W,G), yonder_pg_terrain:consolidate(C,W,G,X,Y,R)
    end);
run(C,{container_slice,W,G,Parent,Revision,After,Limit,Bytes}) ->
    transaction(C,fun() ->
        check_generation(C,W,G),
        Page = yonder_pg_objects:container_page(C,W,Parent,Revision,After,Limit,Bytes),
        {ok,_,Rows} = epgsql:equery(C,entity_select()++" WHERE world_id=$1 AND id=ANY($2::bigint[]) ORDER BY id",[W,maps:get(ids,Page)]),
        {ok,(maps:remove(ids,Page))#{rows=>[entity(Row) || Row<-Rows]}}
    end);
run(C,{object_page,W,G,X,Y,Location,Revision,After,Limit,Bytes}) ->
    transaction(C,fun() ->
        check_generation(C,W,G),
        Page = yonder_pg_objects:page(C,W,X,Y,Location,Revision,After,Limit,Bytes),
        Ids = maps:get(ids,Page),
        {ok,_,Rows} = epgsql:equery(C,entity_select()++" WHERE world_id=$1 AND id=ANY($2::bigint[]) ORDER BY id",[W,Ids]),
        {ok,(maps:remove(ids,Page))#{rows=>[entity(Row) || Row<-Rows]}}
    end);
run(C,{buried_page,W,X,Y,After,Limit}) ->
    {ok,_,Rows} = epgsql:equery(C,entity_select()++
        " WHERE world_id=$1 AND chunk_x=$2 AND chunk_y=$3 AND id>$4"
        " AND buried AND NOT deleted ORDER BY id LIMIT $5",[W,X,Y,After,Limit]),
    {ok,[entity(Row) || Row <- Rows]};
run(C,{entity_page,W,X,Y,After,Limit}) ->
    {ok,_,Rows} = epgsql:equery(C,entity_select()++
        " WHERE world_id=$1 AND chunk_x=$2 AND chunk_y=$3 AND id>$4"
        " AND container_id IS NULL AND NOT deleted AND NOT buried ORDER BY id LIMIT $5",[W,X,Y,After,Limit]),
    {ok,[entity(Row) || Row <- Rows]};
run(C,{container_page,W,Id,Revision,After,Limit}) ->
    transaction(C,fun() ->
        {ok,_,Parents} = epgsql:equery(C,
            "SELECT revision FROM yonder_entities WHERE world_id=$1 AND id=$2 AND NOT deleted FOR SHARE",[W,Id]),
        case Parents of [{Revision}] -> ok; _ -> throw(revision_conflict) end,
        {ok,_,Rows} = epgsql:equery(C,entity_select()++
            " WHERE world_id=$1 AND container_id=$2 AND id>$3 AND NOT deleted ORDER BY id LIMIT $4",
            [W,Id,After,Limit]), {ok,[entity(Row) || Row <- Rows]}
    end);
run(C,{get_checkpoint,W,Id}) ->
    {ok,_,Rows} = epgsql:equery(C,
        "SELECT generation,owner_epoch,sequence,payload,entity_revision FROM yonder_checkpoints WHERE world_id=$1 AND entity_id=$2",[W,Id]),
    case Rows of [] -> not_found; [{G,E,S,P,R}] -> {ok,#{generation=>G,owner_epoch=>E,sequence=>S,payload=>P,entity_revision=>R}} end;
run(C,{checkpoint,W,Generation,Rows}) ->
    transaction(C,fun() ->
        check_generation(C,W,Generation),
        Sorted = lists:sort(fun(A,B) -> maps:get(id,A) < maps:get(id,B) end,Rows),
        Ids = [maps:get(id,R) || R<-Sorted],
        true = length(Ids)=:=length(lists:usort(Ids)),
        {ok,_,Owners} = yonder_pg_query:cached(C,checkpoint_owners,
            "SELECT id,owner_epoch,revision,kind FROM yonder_entities WHERE world_id=$1 AND id=ANY($2::bigint[]) AND NOT deleted ORDER BY id FOR SHARE",[W,Ids]),
        OwnerMap = maps:from_list([{Id,{Epoch,Rev,Kind}} || {Id,Epoch,Rev,Kind}<-Owners]),
        case get({?MODULE,region_owner}) of
            undefined->ok;
            _->yonder_pg_regions:guard(C,W,yonder_pg_regions:entity_keys(C,W,Ids)++
                yonder_pg_regions:checkpoint_keys(Rows))
        end,
        lists:foreach(fun(#{id:=Id,owner_epoch:=Epoch,sequence:=Sequence,payload:=Payload}=Checkpoint) ->
            true = is_binary(Payload) andalso byte_size(Payload)=<8192,
            true = is_integer(Sequence) andalso Sequence>=0,
            EntityRevision = maps:get(entity_revision,Checkpoint,0),
            case maps:find(Id,OwnerMap) of
                {ok,{Epoch,CurrentRevision,Kind}} ->
                    case EntityRevision=:=CurrentRevision orelse (EntityRevision=:=0 andalso Kind=/=1 andalso Kind=/=5) of
                        true->ok; false->throw(revision_conflict)
                    end;
                _ -> throw(stale_owner)
            end
        end,Sorted),
        {ok,_} = yonder_pg_query:cached(C,checkpoint_upsert,
            "INSERT INTO yonder_checkpoints(world_id,entity_id,generation,owner_epoch,sequence,recorded_at,payload,entity_revision)"
            " SELECT $1,id,$2,epoch,seq,clock_timestamp(),body,rev FROM"
            " unnest($3::bigint[],$4::bigint[],$5::bigint[],$6::bigint[],$7::bytea[]) AS batch(id,epoch,rev,seq,body)"
            " ON CONFLICT(world_id,entity_id) DO UPDATE SET generation=EXCLUDED.generation,owner_epoch=EXCLUDED.owner_epoch,"
            " sequence=EXCLUDED.sequence,recorded_at=EXCLUDED.recorded_at,payload=EXCLUDED.payload,entity_revision=EXCLUDED.entity_revision"
            " WHERE (yonder_checkpoints.generation,yonder_checkpoints.owner_epoch,yonder_checkpoints.entity_revision,yonder_checkpoints.sequence)"
            " < (EXCLUDED.generation,EXCLUDED.owner_epoch,EXCLUDED.entity_revision,EXCLUDED.sequence)",
            [W,Generation,Ids,[maps:get(owner_epoch,R) || R<-Sorted],[maps:get(entity_revision,R,0) || R<-Sorted],
             [maps:get(sequence,R) || R<-Sorted],[maps:get(payload,R) || R<-Sorted]]),ok
    end);
run(C,{mutate,W,Actor,Operation,Generation,Hash,Expected,Changes,Result}) ->
    transaction(C,fun() ->
        %% World generation is a fence, not the player's connection number.
        check_generation(C,W,Generation),
        {ok,_} = yonder_pg_query:cached(C,operation_insert,
            "INSERT INTO yonder_operations(world_id,actor_id,operation_id,request_hash)"
            " VALUES($1,$2,$3,$4) ON CONFLICT DO NOTHING",[W,Actor,Operation,Hash]),
        {ok,_,[{SavedHash,SavedResult}]} = yonder_pg_query:cached(C,operation_lock,
            "SELECT request_hash,result FROM yonder_operations"
            " WHERE world_id=$1 AND actor_id=$2 AND operation_id=$3 FOR UPDATE",[W,Actor,Operation]),
        case SavedHash =:= Hash of true -> ok; false -> throw(operation_id_reused) end,
        case SavedResult of
            null ->
                Locks = lock_entities(C,W,Expected),
                case get({?MODULE,region_owner})=/=undefined andalso
                    (get({?MODULE,command})=/=undefined orelse get({?MODULE,interrupt_commands})=:=true) of
                    true->require_lock(Actor,Locks);
                    false->ok
                end,
                {Civic,LogicalChanges}=lists:partition(fun(Change)->element(1,Change)=:=civic end,Changes),
                guard_entities(C,W,maps:keys(Locks),LogicalChanges),
                CivicEffects=lists:append([Es||{civic,Es}<-Civic]),
                ok=yonder_civic_pg:apply(C,W,Actor,Operation,CivicEffects,erlang:system_time(millisecond)),
                {Cooldowns,OtherChanges} = lists:partition(fun yonder_pg_cooldown:change/1,LogicalChanges),
                {Ecology,PhysicalChanges}=lists:partition(fun(Change)->element(1,Change)=:=ecology end,OtherChanges),
                {Quarries,Remaining}=lists:partition(fun(Change)->element(1,Change)=:=quarry end,PhysicalChanges),
                {Terrain,Entities} = lists:partition(fun yonder_pg_terrain:terrain_change/1,Remaining),
                _ = yonder_pg_terrain:lock(C,W,Terrain),
                ok = yonder_quarry_pg:planting(C,W,Ecology),
                QuarryGuards=yonder_quarry_pg:prepare(C,W,Quarries,Terrain),
                ok = yonder_pg_cooldown:apply(C,W,Cooldowns),
                ChangedIds = [change_id(Change) || Change <- Entities],
                case length(ChangedIds) =:= length(lists:usort(ChangedIds)) of
                    true -> ok; false -> throw(duplicate_change)
                end,
                ok=yonder_animal_pg:guard_feeders(C,W,Locks,Entities),
                ok = yonder_pg_objects:touch(C,W,maps:keys(Locks),Entities,yonder_quarry_pg:keys(QuarryGuards)),
                ok=yonder_quarry_pg:guard(C,W,QuarryGuards),
                ok=yonder_ecology_pg:lock_changes(C,W,Entities++Ecology),
                [begin
                    {ok,Effect}=yonder_ecology_pg:mutate(C,W,X,Y,R,Cells,Now,Due),
                    case {get({?MODULE,visible_ecology}),maps:get(packet,Effect,none)} of
                        {Keys,Packet} when is_list(Keys),Packet=/=none->
                            put({?MODULE,visible_ecology},[{X,Y}|Keys]);
                        _->ok end
                end || {ecology,X,Y,R,Cells,Now,Due}<-Ecology],
                lists:foreach(fun(Change) -> apply_change(C,W,Change,Locks) end,Entities),
                ok=yonder_civic_pg:sync(C,W,Entities,erlang:system_time(millisecond)),
                ok=yonder_pg_objects:validate_density(C,W,Entities),
                bump_containers(C,W,Entities,Locks),
                lists:foreach(fun(Change) -> validate_containment(C,W,Change,Locks) end,Entities),
                yonder_pg_terrain:apply(C,W,Terrain),
                case get({?MODULE,command}) of undefined->ok; Command->yonder_pg_commands:apply(C,W,Command) end,
                case get({?MODULE,interrupt_commands}) of true->yonder_pg_commands:interrupt(C,W,Actor); _->ok end,
                {ok,1} = yonder_pg_query:cached(C,operation_finish,
                    "UPDATE yonder_operations SET result=$4,committed_at=clock_timestamp()"
                    " WHERE world_id=$1 AND actor_id=$2 AND operation_id=$3",[W,Actor,Operation,Result]),
                {ok,Result,committed};
            _ -> {ok,SavedResult,replayed}
        end
    end).

live_mutate(C,Q,W,Changes) ->
    %% Clock/fertility-only mutations must not fan an unchanged 1 KiB surface
    %% out to every subscriber. Capture only visible effects of this transaction;
    %% durable notices still handle background publication and recovery.
    Previous=get({?MODULE,visible_ecology}),put({?MODULE,visible_ecology},[]),
    try run(C,Q) of
        {ok,Receipt,committed} ->
            Cooldowns=maps:from_list([begin
                {ok,V}=yonder_pg_cooldown:get(C,W,K,X,Y),{{X,Y},V}
            end || {cooldown,K,X,Y,_,_}<-Changes]),
            Surfaces=maps:from_list([begin {ok,Packet}=yonder_ecology_pg:surface(C,W,X,Y),{{X,Y},Packet}
                end||{X,Y}<-lists:usort(get({?MODULE,visible_ecology}))]),
            {ok,{Receipt,#{cooldowns=>Cooldowns,ecology=>Surfaces}},committed};
        Other -> Other
    catch throw:terrain_revision_conflict->{error,terrain_revision_conflict}
    after case Previous of undefined->erase({?MODULE,visible_ecology});_->put({?MODULE,visible_ecology},Previous) end
    end.

guard_actor(C,W,Id) ->
    case get({?MODULE,region_owner}) of
        undefined->ok;
        _->{ok,_,_}=epgsql:equery(C,"SELECT id FROM yonder_entities WHERE world_id=$1 AND id=$2 FOR UPDATE",[W,Id]),
            guard_entities(C,W,[Id],[])
    end.
guard_entities(C,W,Ids,Changes) ->
    case get({?MODULE,region_owner}) of
        undefined->ok;
        _->yonder_pg_regions:guard(C,W,yonder_pg_regions:entity_keys(C,W,Ids)++
            yonder_pg_regions:change_keys(Changes))
    end.

entity_state(_,_,_,[])->not_found;
entity_state(C,W,G,[Row])->
    E=entity(Row),Id=maps:get(id,E),Epoch=maps:get(owner_epoch,E),Revision=maps:get(revision,E),
    CP=case run(C,{get_checkpoint,W,Id}) of
        {ok,#{generation:=G,owner_epoch:=Epoch,entity_revision:=Revision}=Current}->Current;
        _->none
    end,
    Location=case maps:get(kind,E) of player->yonder_vessel_pg:location(C,W,Id);_->#{} end,
    {ok,#{entity=>E#{vessel_location=>Location},checkpoint=>CP}}.

player_identity(C,W,U) ->
    {ok,_,Rows} = epgsql:equery(C,"SELECT entity_id FROM yonder_player_identity WHERE world_id=$1 AND username=$2",[W,U]),
    case Rows of []->not_found; [{Id}]->{ok,Id} end.

%% Object activation traverses a bounded set of root/container pages. One
%% read-only MVCC snapshot keeps their revisions consistent without retaining
%% row SHARE locks against foreground writers between pages.
read_snapshot(C,Fun)->
    undefined=get({?MODULE,read_snapshot}),
    epgsql:with_transaction(C,fun(_)->
        {ok,[],[]}=epgsql:squery(C,"SET TRANSACTION ISOLATION LEVEL REPEATABLE READ READ ONLY"),
        put({?MODULE,read_snapshot},C),
        try Fun() after erase({?MODULE,read_snapshot}) end
    end,#{ensure_committed=>true,reraise=>true}).
transaction(C,Fun) ->
    case get({?MODULE,read_snapshot}) of
        C->Fun();
        _->epgsql:with_transaction(C,fun(_C) -> Fun() end,#{ensure_committed=>true,reraise=>true}) end.

ecology_transaction(C,Fun)->
    %% PostgreSQL 17+ enforces elapsed transaction time, including time between
    %% statements. SET LOCAL alone would start this deadline after BEGIN.
    {ok,_,_}=epgsql:squery(C,"SET transaction_timeout = '50ms'"),
    try transaction(C,fun()->
        [{ok,_,_},{ok,_,_}]=epgsql:squery(C,"SET LOCAL lock_timeout = '5ms'; SET LOCAL statement_timeout = '25ms'"),
        Fun()
    end)
    after
        %% A deadline terminates the backend. The pool replaces its worker; a
        %% surviving connection restores its ordinary foreground timeouts.
        case is_process_alive(C) of true->_=epgsql:squery(C,"RESET transaction_timeout");false->ok end
    end.

check_generation(C,W,Generation) ->
    {Key,Lock}=case get({?MODULE,read_snapshot}) of C->{generation_snapshot,""};_->{generation," FOR SHARE"} end,
    {ok,_,Worlds} = yonder_pg_query:cached(C,Key,
        "SELECT generation,runtime_epoch FROM yonder_worlds WHERE id=$1 AND active"++Lock,[W]),
    case Worlds of
        [{Generation,Epoch}] -> case get({?MODULE,runtime_epoch}) of
            undefined -> ok; Epoch -> ok; _ -> throw(stale_runtime)
        end;
        _ -> throw(stale_generation)
    end.

bump_containers(C,W,Changes,Locks) ->
    ChangedIds = [change_id(Change) || Change <- Changes],
    Parents = lists:usort(lists:append([begin
        {_,_,Old} = require_lock(change_id(Change),Locks),
        New = case Change of {put,V} -> maps:get(container_id,V,null); _ -> null end,
        [Id || Id <- [Old,New], Id =/= null]
    end || Change <- Changes])),
    Bumped = Parents--ChangedIds,
    case Bumped of
        [] -> ok;
        _ ->
            ExpectedCount = length(Bumped),
            {ok,ExpectedCount} = epgsql:equery(C,"UPDATE yonder_entities SET revision=revision+1 WHERE world_id=$1 AND id=ANY($2::bigint[])",[W,Bumped]),ok
    end.
change_id({put,#{id:=Id}}) -> Id;
change_id({delete,Id}) -> Id.

lock_entities(C,W,Expected) ->
    Sorted = lists:sort(Expected),
    Ids = [Id || {Id,_,_} <- Sorted],
    case length(Ids) =:= length(Expected) andalso length(lists:usort(Ids)) =:= length(Ids) of
        true -> ok;
        false -> throw(invalid_lock_set)
    end,
    {ok,_,Rows} = yonder_pg_query:cached(C,entity_locks,
        "SELECT id,revision,owner_epoch,container_id,deleted FROM yonder_entities"
        " WHERE world_id=$1 AND id=ANY($2::bigint[]) ORDER BY id FOR UPDATE",[W,Ids]),
    Existing = maps:from_list([{Id,{Rev,Epoch,Parent,Deleted}} || {Id,Rev,Epoch,Parent,Deleted}<-Rows]),
    maps:from_list([begin
        case maps:find(Id,Existing) of
            error when Revision=:=0, Epoch=:=0 -> {Id,{0,0,null}};
            {ok,{_,_,_,true}} -> throw(entity_deleted);
            {ok,{Revision,Epoch,Parent,false}} -> {Id,{Revision,Epoch,Parent}};
            {ok,{Revision,_,_,false}} -> throw(stale_owner);
            _ ->
                yonder_metrics:add(db_entity_revision_conflicts),
                logger:warning("entity revision conflict: kind=~p expected=~p actual=~p",
                    [yonder_identity:kind(Id),{Revision,Epoch},maps:get(Id,Existing,none)]),
                throw(revision_conflict)
        end
    end || {Id,Revision,Epoch}<-Sorted]).

apply_change(C,W,{put,#{id:=Id,kind:=Kind,owner_epoch:=Epoch,region_x:=Rx,region_y:=Ry,
                      chunk_x:=Cx,chunk_y:=Cy,payload:=Payload}=Value},Locks) ->
    put_entity(C,W,Id,Kind,Epoch,Rx,Ry,Cx,Cy,Payload,Value,Locks),
    yonder_expansion_storage:update(C,W,Value);
apply_change(C,W,{delete,Id},Locks) ->
    {Revision,_,Parent} = require_lock(Id,Locks),
    require_parent_lock(Parent,Locks),
    case Revision > 0 of true -> ok; false -> throw(not_found) end,
    {ok,1} = yonder_pg_query:cached(C,entity_delete,
        "UPDATE yonder_entities SET revision=revision+1,deleted=true,container_id=NULL WHERE world_id=$1 AND id=$2",[W,Id]),
    yonder_expansion_storage:remove(C,W,Id);
apply_change(_,_,_,_) -> throw(invalid_change).

put_entity(C,W,Id,Kind,Epoch,Rx,Ry,Cx,Cy,Payload,Value,Locks)->
    {Revision,OldEpoch,OldParent} = require_lock(Id,Locks),
    Parent = maps:get(container_id,Value,null),
    require_parent_lock(OldParent,Locks), require_parent_lock(Parent,Locks),
    true = is_binary(Payload) andalso byte_size(Payload) =< 65536,
    true = yonder_identity:kind(Id) =:= Kind,
    %% Handoff increments the fence exactly once; ordinary mutation retains it.
    case (Revision =:= 0 andalso Epoch =:= 1) orelse Epoch =:= OldEpoch orelse Epoch =:= OldEpoch+1 of
        true -> ok; false -> throw(stale_owner)
    end,
    KindTag = Id bsr 56,
    %% Missing rows cannot be FOR UPDATE locked. A competing creation must hit
    %% the unique constraint, never overwrite the winner via an upsert.
    Conflict = case Revision of
        0 -> "";
        _ -> " ON CONFLICT(world_id,id) DO UPDATE SET revision=EXCLUDED.revision,owner_epoch=EXCLUDED.owner_epoch,"
        " region_x=EXCLUDED.region_x,region_y=EXCLUDED.region_y,chunk_x=EXCLUDED.chunk_x,chunk_y=EXCLUDED.chunk_y,"
        " container_id=EXCLUDED.container_id,payload_version=EXCLUDED.payload_version,payload=EXCLUDED.payload,spatial_key=EXCLUDED.spatial_key,buried=EXCLUDED.buried,simulation_owner=EXCLUDED.simulation_owner"
    end,
    {ok,1} = yonder_pg_query:cached(C,case Revision of 0->entity_insert;_->entity_upsert end,
        "INSERT INTO yonder_entities(world_id,id,kind,revision,owner_epoch,region_x,region_y,chunk_x,chunk_y,container_id,payload_version,payload,spatial_key,buried,simulation_owner)"
        " VALUES($1,$2,$3,$4,$5,$6,$7,$8,$9,$10,$11,$12,$13,$14,$15)"++Conflict,
        [W,Id,KindTag,Revision+1,Epoch,Rx,Ry,Cx,Cy,Parent,maps:get(payload_version,Value,1),Payload,
         maps:get(spatial_key,Value,null),maps:get(buried,Value,false),simulation_owner(Kind,Value)]),ok.
require_lock(Id,Locks) ->
    case maps:find(Id,Locks) of {ok,Value} -> Value; error -> throw(incomplete_lock_set) end.
require_parent_lock(null,_) -> ok;
require_parent_lock(Id,Locks) -> require_lock(Id,Locks), ok.

validate_containment(C,W,{put,#{id:=Id}=Value},Locks) ->
    ancestors(C,W,maps:get(container_id,Value,null),#{Id=>true},Locks,64);
validate_containment(C,W,{delete,Id},_) ->
    {ok,_,Children} = epgsql:equery(C,
        "SELECT id FROM yonder_entities WHERE world_id=$1 AND container_id=$2 AND NOT deleted LIMIT 1",[W,Id]),
    case Children of [] -> ok; _ -> throw(container_not_empty) end.
ancestors(_,_,null,_,_,_) -> ok;
ancestors(_,_,_,_,_,0) -> throw(container_depth_budget);
ancestors(C,W,Id,Seen,Locks,Budget) ->
    case maps:is_key(Id,Seen) of true -> throw(container_cycle); false -> ok end,
    require_lock(Id,Locks),
    {ok,_,Rows} = epgsql:equery(C,"SELECT container_id FROM yonder_entities WHERE world_id=$1 AND id=$2 AND NOT deleted",[W,Id]),
    case Rows of
        [{Parent}] -> ancestors(C,W,Parent,Seen#{Id=>true},Locks,Budget-1);
        [] -> throw(container_not_found)
    end.

simulation_owner(player,Value)->case maps:find(simulation_owner,Value) of
    {ok,Token}->Token;
    error->case get({?MODULE,region_owner}) of {_,Token}->Token; _->null end
end;
simulation_owner(_,_) -> null.
entity_select() -> "SELECT id,kind,revision,owner_epoch,region_x,region_y,chunk_x,chunk_y,container_id,payload_version,payload,deleted,spatial_key,buried,simulation_owner FROM yonder_entities".
entity({Id,_Kind,Revision,Epoch,Rx,Ry,Cx,Cy,Parent,Version,Payload,Deleted,SpatialKey,Buried,SimulationOwner}) ->
    #{id=>Id,kind=>yonder_identity:kind(Id),revision=>Revision,owner_epoch=>Epoch,
      region_x=>Rx,region_y=>Ry,chunk_x=>Cx,chunk_y=>Cy,container_id=>Parent,
      payload_version=>Version,payload=>Payload,deleted=>Deleted,spatial_key=>SpatialKey,buried=>Buried,simulation_owner=>SimulationOwner}.

schema_path() -> filename:join([code:priv_dir(yonder),"sql","001_world_storage.sql"]).
ready(C) ->
    Expected = [{V,Hash} || {V,Hash,_} <- migrations()],
    {ok,_,[{Existing}]} = epgsql:equery(C,"SELECT to_regclass('public.yonder_schema')::text",[]),
    case Existing of
        null -> {error,schema_missing};
        _ ->
            {ok,_,Versions} = epgsql:equery(C,"SELECT version,checksum FROM yonder_schema ORDER BY version",[]),
            {ok,_,Settings} = epgsql:equery(C,
                "SELECT current_setting('fsync'),current_setting('full_page_writes'),current_setting('transaction_read_only')",[]),
            case {Versions,Settings} of
                {Expected,[{<<"on">>,<<"on">>,<<"off">>}]} -> ok;
                {Expected,_} -> {error,durability_settings};
                _ -> {error,schema_incompatible}
            end
    end.
migrate(C) ->
    Migrations = migrations(),
    transaction(C,fun() ->
        {ok,_,_} = epgsql:equery(C,"SELECT pg_advisory_xact_lock(894032718)",[]),
        {ok,_,[{Existing}]} = epgsql:equery(C,"SELECT to_regclass('public.yonder_schema')::text",[]),
        Versions = case Existing of
            null -> [];
            _ -> {ok,_,Rows} = epgsql:equery(C,"SELECT version,checksum FROM yonder_schema ORDER BY version",[]), Rows
        end,
        Expected = [{V,Hash} || {V,Hash,_} <- Migrations],
        case lists:prefix(Versions,Expected) of true -> ok; false -> throw(schema_incompatible) end,
        lists:foreach(fun({V,Hash,Sql}) ->
            Results = epgsql:squery(C,Sql),
            ResultList = case is_list(Results) of true -> Results; false -> [Results] end,
            case lists:any(fun({error,_}) -> true; (_) -> false end,ResultList) of
                true -> throw(schema_migration_failed); false -> ok
            end,
            {ok,1} = epgsql:equery(C,"INSERT INTO yonder_schema(version,checksum) VALUES($1,$2)",[V,Hash])
        end,lists:nthtail(length(Versions),Migrations)),
        case lists:keymember(16,1,Versions) of true->ok;false->yonder_animal_pg:migrate(C) end, ok
    end).

migrations() ->
    [begin
        {ok,Sql} = file:read_file(filename:join([code:priv_dir(yonder),"sql",Name])),
        {Version,crypto:hash(sha256,Sql),Sql}
    end || {Version,Name} <- [{1,"001_world_storage.sql"},{2,"002_world_preparation.sql"},
        {3,"003_spatial_identity.sql"},{4,"004_tile_cooldowns.sql"},{5,"005_buried_objects.sql"},{6,"006_checkpoint_revisions.sql"},{7,"007_object_chunk_revisions.sql"},{8,"008_runtime_epoch.sql"},{9,"009_commands.sql"},{10,"010_terrain_maintenance.sql"},{11,"011_region_owners.sql"},{12,"012_regional_players.sql"},{13,"013_expansion.sql"},{14,"014_terrain_decimetres.sql"},{15,"015_mining.sql"},{16,"016_animals.sql"},{17,"017_animal_habitat_spawning.sql"},{18,"018_fishing.sql"},{19,"019_kingdoms.sql"},{20,"020_kingdom_defence.sql"},{21,"021_vessels.sql"},{22,"022_documents.sql"},{23,"023_ecology.sql"},{24,"024_ecology_generation.sql"},{25,"025_ecology_weather.sql"},{26,"026_quarry_guard.sql"},{27,"027_ecology_mine_protection.sql"},{28,"028_ecology_grazing.sql"},{29,"029_climate.sql"},{30,"030_world_baselines.sql"},{31,"031_chunk_dormancy.sql"},{32,"032_world_history.sql"},{33,"033_environment_checkpoints.sql"},{34,"034_wildlife_habitat.sql"}]].

%% Caller owns transaction/world fence. Keep entity, region, chunk lock order.
animal_apply(C,W,G,Expected,Changes)->animal_apply(C,W,G,Expected,Changes,fun()->true end).
animal_apply(C,W,G,Expected,Changes,Validate)->
    object_apply(C,W,G,Expected,Changes,Validate,fun apply_change/4).
%% The ecology caller already computed and fenced the complete tree summary.
%% Persist ordinary entities through exactly the same identity, ownership,
%% object-density and containment guards, then project its bounded batch once.
%% Re-reading/writing that 8 KiB summary for each individual seedling would
%% extend object lock duration and repeat work the caller must overwrite.
ecology_trees_apply(C,W,G,Expected,Changes,Validate) when length(Changes)=<2 ->
    true=lists:all(fun({put,#{kind:=tree,container_id:=null}})->true;(_)->false end,Changes),
    object_apply(C,W,G,Expected,Changes,Validate,fun
        (Connection,World,{put,#{id:=Id,kind:=tree,owner_epoch:=Epoch,region_x:=Rx,region_y:=Ry,
            chunk_x:=Cx,chunk_y:=Cy,payload:=Payload}=Value},Locks)->
            put_entity(Connection,World,Id,tree,Epoch,Rx,Ry,Cx,Cy,Payload,Value,Locks)
    end).
object_apply(C,W,_G,Expected,Changes,Validate,Apply)->
    Locks=lock_entities(C,W,Expected),
    guard_entities(C,W,maps:keys(Locks),Changes),
    {ok,_,Old}=epgsql:equery(C,"SELECT chunk_x,chunk_y FROM yonder_entities WHERE world_id=$1 AND id=ANY($2::bigint[])",[W,maps:keys(Locks)]),
    ok=yonder_pg_objects:touch(C,W,maps:keys(Locks),Changes),
    ok=yonder_ecology_pg:lock_changes(C,W,Changes),
    case Validate() of false->[];true->
    [Apply(C,W,Change,Locks)||Change<-Changes],
    ok=yonder_pg_objects:validate_density(C,W,Changes),
    bump_containers(C,W,Changes,Locks),
    [validate_containment(C,W,Change,Locks)||Change<-Changes],
    Keys=lists:usort(Old++[{maps:get(chunk_x,R),maps:get(chunk_y,R)}||{put,R}<-Changes]),
    [{objects,W,X,Y}||{X,Y}<-Keys]++[{entity,W,Id}||{Id,_,_}<-Expected]++
        [{container,W,maps:get(id,R)}||{put,R}<-Changes,maps:get(kind,R)=:=item] end.
