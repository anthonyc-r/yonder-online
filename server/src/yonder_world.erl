-module(yonder_world).
-behaviour(gen_server).

-export([start_link/0,start_region/1,combat_message/1]).
-export([
    join/2,
    leave/1,
    move/4,
    forage/1,
    chat/2,
    craft_wall/1,
    drop_selected/1,
    place_wall/2,
    dig/1,
    select_item/2,
    context_query/3,
    context_act/3,
    is_enclosed/2,
    give/4,
    hurt/3,
    hurt/4,
    set_condition/3,
    kill/1,
    set_hour/1,
    set_date/3,
    set_moon/1,
    set_weather/1,
    set_weather/2,
    put_weather/3,
    put_weather/4
]).
-export([init/1, handle_call/3, handle_cast/2, handle_info/2, terminate/2, code_change/3,format_status/1]).

-define(MOVE_SPEED, 1.0).
-define(PLACE_RANGE, 2.0).
-define(KNAP_DAMAGE, 10).
-define(DIG_WEAR, 1).
-define(CHOP_WEAR, 1).

-record(state, {
    width,
    height,
    spawn_x,
    spawn_y,
    corners,
    distant,
    terrain_waiting = #{},
    joining_pins = #{},
    object_age = {0,nil},
    object_clock = 0,
    terrain_age = {0,nil},
    terrain_clock = 0,
    walls,
    expansion_walls = #{},
    locked_doors = #{},
    items,
    trees = #{},
    forage_until = #{},
    players = #{},
    names = #{},
    sessions = #{},
    aoi,
    walls_by_chunk = #{},
    items_by_chunk = #{},
    trees_by_chunk = #{},
    tree_at = #{},
    tree_occupancy = [],
    climate,
    buried = #{},
    motion,
    motion_tick_us,
    container_viewers = #{},
    chunk_viewers = #{},
    forage_expiry,
    terrain_cache,
    dirty_poses = #{},
    far_poses = #{},
    pose_far = false,
    pose_work = [],
    streams,
    stream_running = false,
    checkpoints = none,
    rejoins = #{},
    joining = #{},
    commands,
    mine_tiles = #{},
    combat_queue,
    combat_pending = #{}, trade_pending = #{},
    animal_index, animal_cursor = '$end_of_table',
    idle_since = undefined, retiring = false,
    locomotion_active = #{},
    vessel_live = #{}, vessel_sent = #{}, vessel_saved = #{}, vessel_handoffs = #{}
}).

start_link() ->
    gen_server:start_link({local, ?MODULE}, ?MODULE, [], []).

start_region(Region)->gen_server:start_link(?MODULE,{region,Region},[]).

join(SessionPid, Username) ->
    yonder_router:join(SessionPid, Username).

leave(PlayerId) ->
    gen_server:cast(yonder_router:player(PlayerId), {leave, PlayerId}).

move(PlayerId, Yaw, Fwd, Strafe) ->
    gen_server:cast(yonder_router:player(PlayerId), {move, PlayerId, Yaw, Fwd, Strafe}).

forage(PlayerId) ->
    gen_server:call(yonder_router:player(PlayerId), {forage, PlayerId}).

chat(PlayerId, Text) ->
    gen_server:call(yonder_router:player(PlayerId), {chat, PlayerId, Text}).

craft_wall(PlayerId) ->
    gen_server:call(yonder_router:player(PlayerId), {craft, PlayerId}).

drop_selected(PlayerId) ->
    gen_server:call(yonder_router:player(PlayerId), {drop, PlayerId}).

place_wall(PlayerId, Edge) ->
    gen_server:call(yonder_router:player(PlayerId), {place, PlayerId, Edge}).

dig(PlayerId) ->
    gen_server:call(yonder_router:player(PlayerId), {dig, PlayerId}).

select_item(PlayerId, Slot) ->
    gen_server:call(yonder_router:player(PlayerId), {select, PlayerId, Slot}).

context_query(PlayerId, Token, WireTarget) ->
    gen_server:call(yonder_router:player(PlayerId), {context_query, PlayerId, Token, WireTarget}).

context_act(PlayerId, Act, WireTarget) ->
    gen_server:call(yonder_router:player(PlayerId), {context_act, PlayerId, Act, WireTarget}).

is_enclosed(Tx, Ty) ->
    gen_server:call(?MODULE, {enclosed, Tx, Ty}).

%% Shell/debug: add an item to a player. Pushes inventory if they are online.
give(Username, Type, Quality, Weight) ->
    gen_server:call(yonder_router:named(Username), {give, Username, Type, Quality, Weight}).

hurt(Username, Part, Amount) ->
    gen_server:call(yonder_router:named(Username), {hurt, Username, Part, Amount, undefined}).

hurt(Username, Part, Type, Amount) ->
    gen_server:call(yonder_router:named(Username), {hurt, Username, Part, Amount, Type}).

set_condition(Username, Key, Value) ->
    gen_server:call(yonder_router:named(Username), {set_condition, Username, Key, Value}).

kill(Username) ->
    gen_server:call(yonder_router:named(Username), {kill, Username}).

%% Shell/debug: 0 = midnight, 12 = noon. Broadcasts climate immediately.
%% Keeps the calendar day (moon phase) unchanged.
set_hour(Hour) ->
    gen_server:call(?MODULE, {set_hour, Hour}).

%% Shell/debug: year >= 1, month 1–8, day 1–24. Keeps time of day.
set_date(Year, Month, Day) ->
    gen_server:call(?MODULE, {set_date, Year, Month, Day}).

%% Shell/debug: new | full | first_quarter | last_quarter | 0.0–1.0.
set_moon(Spec) ->
    gen_server:call(?MODULE, {set_moon, Spec}).

%% Shell/debug: clear | rain | fog | wind | natural. Map-wide. Broadcasts immediately.
set_weather(Kind) ->
    set_weather(Kind, 180).

set_weather(Kind, Intensity) ->
    gen_server:call(?MODULE, {set_weather, Kind, Intensity}).

%% Shell/debug: stationary front on that player (or their saved position).
put_weather(Username, Kind, Radius) ->
    put_weather(Username, Kind, Radius, 180).

put_weather(Username, Kind, Radius, Intensity) ->
    gen_server:call(yonder_router:named(Username), {put_weather, Username, Kind, Radius, Intensity}).

init([]) -> init({region,maps:get(primary,yonder_router:boot())});
init({region,Region}) ->
    Name = application:get_env(yonder,world_name,<<"development">>),
    case yonder_store_pg:load_region(yonder_router:boot(),Region) of
        {ok, #{width := W, height := H, spawn := {Sx, Sy, _Yaw}, corners := Base} = Loaded} ->
            {Walls, Items} = yonder_store:load_world(),
            Corners = Base,
            Trees = maps:get(trees, Loaded, #{}),
            Digest = maps:get(checksum, Loaded, <<>>),
            Hex = checksum_hex(Digest),
            logger:info("loaded PostgreSQL world ~s ~Bx~B spawn=(~.2f,~.2f) trees=~B sha256=~s",
                        [Name, W, H, Sx, Sy, maps:size(Trees), Hex]),
            Forage = yonder_store:load_forage_until(),
            erlang:send_after(20,self(),terrain_tick),
            erlang:send_after(100,self(),residency_tick),
            erlang:send_after(1000, self(), expire_forage),
            erlang:send_after(1000,self(),expansion_tick),
            erlang:send_after(round(yonder_combat:cfg(tick_ms)),self(),combat_tick),
            erlang:send_after(50,self(),animal_tick),
            erlang:send_after(5000,self(),region_retire_tick),
            erlang:send_after(250,self(),checkpoint_tick),
            Checkpoints = yonder_live_checkpoints:new(),
            erlang:send_after(50, self(), motion_tick),
            erlang:send_after(100, self(), pose_tick),
            TerrainKeys=yonder_terrain:keys(Corners),
            {ok, #state{
                terrain_age=gb_trees:from_orddict(lists:zip(lists:seq(1,length(TerrainKeys)),TerrainKeys)),terrain_clock=length(TerrainKeys),
                object_age=gb_trees:from_orddict(lists:zip(lists:seq(1,length(TerrainKeys)),TerrainKeys)),object_clock=length(TerrainKeys),
                combat_queue = yonder_combat_queue:new(),
                animal_index = begin AnimalTable=yonder_animal_sim:new(),put(yonder_animal_index,AnimalTable),AnimalTable end,
                commands = yonder_commands:new(),
                checkpoints = Checkpoints,
                streams = yonder_streams:new(),
                terrain_cache = yonder_cache:new(16777216),
                motion = yonder_motion:new(), motion_tick_us = erlang:monotonic_time(microsecond),
                width = W, height = H, spawn_x = Sx, spawn_y = Sy,
                corners = Corners, distant = maps:get(distant,Loaded), walls = Walls, expansion_walls=yonder_expansion:blocked_edges(Items),locked_doors=yonder_lock:door_locks(Items), items = Items, mine_tiles=yonder_mining:index(Items), trees = Trees,
                forage_until = Forage, forage_expiry = yonder_expiry:new(Forage),
                aoi = yonder_aoi:new(),
                walls_by_chunk = index_walls(Walls, W, H),
                items_by_chunk = index_items(Items),
                trees_by_chunk = index_trees(Trees),
                tree_at = yonder_map:index_trees_by_tile(Trees),
                tree_occupancy = maps:get(tree_occupancy,Loaded),
                climate = yonder_router:climate(),
                buried = yonder_store:load_buried()
            }};
        {error, Reason} ->
            {stop, {world_load_failed, Name, Reason}}
    end.

handle_call(_,_,#state{retiring=true}=State)->{reply,{error,<<"Join storage busy; please rejoin">>},State};
handle_call({regional_request,Request},From,State) -> handle_local_call(Request,From,State);
handle_call({session_join,_,_}=Request,From,State) ->
    whereis(yonder_router)!{'$gen_call',From,Request},{noreply,State};
handle_call(Request,From,State) -> handle_local_call(Request,From,State).
handle_local_call(Request,From,State) ->
    Actor=case Request of Q when is_tuple(Q),tuple_size(Q)>=2->element(2,Q); _->none end,
    case maps:is_key(Actor,State#state.players) andalso player_storage_busy(State,Actor) of
        true->
            %% Sessions bound this to one active request. Retain the caller,
            %% command identity and session while earlier inventory writes drain.
            %% The session's existing request deadline closes a stalled socket;
            %% do not invent a terminal result for an unclaimed replay.
            Session=maps:get(session,maps:get(Actor,State#state.players)),
            erlang:send_after(20,self(),{after_storage,Actor,Session,Request,From,
                get({?MODULE,command})}),
            {noreply,State};
        false->handle_unblocked_call(Request,From,State)
    end.
handle_unblocked_call({command,Id,Wire,Revision,Request},From,State) ->
    begin_command(State,Id,Wire,Revision,Request,From);
handle_unblocked_call(Request,From,State) ->
    try handle_ready_call(Request,From,State)
    catch throw:{storage_busy,_}->{reply,{error,<<"Storage busy; please try again">>},State};
        throw:{terrain_missing,_}->{reply,{error,<<"Nearby terrain is loading; please retry">>},State} end.
handle_ready_call(Request,From,State) ->
    case maybe_queue(Request, State) of
        pass -> handle_immediate_call(Request, From, State);
        Queued -> Queued
    end.
handle_immediate_call(Request,From,State) ->
    resume_preflight(Request,From,State,erlang:system_time(millisecond)).

%% Multi-endpoint transfers may need separate inventory and ground settlements.
%% Resume preflight at the same timestamp until every endpoint has committed.
resume_preflight(Request,From,State,Now) ->
    case preflight(Request,From,State,Now) of
        ready -> dispatch_call(Request,From,State,Now);
        Other -> Other
    end.
dispatch_call(Request,From,State,Now) ->
    put({?MODULE,decay_now},Now),
    try finish_call(world_call(Request,From,State),From)
    after erase({?MODULE,decay_now}) end.
finish_call(Result,From) ->
    case Result of
        {await_death,Plan,Next} ->
            submit_death(Next,Plan,#{kind=>death,from=>From,player=>maps:get(id,maps:get(before,Plan))});
        {await_economy,Plan,Next} ->
            submit_economy(Next,Plan,#{kind=>call,from=>From,player=>maps:get(id,maps:get(before,Plan))});
        {await_transfer,Plan0,Extra,Next} ->
            Plan=attach_command(Plan0),
            Context = #{from=>From,extra=>Extra,player=>maps:get(id,maps:get(before,Plan))},
            case yonder_store_pg:submit_transfer(Plan,Context) of
                {ok,_} -> {noreply,Next};
                {error,Reason} ->
                    logger:warning("transfer admission failed: ~p",[Reason]),
                    {reply,{error,<<"Transfer could not be saved; please try again">>},Next}
            end;
        Other -> Other
    end.

attach_command(Plan) ->
    case get({?MODULE,command}) of
        Command when is_map(Command)->Plan#{command=>Command};
        _->Plan
    end.
with_command(Plan,Fun) ->
    Previous=get({?MODULE,command}),
    case maps:find(command,Plan) of {ok,Cmd}->put({?MODULE,command},Cmd); error->erase({?MODULE,command}) end,
    try Fun() after case Previous of undefined->erase({?MODULE,command}); _->put({?MODULE,command},Previous) end end.
command_context(Plan,Context)->maps:merge(Context,maps:with([command],Plan)).
command_key(#{actor:=Actor,id:=Id})->{Actor,Id}.
begin_command(State,Id,Wire,Revision,Request,From) ->
    case maps:get(Id,State#state.players,undefined) of
        undefined->{reply,{error,<<"Not in world">>},State};
        _->
            {W,G}=yonder_store_pg:world_identity(),
            Command=#{actor=>Id,id=>yonder_commands:uuid(Wire),wire=>Wire,
                hash=>crypto:hash(sha256,term_to_binary({Request,Revision},[deterministic]))},
            Player=maps:get(Id,State#state.players),Current=yonder_store_pg:player_revision(Id),
            Expected=yonder_command_revision:expected(Revision,
                maps:get(command_revision_floor,Player,Current),Current),
            Query={claim_command,W,G,Id,maps:get(id,Command),maps:get(hash,Command),Expected},
            Context=#{phase=>claim,command=>Command,request=>Request,from=>From},
            case yonder_commands:request(State#state.commands,Query,Context) of
                {ok,_,Next}->{noreply,State#state{commands=Next}};
                {error,_,_}->{reply,{ok,[command_ack(Command,2),{error,<<"Command storage busy; please retry">>}]},State}
            end
    end.
start_join(State,Session,User,Mode,From) ->
    Previous=maps:get(User,State#state.joining,undefined),
    case is_pid(Previous) andalso not is_process_alive(Previous) andalso not maps:is_key({joining,User},State#state.rejoins) of
        true->{noreply,State#state{rejoins=(State#state.rejoins)#{{joining,User}=>{Session,User,Mode,From}}}};
        false->start_join_ready(State,Session,User,Mode,From)
    end.
start_join_ready(State,Session,User,Mode,From) ->
    case map_size(State#state.joining)<32 andalso not maps:is_key(User,State#state.joining) of
        false->{reply,{error,<<"Join storage busy; please rejoin">>},State};
        true->
            Query=yonder_store_pg:player_request(User,yonder_civic_service:spawn_position({State#state.spawn_x,State#state.spawn_y})),
            Context=#{phase=>join,session=>Session,user=>User,mode=>Mode,from=>From,deadline=>erlang:monotonic_time(millisecond)+3000},
            case yonder_commands:request(State#state.commands,Query,Context) of
                {ok,_,Commands}->{noreply,State#state{commands=Commands,joining=(State#state.joining)#{User=>Session}}};
                {error,_,_}->{reply,{error,<<"Recovery storage unavailable; please rejoin">>},State}
            end
    end.
join_loaded(State,Context,{ok,Loaded}) ->
    case is_process_alive(maps:get(session,Context)) of
        false->reject_join(State,Context);
        true->
            Base=yonder_store_pg:accept_player(Loaded),
            wait_join_terrain(State,Context,Base)
    end;
join_loaded(State,Context,Error) -> logger:warning("regional join load failed: ~p",[Error]),reject_join(State,Context).
wait_join_terrain(State,#{user:=User,mode:=Mode}=Context,Base) ->
    Keys=case Mode of immediate->terrain_interest(State,Base); staged->terrain_near(State,Base) end,
    case yonder_store_pg:terrain_request(Keys) of
        false->State#state{terrain_waiting=(State#state.terrain_waiting)#{User=>{Context,Base}}};
        true->
            Now=erlang:system_time(millisecond),
            {Settled,Messages}=plan_player_settlement(Base,Now),
            After=yonder_strength:decay(Settled,Now),
            Plan=settlement_plan(Base,After,Messages),
            case yonder_store_pg:submit_economy(Plan,Context#{kind=>join}) of
                {ok,_}->State#state{joining_pins=(State#state.joining_pins)#{User=>{Context,Base}}};
                {error,_}->reject_join(State,Context)
            end
    end.
reject_join(State,#{user:=User,from:=From}) ->
    gen_server:reply(From,{error,<<"Recovery storage unavailable; please rejoin">>}),
    Rejoins=case maps:take({joining,User},State#state.rejoins) of
        error->State#state.rejoins;
        {{Session,User,Mode,NextFrom},Rest}->self()!{continue_join,Session,User,Mode,NextFrom},Rest
    end,
    State#state{joining_pins=maps:remove(User,State#state.joining_pins),joining=maps:remove(User,State#state.joining),rejoins=Rejoins}.
finish_join(State,#{session:=Session,user:=User,mode:=Mode,from:=From}=Context,Base) ->
    case is_process_alive(Session) of
        false->reject_join(State,Context);
        true->
            {reply,{ok,Id,Player,Snap,Distant,Climate,Chunks,Z},Next}=
                world_call({ready_join,Session,User,Mode,Base},From,State#state{joining_pins=maps:remove(User,State#state.joining_pins),joining=maps:remove(User,State#state.joining)}),
            Reply=case Mode of staged->{ok,Id,Player,Snap,Distant,Climate,Chunks,Z,Next#state.motion};
                immediate->{ok,Id,Player,Snap,Distant,Climate,Chunks,Z} end,
            gen_server:reply(From,Reply),Next
    end.

command_message(Message,State)->
    {Effects,Commands}=yonder_commands:handle(Message,State#state.commands),
    lists:foldl(fun command_effect/2,State#state{commands=Commands},Effects).
command_effect({command_result,#{phase:=document}=Context,Reply},State)->document_loaded(State,Context,Reply);
command_effect({command_result,#{phase:=join}=Context,Reply},State)->join_loaded(State,Context,Reply);
command_effect({retry_command,Token},State)->erlang:send_after(1000,self(),{retry_command,Token}),State;
command_effect({command_result,#{phase:=claim,command:=Command,request:=Request,from:=From},Reply},State)->
    Id=maps:get(actor,Command),Key=command_key(Command),
    case Reply of
        {ok,Status,_} when Status=:=new;Status=:=pending ->
            case yonder_commands:active(State#state.commands,Key) of
                true->gen_server:reply(From,{ok,[command_ack(Command,0)]}),State;
                false->
                    Active=State#state{commands=yonder_commands:activate(State#state.commands,{Key,Command})},
                    case maps:get(Id,State#state.players,#{leaving=>true}) of
                        #{leaving:=true}->fail_command(Active,Command,#{delivery=>call,from=>From,reply=>{error,<<"Session ended">>}});
                        _->
                            put({?MODULE,command},Command),
                            try
                                case handle_call(Request,{self(),{durable_reply,Command,From}},Active) of
                                    {reply,Result,Next}->durable_reply(Next,Command,From,Result);
                                    {noreply,Next}->Next
                                end
                            after erase({?MODULE,command}) end
                    end
            end;
        {ok,Status,_}->
            Code=case Status of completed->1;failed->2;interrupted->3 end,
            gen_server:reply(From,{ok,[command_ack(Command,Code)]}),State;
        {error,Reason}->
            Text=case Reason of revision_conflict-><<"Inventory changed; retry with current revision">>;
                command_id_reused-><<"Command identity reused with different content">>;
                _-><<"Command storage unavailable">> end,
            gen_server:reply(From,{ok,[command_ack(Command,2),{error,Text}]}),State
    end;
command_effect({command_result,#{phase:=finish,command:=Command}=Context,Reply},State)->
    case Reply of
        {ok,Status}->
            Next=State#state{commands=yonder_commands:retire(State#state.commands,command_key(Command))},
            case maps:get(delivery,Context) of
                call->gen_server:reply(maps:get(from,Context),append_ack(maps:get(reply,Context),command_ack(Command,Status))),Next;
                job->
                    Id=maps:get(player,Context),
                    notify_command(Next,Command,Status),
                    finish_job(Next,Id,maps:get(action,Context),1,[{error,maps:get(reason,Context)}]);
                consume->notify_command(Next,Command,Status),finish_consumption(Next,maps:get(context,Context),{error,storage_failed});
                cancel->notify_command(Next,Command,Status),Next
            end;
        {error,_}->
            %% Do not report a definitive command result when its journal
            %% completion has not been verified. Supervised recovery resolves it.
            exit(command_completion_requires_reload)
    end.
command_ack(#{actor:=Id,wire:=Wire},Status)->{command_result,Wire,Status,yonder_store_pg:player_revision(Id)}.
append_ack({ok,Messages},Ack)->{ok,Messages++[Ack]};
append_ack({error,Reason},Ack)->{ok,[{error,Reason},Ack]}.
durable_reply(State,Command,From,{ok,Messages}=Reply)->
    case lists:keymember(action_started,1,Messages) orelse lists:keymember(action_queued,1,Messages) of
        true->gen_server:reply(From,append_ack(Reply,command_ack(Command,0))),State;
        false->
            finish_command(State,Command,1,#{delivery=>call,from=>From,reply=>Reply})
    end;
durable_reply(State,Command,From,{error,_}=Reply)->
    fail_command(State,Command,#{delivery=>call,from=>From,reply=>Reply}).
fail_command(State,Command,Context)->finish_command(State,Command,2,Context).
finish_command(State,Command,Status,Context)->
    {W,G}=yonder_store_pg:world_identity(),
    Query={finish_command,W,G,maps:get(actor,Command),maps:get(id,Command),maps:get(hash,Command),Status},
    case yonder_commands:request(State#state.commands,Query,Context#{phase=>finish,command=>Command}) of
        {ok,_,Next}->State#state{commands=Next};
        {error,_,_}->exit(command_completion_requires_reload)
    end.
complete_command(_Before,Plan,State,Status)->
    case maps:find(command,Plan) of
        error->State;
        {ok,Command}->notify_command(State,Command,Status),
            State#state{commands=yonder_commands:retire(State#state.commands,command_key(Command))}
    end.
interrupt_commands(State,Id)->
    lists:foreach(fun(Cmd)->notify_command(State,Cmd,3) end,yonder_commands:actor(State#state.commands,Id)),
    Next=State#state{commands=yonder_commands:retire_actor(State#state.commands,Id)},
    case maps:get(Id,Next#state.players,none) of
        P when is_map(P)->
            Cleared=P#{action_queue=>[],queue_timer=>none,queue_running=>false},
            notify_owner(Cleared,[queue_message(action_queue,Cleared)]),put_player(Next,Cleared);
        _->Next
    end.
notify_command(State,#{actor:=Id}=Command,Status)->
    case maps:find(Id,State#state.players) of
        {ok,Player}->notify_owner(Player,[command_ack(Command,Status)]);
        error->ok
    end.

decay_now() -> case get({?MODULE,decay_now}) of undefined->erlang:system_time(millisecond); Now->Now end.
preflight({document,Id,_,Target,Aux,_}=Request,From,State,Now)->
    case maps:get(Id,State#state.players,undefined) of
        undefined->ready;
        P->Ground=lists:usort([I||I<-[Target,Aux,maps:get(open_container,P,none)],maps:is_key(I,State#state.items)]),
            preflight_sources([inventory|[{ground,I}||I<-Ground]],Request,From,State,P,Now) end;
preflight({container_command,Id,Op,Cid,_}=Request,From,State,Now) when Op>0 ->
    case maps:get(Id,State#state.players,undefined) of
        undefined->ready;
        P->Parent=case yonder_vessel_cargo:find(world_view(State),Cid) of
                {ok,{Ship,_}}->maps:get(id,Ship);none->Cid end,
            preflight_sources([inventory,{ground,Parent}],Request,From,State,P,Now) end;
preflight({pour_fluid,Id,Source,Target,_}=Request,From,State,Now)->
    case maps:get(Id,State#state.players,undefined) of
        undefined->ready;
        P->Ground=lists:usort([I||I<-[Source,Target],maps:is_key(I,State#state.items)]),
            preflight_sources([inventory|[{ground,I}||I<-Ground]],Request,From,State,P,Now) end;
preflight(Request,From,State,Now) when element(1,Request)=:=trade ->
    case maps:get(element(2,Request),State#state.players,undefined) of
        undefined->ready;P->preflight_source(inventory,Request,From,State,P,Now) end;
preflight({context_act,Id,Act,Wire}=Request,From,State,Now) when Act=:=1121;Act=:=1122;Act=:=1123;Act=:=1128;Act=:=1129 ->
    case maps:get(Id,State#state.players,undefined) of
        undefined->ready;
        P->Target=case yonder_context:decode_target(Wire) of {_,ItemId}->ItemId;_->none end,
            SelectedWater=case maps:get(selected_water,P,none) of {Cid,_}->Cid;_->none end,
            Ground=lists:usort([I||I<-[Target,SelectedWater,maps:get(open_container,P,none)],maps:is_key(I,State#state.items)]),
            preflight_sources([inventory|[{ground,I}||I<-Ground]],Request,From,State,P,Now) end;
preflight({context_act,Id,Act,Wire}=Request,From,State,Now) when Act=:=1;Act=:=2;Act=:=5;Act=:=6;Act=:=920 ->
    case maps:get(Id,State#state.players,undefined) of
        undefined -> ready;
        Player ->
            case yonder_store_pg:pending_player(Id) of
                true -> ready;
                false ->
                    Target=yonder_context:decode_target(Wire),
                    Source=case Target of
                        {inv,_}->inventory;
                        {contained,_}->case maps:get(open_container,Player,none) of
                            none->none;
                            Cid->case yonder_player:item_by_id(Player,Cid) of {ok,_}->inventory; none->{ground,Cid} end
                        end;
                        {item,Item}->{ground,Item};
                        _->none
                    end,
                    preflight_source(Source,Request,From,State,Player,Now)
            end
    end;
preflight(_,_,_,_) -> ready.
preflight_sources([],_,_,_,_,_)->ready;
preflight_sources([Source|Rest],Request,From,State,P,Now)->
    case preflight_source(Source,Request,From,State,P,Now) of
        ready->preflight_sources(Rest,Request,From,State,P,Now);Result->Result end.
preflight_source(inventory,Request,From,State,Player,Now) ->
    {After,Messages}=plan_player_settlement(Player,Now),
    case maps:get(inventory,Player)=:=maps:get(inventory,After) of
        true -> ready;
        false ->
            Plan=(settlement_plan(Player,After,Messages))#{settled_inventory=>true,
                continuation=>{resume,Request,Now}},
            submit_economy(State,Plan,#{kind=>call,from=>From,player=>maps:get(id,Player)})
    end;
preflight_source({ground,Id},Request,From,State,Player,Now) ->
    case maps:get(Id,State#state.items,undefined) of
        undefined -> ready;
        Old -> case settled_ground(Old,Now) of
            unchanged -> ready;
            Next ->
                Context=attach_command(#{kind=>decay,from=>From,request=>Request,now=>Now,player=>maps:get(id,Player)}),
                case yonder_store_pg:submit_decay(Old,Next,Context) of
                    {ok,_}->{noreply,State};
                    {error,_}->{reply,{error,<<"Item storage busy; please try again">>},State}
                end
        end
    end;
preflight_source(_,_,_,_,_,_) -> ready.

world_call(Request,From,State) ->
    case locomotion_blocks(Request,State) of
        true->{reply,{error,<<"You need stable footing first">>},State};
        false->world_call_ready(Request,From,State) end.

locomotion_blocks(Request,State) when is_tuple(Request),tuple_size(Request)>=2 ->
    Physical=case Request of
        {context_act,_,Act,_}->Act=/=0 andalso Act=/=1;
        _->lists:member(element(1,Request),[forage,craft,drop,place,dig,animal_command,combat]) end,
    Physical andalso yonder_locomotion:active(maps:get(element(2,Request),State#state.players,#{}));
locomotion_blocks(_,_) -> false.

world_call_ready({respawn,Id},_From,State)->
    case maps:get(Id,State#state.players,none) of
        #{awaiting_respawn:=true,respawn_confirmed:=true}->{reply,{ok,[]},State};
        #{awaiting_respawn:=true}=P->
            Confirmed=P#{respawn_confirmed=>true},
            {reply,{ok,[]},death_state(do_respawn(put_player(State,Confirmed),Confirmed))};
        _->{reply,{ok,[]},State}
    end;
world_call_ready({combat_status,Id},_From,State)->
    {reply,maps:with([id,combat,equipment,condition,owner_epoch,disconnected_until,x,y],maps:get(Id,State#state.players,#{})),State};
world_call_ready({combat_animal,Id},_From,State)->{reply,maps:get(Id,State#state.items,none),State};
world_call_ready(commit_status,_From,State) ->
    {reply,yonder_store_pg:commit_status(),State};
world_call_ready(checkpoint_status, _From, #state{checkpoints=none}=State) ->
    {reply,disabled,State};
world_call_ready(checkpoint_status, _From, State) ->
    {reply,yonder_live_checkpoints:status(State#state.checkpoints,erlang:monotonic_time(millisecond)),State};
world_call_ready(stream_status, _From, State) ->
    {reply,#{jobs=>yonder_streams:size(State#state.streams),scheduled=>State#state.stream_running},State};
world_call_ready(object_residency_status,_From,State)->{reply,yonder_store_pg:object_status(),State};
world_call_ready(terrain_residency_status,_From,State)->{reply,(yonder_store_pg:terrain_status())#{packed_bytes=>yonder_terrain:bytes(State#state.corners)},State};
world_call_ready(terrain_cache_status, _From, State) ->
    {reply,yonder_cache:status(State#state.terrain_cache),State};
world_call_ready(motion_handle, _From, State) ->
    {reply, State#state.motion, State};
world_call_ready({probe, Nonce}, _From, State) ->
    {reply, {ok, [{probe_reply, Nonce}]}, State};
world_call_ready({session_join, SessionPid, Username}, From, State) ->
    case world_call({join, SessionPid, Username, staged}, From, State) of
        {reply, {ok, Id, Player, Snap, Distant, Climate, Chunks, Z}, Next} ->
            {reply, {ok, Id, Player, Snap, Distant, Climate, Chunks, Z, Next#state.motion}, Next};
        Other -> Other
    end;
world_call_ready({join, SessionPid, Username}, From, State) ->
    world_call({join,SessionPid,Username,immediate},From,State);
world_call_ready({join, SessionPid, Username, Mode}, From, State) ->
    case maps:is_key(Username, State#state.names) of
        true ->
            Id=maps:get(Username,State#state.names),
            Existing=maps:get(Id,State#state.players),
            case maps:is_key(disconnected_until,Existing) andalso not player_storage_busy(State,Id) of
                true->OldSid=maps:get(session,Existing),
                    world_call({ready_join,SessionPid,Username,Mode,maps:without([disconnected_until,combat_input_seq],Existing)},From,
                        State#state{sessions=maps:remove(OldSid,State#state.sessions)});
                false->case {maps:get(leaving,maps:get(Id,State#state.players),false),maps:is_key(Id,State#state.rejoins),map_size(State#state.rejoins)<64} of
                {true,false,true}->
                    {noreply,State#state{rejoins=(State#state.rejoins)#{Id=>{SessionPid,Username,Mode,From}}}};
                _->{reply, {error, <<"Already online">>}, State}
            end end;
        false ->
            start_join(State,SessionPid,Username,Mode,From)
    end;
world_call_ready({ready_join,SessionPid,Username,Mode,Base1},_From,State) ->
            Id=maps:get(entity_id,Base1),
            Base0=case ets:take(yonder_combat_handoffs,Id) of
                [{Id,SessionPid,Epoch,Until,{C,Life}}]->
                    case Epoch+1=:=maps:get(owner_epoch,Base1) andalso Until>combat_now() of true->Base1#{combat=>C,combat_life=>Life};false->Base1 end;
                _->Base1 end,
            {Bx, By} = yonder_map:clamp_pos(
                maps:get(x, Base0), maps:get(y, Base0),
                State#state.width, State#state.height
            ),
            Base = case yonder_locomotion:active(Base0) of
                true->Base0#{x:=Bx,y:=By};
                false->yonder_mining:move(world_view(State),Base0#{x := Bx, y := By},Bx,By,erlang:system_time(millisecond)) end,
            Pos = {maps:get(x, Base), maps:get(y, Base)},
            %% Explicit v2 avoids OTP 27's bulky legacy sets in hot player state.
            Wanted = sets:from_list(yonder_map:interest_chunks(
                maps:get(x, Base), maps:get(y, Base),
                State#state.width, State#state.height
            ),[{version,2}]),
            NearbyIds = [Other || Other<-nearby_player_ids(State, Pos, undefined),yonder_mining:items_reachable(world_view(State),Base,yonder_router:public(Other))],
            StateSettled = case Mode of
                staged -> State;
                immediate -> lists:foldl(fun(C,St)->settle_chunk_items(St,C) end,
                    State,sets:to_list(Wanted))
            end,
            Player0 = Base#{
                id => Id,
                combat_life => maps:get(combat_life,Base,maps:get(owner_epoch,Base)),
                command_revision_floor => yonder_store_pg:player_revision(Id),
                session => SessionPid,
                username => Username,
                chunks => Wanted,
                streaming => Mode =:= staged,
                stream_ready => false,
                lock_blocked => undefined,
                seen => sets:from_list(NearbyIds,[{version,2}]),
                open_container => none
            },
            erlang:monitor(process, SessionPid),
            NearbyPubs = [public_with_z(StateSettled, Oid) || Oid <- NearbyIds],
            Snap = snapshot(StateSettled, NearbyPubs),
            {Distant1,Chunks,StateChunks} = case Mode of
                staged -> {deferred,[],StateSettled};
                immediate ->
                    {InitialChunks,St} = lists:mapfoldl(fun(C,A)->chunk_msg(A,C) end,
                        StateSettled,prioritise_chunks(sets:to_list(Wanted),Pos)),
                    {distant_msg(StateSettled),InitialChunks,St}
            end,
            Z = yonder_player:z(
                Player0, StateSettled#state.corners, StateSettled#state.width,
                StateSettled#state.height
            ),
            Climate = yonder_climate:msg(StateSettled#state.climate),
            {PJoin, _} = touch_condition(StateSettled, Player0, fun(C) -> C end),
            %% Establish visibility/subscriptions at admission, before later
            %% internal-only player updates can skip redundant publication.
            yonder_router:publish(PJoin,Z),
            State1 = StateChunks#state{
                players = (StateSettled#state.players)#{Id => PJoin},
                chunk_viewers = yonder_viewers:update_set(StateSettled#state.chunk_viewers,
                    Id,sets:new([{version,2}]),Wanted),
                names = (StateSettled#state.names)#{Username => Id},
                sessions = (StateSettled#state.sessions)#{SessionPid => Id},
                aoi = yonder_aoi:insert(
                    StateSettled#state.aoi, Id, maps:get(x, PJoin), maps:get(y, PJoin)
                )
            },
            Resume=combat_state(PJoin),
            Q=case maps:get(phase,Resume) of idle->State1#state.combat_queue;
                _->yonder_combat_queue:put(State1#state.combat_queue,Id,max(combat_now(),maps:get(due,Resume)),maps:get(sequence,Resume)) end,
            {State1b, PJoin1} = schedule_followup(State1#state{combat_queue=Q}, PJoin),
            JoinMsg = {player_joined, Id, maps:get(x, PJoin1), maps:get(y, PJoin1),
                       Z, maps:get(yaw, PJoin1), Username},
            State2 = lists:foldl(
                fun(Oid, Acc) ->
                    case maps:get(Oid,Acc#state.players,undefined) of
                        undefined->Acc;
                        Other->yonder_session:push(maps:get(session,Other),JoinMsg),
                            Seen1=sets:add_element(Id,maps:get(seen,Other,sets:new([{version,2}]))),
                            put_player(Acc,Other#{seen:=Seen1})
                    end
                end,
                State1b#state{locomotion_active=(State1b#state.locomotion_active)#{Id=>true}},
                NearbyIds
            ),
            {reply, {ok, Id, PJoin1#{simulation_owner=>self(),command_scope=>yonder_store_pg:world_identity(),entity_revision=>yonder_store_pg:player_revision(Id)}, Snap, Distant1, Climate, Chunks, Z}, State2}
            ;
world_call_ready({forage, PlayerId}, _From, State) ->
    with_player(State, PlayerId, fun(Player) -> do_forage(State, Player) end);
world_call_ready({chat, PlayerId, Text}, _From, State) ->
    with_player(State, PlayerId, fun(Player) -> do_chat(State, Player, Text) end);
world_call_ready({craft, PlayerId}, _From, State) ->
    with_player(State, PlayerId, fun(Player) ->
        reject_if_busy(State, Player, fun() -> do_craft(State, Player) end)
    end);
world_call_ready({drop, PlayerId}, _From, State) ->
    with_player(State, PlayerId, fun(Player) ->
        reject_if_busy(State, Player, fun() -> do_drop(State, Player) end)
    end);
world_call_ready({place, PlayerId, Edge}, _From, State) ->
    with_player(State, PlayerId, fun(Player) ->
        reject_if_busy(State, Player, fun() -> do_place(State, Player, Edge) end)
    end);
world_call_ready({dig, PlayerId}, _From, State) ->
    with_player(State, PlayerId, fun(Player) ->
        reject_if_busy(State, Player, fun() -> do_dig(State, Player) end)
    end);
world_call_ready({select, PlayerId, Slot}, _From, State) ->
    with_player(State, PlayerId, fun(Player) ->
        P1 = yonder_player:select(Player, Slot),
        pack_job(commit_economy(State,yonder_economy:plan(Player,P1,[{inventory,P1}])))
    end);
world_call_ready({animal_command,PlayerId,Op,Id,Mate,Name},_From,State)->
    with_player(State,PlayerId,fun(P)->reject_if_busy(State,P,fun()->
        case yonder_animal_actions:plan(world_view(State),P,Op,Id,Mate,Name,erlang:system_time(millisecond),fun animal_allocate/1) of
            {ok,Plan}->commit_economy(State,Plan);{error,E}->{reply,{error,E},State} end end) end);
world_call_ready({combat,Id,Op,_Seq,Target}=Request,From,State)->
    with_player(State,Id,fun(P)->
        C=combat_state(P),Delay=maps:get(ready_at,C)-combat_now(),
        case Delay>0 of
            true->erlang:send_after(Delay,self(),{after_storage,Id,maps:get(session,P),Request,From,get({?MODULE,command})}),
                {noreply,put_player(State,P#{combat=>C#{equipping=>true}})};
            false->combat_equip(State,P,Op,Target) end end);
world_call_ready({trade,Id,Op,Tid,Rev,Item,Qty},_From,State)->
    with_player(State,Id,fun(P)->{reply,yonder_trade:command(P,Op,Tid,Rev,Item,Qty),State} end);
world_call_ready({container_command,Id,0,Cid,_},_From,State)->
    with_player(State,Id,fun(P)->
        case maps:get(open_container,P,none) of
            Cid->{Next,_}=close_player_container(State,P,Cid),{reply,{ok,[]},Next};
            _->{reply,{ok,[]},State} end end);
world_call_ready({container_command,Id,Op,Cid,Item},_From,State)->
    with_player(State,Id,fun(P)->reject_if_busy(State,P,fun()->
        case maps:get(open_container,P,none)=:=Cid of
            false->{reply,{error,<<"Open that container first">>},State};
            true->case Op of
                1->case yonder_container:store(world_view(State),P,Cid,Item,decay_now()) of
                    {ok,Plan}->commit_economy(State,Plan);
                    {error,E}->{reply,{error,E},State} end;
                2->do_take_contained(State,P,Item)
            end
        end end) end);
world_call_ready({pour_fluid,Id,Source,Target,Type},_From,State)->
    with_player(State,Id,fun(P)->reject_if_busy(State,P,fun()->
        case yonder_fluids:plan(world_view(State),P,Source,Target,Type,fun yonder_store_pg:next_item_id/0,erlang:system_time(millisecond)) of
            {ok,Plan}->commit_economy(State,Plan);
            {error,E}->{reply,{error,E},State} end end) end);
world_call_ready({document,Id,Op,Target,Arg,Text},From,State)->
    with_player(State,Id,fun(P)->document_request(State,P,Op,Target,Arg,Text,From) end);
world_call_ready({civic,Id,Op,Target,Arg,Text},_From,State)->
    with_player(State,Id,fun(P)->case Op of
      0->{reply,{ok,[yonder_civic_service:view(P,world_view(State),Target)]},State};
      24->case maps:get(Target,State#state.items,none) of
        #{type:=market_stall}=I->{reply,{ok,[{log,yonder_civic_actions:market_view(I)}]},State};
        _->{reply,{ok,[yonder_civic_service:view(P,world_view(State))]},State} end;
      _->case yonder_civic_actions:plan(world_view(State),P,Op,Target,Arg,Text,erlang:system_time(millisecond)) of
        {ok,Plan}->commit_economy(State,Plan);{error,E}->{reply,{error,E},State} end end end);
world_call_ready({context_query, PlayerId, Token, Wire}, _From, State) ->
    with_player(State, PlayerId, fun(Player) ->
        Target = yonder_context:decode_target(Wire),
        Acts = yonder_document_actions:actions(world_view(State),Player,Target) ++ yonder_context:actions(world_view(State), Player, Target) ++ yonder_expansion:actions(world_view(State),Player,Target) ++ yonder_animal_actions:actions(world_view(State),Player,Target) ++ yonder_vessel_actions:actions(world_view(State),Player,Target),
        {reply, {ok, [{context_menu, Token, Acts}]}, State}
    end);
world_call_ready({context_act, PlayerId, Act, Wire}, _From, State) ->
    with_player(State, PlayerId, fun(Player) ->
        Target = yonder_context:decode_target(Wire),
        case Act=:=0 orelse (Act=:=743 andalso is_tuple(Target) andalso element(1,Target)=:=player) orelse yonder_context:can_examine(world_view(State),Player,Target) of
            true->do_context_act(State, Player, Act, Target);
            false->{reply,{error,<<"Too far away or on another floor">>},State} end
    end);
world_call_ready({enclosed, Tx, Ty}, _From, State) ->
    {reply, yonder_map:is_enclosed(
        State#state.walls, Tx, Ty, State#state.width, State#state.height,
        fun(X,Y)->yonder_store_pg:terrain_request(terrain_seams(State,[{X div 32,Y div 32}])) end
    ), State};
world_call_ready({give, Username, Type, Quality, Weight}, _From, State) ->
    Item = yonder_item:new(yonder_store:next_item_id(), Type, Quality, Weight),
    case lookup_named(State,Username) of
        {error,Reason} -> {reply,{error,Reason},State};
        {offline,P0} ->
            P1 = yonder_player:add_item(P0, Item),
            case yonder_player:save(P1) of
                ok -> {reply,{ok,offline,Item},State};
                {error,Reason} -> {reply,{error,Reason},State}
            end;
        {online,Player} ->
            P1 = yonder_player:add_item(Player, Item),
            Text = iolist_to_binary(
                io_lib:format(
                    "You are given a ~s, QL ~.1f, ~.2f kg.",
                    [yonder_item:display_name(Item), maps:get(quality, Item),
                     yonder_item:weight(Item)]
                )
            ),
            Plan=yonder_economy:plan(Player,P1,[{inventory,P1},{log,Text}]),
            commit_economy(State,Plan#{continuation=>{give,Item}})
    end;
world_call_ready({hurt, Username, Part, Amount, Type}, _From, State) ->
    debug_hurt(State, Username, Part, Amount, Type);
world_call_ready({set_condition, Username, Key, Value}, _From, State) ->
    debug_set_condition(State, Username, Key, Value);
world_call_ready({kill, Username}, _From, State) ->
    debug_kill(State, Username);
world_call_ready({set_hour, Hour}, _From, State) ->
    Clim = yonder_climate:set_hour(State#state.climate, Hour),
    {reply, ok, publish_climate(State, Clim)};
world_call_ready({set_date, Year, Month, Day}, _From, State) ->
    Clim = yonder_climate:set_date(State#state.climate, Year, Month, Day),
    {reply, yonder_climate:calendar(Clim), publish_climate(State, Clim)};
world_call_ready({set_moon, Spec}, _From, State) ->
    Clim = yonder_climate:set_moon(State#state.climate, Spec),
    {reply, yonder_climate:calendar(Clim), publish_climate(State, Clim)};
world_call_ready({set_weather, Kind, Intensity}, _From, State) ->
    Clim = yonder_climate:set_weather(State#state.climate, Kind, Intensity),
    {reply, ok, publish_climate(State, Clim)};
world_call_ready({put_weather, Username, Kind, Radius, Intensity}, _From, State) ->
    {X, Y} = debug_player_xy(State, Username),
    Clim = yonder_climate:put_front(State#state.climate, Kind, X, Y, Radius, Intensity),
    {reply, {ok, X, Y, Radius, Intensity}, publish_climate(State, Clim)};
world_call_ready(_Req, _From, State) ->
    {reply, {error, unknown}, State}.

handle_cast({resume_handoff,Id,Sid,SourceAck,Latest,Stream},State)->
    case maps:get(Id,State#state.players,none) of
        #{session:=Sid}=P->
            Current=maps:get(acked_seq,P,none),
            Ack=case SourceAck of none->Current; _->case yonder_motion:newer(SourceAck,Current) of true->SourceAck; false->Current end end,
            %% A newly received input may reach ETS before this cast. Preserve
            %% that slot and any acknowledgement the destination already sent.
            case Latest of
                {Seq,Yaw,Fwd,Strafe,At}->
                    Existing=case ets:lookup(State#state.motion,Id) of [{Id,_,E,_,_,_,_}]->E; []->none end,
                    case yonder_motion:newer(Seq,Existing) andalso
                        (Ack=:=none orelse Seq=:=Ack orelse yonder_motion:newer(Seq,Ack)) of
                        true->yonder_motion:submit(State#state.motion,Id,Sid,Seq,Yaw,Fwd,Strafe,At); false->ok end;
                none->ok end,
            {Have,Pending,Revision,DistantRevision,SourceSeen}=Stream,
            Wanted=prioritise_chunks(sets:to_list(maps:get(chunks,P)),{maps:get(x,P),maps:get(y,P)}),
            [yonder_session:push(Sid,{chunk_unload,X,Y}) || {X,Y}<-Have--Wanted],
            Streams=case yonder_router:content_revision()=:=Revision of
                true->yonder_streams:resume(State#state.streams,Id,Wanted,Have,Pending);
                false->yonder_streams:start(State#state.streams,Id,Wanted)
            end,
            %% Handoffs retain the client scene; the admission snapshot was not
            %% sent. Reconcile removals and replay actor introductions through
            %% the ordered outbox, including crew removed by the old region.
            Known=sets:union(SourceSeen,maps:get(seen,P,sets:new([{version,2}]))),
            Next=put_player(State,P#{acked_seq=>Ack,stream_ready:=true,distant_revision=>DistantRevision,
                seen=>Known,replica_sent=>#{}}),
            {noreply,kick_stream(observer_poses(Id,Next#state{streams=Streams},true))};
        _->{noreply,State}
    end;
handle_cast({stream_ready,Id,Sid}, State) ->
    case maps:get(Id,State#state.players,undefined) of
        #{session:=Sid,leaving:=true} -> {noreply,State};
        #{session:=Sid,streaming:=true,stream_ready:=false}=Player ->
            Chunks = prioritise_chunks(sets:to_list(maps:get(chunks,Player)),
                {maps:get(x,Player),maps:get(y,Player)}),
            Next = put_player(State,Player#{stream_ready:=true}),
            {noreply,kick_stream(Next#state{
                streams=yonder_streams:start(Next#state.streams,Id,Chunks)})};
        _ -> {noreply,State}
    end;
handle_cast({combat_input,Id,Session,Op,Seq,Target},State)->
    case maps:get(Id,State#state.players,none) of
        #{session:=Session}=P->case yonder_motion:newer(Seq,maps:get(combat_input_seq,P,none)) andalso
                not maps:is_key(handoff,P) andalso not maps:is_key(pending_death,P) andalso not maps:get(leaving,P,false) andalso
                (Op=:=0 orelse not yonder_locomotion:active(P)) of
            true->P1=P#{combat_input_seq=>Seq},S=put_player(State,P1),
                {reply,Reply,Next}=combat_control(S,P1,Op,Target),
                case Reply of {error,E}->notify_owner(P,[{error,E}]);_->ok end,{noreply,Next};
            false->{noreply,State} end;
        _->{noreply,State} end;
handle_cast({leave, PlayerId}, State) ->
    {noreply, combat_disconnect(State, PlayerId)};
%% Debug/probe API; TCP sessions replace ETS slots directly and never cast per packet.
handle_cast({move, Id, Yaw, Fwd, Strafe}, State) ->
    case maps:get(Id, State#state.players, undefined) of
        #{session := Session} ->
            Seq = erlang:unique_integer([positive]) band 16#ffffffff,
            yonder_motion:submit(State#state.motion, Id, Session, Seq, Yaw, Fwd, Strafe,
                                 erlang:monotonic_time(microsecond));
        _ -> ok
    end,
    {noreply, State};
handle_cast({metrics_probe, Pid, Ref, Sent}, State) ->
    Pid ! {metrics_probe, Ref, Sent},
    {noreply, State};
handle_cast(_Msg, State) ->
    {noreply, State}.

handle_info({trade_prepare,T,Id},State)->{noreply,trade_prepare(State,T,Id)};
handle_info({trade_exchange,Source,T,P,Rows},State)->{noreply,trade_exchange(State,Source,T,P,Rows)};
handle_info({trade_result,Tid,Result},State)->{noreply,trade_result(State,Tid,Result)};
handle_info({pvp_request,Source,Ref,P,C,Rows},State)->
    {noreply,combat_pvp_request(State,Source,Ref,P,C,Rows)};
handle_info({pvp_result,Ref,Result},State)->
    {noreply,combat_pvp_result(State,Ref,Result)};
handle_info({'DOWN',Monitor,process,_,_}=Message,State)->
    case lists:any(fun(E)->maps:get(monitor,E,none)=:=Monitor end,maps:values(State#state.combat_pending)++maps:values(State#state.trade_pending)) of
        true->exit(combat_owner_lost);
        false->handle_ready_info(Message,State) end;
handle_info({after_storage,Id,Session,Request,From,Command}=Message,State)->
    case maps:get(Id,State#state.players,none) of
        #{session:=Session}=Player ->
            case {maps:get(leaving,Player,false) orelse not is_process_alive(Session),
                    player_storage_busy(State,Id)} of
                {true,_}->gen_server:reply(From,{error,<<"Session ended">>}),{noreply,State};
                {false,true}->erlang:send_after(20,self(),Message),{noreply,State};
                {false,false}->
                    with_command(#{command=>Command},fun()->
                        {noreply,resumed_call(handle_unblocked_call(Request,From,State),From)} end)
            end;
        _->gen_server:reply(From,{error,<<"Session ended">>}),{noreply,State}
    end;
handle_info({action_complete,Id,Seq}=Message,State)->
    case maps:get(Id,State#state.players,none) of
        #{session:=Session,busy:=#{seq:=Seq}} ->
            case player_storage_busy(State,Id) of
                true->erlang:send_after(20,self(),{after_storage_action,Id,Session,Seq}),{noreply,State};
                false->handle_ready_info(Message,State)
            end;
        _->{noreply,State}
    end;
handle_info({after_storage_action,Id,Session,Seq},State)->
    case maps:get(Id,State#state.players,none) of
        #{session:=Session}->handle_info({action_complete,Id,Seq},State);
        _->{noreply,State}
    end;
handle_info({yonder_db,_,{error,stale_region_owner}},_State) ->
    exit(storage_region_owner_replaced);
handle_info(Message,State) -> handle_ready_info(Message,State).
handle_ready_info(Message,State) ->
    Id=case Message of {action_complete,I,_}->I; {condition_tick,I}->I;
        {handoff_ready,I,_,_}->I; {handoff_drain,I,_}->I; _->none end,
    case maps:get(Id,State#state.players,none) of
        P when is_map(P)->case yonder_store_pg:terrain_request(terrain_near(State,P)) of
            false->erlang:send_after(20,self(),Message),{noreply,State};
            true->world_info(Message,State) end;
        _->world_info(Message,State)
    end.

world_info({drain_queue,Id,Token},State)->
    {noreply,drain_queue(State,Id,Token)};
world_info({{queue_reply,Id},Reply},State)->
    case maps:get(Id,State#state.players,none) of
        P when is_map(P)->
            Msgs=case Reply of {ok,M}->M; {error,E}->[{error,E}] end,
            notify_owner(P,Msgs),
            {noreply,arm_queue(put_player(State,P#{queue_running=>false}),Id)};
        _->{noreply,State}
    end;
world_info({{durable_reply,Command,From},Reply},State) ->
    {noreply,durable_reply(State,Command,From,Reply)};
world_info({retry_command,Token},State) ->
    case yonder_commands:retry(Token,State#state.commands) of
        {ok,Next}->{noreply,State#state{commands=Next}};
        {error,_,_}->erlang:send_after(1000,self(),{retry_command,Token}),{noreply,State}
    end;
world_info({continue_join,Session,User,Mode,From},State) ->
    case is_process_alive(Session) of
        false->{noreply,State};
        true->
            Request=case Mode of staged->{session_join,Session,User}; _->{join,Session,User} end,
            {noreply,resumed_call(handle_local_call(Request,From,State),From)}
    end;
world_info({handoff_ready,Id,Sid,Ticket},State)->
    case maps:get(Id,State#state.players,none) of
        #{session:=Sid,handoff:={Ticket,waiting}}=P->
            {reply,{ok,Msgs},Next}=stop_action(State,P),notify_owner(P,Msgs),
            self()!{handoff_drain,Id,Ticket},
            {noreply,put_player(Next,(maps:get(Id,Next#state.players))#{handoff=>{Ticket,draining}})};
        _->{noreply,State}
    end;
world_info({handoff_drain,Id,Ticket},State)->
    case maps:get(Id,State#state.players,none) of
        #{ship_id:=Ship,handoff:={Ticket,draining}} when is_map_key(Ship,State#state.vessel_handoffs)->
            {noreply,vessel_handoff_drain(State,Ship)};
        #{handoff:={Ticket,draining}}=P->
            case yonder_store_pg:pending_player(Id) orelse yonder_commands:pending_actor(State#state.commands,Id) of
                true->erlang:send_after(20,self(),{handoff_drain,Id,Ticket}),{noreply,State};
                false->
                    cancel_condition_timer(P),
                    {Advanced,_,_}=advance_condition(State,P,fun(C)->yonder_condition:set_blocked(C,false) end),
                    Saved=Advanced#{busy=>none,condition_timer=>none,handoff=>{Ticket,committing}},
                    Plan=yonder_economy:plan(Saved,Saved,[]),
                    case yonder_store_pg:submit_economy(Plan,#{kind=>handoff,player=>Id,ticket=>Ticket}) of
                        {ok,_}->{noreply,put_player(State,Saved)};
                        {error,_}->erlang:send_after(20,self(),{handoff_drain,Id,Ticket}),{noreply,State}
                    end
            end;
        _->{noreply,State}
    end;
world_info({retry_logout,Id,Session},State) ->
    case maps:get(Id,State#state.players,none) of
        #{session:=Session}->{noreply,do_leave(State,Id)};
        _->{noreply,State}
    end;
world_info(checkpoint_tick, #state{checkpoints=none}=State) -> {noreply,State};
world_info(checkpoint_tick, State) ->
    CP = yonder_live_checkpoints:tick(State#state.checkpoints,State#state.players,
        erlang:monotonic_time(millisecond)),
    erlang:send_after(250,self(),checkpoint_tick),
    {noreply,State#state{checkpoints=CP}};
world_info({yonder_db,_,_}=Reply,State) ->
    {noreply,command_message(Reply,commit_message(Reply,checkpoint_message(Reply,State)))};
world_info({yonder_cache,_,_}=Message,State) ->
    Next=case yonder_store_pg:terrain_message(Message) of
        {loaded,X,Y,Chunk}->
            Age=State#state.terrain_clock+1,
            Loaded = State#state{corners=yonder_terrain:install(State#state.corners,X,Y,Chunk),terrain_clock=Age,
                terrain_age=gb_trees:insert(Age,{X,Y},State#state.terrain_age)},
            refresh_terrain_chunk_players(Loaded,{X,Y});
        _->State
    end,
    {noreply,object_loaded(Message,Next)};
world_info(residency_tick,State)->
    %% Join recovery rows remain pinned between their asynchronous stages.
    Joining=[maps:get(entity_id,P) || {_,P}<-maps:values(maps:merge(State#state.terrain_waiting,State#state.joining_pins))],
    yonder_store_pg:prune_rows(maps:from_keys(maps:keys(State#state.players)++Joining,true)),
    erlang:send_after(100,self(),residency_tick),{noreply,State};
world_info(terrain_tick,State) ->
    erlang:send_after(20,self(),terrain_tick),
    {noreply,object_tick(terrain_tick(refresh_replicas(State)))};
world_info(stream_chunk, State) ->
    {noreply,stream_one(State#state{stream_running=false})};
world_info({expansion_wake,X,Y,Id},State) ->
    case get({expansion_wake,Id}) of
        true->{noreply,State};
        _->put({expansion_wake,Id},true),yonder_store_pg:request_objects({X,Y}),
           erlang:send_after(100,self(),{expansion_settle,Id,50}),{noreply,State}
    end;
world_info({expansion_settle,Id,N},State) ->
    case maps:find(Id,State#state.items) of
        {ok,I}->erase({expansion_wake,Id}),Now=erlang:system_time(millisecond),
            New=case yonder_item:settle(I,Now) of {ok,O}->O;{scrap,O}->O;gone->gone end,
            _=yonder_store_pg:submit_decay(I,New,#{kind=>decay}),{noreply,State};
        error when N>0->erlang:send_after(100,self(),{expansion_settle,Id,N-1}),{noreply,State};
        _->erase({expansion_wake,Id}),{noreply,State}
    end;
world_info(region_retire_tick,State)->
    erlang:send_after(5000,self(),region_retire_tick),
    Now=erlang:monotonic_time(millisecond),
    case region_idle(State) of
        false->{noreply,State#state{idle_since=undefined}};
        true when State#state.idle_since=:=undefined->{noreply,State#state{idle_since=Now}};
        true->case Now-State#state.idle_since>=yonder_animal:cfg(retire_ms) of
            true->{Region,Token}=get(yonder_region_identity),
                yonder_router!{retire_region,Region,self(),Token};false->ok end,
            {noreply,State}
    end;
world_info({retire_probe,Region,Token},State)->
    Ready=region_idle(State),
    yonder_router!{retire_ready,Region,self(),Token,Ready},
    {noreply,State#state{retiring=Ready}};
world_info({combat_snapshot,Sid,Id},State)->
    case maps:get(Id,State#state.players,none) of P when is_map(P)->yonder_session:push(Sid,combat_message(P)),yonder_session:push(Sid,yonder_equipment:message(P));_->ok end,{noreply,State};
world_info({combat_logout,Id,Until},State)->
    case maps:get(Id,State#state.players,none) of
        #{disconnected_until:=Until}->{noreply,do_leave(State,Id)};_->{noreply,State} end;
world_info(combat_tick,State)->
    Started=combat_now(),Next=combat_tick(State),
    erlang:send_after(max(1,round(yonder_combat:cfg(tick_ms))-(combat_now()-Started)),self(),combat_tick),{noreply,Next};
world_info(animal_tick,#state{retiring=true}=State)->{noreply,State};
world_info(expansion_tick,#state{retiring=true}=State)->{noreply,State};
world_info(animal_tick,State)->
    Start=erlang:monotonic_time(microsecond),
    {Ids,Cursor}=yonder_animal_sim:slice(State#state.animal_index,State#state.animal_cursor,yonder_animal:cfg(ai_budget)),
    put(animal_move_batch,[]),
    Next=lists:foldl(fun animal_step/2,State#state{animal_cursor=Cursor},Ids),
    case [Pair||{Old,_}=Pair<-erase(animal_move_batch),not yonder_store_pg:pending_player(maps:get(id,Old))] of
        []->ok;Pairs->_=yonder_store_pg:submit_animals(Pairs) end,
    Elapsed=erlang:monotonic_time(microsecond)-Start,
    yonder_metrics:observe(animal_tick,Elapsed),
    %% Include slice work in the 50 ms cadence. Never enqueue catch-up ticks.
    erlang:send_after(max(1,50-Elapsed div 1000),self(),animal_tick),{noreply,Next};
world_info(expansion_tick, State) ->
    Now=erlang:system_time(millisecond),
    Candidates=[I || I<-maps:values(State#state.items),
        case maps:get(type,I) of
            T when T=:=rabbit;T=:=deer->false;
            _->case maps:is_key(crop,I) of
                true->maps:get(crop_damage,I,100)<100 andalso Now-maps:get(crop_at,I,0)>=3600000;
                false->(yonder_decay:structural(I) andalso Now-yonder_item:last_decay_ms(I)>=3600000) orelse (maps:get(lit,I,false) orelse maps:get(render_temperature,I,maps:get(temperature,I,20.0))>20.0)
                    andalso Now-maps:get(thermal_tick,I,maps:get(heat_tick,I,maps:get(heat_at,I,0)))>=30000
            end
        end],
    lists:foreach(fun(I)->N=case yonder_item:settle(I,Now) of {ok,O}->O;{scrap,O}->O;gone->gone end,case N=:=I of true->ok;false->_=yonder_store_pg:submit_decay(I,N,#{kind=>decay}) end end,lists:sublist(lists:sort(fun(A,B)->maps:get(thermal_tick,A,maps:get(heat_tick,A,maps:get(crop_at,A,maps:get(wander_at,A,yonder_item:last_decay_ms(A)))))=<maps:get(thermal_tick,B,maps:get(heat_tick,B,maps:get(crop_at,B,maps:get(wander_at,B,yonder_item:last_decay_ms(B))))) end,Candidates),8)),
    erlang:send_after(1000,self(),expansion_tick),{noreply,State};
world_info(expire_forage, State) ->
    Now = erlang:system_time(millisecond),
    Expired = yonder_expiry:due(State#state.forage_expiry, Now, 128),
    case yonder_store_pg:submit_expiry(Expired,Now) of
        ok -> ok;
        {error,_} -> retry_expiry(State,maps:with(Expired,State#state.forage_until))
    end,
    erlang:send_after(1000,self(),expire_forage),
    {noreply,State};

world_info(pose_tick, State) ->
    Next=case State#state.pose_work of
        []->publish_slice(State#state{pose_work=maps:keys(State#state.players),pose_far=not State#state.pose_far});
        _->State
    end,
    erlang:send_after(100,self(),pose_tick),{noreply,Next};
world_info(continue_poses, State) ->
    {noreply,publish_slice(State)};
world_info(motion_tick, State) ->
    Now = erlang:monotonic_time(microsecond),
    Start = max(State#state.motion_tick_us, Now-100000),
    StateMoved = yonder_condition:with_config(fun()->
        Entries=ets:tab2list(State#state.motion),
        Inputs=maps:from_list([{element(1,E),true} || E<-Entries]),
        Active=maps:keys(State#state.locomotion_active),
        Moved=lists:foldl(fun(Entry, Acc) -> motion_step(Entry, Start, Now, Acc) end,State,Entries),
        lists:foldl(fun(Id,Acc)->case maps:is_key(Id,Inputs) of
            true->Acc;false->autonomous_motion(Acc,Id,Start,Now) end end,Moved,Active) end),
    State1 = vessel_tick(StateMoved,Start,Now),
    yonder_metrics:observe(motion_tick, erlang:monotonic_time(microsecond)-Now),
    erlang:send_after(max(1, 50-(erlang:monotonic_time(microsecond)-Now) div 1000),
                      self(), motion_tick),
    {noreply, State1#state{motion_tick_us = Now}};
world_info({retry_commit,Token},State) ->
    case yonder_store_pg:retry_commit(Token) of
        ok -> ok;
        {error,not_retryable} -> ok;
        {error,_} -> erlang:send_after(1000,self(),{retry_commit,Token})
    end,
    {noreply,State};
world_info({'DOWN', _Ref, process, Pid, _Reason}=Message, State) ->
    Next=command_message(Message,commit_message(Message,checkpoint_message(Message,State))),
    {noreply, combat_disconnect(Next, maps:get(Pid, Next#state.sessions, undefined))};
world_info({action_complete, PlayerId, Seq}, State) ->
    {noreply, complete_action(State, PlayerId, Seq)};
world_info({condition_tick, PlayerId}, State) ->
    case maps:get(PlayerId,State#state.players,none) of
        #{handoff:={_,committing}}->{noreply,State};
        _->{noreply,maybe_handoff_if_present(do_condition_tick(State,PlayerId),PlayerId)} end;
world_info({regional_climate,Clim,tick},State)->
    broadcast_all(State,yonder_climate:msg(Clim)),{noreply,State#state{climate=Clim}};
world_info({regional_climate,Clim,debug},State)->{noreply,apply_climate(State,Clim)};
world_info(_Info, State) ->
    {noreply, State}.

terminate(_Reason, _State) ->
    ok.

code_change(_Old, State, _Extra) ->
    {ok, State}.

checkpoint_message(_Message,#state{checkpoints=none}=State) -> State;
checkpoint_message(Message,State) ->
    State#state{checkpoints=yonder_live_checkpoints:handle(Message,State#state.checkpoints,
        erlang:monotonic_time(millisecond))}.

step_move_ready(State, PlayerId, Yaw, Fwd, Strafe, Dt) ->
    Ready=case maps:is_key(PlayerId,State#state.locomotion_active) of
        true->State#state{locomotion_active=maps:remove(PlayerId,State#state.locomotion_active)};false->State end,
    Next=step_move_ready_body(Ready,PlayerId,Yaw,Fwd,Strafe,Dt),
    case maps:get(PlayerId,Next#state.players,none) of
        #{pending_death:=true}->Next;
        P when is_map(P)->case yonder_condition:is_dead(maps:get(condition,P)) of
            true->death_state(do_respawn(Next,P));false->Next end;
        _->Next end.

step_move_ready_body(State, PlayerId, Yaw, Fwd, Strafe, Dt) ->
    case maps:get(PlayerId, State#state.players, undefined) of
        undefined ->
            State;
        #{leaving:=true} -> State;
        #{pending_death:=true} -> State;
        #{ship_id:=Ship}=Player when Ship=/=0 -> vessel_player_move(State,Player,Yaw,Fwd,Strafe,Dt);
        Player ->
            {PAdv, OldC} = touch_condition(State, Player, fun(C) -> C end),
            case maps:get(pending_death,PAdv,false) orelse yonder_condition:is_dead(maps:get(condition, PAdv, #{})) of
                true ->
                    death_state(do_respawn(State,PAdv));
                false ->
                    X0 = maps:get(x, PAdv),
                    Y0 = maps:get(y, PAdv),
                    MovedP = apply_move(PAdv, Yaw, Fwd, Strafe, State, Dt),
                    DX=maps:get(x,MovedP)-X0,DY=maps:get(y,MovedP)-Y0,
                    Eligible=(Fwd=/=0 orelse Strafe=/=0) andalso yonder_locomotion:mode(PAdv)=/=falling andalso yonder_locomotion:mode(MovedP)=/=falling andalso not lists:any(fun(WalkP)->maps:get(mine_cell,WalkP,0)=:=0 andalso yonder_map:swimming(State#state.corners,maps:get(x,WalkP),maps:get(y,WalkP),State#state.width,State#state.height) end,[PAdv,MovedP]),
                    M=yonder_map:tile_metres(),
                    DZ=case yonder_locomotion:mode(MovedP)=:=climbing orelse yonder_locomotion:mode(PAdv)=:=climbing of
                        true->yonder_player:z(MovedP,State#state.corners,State#state.width,State#state.height)-yonder_player:z(PAdv,State#state.corners,State#state.width,State#state.height);false->0.0 end,
                    P1=yonder_strength:travel(MovedP,math:sqrt((DX*DX+DY*DY)*M*M+DZ*DZ),Eligible),
                    X1 = maps:get(x, P1),
                    Y1 = maps:get(y, P1),
                    State1 = locomotion_effects(put_player(State, P1), PlayerId, Player),
                    State2 = State1#state{
                        aoi = yonder_aoi:move(State1#state.aoi, PlayerId, X0, Y0, X1, Y1)
                    },
                    State3 = case yonder_map:chunk_of(X0, Y0) =:= yonder_map:chunk_of(X1, Y1) of
                        true -> State2;
                        false -> refresh_chunks(State2, PlayerId)
                    end,
                    State4 = State3#state{dirty_poses=(State3#state.dirty_poses)#{PlayerId=>true}},
                    P2 = maps:get(PlayerId, State4#state.players),
                    {State5, P3} = schedule_followup(State4, P2),
                    {State6, P4} = maybe_close_container(State5, P3),
                    maybe_push_condition(OldC, P4),
                    Moving = clamp_dir(Fwd) /= 0.0 orelse clamp_dir(Strafe) /= 0.0,
                    case {Moving, maps:get(busy, P4, none)} of
                        {true, #{consume := _}} ->
                            {Msgs, State7} = finish_consume(State6, P4, cancel),
                            notify_owner(P4, Msgs),
                            State7;
                        _ ->
                            State6
                    end
            end
    end.

publish_slice(State) ->
    Started=erlang:monotonic_time(microsecond),
    Batch=lists:sublist(State#state.pose_work,16),Rest=lists:nthtail(length(Batch),State#state.pose_work),
    Next=lists:foldl(fun observer_poses/2,State#state{pose_work=Rest},Batch),
    case Rest of []->ok; _->self()!continue_poses end,
    yonder_metrics:observe(pose_tick,erlang:monotonic_time(microsecond)-Started),Next.

%% Each region owns publication to its own observers. Boundary replicas are
%% compact coalesced poses; no remote worker writes a viewer's seen set.
observer_poses(Id,State)->observer_poses(Id,State,false).
observer_poses(Id,State,Resync)->case maps:get(Id,State#state.players,undefined) of
    undefined->State;
    #{leaving:=true}->State;
    P->
        X=maps:get(x,P),Y=maps:get(y,P),Sid=maps:get(session,P),
        Nearby=[V || #{id:=Other}=V<-yonder_router:nearby(X,Y,State#state.width,State#state.height),Other=/=Id,yonder_mining:items_reachable(world_view(State),P,V)],
        Seen=sets:from_list([maps:get(id,V) || V<-Nearby],[{version,2}]),OldSeen=maps:get(seen,P,sets:new([{version,2}])),
        [yonder_session:push(Sid,{player_left,Other}) || Other<-sets:to_list(sets:subtract(OldSeen,Seen))],
        OldSent=maps:get(replica_sent,P,#{}),
        {Rows,Sent}=lists:foldl(fun(#{id:=Other,x:=Ox,y:=Oy,z:=Oz,yaw:=Yaw,username:=Name}=Replica,{Rs,Vs})->
            Pose={player_moved,Other,Ox,Oy,Oz,Yaw},
            case sets:is_element(Other,OldSeen) andalso not Resync of
                false->yonder_session:push(Sid,{player_joined,Other,Ox,Oy,Oz,Yaw,Name}),yonder_router:player(Other)!{combat_snapshot,Sid,Other},{Rs,Vs#{Other=>Pose}};
                true->case passenger_pose_changed(Replica,maps:get(Other,OldSent,none),Pose) andalso
                        (State#state.pose_far orelse yonder_map:in_range({X,Y},{Ox,Oy},12.5)) of
                    true->{[{Pose,yonder_proto:encode(Pose)}|Rs],Vs#{Other=>Pose}};
                    false->{Rs,Vs#{Other=>maps:get(Other,OldSent,none)}}
                end
            end
        end,{[],#{}},Nearby),
        push_pose_pages(Sid,Rows),put_internal_player(State,Id,#{seen=>Seen,replica_sent=>Sent})
end.
%% Hull snapshots carry attached positions once per ship. Keep ordinary pose
%% packets for facing changes and detachments, rather than N moving bodies.
passenger_pose_changed(#{ship_id:=Ship}, {player_moved,Id,_,_,_,Yaw}, {player_moved,Id,_,_,_,Yaw}) when Ship=/=0->false;
passenger_pose_changed(_,Previous,Pose)->Previous=/=Pose.
push_pose_pages(_,[])->ok;
push_pose_pages(Sid,Rows)->Page=lists:sublist(Rows,256),yonder_session:push_poses(Sid,Page),
    push_pose_pages(Sid,lists:nthtail(length(Page),Rows)).

motion_step({Id, Session, _, _, _, _, _} = Entry, Start, Now, State) ->
    case maps:get(Id, State#state.players, undefined) of
        #{handoff:=_} -> State;
        #{session:=Session}=Previous ->
            case yonder_store_pg:terrain_request(terrain_near(State,Previous)) of
                false->yonder_metrics:add(movement_waiting_for_residency),State;
                true->motion_ready(Entry,Start,Now,State,Previous) end;
        _->ets:delete_object(State#state.motion,Entry),State
    end.
motion_ready({Id,Session,Seq,Yaw,Fwd,Strafe,Received}=Entry,Start,Now,State,Previous)->
            StepStart = erlang:monotonic_time(microsecond),
            Active=yonder_locomotion:active(Previous),
            Dt = case Active of true->(Now-Start)/1000000;false->yonder_motion:step_seconds(maps:get(moving, Previous, false), Start, Now, Received) end,
            Fresh=Now-Received<250000,
            State1 = step_move_ready(State, Id, Yaw, case Fresh of true->Fwd;false->0 end, case Fresh of true->Strafe;false->0 end, Dt),
            P = maps:get(Id, State1#state.players),
            Z = yonder_player:z(P, State1#state.corners, State1#state.width, State1#state.height),
            yonder_session:push(Session,{player_moved,Id,maps:get(x,P),maps:get(y,P),Z,maps:get(yaw,P)}),
            case maps:get(acked_seq, P, none) =:= Seq of
                false ->
                    yonder_session:push(Session, {input_ack, Seq, maps:get(x,P), maps:get(y,P), Z, maps:get(yaw,P)}),
                    yonder_metrics:add(movement_acknowledged),
                    yonder_metrics:observe(input_to_simulation, erlang:monotonic_time(microsecond)-Received);
                true -> ok
            end,
            Inactive = Now-Received >= 250000 orelse (Fwd =:= 0 andalso Strafe =:= 0),
            case Inactive of
                true -> ets:delete_object(State#state.motion, Entry);
                false -> ok
            end,
            yonder_metrics:observe(movement_processing, erlang:monotonic_time(microsecond)-StepStart),
            maybe_handoff(put_internal_player(State1,Id,#{acked_seq => Seq, moving => not Inactive}),Id).

maybe_handoff_if_present(State,Id)->case maps:is_key(Id,State#state.players) of true->maybe_handoff(State,Id); false->State end.
maybe_handoff(State,Id)->
    P=maps:get(Id,State#state.players),{Region,_}=get(yonder_region_identity),
    Target=yonder_regions:from_tile({maps:get(x,P),maps:get(y,P)}),
    case maps:get(ship_id,P,0)=:=0 andalso Target=/=Region andalso not maps:is_key(handoff,P) andalso not maps:get(leaving,P,false)
        andalso not maps:get(pending_death,P,false) of
        true->yonder_trade:cancel(Id),Ticket=make_ref(),maps:get(session,P)!{handoff_prepare,self(),Id,Ticket},
            put_player(State,P#{handoff=>{Ticket,waiting}});
        false->State
    end.

player_storage_busy(State,Id) ->
    yonder_store_pg:pending_player(Id) orelse yonder_commands:claiming_actor(State#state.commands,Id).

with_player(State, PlayerId, Fun) ->
    case maps:get(PlayerId, State#state.players, undefined) of
        undefined -> {reply, {error, <<"Not in world">>}, State};
        #{awaiting_respawn:=true,respawn_confirmed:=false} -> {reply,{error,<<"You died. Confirm respawn to continue.">>},State};
        #{pending_death:=true} -> {reply,{error,<<"Waiting for recovery storage">>},State};
        #{handoff:={_,Phase}} when Phase=/=waiting -> {reply,{error,<<"Moving between regions; please wait">>},State};
        Player ->
            case yonder_store_pg:pending_player(PlayerId) of
                true -> {reply,{error,<<"Waiting for transfer storage">>},State};
                false -> Fun(Player)
            end
    end.

put_player(State, #{id := Id} = RawPlayer) ->
    Previous=maps:get(Id,State#state.players,#{}),
    Changed=not maps:is_key(burden,RawPlayer) orelse maps:get(inventory,Previous,[])=/=maps:get(inventory,RawPlayer,[]) orelse yonder_strength:skill(Previous)=/=yonder_strength:skill(RawPlayer),
    Player=case Changed of true->yonder_strength:refresh(RawPlayer);false->RawPlayer end,
    case maps:get(Id,State#state.players,none) of
        Player->State;
        _->put_changed_player(State,Player)
    end.
%% Acknowledgements, observer bookkeeping and attached motion use this path. The player
%% already has subscriptions and a checkpoint schedule; due checkpoints read
%% this current player map, so internal updates are still included in saves.
put_internal_player(State,Id,Fields)->
    Player=maps:get(Id,State#state.players),
    State#state{players=(State#state.players)#{Id=>maps:merge(Player,Fields)}}.
put_changed_player(State, #{id := Id, username := Name} = RawPlayer) ->
    Previous=maps:get(Id,State#state.players,#{}),
    InventoryChanged=maps:get(equipment,Previous,#{})=/=maps:get(equipment,RawPlayer,#{}) orelse maps:get(inventory,Previous,[])=/=maps:get(inventory,RawPlayer,[]),
    AppearanceChanged=InventoryChanged andalso yonder_equipment:render_key(Previous)=/=yonder_equipment:render_key(RawPlayer),
    Presented=case AppearanceChanged of true->RawPlayer#{equipment=>yonder_equipment:normalize(RawPlayer),appearance_revision=>maps:get(appearance_revision,Previous,0)+1};false->RawPlayer end,
    Player=lock_player_access(State,Presented),
    case maps:is_key(session,Player) of false->ok;true->
        case maps:get(burden,Previous,none)=/=maps:get(burden,Player,none) of
            true->notify_owner(Player,[{burden,Player},yonder_locomotion:message(Player)]);false->ok end,
        case AppearanceChanged of true->Message=yonder_equipment:message(Player),notify_owner(Player,[Message]),
            [yonder_session:push(maps:get(session,V),Message)||V<-yonder_router:nearby(maps:get(x,Player),maps:get(y,Player),State#state.width,State#state.height),maps:get(id,V)=/=Id];false->ok end
    end,
    refresh_carried_container(Previous,Player),
    Old = maps:get(open_container, Previous, none),
    Viewers = yonder_viewers:update(State#state.container_viewers, Id, Old,
                                    maps:get(open_container,Player,none)),
    CP = case State#state.checkpoints of
        none -> none;
        Current -> yonder_live_checkpoints:register(Current,Player)
    end,
    %% Acknowledgements, conditions and viewer bookkeeping do not change the
    %% public pose. Terrain edits explicitly refresh grounded players below.
    case replica_fields(Previous)=:=replica_fields(Player) of
        true->ok;
        false->publish_replica(State,Player)
    end,
    State#state{
        locomotion_active = case (yonder_locomotion:active(Player) orelse
            (maps:is_key(Id,State#state.locomotion_active) andalso maps:get(locomotion,Previous,none)=:=maps:get(locomotion,Player,none)))
            andalso not maps:get(leaving,Player,false) andalso not maps:get(pending_death,Player,false) of
            true->(State#state.locomotion_active)#{Id=>true};false->maps:remove(Id,State#state.locomotion_active) end,
        checkpoints = CP,
        container_viewers = Viewers,
        chunk_viewers = yonder_viewers:update_set(State#state.chunk_viewers,Id,
            maps:get(chunks,Previous,sets:new([{version,2}])),
            maps:get(chunks,Player,sets:new([{version,2}]))),
        players = (State#state.players)#{Id => Player},
        names = (State#state.names)#{Name => Id}
    }.

replica_fields(P)->{maps:get(x,P,absent),maps:get(y,P,absent),maps:get(yaw,P,absent),
    maps:get(session,P,absent),maps:get(username,P,absent),maps:get(chunks,P,absent),
    maps:get(mine_cell,P,absent),maps:get(floor_z,P,absent),maps:get(ship_id,P,0),
    maps:get(owner_epoch,P,absent),maps:get(combat_life,P,absent),maps:get(locomotion,P,absent),maps:get(pending_death,P,false)}.

%% Surface elevation is derived state: changing soil must update stationary
%% owners and observers, including players in another region loading a replica.
refresh_terrain_players(State,[]) -> State;
refresh_terrain_players(State,Coordinates) ->
    refresh_grounded_players(State,fun(P) ->
        {Tx,Ty}=yonder_map:tile_of(maps:get(x,P),maps:get(y,P),State#state.width,State#state.height),
        lists:any(fun({X,Y})->X>=Tx andalso X=<Tx+1 andalso Y>=Ty andalso Y=<Ty+1 end,Coordinates)
    end).
refresh_terrain_chunk_players(State,Key) ->
    refresh_grounded_players(State,fun(P) -> lists:member(Key,terrain_near(State,P)) end).
refresh_grounded_players(State,Affected) ->
    Active=maps:fold(fun(Id,P,Acc) ->
        case Affected(P) of
            false -> Acc;
            true ->
                try
                    Z=yonder_player:z(P,State#state.corners,State#state.width,State#state.height),
                    yonder_router:publish(P,Z),
                    yonder_session:push(maps:get(session,P),{player_moved,Id,
                        maps:get(x,P),maps:get(y,P),Z,maps:get(yaw,P)})
                catch throw:{terrain_missing,_}->ok end,
                case maps:get(mine_cell,P,0) of 0->Acc#{Id=>true};_->Acc end
        end
    end,State#state.locomotion_active,State#state.players),
    State#state{locomotion_active=Active}.

publish_replica(State,Player) ->
    Z=try yonder_player:z(Player,State#state.corners,State#state.width,State#state.height)
        catch throw:{terrain_missing,_}->case yonder_router:public(maps:get(id,Player)) of
            #{z:=PreviousZ}->PreviousZ; _->0.0 end end,
    yonder_router:publish(Player,Z).

debug_player_xy(State, Username) ->
    case maps:get(Username, State#state.names, undefined) of
        undefined ->
            case yonder_store:load_player(Username) of
                none -> yonder_civic_service:spawn_position({State#state.spawn_x,State#state.spawn_y});
                {ok,P} -> {maps:get(x,P),maps:get(y,P)}
            end;
        Id ->
            P = maps:get(Id, State#state.players),
            {maps:get(x, P), maps:get(y, P)}
    end.

%% A delayed save retry belongs to this session incarnation. It must never
%% log out a replacement connection that has rejoined with the same player ID.
schedule_logout(State,Id,Delay)->
    case maps:get(Id,State#state.players,none) of
        #{session:=Session}->erlang:send_after(Delay,self(),{retry_logout,Id,Session});
        _->ok
    end.
do_leave(State, undefined) ->
    State;
do_leave(State,PlayerId) ->
    case maps:get(PlayerId,State#state.players,none) of
        P when is_map(P)->case yonder_store_pg:terrain_request(terrain_near(State,P)) of
            true->leave_with_terrain(State,PlayerId);
            false->schedule_logout(State,PlayerId,20),mark_leaving(State,P) end;
        _->State
    end.
leave_with_terrain(State,PlayerId)->
    case yonder_store_pg:pending_player(PlayerId) of
        true ->
            %% Keep identity and inventory fenced until the durable outcome is
            %% known. A replacement login cannot attach to this pending player.
            yonder_motion:remove(State#state.motion,PlayerId),
            Player=maps:get(PlayerId,State#state.players),
            case yonder_store_pg:checkpoint_held(PlayerId) of
                true->schedule_logout(State,PlayerId,20); false->ok
            end,
            mark_leaving(State,Player);
        false ->
            case maps:get(PlayerId,State#state.players,undefined) of
                #{busy:=#{consume:=_}}=Player ->
                    {_,Next}=finish_consume(State,Player,cancel),
                    case yonder_store_pg:pending_player(PlayerId) of
                        true->mark_leaving(Next,maps:get(PlayerId,Next#state.players));
                        false->submit_logout(Next,PlayerId)
                    end;
                _->submit_logout(State,PlayerId)
            end
    end.
mark_leaving(State,Player) ->
    Id=maps:get(id,Player),yonder_trade:cancel(Id),
    put_player(State#state{streams=yonder_streams:remove(State#state.streams,Id)},Player#{leaving=>true}).
submit_logout(State,Id) ->
    case maps:get(Id,State#state.players,undefined) of
        undefined -> State;
        Player ->
            yonder_motion:remove(State#state.motion,Id),
            cancel_busy(Player),cancel_condition_timer(Player),
            {Advanced,_,_}=advance_condition(State,Player,fun(C)->yonder_condition:set_blocked(C,false) end),
            Saved=Advanced#{busy=>none,condition_timer=>none,leaving=>true},
            Plan=yonder_economy:plan(Saved,Saved,[]),
            Next=mark_leaving(State,Saved),
            case yonder_store_pg:submit_economy(Plan,#{kind=>logout,player=>Id}) of
                {ok,_}->Next;
                {error,_}->schedule_logout(Next,Id,1000),Next
            end
    end.
leave_ready(State, PlayerId) ->
    yonder_motion:remove(State#state.motion, PlayerId),
    case maps:take(PlayerId, State#state.players) of
        error ->
            State;
        {Player, Players} ->
            yonder_router:remove(PlayerId),
            cancel_busy(Player),cancel_condition_timer(Player),
            Rejoins=case maps:take(PlayerId,State#state.rejoins) of
                error->State#state.rejoins;
                {{Session,User,Mode,From},Rest}->self()!{continue_join,Session,User,Mode,From},Rest
            end,
            Names = maps:remove(maps:get(username, Player), State#state.names),
            Sessions = maps:remove(maps:get(session, Player), State#state.sessions),
            Aoi = yonder_aoi:delete(
                State#state.aoi, PlayerId, maps:get(x, Player), maps:get(y, Player)
            ),
            State1 = State#state{
                players = Players, names = Names, sessions = Sessions, aoi = Aoi, rejoins = Rejoins,
                locomotion_active=maps:remove(PlayerId,State#state.locomotion_active),
                checkpoints = case State#state.checkpoints of none->none;
                    CP->yonder_live_checkpoints:remove(CP,PlayerId) end,
                dirty_poses = maps:remove(PlayerId,State#state.dirty_poses),
                far_poses = maps:remove(PlayerId,State#state.far_poses),
                streams = yonder_streams:remove(State#state.streams,PlayerId),
                chunk_viewers = yonder_viewers:update_set(State#state.chunk_viewers,PlayerId,
                    maps:get(chunks,Player,sets:new([{version,2}])),sets:new([{version,2}])),
                container_viewers = yonder_viewers:update(State#state.container_viewers, PlayerId,
                    maps:get(open_container,Player,none),none)
            },
            LeftMsg = {player_left, PlayerId},
            lists:foldl(
                fun(Oid, Acc) ->
                    case maps:get(Oid, Acc#state.players, undefined) of
                        undefined ->
                            Acc;
                        Other ->
                            yonder_session:push(maps:get(session, Other), LeftMsg),
                            Seen1 = sets:del_element(PlayerId, maps:get(seen, Other, sets:new([{version,2}]))),
                            put_player(Acc, Other#{seen := Seen1})
                    end
                end,
                State1,
                sets:to_list(maps:get(seen, Player, sets:new([{version,2}])))
            )
    end.

%% Only the simulation scheduler supplies elapsed time; packet rate cannot add steps.
apply_move(Player, Yaw, Fwd, Strafe, State, Dt) ->
    Fn=clamp_dir(Fwd),Sn=clamp_dir(Strafe),
    Speed=yonder_condition:move_speed(player_condition(Player))*yonder_strength:speed(Player)*2/yonder_map:tile_metres(),
    N=max(1.0,math:sqrt(Fn*Fn+Sn*Sn)),T=max(0.0,min(0.1,Dt)),
    {X,Y}=yonder_map:clamp_pos(maps:get(x,Player)+(math:sin(Yaw)*Fn+math:cos(Yaw)*Sn)*Speed*T/N,
        maps:get(y,Player)+(math:cos(Yaw)*Fn-math:sin(Yaw)*Sn)*Speed*T/N,State#state.width,State#state.height),
    Moved=case maps:get(mine_cell,Player,0) of
        0 ->
            Sample=fun(SX,SY)->yonder_locomotion:sample(State#state.corners,SX,SY,State#state.width,State#state.height) end,
            Walls=maps:merge(maps:merge(State#state.walls,State#state.expansion_walls),yonder_lock:denied_edges(State#state.locked_doors,Player)),
            Collide=fun(Old,{CX,CY})->
                Target=yonder_map:clamp_pos(CX,CY,State#state.width,State#state.height),
                Wall=yonder_collision:move(Walls,Old,Target),
                yonder_collision:trees(State#state.tree_at,State#state.trees,Old,Wall) end,
            %% Resolve a reachable opening before the uncut heightfield can
            %% activate climbing. Probe from the original pose and retain all
            %% surface collisions; airborne motion stays with the integrator.
            Entry=case yonder_locomotion:mode(Player)=/=falling andalso
                maps:is_key({floor(X),floor(Y)},State#state.mine_tiles) of
                false->Player;
                true->Ground=Sample(maps:get(x,Player),maps:get(y,Player)),
                    Z=maps:get(z,maps:get(locomotion,Player,#{}),maps:get(z,Ground)),
                    case Z=<maps:get(z,Ground)+0.20 of
                        false->Player;
                        true->{MX,MY}=Collide({maps:get(x,Player),maps:get(y,Player)},{X,Y}),
                            yonder_mining:move(world_view(State),Player,MX,MY,erlang:system_time(millisecond)) end end,
            case maps:get(mine_cell,Entry,0) of
                0->yonder_locomotion:step(Player,Yaw,Fn,Sn,Dt,Sample,Collide);
                _->maps:without([locomotion,locomotion_events],Entry) end;
        _ ->
            yonder_mining:move(world_view(State),maps:remove(locomotion,Player),X,Y,erlang:system_time(millisecond)) end,
    Clean=case maps:get(locomotion_events,Moved,[]) of []->maps:remove(locomotion_events,Moved);_->Moved end,
    Clean#{yaw=>Yaw,last_move_us=>erlang:monotonic_time(microsecond),moving=>Fn/=0.0 orelse Sn/=0.0,
        swimming_moving=>maps:get(x,Clean)=/=maps:get(x,Player) orelse maps:get(y,Clean)=/=maps:get(y,Player)}.

autonomous_motion(State,Id,Start,Now) ->
    case maps:get(Id,State#state.players,none) of
        #{handoff:=_}->State;
        #{leaving:=true}->State;
        #{pending_death:=true}->State;
        P when is_map(P)->case yonder_store_pg:terrain_request(terrain_near(State,P)) of
            false->State;
            true->Next=step_move_ready(State,Id,maps:get(yaw,P),0,0,(Now-Start)/1000000),
                Current=maps:get(Id,Next#state.players),
                Z=yonder_player:z(Current,Next#state.corners,Next#state.width,Next#state.height),
                OldZ=yonder_player:z(P,State#state.corners,State#state.width,State#state.height),
                case {maps:get(x,P),maps:get(y,P),OldZ}=:={maps:get(x,Current),maps:get(y,Current),Z} of
                    true->ok;false->notify_owner(Current,[{player_moved,Id,maps:get(x,Current),maps:get(y,Current),Z,maps:get(yaw,Current)}]) end,
                maybe_handoff(Next,Id) end;
        _->State#state{locomotion_active=maps:remove(Id,State#state.locomotion_active)} end.

locomotion_effects(State,Id,Previous) ->
    P=maps:get(Id,State#state.players),
    case yonder_locomotion:mode(P)=:=yonder_locomotion:mode(Previous) andalso
        yonder_condition:stamina_zero(maps:get(condition,P))=:=yonder_condition:stamina_zero(maps:get(condition,Previous)) andalso
        maps:get(locomotion_events,P,[])=:=[] of
        true->case maps:get(climb_seconds,P,0.0)>=yonder_locomotion:cfg(skill_seconds) of
            true->save_climbing_progress(State,Id);false->State end;
        false->locomotion_effects(State,Id) end.

locomotion_effects(State,Id) ->
    P=maps:get(Id,State#state.players),
    [notify_owner(P,[{log,case E of grip_lost-><<"You lose your grip!">>;
        {landed,D}->iolist_to_binary(io_lib:format("You fall and suffer ~B damage.",[round(D)])) end}]) || E<-lists:reverse(maps:get(locomotion_events,P,[]))],
    S0=put_player(State,maps:remove(locomotion_events,P)),
    NeedsStop=yonder_locomotion:active(P) andalso (maps:get(busy,P,none)=/=none orelse
        maps:get(action_queue,P,[])=/=[] orelse maps:get(target,combat_state(P))=/=0),
    S1=case NeedsStop of
        false->S0;
        true->
            {reply,{ok,Msgs},Stopped}=stop_action(S0,maps:get(Id,S0#state.players)),notify_owner(P,Msgs),
            Current=maps:get(Id,Stopped#state.players),C=combat_state(Current),
            case maps:get(target,C) of 0->Stopped;
                _->combat_put(Stopped,Current,C#{phase=>idle,target=>0,sequence=>maps:get(sequence,C)+1}) end end,
    Current1=maps:get(Id,S1#state.players),
    Msg=yonder_locomotion:message(Current1),
    S2=case maps:get(locomotion_sent,Current1,none)=:=Msg of
        true->S1;false->notify_owner(Current1,[Msg]),put_internal_player(S1,Id,#{locomotion_sent=>Msg}) end,
    case yonder_condition:is_dead(maps:get(condition,Current1)) of
        true->S2;false->save_climbing_progress(S2,Id) end.

save_climbing_progress(State,Id) ->
    P=maps:get(Id,State#state.players),Seconds=maps:get(climb_seconds,P,0.0),Period=yonder_locomotion:cfg(skill_seconds),
    Count=trunc(Seconds/Period),
    case Count>0 andalso not player_storage_busy(State,Id) andalso not maps:is_key(handoff,P) andalso not maps:get(leaving,P,false) of
        false->State;
        true->Skills=maps:get(skills,P),Old=maps:get(climbing,Skills,1.0),
            New=lists:foldl(fun(_,V)->yonder_craft:tick_skill(V) end,Old,lists:seq(1,min(Count,1000))),
            Spent=min(Count,1000)*Period,After=P#{skills=>Skills#{climbing=>New},climb_seconds=>Seconds-Spent},
            Plan=yonder_economy:plan(P,After,[{skills,After}]),
            case yonder_store_pg:submit_economy(Plan,#{kind=>climbing,player=>Id,seconds=>Spent}) of
                {ok,_}->State;{error,_}->State end end.

save_strength_progress(State,Id)->
    P=maps:get(Id,State#state.players),Now=erlang:system_time(millisecond),
    Due=maps:get(strength_effort,P,0.0)>=yonder_strength:cfg(training_metres) orelse Now-maps:get(strength_decay_at,P,0)>=3600000,
    case Due andalso not player_storage_busy(State,Id) andalso not maps:is_key(handoff,P) andalso not maps:get(leaving,P,false) of
        false->State;
        true->{After,Spent}=yonder_strength:training(P,Now),
            Plan=yonder_economy:plan(P,After,[{skills,After}]),
            _=yonder_store_pg:submit_economy(Plan,#{kind=>strength,player=>Id,effort=>Spent}),State
    end.

clamp_dir(V) when V > 0 -> 1.0;
clamp_dir(V) when V < 0 -> -1.0;
clamp_dir(_) -> 0.0.

do_forage(State, Player) ->
    {Tx, Ty} = yonder_map:tile_of(
        maps:get(x, Player), maps:get(y, Player),
        State#state.width, State#state.height
    ),
    start_forage(State, Player, Tx, Ty).

do_context_act(State,Player,A,Target) when A>=1250,A=<1252 ->
    W=world_view(State),
    case yonder_lock:plan(W,Player,A,Target,erlang:system_time(millisecond),fun()->0 end,validate) of
        {error,E}->{reply,{error,E},State};
        {ok,_}->start_or_run(State,Player,A,{lock,A,Target,yonder_water:selection(Player),yonder_lock:target_lock(W,Player,Target)}) end;
do_context_act(State,Player,A,Target) when A=:=1121;A=:=1122;A=:=1123;A=:=1128;A=:=1129 ->
    case yonder_document_actions:context_request(world_view(State),Player,A,Target) of
        none->{reply,{error,<<"Activate the matching item first">>},State};
        {Op,Id,Aux}->case yonder_document_actions:plan(world_view(State),Player,Op,Id,Aux,<<>>,#{},erlang:system_time(millisecond)) of
            {error,E}->{reply,{error,E},State};
            {ok,Plan}->case yonder_document_actions:duration(Op,Player,<<>>) of
                0->pack_job(commit_economy(State,Plan));
                Ms->start_timed(State,Player,A,{document_context,A,Target,yonder_water:selection(Player)},Ms) end end
    end;
do_context_act(State,Player,920,{contained,Id}) ->
    case yonder_water:activate(world_view(State),Player,Id) of
        {ok,Next}->pack_job(commit_economy(State,yonder_economy:plan(Player,Next,[{inventory,Next}])));
        {error,E}->{reply,{error,E},State}
    end;
do_context_act(State,Player,A,Target) when A>=850,A=<854 ->
    Clean=maps:remove(vessel_preview,Player),
    case yonder_vessel_actions:plan(world_view(State),Clean,A-50,Target,erlang:system_time(millisecond),fun()->0 end,validate) of
        {error,E}->{reply,{error,E},State};
        {ok,Plan}->[{put,Ship}]=maps:get(ground,Plan),V=maps:get(vessel,Ship),
            {ok,Selected}=yonder_player:selected_item(Player),
            Preview=#{action=>A-50,target=>Target,selected=>maps:get(id,Selected),
                pose=>{maps:get(x,V),maps:get(y,V),maps:get(yaw,V)},expires=>erlang:system_time(millisecond)+60000},
            {reply,{ok,[{vessel_preview,A-50,Target,Ship}]},put_player(State,Player#{vessel_preview=>Preview})}
    end;
do_context_act(State,Player,A,Target) when A>=800,A=<804 ->
    Selected=case yonder_player:selected_item(Player) of {ok,I}->maps:get(id,I);_->none end,
    case maps:get(vessel_preview,Player,none) of
        #{action:=A,target:=Target,selected:=Selected,expires:=Until} when Until>0->
            case Until>erlang:system_time(millisecond) of
                true->do_vessel_action(State,Player,A,Target);
                false->{reply,{error,<<"Placement preview expired; choose the vessel again">>},State} end;
        _->{reply,{error,<<"Preview the vessel placement first">>},State}
    end;
do_context_act(State,Player,A,Target) when A>=805,A=<840 ->
    do_vessel_action(State,Player,A,Target);
do_context_act(State,Player,A,Target) when A=:=750;A=:=751 ->
    case yonder_fishing:check(world_view(State),Player,A,Target) of
        {error,E}->{reply,{error,E},State};
        ok->Tool=case yonder_player:selected_item(Player) of {ok,I}->maps:get(id,I);_->none end,
            BaitId=case A of 750->{ok,B}=yonder_fishing:bait(Player),maps:get(id,B);_->none end,
            start_or_run(State,Player,A,{fishing,A,Target,Tool,BaitId}) end;
do_context_act(State,Player,743,{player,Id})->combat_engage(State,Player,Id);
do_context_act(State,Player,743,{item,Id})->combat_engage(State,Player,Id);
do_context_act(State,Player,Act,{contained,Id}) when Act>=740,Act=<742 ->
    do_context_act(State,Player,Act,{item,Id});
do_context_act(State,Player,Act,{item,Id}) when Act>=740,Act=<742 ->
    case yonder_animal_actions:plan(world_view(State),Player,Act,Id,0,<<>>,erlang:system_time(millisecond),fun(_)->0 end) of
        {error,E}->{reply,{error,E},State};
        {ok,_}->Tool=case yonder_player:selected_item(Player) of {ok,I}->maps:get(id,I);_->none end,
            start_or_run(State,Player,Act,{animal,Act,Id,Tool}) end;
do_context_act(State,Player,Act,Target) when Act>=700,Act=<716 ->
    case yonder_mining:check(world_view(State),Player,Act,Target) of
        {error,E}->{reply,{error,E},State};
        ok->Tool=case yonder_player:selected_item(Player) of {ok,I}->maps:get(id,I);_->none end,
            start_or_run(State,Player,Act,{mining,Act,Target,Tool})
    end;
do_context_act(State, Player, Act, Target) when Act >= 256 ->
    case yonder_expansion:check(world_view(State),Player,Act,Target) of
        {error,E} -> {reply,{error,E},State};
        ok -> Tool=yonder_water:selection(Player),
            start_or_run(State,Player,Act,{expansion,Act,Target,Tool})
    end;
do_context_act(State, Player, 0, _Target) ->
    {reply,{ok,Msgs},Next}=stop_action(State,Player),
    {reply,{ok,More},Final}=combat_control(Next,maps:get(maps:get(id,Player),Next#state.players),0,0),
    {reply,{ok,Msgs++More},Final};
do_context_act(State, Player, 1, Target) ->
    {State1, Player1, Extra} = settle_examine(State, Player, Target),
    case yonder_context:can_examine(world_view(State1), Player1, Target) of
        false ->
            {reply, {error, <<"Too far away">>}, State1};
        true ->
            BaseText = yonder_context:examine(world_view(State1), Player1, Target),
            AnimalInfo=case Target of {item,AnimalId}->case maps:get(AnimalId,State1#state.items,none) of
                #{animal:=_}->[yonder_animal_actions:info(world_view(State1),Player1,AnimalId,erlang:system_time(millisecond))];_->[] end;_->[] end,
            Detail=yonder_expansion:describe(world_view(State1),Player1,Target,erlang:system_time(millisecond)),
            Text= <<BaseText/binary,Detail/binary>>,
            {reply, {ok, [{log, Text} | Extra++AnimalInfo]}, State1}
    end;
do_context_act(State, Player, 2, {inv, Id}) ->
    reject_if_busy(State, Player, fun() -> drop_item_id(State, Player, Id) end);
do_context_act(State, Player, 2, {contained, Id}) ->
    reject_if_busy(State,Player,fun()->case yonder_water:drain(world_view(State),Player,{contained,Id}) of
        {ok,Plan}->pack_job(commit_economy(State,Plan));{error,E}->{reply,{error,E},State} end end);
do_context_act(State, Player, 3, {inv, Id}) ->
    reject_if_busy(State, Player, fun() -> do_combine(State, Player, Id) end);
do_context_act(State, Player, 4, Target) ->
    case yonder_context:forage_tile(world_view(State), Player, Target) of
        {ok, Tx, Ty} ->
            start_forage(State, Player, Tx, Ty);
        error ->
            case yonder_context:primary_tile(Target) of
                {ok, Tx, Ty} ->
                    start_forage(State, Player, Tx, Ty);
                error ->
                    {reply, {error, <<"Nothing to forage here">>}, State}
            end
    end;
do_context_act(State, Player, 5, {item, Id}) ->
    reject_if_busy(State, Player, fun() -> do_take_ground(State, Player, Id) end);
do_context_act(State, Player, 5, {contained, Id}) ->
    reject_if_busy(State, Player, fun() -> do_take_contained(State, Player, Id) end);
do_context_act(State, Player, 6, Target) ->
    reject_if_busy(State, Player, fun() -> do_open(State, Player, Target) end);
do_context_act(State, Player, 7, Target) ->
    reject_if_busy(State, Player, fun() ->
        case yonder_context:place_edge(world_view(State), Player, Target) of
            {ok, Edge} ->
                do_place(State, Player, Edge);
            none ->
                {reply, {error, <<"Cannot place there">>}, State}
        end
    end);
do_context_act(State, Player, 8, {inv, Id}) ->
    reject_if_busy(State, Player, fun() -> do_knap(State, Player, Id) end);
do_context_act(State, Player, 9, Target) ->
    case yonder_context:dig_tile(world_view(State), Player, Target) of
        {ok, Tx, Ty} ->
            start_dig(State, Player, Tx, Ty);
        error ->
            {reply, {error, dig_fail_reason(world_view(State), Player, Target)}, State}
    end;
do_context_act(State, Player, 10, {inv, Id}) ->
    reject_if_busy(State, Player, fun() -> do_eat(State, Player, Id) end);
do_context_act(State, Player, 11, Target) ->
    reject_if_busy(State, Player, fun() ->
        case yonder_context:drink_tile(world_view(State), Player, Target) of
            {ok, _Tx, _Ty} ->
                do_drink(State, Player);
            error ->
                {reply, {error, <<"Nothing to drink here">>}, State}
        end
    end);
do_context_act(State, Player, 12, {item, Id}) ->
    reject_if_busy(State, Player, fun() -> start_bury(State, Player, Id) end);
do_context_act(State, Player, 13, {tree, Id}) ->
    start_chop_tree(State, Player, Id);
do_context_act(State, Player, 13, {item, Id}) ->
    start_chop_felled(State, Player, Id);
do_context_act(State, Player, Act, {inv, Id}) ->
    case yonder_craft:recipe_by_action(Act) of
        none ->
            {reply, {error, <<"Unknown action">>}, State};
        _Recipe ->
            reject_if_busy(State, Player, fun() ->
                case yonder_craft:can_craft(Player, Act, Id) of
                    {error, Reason} ->
                        {reply, {error, Reason}, State};
                    ok ->
                        {ok, #{id := ToolId}} = yonder_player:selected_item(Player),
                        start_or_run(State, Player, Act, {craft, Act, Id, ToolId})
                end
            end)
    end;
do_context_act(State, _Player, _, _) ->
    {reply, {error, <<"Unknown action">>}, State}.

do_vessel_action(State,Player,A,Target)->
    case yonder_vessel_actions:plan(world_view(State),Player,A,Target,erlang:system_time(millisecond),fun()->0 end,validate) of
        {error,E}->{reply,{error,E},State};
        {ok,_}->Tool=case yonder_player:selected_item(Player) of {ok,I}->maps:get(id,I);_->none end,
            start_or_run(State,Player,A,{vessel,A,Target,Tool}) end.

%% The server owns admission and FIFO order. Store requests, not speculative
%% outcomes: normal validation runs again when the request reaches the front.
queue_actor({context_act,Id,Act,_}) when Act =/= 0, Act =/= 1, Act =/= 6, Act =/= 743, Act =/= 920 -> Id;
queue_actor({container_command,Id,Op,_,_}) when Op>0->Id;
queue_actor({pour_fluid,Id,_,_,_})->Id;
queue_actor({document,Id,Op,_,_,_}) when Op>0,Op=<10;Op=:=13;Op=:=14;Op>=16,Op=<18->Id;
queue_actor({civic,Id,Op,_,_,_}) when Op>0,Op=/=24->Id;
queue_actor({animal_command,Id,_,_,_,_})->Id;
queue_actor({forage,Id}) -> Id;
queue_actor({craft,Id}) -> Id;
queue_actor({dig,Id}) -> Id;
queue_actor({drop,Id}) -> Id;
queue_actor({place,Id,_}) -> Id;
queue_actor(_) -> none.

maybe_queue(Request, State) ->
    Id=queue_actor(Request),
    case {get({?MODULE,queue_dispatch}),maps:get(Id,State#state.players,none)} of
        {true,_}->pass;
        {_,P} when is_map(P)->
            Q=maps:get(action_queue,P,[]),
            Busy=maps:get(busy,P,none)=/=none orelse maps:get(queue_running,P,false) orelse Q=/=[],
            case Busy of
                false->pass;
                true->with_player(State,Id,fun(_) ->
                    case length(Q) < yonder_mind:capacity(P) andalso not maps:get(leaving,P,false) of
                        false->{reply,{error,<<"Action queue is full">>},State};
                        true->
                            Tool=yonder_water:selection(P),
                            Entry=attach_command(#{request=>Request,tool=>Tool}),
                            P1=P#{action_queue=>Q++[Entry]},
                            Next=arm_queue(put_player(State,P1),Id),
                            {reply,{ok,[queue_message(action_queued,P1)]},Next}
                    end
                end)
            end;
        _->pass
    end.
queue_message(Kind,P)->{Kind,length(maps:get(action_queue,P,[])),yonder_mind:capacity(P)}.
arm_queue(State,Id)->
    case maps:get(Id,State#state.players,none) of
        P when is_map(P)->
            case {maps:get(action_queue,P,[]),maps:get(queue_timer,P,none)} of
                {[],_}->State;
                {_,none}->Token=make_ref(),erlang:send_after(100,self(),{drain_queue,Id,Token}),
                    put_player(State,P#{queue_timer=>Token});
                _->State
            end;
        _->State
    end.
drain_queue(State,Id,Token)->
    case maps:get(Id,State#state.players,none) of
        #{queue_timer:=Token}=P0->
            P=P0#{queue_timer=>none}, S=put_player(State,P),
            case maps:get(action_queue,P,[]) of
                []->S;
                [Entry|Rest]->
                    Blocked=maps:get(busy,P,none)=/=none orelse maps:get(queue_running,P,false)
                        orelse player_storage_busy(State,Id),
                    case maps:get(leaving,P,false) orelse maps:is_key(pending_death,P) orelse maps:is_key(handoff,P) of
                        true->clear_queue(S,P);
                        false when Blocked->arm_queue(S,Id);
                        false->
                            P1=P#{action_queue=>Rest,queue_running=>true},
                            S1=put_player(S,P1),notify_owner(P1,[queue_message(action_queue,P1)]),
                            From={self(),{queue_reply,Id}},
                            CallFrom=case maps:find(command,Entry) of
                                {ok,C}->{self(),{durable_reply,C,From}}; error->From end,
                            with_command(Entry,fun()->
                                put({?MODULE,queue_dispatch},true),
                                try
                                    Tool=yonder_water:selection(P1),
                                    Result=case Tool=:=maps:get(tool,Entry) of
                                        true->handle_local_call(maps:get(request,Entry),CallFrom,S1);
                                        false->{reply,{error,<<"The activated tool changed">>},S1}
                                    end,
                                    case Result of
                                        {reply,Reply,Next}->
                                            case maps:find(command,Entry) of
                                                {ok,Cmd}->durable_reply(Next,Cmd,From,Reply);
                                                error->gen_server:reply(From,Reply),Next
                                            end;
                                        {noreply,Next}->Next
                                    end
                                after erase({?MODULE,queue_dispatch}) end
                            end)
                    end
            end;
        _->State
    end.
clear_queue(State,P)->
    Next=lists:foldl(fun(E,S)->case maps:find(command,E) of
        {ok,Cmd}->finish_command(S,Cmd,3,#{delivery=>cancel});error->S end
    end,State,maps:get(action_queue,P,[])),
    P1=P#{action_queue=>[],queue_timer=>none},
    notify_owner(P1,[queue_message(action_queue,P1)]),put_player(Next,P1).

reject_if_busy(State, Player, Fun) ->
    case maps:get(busy, Player, none) of
        none -> Fun();
        _ -> {reply, {error, <<"You are busy">>}, State}
    end.

cancel_busy(#{busy := #{ref := Ref}}) ->
    erlang:cancel_timer(Ref),
    ok;
cancel_busy(_) ->
    ok.

cancel_condition_timer(#{condition_timer := Ref}) when Ref =/= none ->
    erlang:cancel_timer(Ref),
    ok;
cancel_condition_timer(_) ->
    ok.

start_or_run(State, #{locomotion:=#{mode:=Mode}}, _Act, _Job) when Mode=/=walking ->
    {reply,{error,<<"You need stable footing first">>},State};
start_or_run(State, #{combat:=#{target:=Target}}, _Act, _Job) when Target=/=0 ->
    {reply,{error,<<"Disengage before starting work">>},State};
start_or_run(State, Player, Act, Job) ->
    case {yonder_context:duration_ms(Act, Player), maps:get(busy, Player, none)} of
        {0, _} ->
            pack_job(run_job(State, Player, Job));
        {_, Busy} when Busy =/= none ->
            {reply, {error, <<"You are busy">>}, State};
        {Ms, _} ->
            start_timed(State, Player, Act, Job, Ms)
    end.

start_timed(State, Player, Act, Job, Ms) ->
    Rate = yonder_condition:stamina_drain_rate(Act),
    {PCost, _} = touch_condition(State, Player, fun(C) ->
        yonder_condition:set_blocked(C, true, Rate)
    end),
    Seq = maps:get(action_seq, PCost, 0) + 1,
    Id = maps:get(id, PCost),
    Ref = erlang:send_after(Ms, self(), {action_complete, Id, Seq}),
    PBusy = PCost#{
        busy => attach_command(#{seq => Seq, action_id => Act, job => Job, ref => Ref}),
        action_seq => Seq
    },
    {State1, P1} = schedule_followup(State, PBusy),
    Label = case Act of 750->{ok,Bait}=yonder_fishing:bait(Player), <<"Fishing with ",(yonder_item:display_name(Bait))/binary>>;_->yonder_context:action_label(Act) end,
    {reply, {ok, [{action_started, Act, Ms, Label}, {player_condition, P1}]}, State1}.

complete_action(State, PlayerId, Seq) ->
    case maps:get(PlayerId, State#state.players, undefined) of
        #{busy := #{seq := Seq, job := {consume, _}}} = Player ->
            {Msgs, State1} = finish_consume(State, Player, complete),
            notify_owner(Player, Msgs),
            State1;
        #{busy := #{seq := Seq, job := Job, action_id := Act}=Busy} = Player ->
            PClear = Player#{busy := none},
            {PUnblock, _} = touch_condition(State, PClear, fun(C) ->
                yonder_condition:set_blocked(C, false)
            end),
            State1 = put_player(State, PUnblock),
            case command_job(State1,PUnblock,Job,Busy) of
                {await_economy,Plan,Pending} ->
                    {noreply,Next}=submit_economy(Pending,Plan,#{kind=>job,action=>Act,player=>PlayerId}),Next;
                {ok, M, S} -> finish_job(S,PlayerId,Act,0,M);
                {error, Reason, S} -> command_job_failure(S,Busy,PlayerId,Act,Reason)
            end;
        _ -> State
    end.

command_job(State,Player,Job,Busy) ->
    put({?MODULE,command},maps:get(command,Busy,none)),
    try
        case run_job(State,Player,Job) of
            {await_economy,Plan,Next}->{await_economy,attach_command(Plan),Next};
            Other->Other
        end
    after erase({?MODULE,command}) end.
command_job_failure(State,Busy,Id,Act,Reason) ->
    case maps:find(command,Busy) of
        {ok,Command}->fail_command(State,Command,#{delivery=>job,player=>Id,action=>Act,reason=>Reason});
        error->finish_job(State,Id,Act,1,[{error,Reason}])
    end.

finish_job(State2,PlayerId,Act,Status,Msgs) ->
            PAfter = maps:get(PlayerId, State2#state.players),
            {State3, P3} = schedule_followup(State2, PAfter),
            case P3 of
                #{session := Sid} ->
                    yonder_session:push(Sid, {action_done, Act, Status}),
                    lists:foreach(fun(M) -> yonder_session:push(Sid, M) end, Msgs),
                    yonder_session:push(Sid, {player_condition, P3});
                _ ->
                    ok
            end,
            State3.

pack_job({await_economy,_,_}=Await) -> Await;
pack_job({ok, Msgs, State}) ->
    {reply, {ok, Msgs}, State};
pack_job({error, Reason, State}) ->
    {reply, {error, Reason}, State}.

run_job(State,Player,Job) ->
    try plan_job(State,Player,Job)
    catch throw:{storage_busy,_}->{error,<<"Storage busy; please try again">>,State} end.

plan_job(State,Player,{lock,A,T,Tool,LockId})->
    W=world_view(State),
    case yonder_water:selection(Player)=:=Tool andalso yonder_lock:target_lock(W,Player,T)=:=LockId of
        false->{error,<<"The activated item or fitted lock changed">>,State};
        true->case yonder_lock:plan(W,Player,A,T,erlang:system_time(millisecond),fun yonder_store:next_item_id/0,roll) of
            {ok,Plan}->commit_economy(State,Plan);{error,E}->{error,E,State} end end;
plan_job(State,Player,{document_selected,Job,Tool})->
    case yonder_water:selection(Player)=:=Tool of
        false->{error,<<"The activated item changed">>,State};
        true->plan_job(State,Player,Job) end;
plan_job(State,Player,{document_context,A,Target,Tool})->
    case yonder_water:selection(Player)=:=Tool of
        false->{error,<<"The activated item changed">>,State};
        true->case yonder_document_actions:context_request(world_view(State),Player,A,Target) of
            none->{error,<<"The materials are no longer available">>,State};
            {Op,Id,Aux}->plan_job(State,Player,{document,Op,Id,Aux,<<>>,#{}}) end end;
plan_job(State,Player,{document,Op,Id,Aux,Text,Page})->
    case yonder_document_actions:plan(world_view(State),Player,Op,Id,Aux,Text,Page,erlang:system_time(millisecond)) of
        {ok,Plan}->commit_economy(State,Plan);{error,E}->{error,E,State} end;
plan_job(State,Player,{vessel,A,T,Tool})->
    Selected=case yonder_player:selected_item(Player) of {ok,I}->maps:get(id,I);_->none end,
    case Selected=:=Tool of false->{error,<<"The activated item changed">>,State};true->
        case yonder_vessel_actions:plan(world_view(State),Player,A,T,erlang:system_time(millisecond),fun yonder_store:next_item_id/0,roll) of
            {ok,Plan}->commit_economy(State,Plan);{error,E}->{error,E,State} end end;
plan_job(State,Player,{fishing,A,T,Tool,BaitId})->
    Selected=case yonder_player:selected_item(Player) of {ok,I}->maps:get(id,I);_->none end,
    case Selected=:=Tool of false->{error,<<"The activated item changed">>,State};true->
        case yonder_fishing:plan(world_view(State),Player,A,T,erlang:system_time(millisecond),fun yonder_store:next_item_id/0,BaitId) of
            {ok,Plan}->commit_economy(State,Plan);{error,E}->{error,E,State} end end;
plan_job(State,Player,{animal,Act,Id,Tool})->
    Selected=case yonder_player:selected_item(Player) of {ok,I}->maps:get(id,I);_->none end,
    case Selected=:=Tool of false->{error,<<"The activated item changed">>,State};true->
        case yonder_animal_actions:plan(world_view(State),Player,Act,Id,0,<<>>,erlang:system_time(millisecond),fun animal_allocate/1) of
            {ok,Plan}->commit_economy(State,Plan);{error,E}->{error,E,State} end end;
plan_job(State,Player,{mining,Act,Target,Tool}) ->
    Selected=case yonder_player:selected_item(Player) of {ok,I}->maps:get(id,I);_->none end,
    case Selected=:=Tool of false->{error,<<"The activated tool changed">>,State};true->
        case yonder_mining:plan(world_view(State),Player,Act,Target,erlang:system_time(millisecond),fun yonder_store:next_item_id/0) of
            {ok,Plan}->commit_economy(State,Plan);{error,E}->{error,E,State} end end;
plan_job(State,Player,{expansion,Act,Target,Tool}) ->
    Selected=yonder_water:selection(Player),
    case Selected =:= Tool of
      false -> {error,<<"The activated tool changed">>,State};
      true -> case yonder_expansion:plan(world_view(State),Player,Act,Target,erlang:system_time(millisecond),fun yonder_store:next_item_id/0,roll) of
        {ok,Plan}->commit_economy(State,Plan); {error,E}->{error,E,State}
      end
    end;
plan_job(State, Player, {forage_tile, Tx, Ty}) ->
    finish_forage_tile(State, Player, Tx, Ty);
plan_job(State, Player, {craft, Act, TargetId, ToolId}) ->
    finish_craft(State, Player, Act, TargetId, ToolId);
plan_job(State, Player, {dig_tile, Tx, Ty, ToolId}) ->
    finish_dig(State, Player, Tx, Ty, ToolId);
plan_job(State, Player, {bury, Id, ToolId}) ->
    finish_bury(State, Player, Id, ToolId);
plan_job(State, Player, {chop_tree, TreeId, ToolId}) ->
    finish_chop_tree(State, Player, TreeId, ToolId);
plan_job(State, Player, {chop_felled, ItemId, ToolId}) ->
    finish_chop_felled(State, Player, ItemId, ToolId).

start_forage(State,#{mine_cell:=C},_,_) when C=/=0 -> {reply,{error,<<"Forage on the surface">>},State};
start_forage(State, Player, Tx, Ty) ->
    case maps:get(busy, Player, none) of
        none ->
            case yonder_map:tile_reach(
                maps:get(x, Player), maps:get(y, Player), Tx, Ty,
                State#state.width, State#state.height
            ) of
                false ->
                    {reply, {error, <<"Too far to forage">>}, State};
                true ->
                    Face = yonder_map:face_material(State#state.corners, Tx, Ty),
                    case yonder_map:forageable(Face) of
                        false ->
                            {reply, {error, <<"Nothing to forage here">>}, State};
                        true ->
                            case yonder_context:exhausted(world_view(State), Tx, Ty) of
                                true ->
                                    {reply, {error, <<"This area is exhausted">>}, State};
                                false ->
                                    case reserve_forage(State,Player,Tx,Ty) of
                                        {await_economy,Plan,Reserved} ->
                                            {await_economy,Plan#{continuation=>{forage,Tx,Ty}},Reserved};
                                        {ok,_,Reserved} -> start_or_run(Reserved,Player,4,{forage_tile,Tx,Ty});
                                        Error -> pack_job(Error)
                                    end
                            end
                    end
            end;
        _ ->
            {reply, {error, <<"You are busy">>}, State}
    end.

reserve_forage(State,Player,Tx,Ty) ->
    case yonder_context:exhaust_ms() of
        Ms when is_integer(Ms), Ms > 0 ->
            Until = erlang:system_time(millisecond)+Ms,
            Old = maps:get({Tx,Ty},State#state.forage_until,none),
            Plan = (yonder_economy:plan(Player,Player,[]))#{cooldowns=>[{{Tx,Ty},Old,Until}]},
            commit_economy(State,Plan);
        _ -> {ok,[],State}
    end.

finish_forage_tile(State, Player, Tx, Ty) ->
    Face = yonder_map:face_material(State#state.corners, Tx, Ty),
    InReach = yonder_map:tile_reach(
        maps:get(x, Player), maps:get(y, Player), Tx, Ty,
        State#state.width, State#state.height
    ),
    case yonder_map:forageable(Face) andalso InReach of
        false ->
            {error, <<"Nothing to forage here">>, State};
        true ->
            Skill = maps:get(foraging, maps:get(skills, Player)),
            Skill1 = yonder_craft:tick_skill(Skill),
            Skills0 = maps:get(skills, Player),
            P0 = Player#{skills := Skills0#{foraging := Skill1}},
            case yonder_expansion:forage(Face,Skill) of
                empty ->
                    commit_economy(State,yonder_economy:plan(Player,P0,
                        [{skills,P0},{log,<<"You find nothing.">>}]));
                Type ->
                    Ql = yonder_craft:roll_quality(Skill),
                    ItemId = yonder_store:next_item_id(),
                    Item = case Type of
                        garden_seed -> yonder_gardening:forage(ItemId,
                            maps:get(gardening,Skills0,1.0),Ql,erlang:system_time(millisecond));
                        _ -> yonder_item:new(ItemId,Type,Ql,yonder_item:roll_weight(Type))
                    end,
                    W = yonder_item:weight(Item),
                    P1 = yonder_player:add_item(P0, Item),
                    Text = iolist_to_binary(
                        io_lib:format(
                            "You forage a ~s, QL ~.1f, ~.2f kg",
                            [yonder_item:display_name(Item), Ql, W]
                        )
                    ),
                    commit_economy(State,yonder_economy:plan(Player,P1,
                        [{inventory,P1},{skills,P1},{log,Text}]))
            end
    end.

world_view(State) ->
    #{
        corners => State#state.corners,
        walls => State#state.walls,
        items_by_chunk=>State#state.items_by_chunk,expansion_walls=>State#state.expansion_walls,
        stored_items=>State#state.items,
        items => yonder_vessel_animals:project(maps:merge(State#state.items,State#state.vessel_live)), mine_tiles=>State#state.mine_tiles,
        trees => State#state.trees,
        tree_at => State#state.tree_at,
        players => State#state.players,
        width => State#state.width,
        height => State#state.height,
        forage_until => State#state.forage_until
    }.

do_chat(State, Player, Text) ->
    case sanitize_chat(Text) of
        error ->
            {reply, {ok, []}, State};
        {ok, Clean} ->
            Name = maps:get(username, Player),
            broadcast_local(State, {maps:get(x, Player), maps:get(y, Player)},
                            {chat, Name, Clean}),
            {reply, {ok, []}, State}
    end.

sanitize_chat(Bin) when is_binary(Bin) ->
    Ascii = << <<C>> || <<C>> <= Bin, C >= 32, C =< 126 >>,
    case byte_size(Ascii) of
        0 -> error;
        N when N > 180 -> {ok, binary:part(Ascii, 0, 180)};
        _ -> {ok, Ascii}
    end;
sanitize_chat(_) ->
    error.

do_craft(State, Player) ->
    case yonder_craft:craft_wall(Player) of
        {error, Reason} ->
            {reply, {error, Reason}, State};
        {ok, WallQl, Remaining, Carp1, WallW} ->
            Item = yonder_item:new(yonder_store:next_item_id(), wooden_wall, WallQl, WallW),
            Skills1 = maps:get(skills, Player),
            P0 = yonder_mind:gain(yonder_player:clamp_selected(Player#{
                inventory := Remaining ++ [Item],
                skills := Skills1#{carpentry := Carp1}
            })),
            {P1, _} = stamina_plan(State, P0, 5),
            Text = iolist_to_binary(
                io_lib:format("You craft a wooden wall, QL ~.1f", [WallQl])
            ),
            Plan = (yonder_economy:plan(Player,P1,
                [{inventory,P1},{skills,P1},{player_condition,P1},{log,Text}]))#{condition_changed=>true},
            pack_job(commit_economy(State,Plan))
    end.

do_drop(State, Player) ->
    case yonder_player:selected_item(Player) of
        none ->
            {reply, {error, <<"Nothing selected">>}, State};
        {ok, #{id := Id}} ->
            drop_item_id(State, Player, Id)
    end.

drop_item_id(State, Player, Id) ->
    case yonder_player:item_by_id(Player, Id) of
        {ok,#{type:=water}} ->
            {ok,Plan}=yonder_water:drain(world_view(State),Player,{inv,Id}),pack_job(commit_economy(State,Plan));
        none ->
            {reply, {error, <<"No such item">>}, State};
        {ok, Item} ->
            case maps:get(ship_id,Player,0)=:=0 andalso maps:get(mine_cell,Player,0)=:=0 andalso yonder_map:fillable(maps:get(type, Item)) of
                true ->
                    do_fill_drop(State, Player, Item);
                false ->
                    spawn_ground_drop(State, Player, Item)
            end
    end.

spawn_ground_drop(State, Player, Item) ->
    case yonder_vessel:is_vessel(maps:get(type,Item)) of
        true->case yonder_vessel_actions:drop(world_view(State),Player,
            maps:get(id,Item),drop_pose(State,Player),fun yonder_store:next_item_id/0) of
                {ok,Plan}->commit_economy(State,Plan);
                {error,E}->{reply,{error,E},State} end;
        false->spawn_ordinary_drop(State,Player,Item)
    end.

spawn_ordinary_drop(State, #{ship_id:=Sid}=Player, Item) when Sid>0 ->
    case yonder_vessel_deck:drop(world_view(State),Player,Item) of
        {ok,Plan}->commit_economy(State,Plan);
        {error,E}->{reply,{error,E},State} end;
spawn_ordinary_drop(State, Player, Item) ->
    commit_transfer(State, yonder_transfer:drop(Player, maps:get(id,Item), drop_pose(State,Player)), []).

%% Each 20 kg of dirt/peat/sand raises the nearest corner by one height step.
%% Leftover mass stays in inventory; piles under 20 kg drop as ground items.
do_fill_drop(State, Player, Item) ->
    Px = maps:get(x, Player),
    Py = maps:get(y, Player),
    {Cx, Cy} = yonder_map:nearest_corner(
        Px, Py, State#state.width, State#state.height
    ),
    H = yonder_map:corner_height(yonder_terrain:get({Cx, Cy},State#state.corners)),
    W = yonder_item:weight(Item),
    Units = yonder_map:fill_units(W, H),
    case Units of
        0 ->
            spawn_ground_drop(State, Player, Item);
        N ->
            UsedKg = N * yonder_map:dig_kg(),
            Left = W - UsedKg,
            Mat = maps:get(type, Item),
            Id = maps:get(id, Item),
            case consume_fill_mass(Player, Id, Item, Left) of
                {error, Reason} ->
                    {reply, {error, Reason}, State};
                {ok, P1} ->
                    {_NewH, _NewMat, Corners} =
                        yonder_map:apply_fill(State#state.corners, Cx, Cy, Mat, N),
                    Text = iolist_to_binary(
                        io_lib:format(
                            "You dump ~.2f kg of ~s, raising the ground.",
                            [UsedKg, yonder:item_name(Mat)]
                        )
                    ),
                    Plan = yonder_economy:terrain(
                        yonder_economy:plan(Player,P1,[{inventory,P1},{log,Text}]),
                        {Cx,Cy},yonder_terrain:get({Cx,Cy},State#state.corners),yonder_terrain:get({Cx,Cy},Corners)),
                    pack_job(commit_economy(State,Plan))
            end
    end.

consume_fill_mass(Player, Id, Item, Left) ->
    case Left + 1.0e-9 < yonder_item:min_weight() of
        true ->
            case yonder_player:take_id(Player, Id) of
                {error, Reason} -> {error, Reason};
                {ok, _, P1} -> {ok, P1}
            end;
        false ->
            yonder_player:replace_id(Player, Id, Item#{weight => Left})
    end.

do_combine(State, Player, TargetId) ->
    case yonder_player:selected_item(Player) of
        {ok, Keep} ->
            case yonder_player:item_by_id(Player, TargetId) of
                {ok, Add} ->
                    case yonder_item:combine(Keep, Add) of
                        {error, Reason} ->
                            {reply, {error, Reason}, State};
                        {ok, Merged} ->
                            {ok, _, P1} = yonder_player:take_id(Player, TargetId),
                            {ok, P2} = yonder_player:replace_id(P1, maps:get(id, Keep), Merged),
                            {ok, Item} = yonder_player:item_by_id(P2, maps:get(id, Keep)),
                            Text = iolist_to_binary(
                                io_lib:format(
                                    "You combine them into a ~s, QL ~.1f, ~.2f kg.",
                                    [yonder_item:display_name(Item), maps:get(quality, Item),
                                     yonder_item:weight(Item)]
                                )
                            ),
                            pack_job(commit_economy(State,yonder_economy:plan(
                                Player,P2,[{inventory,P2},{log,Text}])))
                    end;
                none ->
                    {reply, {error, <<"No such item">>}, State}
            end;
        _ ->
            {reply, {error, <<"Activate an item first">>}, State}
    end.

do_knap(State, Player, TargetId) ->
    case yonder_craft:knap_knife(Player, TargetId) of
        {error, Reason} ->
            {reply, {error, Reason}, State};
        {ok, KnifeQl, Forage1} ->
            {ok, #{id := ToolId}} = yonder_player:selected_item(Player),
            case yonder_player:take_id(Player, TargetId) of
                {error, Reason} ->
                    {reply, {error, Reason}, State};
                {ok, _Target, P1} ->
                    Knife = yonder_item:new(
                        yonder_store:next_item_id(), crude_knife, KnifeQl
                    ),
                    P2 = yonder_player:add_item(P1, Knife),
                    {ok, WearText, P3} = yonder_player:apply_damage_id(P2, ToolId, ?KNAP_DAMAGE),
                    Skills1 = maps:get(skills, P3),
                    P4 = yonder_mind:gain(P3#{skills := Skills1#{foraging := Forage1}}),
                    {P5, _} = stamina_plan(State, P4, 8),
                    Text0 = iolist_to_binary(
                        io_lib:format(
                            "You chip a ~s, QL ~.1f, ~.2f kg.",
                            [yonder_item:display_name(Knife), KnifeQl, yonder_item:weight(Knife)]
                        )
                    ),
                    Text = case WearText of
                        <<>> -> Text0;
                        _ -> <<Text0/binary, " ", WearText/binary>>
                    end,
                    Plan = (yonder_economy:plan(Player,P5,
                        [{inventory,P5},{skills,P5},{player_condition,P5},{log,Text}]))#{condition_changed=>true},
                    pack_job(commit_economy(State,Plan))
            end
    end.

finish_craft(State, Player, Act, TargetId, ToolId) ->
    case yonder_craft:try_craft(Player, Act, TargetId) of
        {error, Reason} ->
            {error, Reason, State};
        {ok, success, P1, Product, Meta} ->
            Type = maps:get(type, Product),
            Item = yonder_item:new(
                yonder_store:next_item_id(),
                Type,
                maps:get(quality, Product),
                maps:get(weight, Product),
                maps:get(material, Product, yonder_item:default_material(Type))
            ),
            P2 = yonder_player:add_item(P1, Item),
            {ok, WearText, P3} = wear_tool(P2, ToolId, Meta),
            Text0 = iolist_to_binary(
                io_lib:format(
                    "You create a ~s, QL ~.1f, ~.2f kg.",
                    [yonder_item:display_name(Item), maps:get(quality, Item),
                     yonder_item:weight(Item)]
                )
            ),
            commit_economy(State,yonder_economy:plan(Player,P3,
                [{inventory,P3},{skills,P3},{log,join_log(Text0,WearText)}]));
        {ok, fail, P1, Meta} ->
            {ok, WearText, P2} = wear_tool(P1, ToolId, Meta),
            Recipe = maps:get(recipe, Meta),
            MatName = yonder:item_name(maps:get(material, Recipe)),
            Text0 = case maps:get(ruined, Meta, false) of
                true ->
                    iolist_to_binary(
                        io_lib:format("You fail to create a ~s. The ~s is ruined.",
                                      [yonder:item_name(maps:get(product, Recipe)), MatName])
                    );
                false ->
                    iolist_to_binary(
                        io_lib:format("You fail to create a ~s. The ~s is damaged.",
                                      [yonder:item_name(maps:get(product, Recipe)), MatName])
                    )
            end,
            commit_economy(State,yonder_economy:plan(Player,P2,
                [{inventory,P2},{skills,P2},{log,join_log(Text0,WearText)}]))
    end.

wear_tool(Player, none, _) ->
    {ok, <<>>, Player};
wear_tool(Player, ToolId, #{recipe := Recipe}) ->
    yonder_player:apply_damage_id(Player, ToolId, maps:get(tool_wear, Recipe, 0));
wear_tool(Player, _, _) ->
    {ok, <<>>, Player}.

join_log(Text, <<>>) -> Text;
join_log(Text, Extra) -> <<Text/binary, " ", Extra/binary>>.

do_place(State, Player, Edge) ->
    case yonder_map:edge_valid(Edge, State#state.width, State#state.height) of
        false ->
            {reply, {error, <<"Invalid edge">>}, State};
        true ->
            do_place_valid(State, Player, Edge)
    end.

do_place_valid(State, Player, Edge) ->
    case maps:is_key(Edge, State#state.walls) of
        true ->
            {reply, {error, <<"A wall already occupies that edge">>}, State};
        false ->
            case yonder_player:selected_item(Player) of
                none ->
                    {reply, {error, <<"Nothing selected">>}, State};
                {ok, #{type := T}} when T =/= wooden_wall ->
                    {reply, {error, <<"Select a wooden wall to place">>}, State};
                {ok, _} ->
                    {Mx, My} = yonder_map:edge_midpoint(Edge),
                    case yonder_map:in_range({maps:get(x, Player), maps:get(y, Player)}, {Mx, My}, ?PLACE_RANGE) of
                        false ->
                            {reply, {error, <<"Too far from that edge">>}, State};
                        true ->
                            case yonder_player:take_selected(Player) of
                                {error, Reason} ->
                                    {reply, {error, Reason}, State};
                                {ok, Item, P1} ->
                                    Q = maps:get(quality, Item),
                                    Type = maps:get(type, Item),
                                    Plan = yonder_economy:place_wall(Player,P1,{Edge,Type,Q}),
                                    pack_job(commit_economy(State,Plan))
                            end
                    end
            end
    end.

do_dig(State, Player) ->
    {Tx, Ty} = yonder_map:tile_of(
        maps:get(x, Player), maps:get(y, Player),
        State#state.width, State#state.height
    ),
    start_dig(State, Player, Tx, Ty).

start_dig(State, Player, Tx, Ty) ->
    case maps:get(busy, Player, none) of
        none ->
            case yonder_context:check_dig(world_view(State), Player, Tx, Ty) of
                {error, Reason} ->
                    {reply, {error, Reason}, State};
                ok ->
                    {ok, #{id := ToolId}} = yonder_player:selected_item(Player),
                    start_or_run(State, Player, 9, {dig_tile, Tx, Ty, ToolId})
            end;
        _ ->
            {reply, {error, <<"You are busy">>}, State}
    end.

dig_fail_reason(World, Player, {tile, Tx, Ty}) ->
    case yonder_context:check_dig(World, Player, Tx, Ty) of
        {error, Reason} -> Reason;
        ok -> <<"Cannot dig there">>
    end;
dig_fail_reason(_, _, _) ->
    <<"Cannot dig there">>.

finish_dig(State, Player, Tx, Ty, ToolId) ->
    case yonder_context:check_dig(world_view(State), Player, Tx, Ty) of
        {error, Reason} ->
            {error, Reason, State};
        ok ->
            case still_shovel(Player, ToolId) of
                false ->
                    {error, <<"Activate a shovel first">>, State};
                true ->
                    apply_finished_dig(State, Player, Tx, Ty, ToolId)
            end
    end.

still_shovel(Player, ToolId) ->
    case yonder_player:item_by_id(Player, ToolId) of
        {ok, #{type := T}} when T=:=shovel;T=:=metal_shovel -> true;
        _ -> false
    end.

still_hatchet(Player, ToolId) ->
    case yonder_player:item_by_id(Player, ToolId) of
        {ok, #{type := T}} when T=:=hatchet;T=:=metal_hatchet;T=:=metal_axe -> true;
        _ -> false
    end.

start_chop_tree(State, Player, Id) ->
    case maps:get(busy, Player, none) of
        none ->
            case maps:get(Id, State#state.trees, undefined) of
                undefined ->
                    {reply, {error, <<"Nothing to chop">>}, State};
                Tree ->
                    case yonder_context:check_chop_tree(world_view(State), Player, Tree) of
                        {error, Reason} ->
                            {reply, {error, Reason}, State};
                        ok ->
                            {ok, #{id := ToolId}} = yonder_player:selected_item(Player),
                            start_or_run(State, Player, 13, {chop_tree, Id, ToolId})
                    end
            end;
        _ ->
            {reply, {error, <<"You are busy">>}, State}
    end.

start_chop_felled(State, Player, Id) ->
    case maps:get(busy, Player, none) of
        none ->
            case maps:get(Id, State#state.items, undefined) of
                undefined ->
                    {reply, {error, <<"Nothing to chop">>}, State};
                Item ->
                    case yonder_context:check_chop_felled(world_view(State), Player, Item) of
                        {error, Reason} ->
                            {reply, {error, Reason}, State};
                        ok ->
                            {ok, #{id := ToolId}} = yonder_player:selected_item(Player),
                            start_or_run(State, Player, 13, {chop_felled, Id, ToolId})
                    end
            end;
        _ ->
            {reply, {error, <<"You are busy">>}, State}
    end.

finish_chop_tree(State, Player, TreeId, ToolId) ->
    case maps:get(TreeId, State#state.trees, undefined) of
        undefined ->
            {error, <<"Nothing to chop">>, State};
        Tree0 ->
            Tree = yonder_wood:ensure_stats(Tree0),
            case yonder_context:check_chop_tree(world_view(State), Player, Tree) of
                {error, Reason} ->
                    {error, Reason, State};
                ok ->
                    case still_hatchet(Player, ToolId) of
                        false ->
                            {error, <<"Activate a hatchet first">>, State};
                        true ->
                            apply_chop_tree(State, Player, Tree, ToolId)
                    end
            end
    end.

finish_chop_felled(State, Player, ItemId, ToolId) ->
    case maps:get(ItemId, State#state.items, undefined) of
        #{type := felled_tree} = Item ->
            case yonder_context:check_chop_felled(world_view(State), Player, Item) of
                {error, Reason} ->
                    {error, Reason, State};
                ok ->
                    case still_hatchet(Player, ToolId) of
                        false ->
                            {error, <<"Activate a hatchet first">>, State};
                        true ->
                            apply_chop_felled(State, Player, Item, ToolId)
                    end
            end;
        _ ->
            {error, <<"Nothing to chop">>, State}
    end.

tick_woodcutting(Player, Skill1) ->
    Skills1 = maps:get(skills, Player),
    Player#{skills := Skills1#{woodcutting := Skill1}}.

apply_chop_tree(State, Player, Tree, ToolId) ->
    Skill = maps:get(woodcutting, maps:get(skills, Player, #{}), 1.0),
    ToolQl = case yonder_player:item_by_id(Player, ToolId) of
        {ok, Hatchet} -> yonder_craft:effective_ql(Hatchet);
        _ -> 1.0
    end,
    Kind = case yonder_wood:is_stump(Tree) of
        true -> stump;
        false -> tree
    end,
    Amount = yonder_wood:chop_damage(Skill, ToolQl, Kind),
    Tree1 = yonder_wood:apply_chop_damage(Tree, Amount),
    P1 = tick_woodcutting(Player, yonder_craft:tick_skill(Skill)),
    {ok, WearText, P2} = yonder_player:apply_damage_id(P1, ToolId, ?CHOP_WEAR),
    {NewTree,Ground,Events,Text} = case {Kind, maps:get(damage,Tree1) >= 100} of
        {stump,true} -> {gone,[],[],<<"You destroy the stump.">>};
        {tree,true} -> fell_outcome(Tree1,ToolQl,Skill);
        {stump,false} -> {Tree1,[],[],<<"You chop the stump.">>};
        {tree,false} -> {Tree1,[],[],<<"You chop the pine tree.">>}
    end,
    Plan = yonder_economy:plan(Player,P2,
        [{inventory,P2},{skills,P2},{log,join_log(Text,WearText)}]),
    commit_economy(State,Plan#{trees=>[{Tree,NewTree}],ground=>Ground,events=>Events,
        expected_ground=>[{maps:get(id,I),absent} || {put,I}<-Ground]}).

%% Materialize the new identity and quality once, before storage admission.
fell_outcome(Tree, ToolQl, Skill) ->
    Mass = yonder_wood:mass(Tree),
    Ql = yonder_wood:fell_quality(Skill,yonder_wood:quality(Tree),ToolQl),
    Stump = Tree#{stage:=yonder_wood:stump_stage(),damage:=0},
    Ox = max(0.05,min(0.95,maps:get(ox,Tree,0.5)+0.22)),
    Felled = (yonder_item:new(yonder_store:next_item_id(),felled_tree,Ql,Mass,
        yonder_wood:wood_material(Tree)))#{tile_x=>maps:get(tile_x,Tree),tile_y=>maps:get(tile_y,Tree),
            ox=>Ox,oy=>maps:get(oy,Tree,0.5),
            felled_from=>maps:with([scale,yaw],Tree)},
    Text = iolist_to_binary(io_lib:format(
        "The ~s tree falls. A stump remains. QL ~.1f, ~.2f kg.",
        [yonder_wood:species_name(Tree),Ql,Mass])),
    {Stump,[{put,Felled}],[{spawn,Felled}],Text}.

apply_chop_felled(State, Player, Item, ToolId) ->
    Skill = maps:get(woodcutting, maps:get(skills, Player, #{}), 1.0),
    ToolQl = case yonder_player:item_by_id(Player, ToolId) of
        {ok, Hatchet} -> yonder_craft:effective_ql(Hatchet);
        _ -> 1.0
    end,
    Remain = yonder_item:weight(Item),
    P1 = tick_woodcutting(Player, yonder_craft:tick_skill(Skill)),
    {ok, WearText, P2} = yonder_player:apply_damage_id(P1, ToolId, ?CHOP_WEAR),
    MinW = yonder_item:min_weight(),
    {Ground,Events,Text} = case Remain < MinW of
        true ->
            {[{delete,maps:get(id,Item)}],[{remove,Item}],<<"The felled tree is gone.">>};
        false ->
            Take = max(MinW, yonder_wood:log_kg(Remain)),
            Take1 = min(Take, Remain),
            Ql = yonder_wood:log_quality(Skill, maps:get(quality, Item, 1.0), ToolQl),
            Tx = maps:get(tile_x, Item),
            Ty = maps:get(tile_y, Item),
            Ox = max(0.05, min(0.95, maps:get(ox, Item, 0.5) + 0.08)),
            Oy = maps:get(oy, Item, 0.5),
            Log = (yonder_item:new(
                yonder_store:next_item_id(), log, Ql, Take1,
                yonder_item:material(Item)
            ))#{
                tile_x => Tx, tile_y => Ty, ox => Ox, oy => Oy
            },
            Left = Remain - Take1,
            {Trunk,TrunkEvents} = case Left < MinW of
                true -> {[{delete,maps:get(id,Item)}],[{remove,Item}]};
                false -> {[{put,Item#{weight:=Left}}],[]}
            end,
            LogText = iolist_to_binary(
                io_lib:format("You chop a ~s, QL ~.1f, ~.2f kg.",
                    [yonder_item:display_name(Log), Ql, Take1])
            ),
            {Trunk++[{put,Log}],TrunkEvents++[{spawn,Log}],LogText}
    end,
    Id = maps:get(id,Item),
    Expected = [{Id,Item}|[{maps:get(id,I),absent} || {put,I}<-Ground,maps:get(id,I) =/= Id]],
    Plan = yonder_economy:plan(Player,P2,[{inventory,P2},{skills,P2},{log,join_log(Text,WearText)}]),
    commit_economy(State,Plan#{expected_ground=>Expected,ground=>Ground,events=>Events}).

apply_tree_update(State, Tree) ->
    Id = maps:get(id, Tree),
    Old = maps:get(Id, State#state.trees, undefined),
    Index0 = case Old of
        undefined -> State#state.trees_by_chunk;
        _ -> drop_tree_index(State#state.trees_by_chunk, Id, Old)
    end,
    Tx = maps:get(tile_x, Tree),
    Ty = maps:get(tile_y, Tree),
    State1 = State#state{
        trees = (State#state.trees)#{Id => Tree},
        trees_by_chunk = add_tree_index(Index0, Id, Tree),
        tree_at = (State#state.tree_at)#{{Tx, Ty} => Id}
    },
    Msg = case Old of
        undefined -> {tree_spawned, Tree};
        _ -> {tree_updated, Tree}
    end,
    broadcast_object(State1, {Tx, Ty}, Msg),
    State1.

apply_tree_removal(State, Tree) ->
    Id = maps:get(id, Tree),
    Tx = maps:get(tile_x, Tree, 0),
    Ty = maps:get(tile_y, Tree, 0),
    Occ = yonder_map:adjust_tree_occupancy(
        State#state.tree_occupancy, State#state.width, State#state.height, Tx, Ty, -1
    ),
    State1 = State#state{
        trees = maps:remove(Id, State#state.trees),
        trees_by_chunk = drop_tree_index(State#state.trees_by_chunk, Id, Tree),
        tree_at = maps:remove({Tx, Ty}, State#state.tree_at),
        tree_occupancy = Occ,
        distant=(State#state.distant)#{revision=>maps:get(revision,State#state.distant)+1}
    },
    broadcast_object(State1, {Tx, Ty}, {tree_removed, Id}),
    State1.

apply_finished_dig(State, Player, Tx, Ty, ToolId) ->
    Px = maps:get(x, Player),
    Py = maps:get(y, Player),
    {ok, {Cx, Cy}} = yonder_map:open_dig_corner(State#state.corners, Px, Py, Tx, Ty),
    {_NewH, _NewMat, ItemType, Corners} =
        yonder_map:apply_dig(State#state.corners, Cx, Cy),
    Skill = maps:get(digging, maps:get(skills, Player)),
    ToolQl = case yonder_player:item_by_id(Player, ToolId) of
        {ok, Shovel} -> yonder_craft:effective_ql(Shovel);
        _ -> 1.0
    end,
    Ql = yonder_craft:roll_quality(Skill, ToolQl),
    Skill1 = yonder_craft:tick_skill(Skill),
    W = yonder_map:dig_kg(),
    Item = yonder_item:new(yonder_store:next_item_id(), ItemType, Ql, W),
    P1 = yonder_player:add_item(Player, Item),
    Skills1 = maps:get(skills, P1),
    P2 = P1#{skills := Skills1#{digging := Skill1}},
    {ok, WearText, P3} = yonder_player:apply_damage_id(P2, ToolId, ?DIG_WEAR),
    Text0 = iolist_to_binary(
        io_lib:format(
            "You dig up ~.2f kg of ~s, QL ~.1f.",
            [W, yonder_item:display_name(Item), Ql]
        )
    ),
    Plan0 = yonder_economy:terrain(yonder_economy:plan(Player,P3,
        [{inventory,P3},{skills,P3},{log,join_log(Text0,WearText)}]),
        {Cx,Cy},yonder_terrain:get({Cx,Cy},State#state.corners),yonder_terrain:get({Cx,Cy},Corners)),
    Buried = case maps:get({Tx,Ty},State#state.buried,[]) of [] -> none; [Oldest|_] -> Oldest end,
    %% IDs and random outcomes are materialized once before transaction retry.
    SkeletonId = case Buried of none -> 0; _ -> yonder_store:next_item_id() end,
    case yonder_economy:unearth(Plan0,Buried,erlang:system_time(millisecond),SkeletonId) of
        {ok,Plan} -> commit_economy(State,Plan);
        {error,Reason} -> {error,Reason,State}
    end.

snapshot(State, Players) ->
    #{
        width => State#state.width,
        height => State#state.height,
        chunk_size => yonder_map:chunk_size(),
        water_height => yonder_map:water_height(),
        players => Players
    }.

chunk_msg(State, {Cx, Cy} = Chunk) ->
    {Ox, Oy, Tw, Th} = yonder_map:chunk_rect(
        Cx, Cy, State#state.width, State#state.height
    ),
    Walls = maps:to_list(maps:get(Chunk, State#state.walls_by_chunk, #{})),
    ItemIds = maps:keys(maps:get(Chunk, State#state.items_by_chunk, #{})),
    Items = [
        maps:get(Id, State#state.items)
        || Id <- ItemIds, maps:is_key(Id, State#state.items)
    ],
    TreeIds = maps:keys(maps:get(Chunk, State#state.trees_by_chunk, #{})),
    Trees = [
        maps:get(Id, State#state.trees)
        || Id <- TreeIds, maps:is_key(Id, State#state.trees)
    ],
    {Packed,Cache} = packed_chunk(State,Chunk,Ox,Oy,Tw,Th),
    {{chunk_data, #{
        x => Cx, y => Cy, tw => Tw, th => Th,
        corners => Packed, habitat=>yonder_terrain:habitat_page(State#state.corners,Cx,Cy),
        walls => Walls, items => Items, trees => Trees
    }},State#state{terrain_cache=Cache}}.

packed_chunk(State,Chunk,Ox,Oy,Tw,Th) ->
    case yonder_cache:get(State#state.terrain_cache,Chunk) of
        {hit,Packed,Cache} ->
            yonder_metrics:add(terrain_cache_hits), {Packed,Cache};
        {miss,Cache} ->
            yonder_metrics:add(terrain_cache_misses),
            Packed = yonder_proto:encode_corner_list(
                yonder_map:chunk_corners(State#state.corners,Ox,Oy,Tw,Th)),
            {_,Next} = yonder_cache:put(Cache,Chunk,Packed),
            {Packed,Next}
    end.

invalidate_terrain(State,Terrain) ->
    lists:foldl(fun({{X,Y},_,_},Cache) ->
        lists:foldl(fun(C,Acc) -> yonder_cache:invalidate(Acc,C) end,Cache,
            yonder_map:chunks_for_corner(X,Y,State#state.width,State#state.height))
    end,State#state.terrain_cache,Terrain).

terrain_near(State,P) ->
    {Cx,Cy}=yonder_map:chunk_of(maps:get(x,P),maps:get(y,P)),
    [{X,Y} || X<-lists:seq(max(0,Cx-1),min((State#state.width-1) div 32,Cx+1)),
        Y<-lists:seq(max(0,Cy-1),min((State#state.height-1) div 32,Cy+1))].
terrain_interest(State,P)->terrain_seams(State,yonder_map:interest_chunks(maps:get(x,P),maps:get(y,P),State#state.width,State#state.height)).
terrain_seams(State,Chunks)->lists:usort([{X+Dx,Y+Dy} || {X,Y}<-Chunks,Dx<-[0,1],Dy<-[0,1],
    (X+Dx)*32<State#state.width,(Y+Dy)*32<State#state.height]).
terrain_tick(State) ->
    Wait=State#state.terrain_waiting,
    Next=lists:foldl(fun({_User,{Context,Base}},St)->
        case is_process_alive(maps:get(session,Context)) andalso erlang:monotonic_time(millisecond)<maps:get(deadline,Context) of
            true->wait_join_terrain(St,Context,Base); false->reject_join(St,Context)
        end
    end,State#state{terrain_waiting=#{}},maps:to_list(Wait)),
    #{pages:=Pages,pending:=Pending,limit:=Limit}=yonder_store_pg:terrain_status(),
    case yonder_router:pressure() orelse Pages+Pending>=Limit-8 of
        true->
            {SpawnX,SpawnY}=yonder_civic_service:spawn_position({State#state.spawn_x,State#state.spawn_y}),Spawn=#{x=>SpawnX,y=>SpawnY},
            Active=lists:append([terrain_near(Next,P) || P<-maps:values(Next#state.players)]),
            Joining=lists:append([case maps:get(mode,C) of immediate->terrain_interest(Next,P); staged->terrain_near(Next,P) end ||
                {C,P}<-maps:values(maps:merge(Next#state.terrain_waiting,Next#state.joining_pins))]),
            Streaming=terrain_seams(Next,yonder_streams:resident_chunks(Next#state.streams)),
            Pins=maps:from_keys(terrain_near(Next,Spawn)++Active++Joining++Streaming,true),
            evict_terrain(Next,Pins,32);
        false->Next
    end.
evict_terrain(State,_,0)->State;
evict_terrain(State,Pins,N)->
    case gb_trees:is_empty(State#state.terrain_age) of
        true->State;
        false->
            {_,Key,Rest}=gb_trees:take_smallest(State#state.terrain_age),
            case maps:is_key(Key,Pins) of
                true->Age=State#state.terrain_clock+1,
                    evict_terrain(State#state{terrain_age=gb_trees:insert(Age,Key,Rest),terrain_clock=Age},Pins,N-1);
                false->yonder_store_pg:forget_chunks([Key]),
                    evict_terrain(State#state{terrain_cache=yonder_cache:invalidate(State#state.terrain_cache,Key),terrain_age=Rest,corners=yonder_terrain:remove(State#state.corners,[Key])},Pins,N-1)
            end
    end.

object_loaded(Message,State)->
    case yonder_store_pg:object_message(Message) of
        {loaded,Key,{Trees,Walls,Items,Buried,Cool}}->
            Added=maps:map(fun(_,#{until_ms:=U})->U end,Cool),
            maps:foreach(fun(K,U)->yonder_expiry:replace(State#state.forage_expiry,K,maps:get(K,State#state.forage_until,0),U) end,Added),
            Forage=maps:merge(State#state.forage_until,Added),Clock=State#state.object_clock+1,
            LoadedState=State#state{trees=maps:merge(State#state.trees,Trees),walls=maps:merge(State#state.walls,Walls),
                mine_tiles=maps:fold(fun(_,I,A)->yonder_mining:index_put(A,I) end,State#state.mine_tiles,Items),
                items=maps:merge(State#state.items,Items),expansion_walls=yonder_expansion:blocked_edges(maps:merge(State#state.items,Items)),locked_doors=yonder_lock:door_locks(maps:merge(State#state.items,Items)),buried=maps:merge(State#state.buried,Buried),
                trees_by_chunk=maps:fold(fun(I,T,A)->add_tree_index(A,I,T) end,State#state.trees_by_chunk,Trees),
                items_by_chunk=maps:fold(fun(I,T,A)->replace_item_index(A,State#state.items,I,T) end,State#state.items_by_chunk,Items),
                walls_by_chunk=maps:fold(fun(E,V,A)->add_wall_index(A,E,V,State#state.width,State#state.height) end,State#state.walls_by_chunk,Walls),
                tree_at=maps:merge(State#state.tree_at,yonder_map:index_trees_by_tile(Trees)),
                forage_until=Forage,
                object_age=gb_trees:insert(Clock,Key,State#state.object_age),object_clock=Clock},
            refresh_changed_ground_containers(refresh_lock_players(vessel_hydrate(LoadedState,Items)),State,[{put,I}||I<-maps:values(Items)]);
        _->State
    end.
object_tick(State)->
    #{bytes:=Bytes,pending:=Pending,limit:=Limit}=yonder_store_pg:object_status(),
    #{pending:=Commits}=yonder_store_pg:commit_status(),
    case (yonder_router:pressure() orelse Bytes+Pending*41943040>=Limit-83886080) andalso Commits=:=0 of
        false->State;
        true->
            {SpawnX,SpawnY}=yonder_civic_service:spawn_position({State#state.spawn_x,State#state.spawn_y}),Spawn=#{x=>SpawnX,y=>SpawnY},
            %% Pin collision/action neighbours and unfinished streams, not the
            %% entire rendered window. A dense window can exhaust read headroom
            %% with every resident page pinned, leaving streaming retrying forever.
            Active=lists:append([terrain_near(State,P) || P<-maps:values(State#state.players)]),
            Joining=lists:append([case maps:get(mode,C) of immediate->terrain_interest(State,P); staged->terrain_near(State,P) end ||
                {C,P}<-maps:values(maps:merge(State#state.terrain_waiting,State#state.joining_pins))]),
            Streaming=terrain_seams(State,yonder_streams:resident_chunks(State#state.streams)),
            evict_objects(State,maps:from_keys(terrain_near(State,Spawn)++Active++Joining++Streaming,true),2)
    end.
evict_objects(State,_,0)->State;
evict_objects(State,Pins,N)->
    case gb_trees:is_empty(State#state.object_age) of
        true->State;
        false->{_,Key,Rest}=gb_trees:take_smallest(State#state.object_age),
            case maps:is_key(Key,Pins) of
                true->Clock=State#state.object_clock+1,
                    evict_objects(State#state{object_age=gb_trees:insert(Clock,Key,Rest),object_clock=Clock},Pins,N-1);
                false->
                    yonder_store_pg:forget_objects(Key),
                    Next=drop_object_chunk(State#state{object_age=Rest},Key),
                    evict_objects(Next,Pins,N-1)
            end
    end.

drop_object_chunk(State,Key)->
                    yonder_store_pg:forget_objects(Key),
                    TreeIds=maps:keys(maps:get(Key,State#state.trees_by_chunk,#{})),
                    ItemIds=[I || I<-maps:keys(maps:get(Key,State#state.items_by_chunk,#{})), {ok,Item}<-[maps:find(I,State#state.items)], not lists:any(fun(K)->K=/=Key andalso yonder_store_pg:objects_loaded(K) end,yonder_expansion_storage:chunks(Item))],
                    [yonder_animal_sim:remove(State#state.animal_index,I)||I<-ItemIds],
                    WallKeys=[E || E={_,X,Y}<-maps:keys(maps:get(Key,State#state.walls_by_chunk,#{})),
                        {min(X,State#state.width-1) div 32,min(Y,State#state.height-1) div 32}=:=Key],
                    TreeAt=lists:foldl(fun(I,A)->T=maps:get(I,State#state.trees),maps:remove({maps:get(tile_x,T),maps:get(tile_y,T)},A) end,State#state.tree_at,TreeIds),
                    WallIndex=lists:foldl(fun(E,A)->lists:foldl(fun(C,B)->
                        Cell=maps:remove(E,maps:get(C,B,#{})),case map_size(Cell) of 0->maps:remove(C,B); _->B#{C=>Cell} end
                    end,A,yonder_map:chunks_for_wall(E,State#state.width,State#state.height)) end,State#state.walls_by_chunk,WallKeys),
                    {Cx,Cy}=Key,Tiles=[{X,Y} || X<-lists:seq(Cx*32,Cx*32+31),Y<-lists:seq(Cy*32,Cy*32+31)],
                    CoolKeys=[K || K<-Tiles,maps:is_key(K,State#state.forage_until)],
                    lists:foreach(fun(K)->ets:delete(State#state.forage_expiry,{maps:get(K,State#state.forage_until),K}) end,CoolKeys),
    State#state{vessel_live=maps:without(ItemIds,State#state.vessel_live),mine_tiles=lists:foldl(fun(Id,A)->yonder_mining:index_remove(A,maps:get(Id,State#state.items)) end,State#state.mine_tiles,ItemIds),trees=maps:without(TreeIds,State#state.trees),items=maps:without(ItemIds,State#state.items),expansion_walls=yonder_expansion:blocked_edges(maps:without(ItemIds,State#state.items)),locked_doors=yonder_lock:door_locks(maps:without(ItemIds,State#state.items)),
                        walls=maps:without(WallKeys,State#state.walls),buried=maps:without(Tiles,State#state.buried),
                        trees_by_chunk=maps:remove(Key,State#state.trees_by_chunk),items_by_chunk=maps:remove(Key,State#state.items_by_chunk),
                        walls_by_chunk=WallIndex,tree_at=TreeAt,forage_until=maps:without(CoolKeys,State#state.forage_until)}.

refresh_replicas(State)->
    case yonder_store_pg:commit_status() of
        #{pending:=0}->
            lists:foldl(fun refresh_replica/2,State,yonder_router:invalidations());
        _->State
    end.
refresh_replica(Key,State)->
    case yonder_store_pg:invalidate_replica(Key) of
        ok->refresh_replica_ready(Key,State);
        {error,_}->ets:insert(yonder_replica_dirty,{{self(),Key},true}),State end.
%% Animal/object edits do not invalidate collision terrain or cancel terrain
%% reads. Continuous motion across a seam must not starve player movement.
refresh_replica_ready({animal_objects,X,Y},State)->
    Key={X,Y},Next=drop_object_chunk(State,Key),
    Next#state{object_age=gb_trees:from_orddict([{A,K} || {A,K}<-gb_trees:to_list(Next#state.object_age),K=/=Key])};
refresh_replica_ready({objects,X,Y},State)->
    Key={X,Y},Next=drop_object_chunk(State,Key),
    lists:foldl(fun({Id,P},St)->
        Wanted=sets:to_list(maps:get(chunks,P)),Added=[K || K<-Wanted,K=:=Key],
        case Added of []->St;_->kick_stream(St#state{streams=yonder_streams:update(St#state.streams,Id,
            prioritise_chunks(Wanted,{maps:get(x,P),maps:get(y,P)}),Added)}) end
    end,Next#state{object_age=gb_trees:from_orddict([{A,K} || {A,K}<-gb_trees:to_list(Next#state.object_age),K=/=Key])},maps:to_list(Next#state.players));
refresh_replica_ready({X,Y}=Key,State)->
    Next=drop_object_chunk(State,Key),
    Corners=yonder_terrain:remove(Next#state.corners,[Key]),
    Affected=[{X+Dx,Y+Dy} || Dx<-[-1,0],Dy<-[-1,0],X+Dx>=0,Y+Dy>=0],
    Cache=lists:foldl(fun(K,C)->yonder_cache:invalidate(C,K) end,Next#state.terrain_cache,Affected),
    lists:foldl(fun({Id,P},St)->
        Wanted=sets:to_list(maps:get(chunks,P)),Added=[K || K<-Affected,lists:member(K,Wanted)],
        case Added of []->St;_->kick_stream(St#state{streams=yonder_streams:update(St#state.streams,Id,
            prioritise_chunks(Wanted,{maps:get(x,P),maps:get(y,P)}),Added)}) end
    end,Next#state{corners=Corners,terrain_cache=Cache,
        terrain_age=gb_trees:from_orddict([{A,K} || {A,K}<-gb_trees:to_list(Next#state.terrain_age),K=/=Key]),
        object_age=gb_trees:from_orddict([{A,K} || {A,K}<-gb_trees:to_list(Next#state.object_age),K=/=Key])},maps:to_list(Next#state.players)).

prioritise_chunks(Chunks,{X,Y}) ->
    {Cx,Cy} = yonder_map:chunk_of(X,Y),
    [C || {_,C} <- lists:sort([{(I-Cx)*(I-Cx)+(J-Cy)*(J-Cy),{I,J}} || {I,J} <- Chunks])].

refresh_chunks(State, PlayerId) ->
    case maps:get(PlayerId, State#state.players, undefined) of
        undefined ->
            State;
        Player ->
            Wanted = sets:from_list(yonder_map:interest_chunks(
                maps:get(x, Player), maps:get(y, Player),
                State#state.width, State#state.height
            ),[{version,2}]),
            Have = maps:get(chunks, Player, sets:new([{version,2}])),
            Sid = maps:get(session, Player),
            Added = sets:to_list(sets:subtract(Wanted,Have)),
            Ordered = prioritise_chunks(sets:to_list(Wanted),
                {maps:get(x,Player),maps:get(y,Player)}),
            State2 = case {maps:get(streaming,Player,false),maps:get(stream_ready,Player,false)} of
                {true,true} -> kick_stream(State#state{streams=
                    yonder_streams:update(State#state.streams,PlayerId,Ordered,Added)});
                {true,false} -> State;
                {false,_} -> kick_stream(State#state{streams=yonder_streams:update(State#state.streams,PlayerId,Ordered,Added)})
            end,
            lists:foreach(
                fun({Cx, Cy}) -> yonder_session:push(Sid, {chunk_unload, Cx, Cy}) end,
                sets:to_list(sets:subtract(Have, Wanted))
            ),
            put_player(State2, Player#{chunks := Wanted})
    end.

kick_stream(#state{stream_running=true}=State) -> State;
kick_stream(State) ->
    case yonder_streams:size(State#state.streams) of
        0 -> State;
        _ -> self() ! stream_chunk, State#state{stream_running=true}
    end.
stream_one(State) ->
    case yonder_streams:next(State#state.streams) of
        none -> State;
        {Id,Request,Streams} ->
            Next = State#state{streams=Streams},
            case maps:get(Id,Next#state.players,undefined) of
                undefined -> kick_stream(Next#state{streams=yonder_streams:remove(Streams,Id)});
                #{session:=Sid} ->
                    Started = erlang:monotonic_time(microsecond),
                    Result = case Request of
                        {chunk,C} ->
                            case yonder_store_pg:terrain_request(terrain_seams(Next,[C])) of
                                true->
                                    Epoch=erlang:unique_integer([positive,monotonic]),
                                    {Cx,Cy}=C,{Ox,Oy,Tw,Th}=yonder_map:chunk_rect(Cx,Cy,Next#state.width,Next#state.height),
                                    {Packed,Cache}=packed_chunk(Next,C,Ox,Oy,Tw,Th),
                                    yonder_session:push(Sid,{chunk_begin,Epoch,#{x=>Cx,y=>Cy,tw=>Tw,th=>Th,corners=>Packed,
                                        habitat=>yonder_terrain:habitat_page(Next#state.corners,Cx,Cy),walls=>[],items=>[],trees=>[]}}),
                                    Next#state{terrain_cache=Cache,streams=yonder_streams:continue_chunk(Streams,Id,C,Epoch,yonder_store_pg:stream_revision(C),0)};
                                false->
                                    yonder_metrics:add(stream_waiting_for_residency),
                                    Player=maps:get(Id,Next#state.players),
                                    Jobs=yonder_streams:update(Streams,Id,prioritise_chunks(sets:to_list(maps:get(chunks,Player)),
                                        {maps:get(x,Player),maps:get(y,Player)}),[C]),
                                    erlang:send_after(2,self(),stream_chunk),Next#state{streams=Jobs,stream_running=true}
                            end;
                        {page,C,Epoch,Revision,Offset,After}->stream_objects(Next,Id,Sid,C,Epoch,Revision,Offset,After);
                        distant -> stream_distant(Next,Id,Sid,0);
                        {distant,Offset} -> stream_distant(Next,Id,Sid,Offset)
                    end,
                    yonder_metrics:observe(stream_chunk,erlang:monotonic_time(microsecond)-Started),
                    kick_stream(Result)
            end
    end.
stream_objects(State,Id,Sid,Chunk,Epoch,Revision,Offset,After)->
    %% Animal-only replica refreshes may retire the object bundle, but do not
    %% invalidate stationary scenery or its cursor. Wait without clearing the client.
    case yonder_store_pg:objects_loaded(Chunk) of
        false->
            yonder_store_pg:terrain_request(terrain_seams(State,[Chunk])),
            erlang:send_after(2,self(),stream_chunk),
            State#state{stream_running=true,streams=yonder_streams:continue_chunk(State#state.streams,Id,Chunk,Epoch,Revision,Offset,After)};
        true->stream_resident_objects(State,Id,Sid,Chunk,Epoch,Revision,Offset,After)
    end.
stream_resident_objects(State,Id,Sid,{X,Y}=Chunk,Epoch,Revision,Offset,After)->
    case yonder_store_pg:stream_revision(Chunk)=:=Revision of
        false->P=maps:get(Id,State#state.players),
            State#state{streams=yonder_streams:update(State#state.streams,Id,prioritise_chunks(sets:to_list(maps:get(chunks,P)),{maps:get(x,P),maps:get(y,P)}),[Chunk])};
        true->
            Walls=[{wall,E,V} || {E,V}<-lists:sort(maps:to_list(maps:get(Chunk,State#state.walls_by_chunk,#{})))],
            Items=[{item,I} || I<-lists:sort(maps:keys(maps:get(Chunk,State#state.items_by_chunk,#{})))],
            Trees=[{tree,I} || I<-lists:sort(maps:keys(maps:get(Chunk,State#state.trees_by_chunk,#{})))],
            {Page,Last,NextKey}=stream_object_page(Walls,Items,Trees,After),
            %% Cleanup is best effort, not a prerequisite for reading scenery.
            %% An expired corpse can legitimately contain more than the decay
            %% transaction's 64-row budget. Retrying that error here forever
            %% blocks this page and every neighbouring chunk behind it.
            %% Publish committed state; successful cleanup sends ordered deltas
            %% and invalidates unfinished pages when its commit is applied.
            Decays=[settle_stream_item(maps:get(I,State#state.items)) || {item,I}<-Page],
            yonder_metrics:add(stream_cleanup_deferred,length([E || E={error,_}<-Decays])),
            Msg=#{x=>X,y=>Y,walls=>[{E,V} || {wall,E,V}<-Page],items=>[maps:get(I,State#state.items) || {item,I}<-Page],trees=>[maps:get(I,State#state.trees) || {tree,I}<-Page]},
            yonder_session:push(Sid,{object_page,Epoch,Offset,Last,Msg}),
            [yonder_session:push(Sid,combat_animal_message(I))||#{animal:=_}=I<-maps:get(items,Msg)],
            case Last of 1->State; 0->State#state{streams=yonder_streams:continue_chunk(State#state.streams,Id,Chunk,Epoch,Revision,Offset+length(Page),NextKey)} end
    end.

%% A key cursor survives animals entering/leaving before the current page.
%% Wire offsets still count emitted objects, as required by the client protocol.
stream_object_page(Walls,Items,Trees,After)->
    Keyed=[{{0,E},V} || V={wall,E,_}<-Walls]++
          [{{1,I},V} || V={item,I}<-Items]++[{{2,I},V} || V={tree,I}<-Trees],
    Remaining=[{K,V} || {K,V}<-Keyed,After=:=none orelse K>After],
    Taken=lists:sublist(Remaining,64),
    {[V || {_,V}<-Taken],case length(Remaining)=<64 of true->1;false->0 end,
        case Taken of []->After;_->element(1,lists:last(Taken)) end}.

stream_distant(State,Id,Sid,Offset0) ->
    %% Pages carry independent revisions on the client. Unrelated regional
    %% terrain updates must not restart a large overview before its final page.
    Page=yonder_distant:page(State#state.distant,State#state.tree_occupancy,Offset0),
    P=maps:get(Id,State#state.players),Next=put_player(State,P#{distant_revision=>maps:get(revision,Page)}),
    yonder_session:push(Sid,{distant_page,Page}),
    case maps:get(more,Page) of
        true->Next#state{streams=yonder_streams:continue_distant(Next#state.streams,Id,maps:get(offset,Page)+maps:get(count,Page))};
        false->Next
    end.
distant_msg(State) -> yonder_distant:grid(State#state.distant,State#state.tree_occupancy).

broadcast_object(State,_,{item_spawned,I}=Msg) ->
    broadcast_chunks(State,yonder_expansion_storage:chunks(I),Msg);
broadcast_object(State,{Tx,Ty},Msg) ->
    broadcast_chunks(State,[yonder_map:chunk_of(Tx,Ty)],Msg).
broadcast_chunks(_State,Chunks,Msg) ->
    yonder_session:push_many(yonder_router:subscribers(Chunks),Msg).

broadcast_local(State,{X,Y},Msg) ->
    yonder_session:push_many([maps:get(session,V) || V<-yonder_router:nearby(X,Y,State#state.width,State#state.height)],Msg).

%% Rare timer (climate), not per-move. O(online players).
broadcast_all(State, Msg) ->
    maps:fold(
        fun(_Id, Player, ok) ->
            case Player of
                #{session := Sid} -> yonder_session:push(Sid, Msg);
                _ -> ok
            end,
            ok
        end,
        ok,
        State#state.players
    ).

%% Debug hour/weather/date jumps. The 5 s climate tick does not fold players.
publish_climate(State,Clim)->yonder_router:set_climate(Clim),apply_climate(State,Clim).

apply_climate(State0, Clim) ->
    State = State0#state{climate = Clim},
    broadcast_all(State, yonder_climate:msg(Clim)),
    Players = maps:filter(fun(_,P)->yonder_store_pg:terrain_request(terrain_near(State,P)) end,State#state.players),
    maps:fold(
        fun(_Id, Player, St) ->
            Ambient = yonder_climate:ambient_temperature(
                Clim,
                maps:get(x, Player, 0.0),
                maps:get(y, Player, 0.0)
            ),
            {P1, _} = touch_condition(St, Player, fun(C) ->
                yonder_condition:apply_ambient(C, Ambient)
            end),
            push_condition(P1),
            put_player(St, P1)
        end,
        State,
        Players
    ).

nearby_player_ids(State,{X,Y},ExceptId)->
    [Id || #{id:=Id}<-yonder_router:nearby(X,Y,State#state.width,State#state.height),Id=/=ExceptId].
public_with_z(_State,Id)->yonder_router:public(Id).
refresh_player_aoi(State,Id)->observer_poses(Id,State).

index_walls(Walls, W, H) ->
    maps:fold(
        fun(Edge, Val, Acc) -> add_wall_index(Acc, Edge, Val, W, H) end,
        #{},
        Walls
    ).

add_wall_index(Index, Edge, Val, W, H) ->
    lists:foldl(
        fun(C, Acc) ->
            Cell = maps:get(C, Acc, #{}),
            Acc#{C => Cell#{Edge => Val}}
        end,
        Index,
        yonder_map:chunks_for_wall(Edge, W, H)
    ).

index_items(Items) ->
    maps:fold(
        fun(Id, Item, Acc) -> add_item_index(Acc, Id, Item) end,
        #{},
        Items
    ).

%% A neighbour's new chunk can arrive before invalidation of its old chunk.
%% Replace the previous footprint when accepting a moving object's snapshot.
replace_item_index(Index, Items, Id, Item) ->
    Clean=case maps:find(Id,Items) of
        {ok,Previous}->drop_item_index(Index,Id,Previous);
        error->Index
    end,
    add_item_index(Clean,Id,Item).

add_item_index(Index, Id, Item) ->
    yonder_animal_sim:put(get(yonder_animal_index),Item),
    lists:foldl(
        fun(C, Acc) ->
            Cell = maps:get(C, Acc, #{}),
            Acc#{C => Cell#{Id => true}}
        end,
        Index,
        yonder_expansion_storage:chunks(Item)
    ).

drop_item_index(Index, Id, Item) ->
    lists:foldl(
        fun(C, Acc) ->
            Cell = maps:remove(Id, maps:get(C, Acc, #{})),
            case maps:size(Cell) of
                0 -> maps:remove(C, Acc);
                _ -> Acc#{C => Cell}
            end
        end,
        Index,
        yonder_expansion_storage:chunks(Item)
    ).

index_trees(Trees) ->
    maps:fold(
        fun(Id, Tree, Acc) -> add_tree_index(Acc, Id, Tree) end,
        #{},
        Trees
    ).

add_tree_index(Index, Id, #{tile_x := Tx, tile_y := Ty}) ->
    lists:foldl(
        fun(C, Acc) ->
            Cell = maps:get(C, Acc, #{}),
            Acc#{C => Cell#{Id => true}}
        end,
        Index,
        yonder_map:chunks_for_item(Tx, Ty)
    ).

drop_tree_index(Index, Id, #{tile_x := Tx, tile_y := Ty}) ->
    lists:foldl(
        fun(C, Acc) ->
            Cell = maps:remove(Id, maps:get(C, Acc, #{})),
            case maps:size(Cell) of
                0 -> maps:remove(C, Acc);
                _ -> Acc#{C => Cell}
            end
        end,
        Index,
        yonder_map:chunks_for_item(Tx, Ty)
    ).

player_condition(#{condition:=C})->C;
player_condition(_)->yonder_condition:new().

advance_condition(State, Player, Fun) ->
    Now = erlang:monotonic_time(microsecond),
    Cond0 = player_condition(Player),
    Last = maps:get(last_condition_us, Cond0, Now),
    Dt = max(0.0, (Now - Last) / 1000000.0),
    Ambient = yonder_climate:ambient_temperature(
        State#state.climate,
        maps:get(x, Player, 0.0),
        maps:get(y, Player, 0.0)
    ),
    Swimming = maps:get(ship_id,Player,0)=:=0 andalso yonder_locomotion:mode(Player)=/=falling andalso maps:get(mine_cell,Player,0)=:=0 andalso yonder_map:swimming(
        State#state.corners,
        maps:get(x, Player, 0.0),
        maps:get(y, Player, 0.0),
        State#state.width,
        State#state.height
    ),
    Moving = case Swimming of true->maps:get(swimming_moving,Player,false);false->maps:get(moving,Player,false) end =:= true,
    EffectiveAmbient=case maps:get(mine_cell,Player,0) of 0->Ambient;_->yonder_mining_config:get(underground_ambient) end,
    Cond1 = Fun(yonder_condition:advance(Cond0, Dt, EffectiveAmbient, #{
        swimming => Swimming,
        locomotion_active => yonder_locomotion:active(Player),
        moving => Moving
    })),
    {Player#{condition=>Cond1#{last_condition_us=>Now}},Cond0,Dt}.

touch_condition(State, Player, Fun) ->
    {Physiology,Cond0,Dt}=advance_condition(State,Player,Fun),
    case maps:find(id,Player) of
        {ok,Id} ->
            case player_storage_busy(State,Id) of
                true -> {Physiology,Cond0};
                false ->
                    {Sipped,Cond2}=sip_busy(Physiology,Dt),
                    case maps:get(inventory,Physiology)=:=maps:get(inventory,Sipped) andalso
                            maps:get(condition,Physiology)=:=Cond2 of
                        true -> {Physiology,Cond0};
                        false ->
                            Plan=condition_plan(Physiology,Sipped,#{consume_progress=>true}),
                            _=yonder_store_pg:submit_economy(Plan,command_context(Plan,#{kind=>sip,player=>Id})),
                            {Physiology,Cond0}
                    end
            end;
        error -> {Physiology,Cond0}
    end.

condition_plan(Before,After,Extra) ->
    Old=maps:get(condition,Before),New=maps:get(condition,After),
    Delta=maps:from_list([{K,maps:get(K,New)-maps:get(K,Old)} ||
        K<-[stamina,hunger,thirst,malnutrition,nutrition_reserve,temperature,wetness]]),
    Plan=maps:merge(yonder_economy:plan(Before,After,[]),Extra#{condition_delta=>Delta}),
    case maps:get(busy,Before,none) of #{command:=Command}->Plan#{command=>Command}; _->Plan end.
apply_condition_delta(Current,Delta) ->
    maps:fold(fun(K,D,C)->
        Max=case K of nutrition_reserve->yonder_condition:cfg(max_nutrition_reserve); _->100.0 end,
        C#{K=>max(0.0,min(Max,maps:get(K,C)+D))}
    end,Current,Delta).

sip_busy(Player, Dt) ->
    case maps:get(busy, Player, none) of
        #{consume := Cons} = Busy ->
            C = maps:get(condition, Player),
            {C1, Cons1} = yonder_condition:sip(C, Cons, Dt),
            P1 = Player#{condition := C1, busy := Busy#{consume := Cons1}},
            {apply_consume_mass(P1, Cons1), C1};
        _ ->
            {Player, maps:get(condition, Player)}
    end.

schedule_followup(State, #{awaiting_respawn:=true}=Player) ->
    cancel_condition_timer(Player),
    Waiting=Player#{condition_timer=>none},
    {put_player(State,Waiting),Waiting};
schedule_followup(State, Player) ->
    Id = maps:get(id, Player),
    Want = followup_interval(Player),
    OldRef = maps:get(condition_timer, Player, none),
    OldMs = maps:get(condition_timer_ms, Player, none),
    case {OldRef, OldMs} of
        {Ref, Want} when Ref =/= none ->
            {put_player(State, Player), Player};
        {none, _} ->
            start_followup(State, Player, Id, Want);
        {Ref, _} ->
            erlang:cancel_timer(Ref),
            start_followup(State, Player#{condition_timer => none}, Id, Want)
    end.

followup_interval(Player) ->
    case yonder_condition:needs_followup(maps:get(condition, Player, #{}))
        orelse is_consuming(Player)
    of
        true -> yonder_condition:followup_ms();
        false -> yonder_condition:idle_followup_ms()
    end.

start_followup(State, Player, Id, Ms) ->
    Ref = erlang:send_after(Ms, self(), {condition_tick, Id}),
    P1 = Player#{condition_timer => Ref, condition_timer_ms => Ms},
    {put_player(State, P1), P1}.

is_consuming(#{busy := #{consume := _}}) -> true;
is_consuming(_) -> false.

stamina_plan(State, Player, Act) ->
    Cost=yonder_condition:stamina_cost(Act),
    {Next,Old}=touch_condition(State, Player, fun(C) -> yonder_condition:consume_stamina(C,Cost) end),
    {Next#{economic_stamina_cost=>Cost},Old}.

maybe_push_condition(OldC, Player) ->
    NewC = maps:get(condition, Player, #{}),
    case yonder_condition:display_key(OldC) =/= yonder_condition:display_key(NewC)
        orelse yonder_condition:stamina_zero(OldC) =/= yonder_condition:stamina_zero(NewC)
    of
        true -> push_condition(Player);
        false -> ok
    end.

push_condition(#{session := Sid} = Player) ->
    yonder_session:push(Sid, {player_condition, #{condition => maps:get(condition, Player)}});
push_condition(_) ->
    ok.

do_condition_tick(State, PlayerId) ->
    case maps:get(PlayerId, State#state.players, undefined) of
        #{awaiting_respawn:=true,respawn_confirmed:=false}->State;
        undefined -> State;
        #{leaving:=true} -> State;
        Player ->
            P0 = Player#{condition_timer => none},
            {P1, _} = touch_condition(State, P0, fun(C) -> C end),
            case maps:get(pending_death,P1,false) orelse yonder_condition:is_dead(maps:get(condition, P1, #{})) of
                true ->
                    death_state(do_respawn(put_player(State,P1),P1));
                false ->
                    {PInv, InvMsgs} = case player_storage_busy(State,PlayerId) of
                        true->{P1,[]}; false->background_player_settlement(P1) end,
                    State1 = put_player(State, PInv),
                    case consume_finished(PInv) of
                        true ->
                            {Msgs, State2} = finish_consume(State1, PInv, satiated),
                            notify_owner(PInv, Msgs ++ InvMsgs),
                            State2;
                        false ->
                            {State2, P2} = schedule_followup(State1, PInv),
                            push_condition(P2),
                            maybe_push_consume_inv(P2),
                            notify_owner(P2, InvMsgs),
                            save_climbing_progress(save_strength_progress(State2,PlayerId),PlayerId)
                    end
            end
    end.

do_eat(State, Player, Id) ->
    case yonder_player:item_by_id(Player, Id) of
        none ->
            {reply, {error, <<"No such item">>}, State};
        {ok, #{type := Type} = Item} ->
            case yonder_condition:is_food(Type) of
                false ->
                    {reply, {error, <<"That is not edible">>}, State};
                true ->
                    {P0, _} = touch_condition(State, Player, fun(C) -> C end),
                    W = yonder_item:weight(Item),
                    Ql = yonder_craft:effective_ql(Item),
                    case yonder_condition:consume_plan(maps:get(condition, P0), Type, W, Ql) of
                        {error, Reason} ->
                            {reply, {error, Reason}, State};
                        {ok, Cons, Ms} ->
                            begin_consume(State, P0, 10, Type, Cons#{item_id => Id}, Ms)
                    end
            end
    end.

do_drink(State, Player) ->
    {P0, _} = touch_condition(State, Player, fun(C) -> C end),
    case yonder_condition:consume_plan(maps:get(condition, P0), tile_water) of
        {error, Reason} ->
            {reply, {error, Reason}, State};
        {ok, Cons, Ms} ->
            begin_consume(State, P0, 11, tile_water, Cons, Ms)
    end.

begin_consume(State, Player, Act, Type, Cons, Ms) ->
    Seq = maps:get(action_seq, Player, 0) + 1,
    Id = maps:get(id, Player),
    Ref = erlang:send_after(Ms, self(), {action_complete, Id, Seq}),
    PBusy = Player#{
        busy => attach_command(#{
            seq => Seq,
            action_id => Act,
            job => {consume, Type},
            ref => Ref,
            consume => Cons
        }),
        action_seq => Seq
    },
    {State1, P1} = schedule_followup(State, PBusy),
    Label = consume_label(Type),
    {reply, {ok, [{action_started, Act, Ms, Label}, {player_condition, P1}]}, State1}.

finish_consume(State, Player, Mode) ->
    case maps:get(busy,Player,none) of
        #{consume:=Cons,action_id:=Act,job:={consume,Type}}=Busy ->
            Id=maps:get(id,Player),
            case player_storage_busy(State,Id) of
                true -> {[],put_player(State,Player#{busy=>Busy#{finish_mode=>Mode}})};
                false ->
                    {Physiology,_,Dt}=advance_condition(State,Player,fun(C)->C end),
                    Seconds=case Mode of complete->1.0e9; _->Dt end,
                    {Condition,Consumed}=yonder_condition:sip(maps:get(condition,Physiology),Cons,Seconds),
                    After=apply_consume_mass(Physiology#{condition=>Condition,busy=>none},Consumed),
                    Plan=condition_plan(Physiology,After,#{consume_complete=>true}),
                    Context=command_context(Plan,#{kind=>consume,player=>Id,mode=>Mode,action=>Act,type=>Type}),
                    case yonder_store_pg:submit_economy(Plan,Context) of
                        {ok,_} -> {[],put_player(State,Physiology#{busy=>Busy#{finish_mode=>Mode}})};
                        {error,_} -> {[],finish_consumption(State,Context,{error,unavailable})}
                    end
            end;
        _ -> {[],State}
    end.
finish_consumption(State,#{player:=Id,mode:=Mode,action:=Act,type:=Type},Result) ->
    Current=maps:get(Id,State#state.players),cancel_busy(Current),
    {Next,Player}=schedule_followup(State,Current#{busy=>none}),
    {Status,Log}=case Result of
        {ok,_}->{case Mode of cancel->1; _->0 end,{log,consume_log(Type,Mode)}};
        _->{1,{error,<<"Consumption could not be saved; please try again">>}}
    end,
    notify_owner(Player,[{action_done,Act,Status},{inventory,Player},{player_condition,Player},Log]),Next.

stop_action(State0, Player0) ->
    State=clear_queue(State0,Player0),
    Player=maps:get(maps:get(id,Player0),State#state.players),
    case maps:get(busy, Player, none) of
        none ->
            {reply, {ok, []}, State};
        #{consume := _} ->
            {Msgs, State1} = finish_consume(State, Player, cancel),
            {reply, {ok, Msgs}, State1};
        #{ref := Ref, action_id := Act}=Busy ->
            erlang:cancel_timer(Ref),
            {P1, _} = touch_condition(State, Player#{busy := none}, fun(C) ->
                yonder_condition:set_blocked(C, false)
            end),
            {State1, P2} = schedule_followup(put_player(State, P1), P1),
            Next=case maps:find(command,Busy) of
                {ok,Cmd}->finish_command(State1,Cmd,3,#{delivery=>cancel}); error->State1 end,
            {reply, {ok, [{action_done, Act, 1}, {player_condition, P2}, {log, <<"You stop.">>}]},Next}
    end.

consume_finished(#{busy := #{consume := Cons}, condition := C}) ->
    yonder_condition:consume_done(C, Cons);
consume_finished(_) ->
    false.

notify_owner(#{session := Sid}, Msgs) ->
    lists:foreach(fun(M) -> yonder_session:push(Sid, M) end, Msgs);
notify_owner(_, _) ->
    ok.

maybe_push_consume_inv(#{session := Sid, busy := #{consume := #{item_id := _}}} = Player) ->
    yonder_session:push(Sid, {inventory, Player});
maybe_push_consume_inv(_) ->
    ok.

apply_consume_mass(Player, #{kind := item, item_id := Id, mass_left := Left})
  when is_integer(Id) ->
    case yonder_player:item_by_id(Player, Id) of
        {ok, Item} ->
            case consume_fill_mass(Player, Id, Item, Left) of
                {ok, P1} -> P1;
                {error, _} -> Player
            end;
        none ->
            Player
    end;
apply_consume_mass(Player, _) ->
    Player.

consume_label(tile_water) -> <<"Drink">>;
consume_label(Type) -> yonder_condition:eat_label(Type).

consume_log(_Type, cancel) ->
    <<"You stop.">>;
consume_log(tile_water, _) ->
    <<"You drink.">>;
consume_log(Type, _) ->
    Verb = string:lowercase(binary_to_list(yonder_condition:eat_label(Type))),
    Name = yonder:item_name(Type),
    iolist_to_binary(["You ", Verb, " the ", Name, "."]).

death_state({await_death,Plan,State}) ->
    {noreply,Next}=submit_death(State,Plan,#{kind=>death,player=>maps:get(id,maps:get(before,Plan))}),Next;
death_state({ok,State,_}) -> State;
death_state({error,_,State}) -> State.
death_reply({await_death,_,_}=Await) -> Await;
death_reply({ok,State,_}) -> {reply,dead,State};
death_reply({error,Reason,State}) -> {reply,{error,Reason},State}.

%% Online deaths wait for an explicit request. Keep the existing atomic
%% corpse/inventory/respawn transaction and its paced storage retries intact.
do_respawn(State,#{respawn_confirmed:=true}=Player) ->
    respawn_confirmed(State,Player);
do_respawn(State,#{awaiting_respawn:=true}=Player) ->
    {ok,put_player(State,Player),Player};
do_respawn(State,Player) ->
    yonder_trade:cancel(maps:get(id,Player)),
    cancel_busy(Player),cancel_condition_timer(Player),
    Id=maps:get(id,Player),
    yonder_motion:remove(State#state.motion,Id),
    Waiting=Player#{awaiting_respawn=>true,respawn_confirmed=>false,pending_death=>true,
        busy=>none,condition_timer=>none,moving=>false,combat=>combat_default()},
    Next=clear_queue(put_player(State#state{combat_queue=yonder_combat_queue:remove(State#state.combat_queue,Id)},Waiting),Waiting),
    notify_owner(Waiting,[player_died,{player_condition,Waiting}]),
    {ok,Next,Waiting}.

respawn_confirmed(State,Player) ->
    Now = erlang:monotonic_time(microsecond),
    case maps:get(death_retry_us,Player,Now) > Now of
        true -> {error,<<"Waiting for recovery storage">>,put_player(State,Player)};
        false ->
            case yonder_store_pg:pending_player(maps:get(id,Player)) of
                true -> defer_death(State,Player,Now);
                false -> respawn_ready(State,Player,Now)
            end
    end.
respawn_ready(State,Player,Now) ->
    {SpawnX,SpawnY}=yonder_civic_service:spawn_position({State#state.spawn_x,State#state.spawn_y}),Spawn=#{x=>SpawnX,y=>SpawnY},
    case yonder_store_pg:terrain_request(terrain_near(State,Spawn)) of
        false->defer_death(State,Player,Now);
        true->respawn_loaded(State,Player,Now)
    end.
respawn_loaded(State,Player,Now)->
    try
        {Plan,After,Corpse}=death_plan(State,Player),
        {await_death,Plan#{death_after=>After,death_corpse=>Corpse},State}
    catch throw:{storage_busy,_}->defer_death(State,Player,Now) end.
submit_death(State,Plan,Context) ->
    Id=maps:get(player,Context),Player=maps:get(Id,State#state.players),
    case yonder_store_pg:submit_economy(Plan,Context) of
        {ok,_} -> {noreply,put_player(State,Player#{pending_death=>true})};
        {error,Reason} ->
            logger:warning("death admission failed for player ~p: ~p",[Id,Reason]),
            {noreply,death_result(State,Context,{error,Reason})}
    end.
apply_death(State,#{death_after:=After,death_corpse:=Corpse,before:=Before}=Plan) ->
    Player=maps:get(maps:get(id,Before),State#state.players),
    true=maps:get(session,Player)=:=maps:get(session,Before),
            cancel_busy(Player), cancel_condition_timer(Player),
            case maps:get(open_container,Player,none) of
                none -> ok;
                Cid -> notify_owner(Player,[{container_closed,Cid}])
            end,
            Id = maps:get(id,After), X = maps:get(x,After), Y = maps:get(y,After),
            Aoi = yonder_aoi:move(State#state.aoi,Id,maps:get(x,Player),maps:get(y,Player),X,Y),
            {Id,NewEpoch,_}=yonder_store_pg:checkpoint_identity(After),
            State1 = put_player(State#state{aoi=Aoi,combat_queue=yonder_combat_queue:remove(State#state.combat_queue,Id)},
                After#{owner_epoch=>NewEpoch,combat_life=>NewEpoch,command_revision_floor=>yonder_store_pg:player_revision(Id)}),
            State2 = case maps:get(vessel_death,Plan,none) of
                none->apply_ground_effects(State1,[{put,Corpse}],[{spawn,Corpse}]);
                {_,Ship}->apply_ground_effects(State1,[{put,Ship}],[{spawn,Ship}]) end,
            State3 = refresh_player_aoi(refresh_chunks(State2,Id),Id),
            Current = maps:get(Id,State3#state.players),
            {State4,P1} = schedule_followup(State3,Current),
            Z = yonder_player:z(P1,State#state.corners,State#state.width,State#state.height),
            notify_owner(P1,[{player_respawned,X,Y,Z,maps:get(yaw,P1)},yonder_locomotion:message(P1),
                {player_condition,P1},{inventory,P1},{log,<<"You collapse.">>}]),
            State4.
death_result(State,Context,Result) ->
    Next=case Result of
        {ok,_}->State;
        {error,_}->
            Player=maps:get(maps:get(player,Context),State#state.players),
            {error,_,Deferred}=defer_death(State,Player,erlang:monotonic_time(microsecond)),Deferred
    end,
    case maps:find(from,Context) of
        {ok,From}->gen_server:reply(From,case Result of {ok,_}->dead; _->{error,<<"Death could not be saved; recovery will retry">>} end);
        error->ok
    end,Next.

defer_death(State,Player,Now) ->
    cancel_busy(Player), cancel_condition_timer(Player),
    Id = maps:get(id,Player),
    Ref = erlang:send_after(1000,self(),{condition_tick,Id}),
    Pending = Player#{busy=>none,pending_death=>true,death_retry_us=>Now+1000000,
        condition_timer=>Ref,condition_timer_ms=>1000},
    {error,<<"Death could not be saved; recovery will retry">>,put_player(State,Pending)}.

death_plan(State,Player) ->
    {SpawnX,SpawnY}=yonder_civic_service:spawn_position({State#state.spawn_x,State#state.spawn_y}),
    Spawn = yonder_map:clamp_pos(SpawnX,SpawnY,State#state.width,State#state.height),
    yonder_vessel_deck:death(world_view(State),Player,yonder_death:plan(Player,yonder_store:next_item_id(),drop_pose(State,Player),Spawn,
        erlang:system_time(millisecond),erlang:monotonic_time(microsecond))).

debug_hurt(State, Username, Part, Amount, Type) ->
    Context = case Type of
        undefined -> #{};
        _ -> #{type => Type}
    end,
    case yonder_condition:part_from_atom(Part) of
        none ->
            {reply, {error, unknown_part}, State};
        {ok, PartAtom} ->
            case lookup_named(State, Username) of
                {error,Reason} -> {reply,{error,Reason},State};
                {offline, P0} ->
                    case yonder_condition:apply_damage(
                        player_condition(P0),
                        PartAtom, Amount, Context
                    ) of
                        {ok, C} ->
                            {reply,yonder_player:save(P0#{condition=>C}),State};
                        {dead, C} ->
                            death_reply(offline_respawn(State,P0#{condition=>C}))
                    end;
                {online, Player} ->
                    {P1, _} = touch_condition(State, Player, fun(C) -> C end),
                    case yonder_condition:apply_damage(
                        maps:get(condition, P1), PartAtom, Amount, Context
                    ) of
                        {ok, C} ->
                            P2 = P1#{condition => C},
                            {State1, P3} = schedule_followup(State, P2),
                            push_condition(P3),
                            {reply, ok, State1};
                        {dead, C} ->
                            death_reply(do_respawn(State,P1#{condition=>C}))
                    end
            end
    end.

debug_set_condition(State, Username, Key, Value) ->
    case condition_key(Key) of
        none ->
            {reply, {error, unknown_field}, State};
        Field ->
            Put = fun(C) ->
                case Field of
                    nutrition_reserve ->
                        Max = yonder_condition:cfg(max_nutrition_reserve),
                        C#{nutrition_reserve => max(0.0, min(Max, float_num(Value)))};
                    _ ->
                        C#{Field => max(0.0, min(100.0, float_num(Value)))}
                end
            end,
            case lookup_named(State, Username) of
                {error,Reason} -> {reply,{error,Reason},State};
                {offline, P0} ->
                    C1 = Put(player_condition(P0)),
                    {reply,yonder_player:save(P0#{condition=>C1}),State};
                {online, Player} ->
                    {P1, _} = touch_condition(State, Player, Put),
                    {State1, P2} = schedule_followup(State, P1),
                    push_condition(P2),
                    {reply, ok, State1}
            end
    end.

debug_kill(State, Username) ->
    case lookup_named(State, Username) of
        {error,Reason} -> {reply,{error,Reason},State};
        {offline, P0} ->
            death_reply(offline_respawn(State,P0));
        {online, Player} ->
            {P1, _} = touch_condition(State, Player, fun(C) -> C end),
            death_reply(do_respawn(State,P1))
    end.

lookup_named(State, Username) ->
    User = case Username of
        B when is_binary(B) -> B;
        L when is_list(L) -> unicode:characters_to_binary(L);
        A when is_atom(A) -> atom_to_binary(A, utf8)
    end,
    case maps:get(User, State#state.names, undefined) of
        undefined ->
            case yonder_store:load_player(User) of
                none -> {error,unknown_player};
                {ok,Data} ->
                    P=maps:merge(yonder_player:new(User,yonder_civic_service:spawn_position({State#state.spawn_x,State#state.spawn_y})),Data),
                    {offline,P#{condition=>yonder_condition:from_store(maps:get(condition,Data,#{}))}}
            end;
        Id ->
            {online, maps:get(Id, State#state.players)}
    end.

offline_respawn(State,Player) ->
    case yonder_store_pg:terrain_request(terrain_near(State,Player)) of
        false->{error,region_loading,State}; true->offline_respawn_ready(State,Player)
    end.
offline_respawn_ready(State,Player) ->
    {Plan,After,Corpse} = death_plan(State,Player),
    case yonder_store:commit_economy(Plan) of
        ok -> Item=case maps:get(vessel_death,Plan,none) of none->Corpse;{_,Ship}->Ship end,
            {ok,apply_ground_effects(State,[{put,Item}],[{spawn,Item}]),After};
        {error,Reason} -> {error,{death_commit_failed,Reason},State}
    end.

condition_key(stamina) -> stamina;
condition_key(hunger) -> hunger;
condition_key(thirst) -> thirst;
condition_key(malnutrition) -> malnutrition;
condition_key(nutrition_reserve) -> nutrition_reserve;
condition_key(temperature) -> temperature;
condition_key(K) when is_list(K) ->
    try condition_key(list_to_existing_atom(K)) catch _:_ -> none end;
condition_key(K) when is_binary(K) ->
    try condition_key(binary_to_existing_atom(K, utf8)) catch _:_ -> none end;
condition_key(_) -> none.

float_num(V) when is_integer(V) -> float(V);
float_num(V) when is_float(V) -> V;
float_num(_) -> 0.0.

drop_pose(State, Player) ->
    {Tx, Ty} = yonder_map:tile_of(
        maps:get(x, Player), maps:get(y, Player),
        State#state.width, State#state.height
    ),
    {Tx, Ty, maps:get(x, Player) - Tx, maps:get(y, Player) - Ty}.


remove_ground_item(State, Id) ->
    yonder_animal_sim:remove(State#state.animal_index,Id),
    case maps:get(Id, State#state.items, undefined) of
        undefined ->
            State;
        Item ->
            State1 = State#state{
                items = maps:remove(Id, State#state.items),
                expansion_walls=maps:without(maps:keys(yonder_expansion:blocked_edges(#{Id=>Item})),State#state.expansion_walls),
                locked_doors=maps:without(maps:keys(yonder_lock:door_locks(#{Id=>Item})),State#state.locked_doors),
                items_by_chunk = drop_item_index(State#state.items_by_chunk, Id, Item)
            },
            State2 = refresh_lock_players(close_container_tree(State1, Item)),
            broadcast_chunks(State2,yonder_expansion_storage:chunks(Item),{item_removed,Id}),
            State2
    end.

put_ground_item(State, Item) ->
    Id = maps:get(id, Item),
    Old=maps:get(Id,State#state.items,#{}),
    Index=maps:merge(maps:without(maps:keys(yonder_expansion:blocked_edges(#{Id=>Old})),State#state.expansion_walls),yonder_expansion:blocked_edges(#{Id=>Item})),
    Next=State#state{items = (State#state.items)#{Id => Item},expansion_walls=Index,locked_doors=yonder_lock:door_locks((State#state.items)#{Id=>Item})},
    case maps:is_key(vessel,Item) of
        true->vessel_sync(Next#state{items_by_chunk=replace_item_index(State#state.items_by_chunk,State#state.items,Id,Item)},[{put,Item}],State);
        false->Next
    end.

settle_chunk_items(State, Chunk) ->
    Ids = maps:keys(maps:get(Chunk, State#state.items_by_chunk, #{})),
    lists:foldl(fun(Id, St) -> settle_ground(St, Id) end, State, Ids).

settle_ground(State, Id) ->
    case maps:get(Id,State#state.items,undefined) of
        undefined -> State;
        Old -> case settled_ground(Old,decay_now()) of
            unchanged -> State;
            Next ->
                _=yonder_store_pg:submit_decay(Old,Next,#{kind=>decay}),State
        end
    end.
settle_stream_item(Old) ->
    case settled_ground(Old,decay_now()) of
        unchanged -> ok;
        gone -> yonder_store_pg:submit_decay(Old,gone,#{kind=>decay});
        Next ->
            %% Clock-only writes would restart a snapshot on every pass.
            %% Interaction preflight still settles the exact elapsed time.
            case item_vis(Old)=:=item_vis(Next) of
                true->ok;
                false->yonder_store_pg:submit_decay(Old,Next,#{kind=>decay})
            end
    end.
settled_ground(Item,Now) ->
    case yonder_item:settle(Item,Now) of
        gone -> gone;
        {scrap,Scrap} -> world_pose(Scrap,Item);
        {ok,Settled} ->
            Ground=world_pose(Settled,Item),
            case item_vis(Item)=:=item_vis(Ground) andalso
                    yonder_item:last_decay_ms(Item)=:=yonder_item:last_decay_ms(Ground) of
                true->unchanged; false->Ground
            end
    end.
apply_decay(State,#{old:=Old,next:=gone}=Plan) ->
    Spilled=decay_spills(Plan),
    Removed=remove_ground_item(State,maps:get(id,Old)),
    apply_ground_effects(Removed,[{put,I}||I<-Spilled],[{spawn,I}||I<-Spilled]);
apply_decay(State,#{old:=Old,next:=New}=Plan) ->
    Base=put_ground_item(State,New),
    Spilled=decay_spills(Plan),
    Next=case yonder_item:is_container(Old) andalso not yonder_item:is_container(New) of
        true->apply_ground_effects(close_container_id(Base,maps:get(id,Old)),[{put,I}||I<-Spilled],[{spawn,I}||I<-Spilled]);
        false->apply_ground_effects(Base,[{put,I}||I<-Spilled],[{spawn,I}||I<-Spilled]) end,
    case item_vis(Old)=:=item_vis(New) of
        true->refresh_lock_players(Next);
        false->
            broadcast_object(Next,{maps:get(tile_x,New),maps:get(tile_y,New)},{item_spawned,New}),
            refresh_changed_container(refresh_lock_players(Next),Old,New)
    end.
decay_spills(#{spilled:=Spilled})->Spilled;
decay_spills(#{old:=Old,next:=Next})->yonder_burial_pg:decay_spills(Old,Next).

finish_decay(State,#{from:=From,request:=Request,now:=Now,player:=Id}=Context) ->
    with_command(Context,fun()->finish_transfer_leave(resumed_call(resume_preflight(Request,From,State,Now),From),Id) end);
finish_decay(State,_) -> State.
resumed_call({reply,Reply,State},From) -> gen_server:reply(From,Reply),State;
resumed_call({noreply,State},_) -> State.

world_pose(Item, From) ->
    Item#{
        tile_x => maps:get(tile_x, From),
        tile_y => maps:get(tile_y, From),
        ox => maps:get(ox, From, 0.5),
        oy => maps:get(oy, From, 0.5)
    }.

item_vis(Item) ->
    visible_item(yonder_lock:map_attachments(fun(L)->maps:without([last_decay_ms,decay_state],L) end,Item)).
visible_item(Item) ->
    {maps:get(id, Item, undefined), maps:get(type, Item, undefined),
     yonder_item:damage(Item), maps:with([fitted_lock,temperature,render_temperature,lit,crop_damage,weight,quality,ink_ul,ink_ql,ink_damage,ox,oy],Item),
     maps:without([last_decay_ms,decay_state],maps:get(construction,Item,#{})),
     [maps:map(fun(_,S)->maps:without([last_decay_ms,decay_state],S) end,maps:get(K,Item,#{})) || K<-[sections,roofs]],
     [item_vis(C) || C <- yonder_item:contents(Item)]}.

%% The condition loop runs much more often than item aging needs. Keep eager
%% action settlement, but coalesce background inventory writes (including worn
%% armour) without changing elapsed-time decay or adding another timer.
background_player_settlement(Player)->
    Now=erlang:monotonic_time(millisecond),
    Last=maps:get(inventory_background_at,Player,Now),
    Period=application:get_env(yonder,inventory_background_ms,60000),
    case Now-Last>=Period of
        true->settle_player_items(Player#{inventory_background_at=>Now},true);
        false->{Player#{inventory_background_at=>Last},[]}
    end.

settle_player_items(Player) -> settle_player_items(Player,false).
settle_player_items(Player,Background) ->
    {After,Messages}=plan_player_settlement(Player,decay_now()),
    Old=maps:get(inventory,Player),New=maps:get(inventory,After),
    %% An aging-only timestamp/residue update can stay lazy. Recompute from the
    %% original timestamp next time; actions still settle the complete state.
    Skip=Old=:=New orelse (Background andalso item_vis_list(Old)=:=item_vis_list(New)),
    case Skip of
        true -> case Background of true->{Player,[]};false->{After,Messages} end;
        false ->
            Plan=(settlement_plan(Player,After,Messages))#{settled_inventory=>true},
            case maps:find(id,Player) of
                {ok,Id} ->
                    _=yonder_store_pg:submit_economy(Plan,#{kind=>settlement,player=>Id}),{Player,[]};
                error ->
                    case yonder_store:commit_economy(Plan) of ok->{After,Messages}; {error,_}->{Player,[]} end
            end
    end.
settlement_plan(Before,After,Messages) ->
    %% Nested host decay may reparent surviving contents and fitted locks.
    %% Flatten both inventories so every moved identity is written once.
    Plan=(yonder_economy:plan(Before,After,Messages))#{expansion=>true},
    Lost=[I || I<-maps:get(inventory,Before), yonder_item:is_container(I),
        not lists:any(fun(N)->maps:get(id,N)=:=maps:get(id,I) andalso yonder_item:is_container(N) end,maps:get(inventory,After))],
    X=trunc(maps:get(x,Before)),Y=trunc(maps:get(y,Before)),
    Spilled=lists:append([yonder_expansion:spill_contents(I#{tile_x=>X,tile_y=>Y})||I<-Lost]),
    case Spilled of []->Plan;_->Plan#{expansion=>true,
        expected_ground=>[{maps:get(id,I),absent}||I<-Spilled],
        ground=>[{put,I}||I<-Spilled],events=>[{spawn,I}||I<-Spilled]} end.

plan_player_settlement(Player,Now) ->
    Old = maps:get(inventory, Player, []),
    {P1, Logs} = yonder_player:settle_inventory(Player,Now),
    New = maps:get(inventory, P1, []),
    VisChanged = item_vis_list(Old) =/= item_vis_list(New),
    {P2, Extra} = case maps:get(open_container, P1, none) of
        none ->
            {P1, []};
        Cid ->
            case yonder_player:item_by_id(P1, Cid) of
                {ok, C} when VisChanged ->
                    {P1, [container_msg(Cid, C)]};
                {ok, _} ->
                    {P1, []};
                none ->
                    WasInv = lists:any(
                        fun(I) -> maps:get(id, I, undefined) =:= Cid end,
                        Old
                    ),
                    case WasInv of
                        true ->
                            {P1#{open_container => none}, [{container_closed, Cid}]};
                        false ->
                            {P1, []}
                    end
            end
    end,
    InvMsgs = case VisChanged of
        true -> [{inventory, P2} | [{log, T} || T <- Logs]] ++ Extra;
        false -> Extra
    end,
    {P2, InvMsgs}.

item_vis_list(Items) when is_list(Items) ->
    [item_vis(I) || I <- Items];
item_vis_list(_) ->
    [].

settle_examine(State, Player, {item, Id}) ->
    State1 = settle_ground(State, Id),
    P1 = maps:get(maps:get(id, Player), State1#state.players, Player),
    {State1, P1, []};
settle_examine(State, Player, {inv, _}) ->
    {P1, Msgs} = settle_player_items(Player),
    {put_player(State, P1), P1, Msgs};
settle_examine(State, Player, {contained, _}) ->
    case maps:get(open_container, Player, none) of
        none ->
            {State, Player, []};
        Cid ->
            case yonder_player:item_by_id(Player, Cid) of
                {ok, _} ->
                    {P1, Msgs} = settle_player_items(Player),
                    {put_player(State, P1), P1, Msgs};
                none ->
                    State1 = settle_ground(State, Cid),
                    P1 = maps:get(maps:get(id, Player), State1#state.players, Player),
                    {State1, P1, []}
            end
    end;
settle_examine(State, Player, _) ->
    {State, Player, []}.


do_take_ground(State, Player, Id) ->
    State1 = settle_ground(State, Id),
    case maps:get(Id, State1#state.items, undefined) of
        undefined -> {reply, {error, <<"Nothing there">>}, State1};
        Item -> commit_transfer(State1, yonder_transfer:take_ground(world_view(State1),Player,Item), [])
    end.

do_take_contained(State, Player, Id) ->
    case maps:get(open_container, Player, none) of
        none ->
            {reply, {error, <<"Nothing is open">>}, State};
        Cid ->
            case yonder_player:item_by_id(Player, Cid) of
                {ok, _} ->
                    {P1, InvMsgs} = settle_player_items(Player),
                    take_from_inv_container(put_player(State, P1), P1, Cid, Id, InvMsgs);
                none ->
                    State1 = settle_ground(State, Cid),
                    P1 = maps:get(maps:get(id, Player), State1#state.players, Player),
                    take_from_ground_container(State1, P1, Cid, Id)
            end
    end.

take_from_inv_container(State, Player, Cid, Id, Extra) ->
    commit_transfer(State, yonder_transfer:take_carried(Player,Cid,Id), Extra).

take_from_ground_container(State, Player, Cid, Id) ->
    W=world_view(State),
    case yonder_vessel_cargo:find(W,Cid) of
        {ok,_}->case yonder_vessel_cargo:take(W,Player,Cid,Id) of
            {ok,Plan}->commit_economy(State,Plan);
            {error,E}->{reply,{error,E},State} end;
        none->case maps:get(Cid,maps:get(items,W),none) of
            #{vessel:=_}=Ship->case yonder_vessel_deck:take(W,Player,Ship,Id) of
                {ok,Plan}->commit_economy(State,Plan);{error,E}->{reply,{error,E},State} end;
            _->take_from_ground_container_plain(State,Player,Cid,Id) end
    end.
take_from_ground_container_plain(State, Player, Cid, Id) ->
    case maps:get(Cid, State#state.items, undefined) of
        undefined -> {reply, {error, <<"Nothing there">>}, State};
        C -> commit_transfer(State, yonder_transfer:take_stored(world_view(State),Player,C,Id), [])
    end.

%% Submission is finalized by handle_call, which owns the caller's reply tag.
commit_transfer(State, {error,Reason}, _Extra) ->
    {reply,{error,Reason},State};
commit_transfer(State, {ok,Plan}, Extra) ->
    {await_transfer,Plan,Extra,State}.

commit_message(Message,State) ->
    lists:foldl(fun
        ({apply,_,#{vessel_handoff:={_,Ship,_},vessel_resume:=Motion},_,#{kind:=vessel_handoff,vessel:=Id,ticket:=Ticket,players:=Pids}},St)->
            Target=yonder_regions:from_tile({maps:get(tile_x,Ship),maps:get(tile_y,Ship)}),
            ets:insert(yonder_vessel_transits,{Id,Target,none,erlang:monotonic_time(millisecond)+10000,Motion,Pids}),
            St0=put_ground_item(St,Ship),
            St1=St0#state{vessel_live=maps:remove(Id,St0#state.vessel_live),vessel_handoffs=maps:remove(Id,St0#state.vessel_handoffs)},
            lists:foldl(fun(P,A)->vessel_handoff_finish(A,P,Ticket) end,St1,Pids);
        ({failed,_,Reason,#{kind:=vessel_handoff,vessel:=Id,players:=Pids}},St)->
            logger:warning("vessel handoff failed: ~p",[Reason]),
            St0=St#state{vessel_live=maps:remove(Id,St#state.vessel_live),vessel_handoffs=maps:remove(Id,St#state.vessel_handoffs)},
            lists:foldl(fun(P,A)->case maps:get(P,A#state.players,none) of
                #{session:=Sid}->exit(Sid,region_transfer_failed),do_leave(A,P);_->A end end,St0,Pids);
        ({apply,_,_,_,#{kind:=handoff,player:=Id,ticket:=Ticket}},St)->
            P=maps:get(Id,St#state.players),Sid=maps:get(session,P),
            Revision=yonder_router:content_revision(),
            Stream={sets:to_list(maps:get(chunks,P,sets:new([{version,2}]))),
                yonder_streams:checkpoint(St#state.streams,Id),Revision,maps:get(distant_revision,P,none),
                maps:get(seen,P,sets:new([{version,2}]))},
            ets:insert(yonder_combat_handoffs,{Id,Sid,maps:get(owner_epoch,P),combat_now()+60000,{combat_state(P),maps:get(combat_life,P,maps:get(owner_epoch,P))}}),
            Next=leave_ready(St,Id),
            Sid!{handoff_saved,self(),Ticket,Stream,maps:get(acked_seq,P,none)},Next;
        ({failed,_,Reason,#{kind:=handoff,player:=Id}},St)->
            yonder_metrics:add(handoff_commit_failures),logger:warning("handoff commit failed: ~p",[Reason]),
            P=maps:get(Id,St#state.players),exit(maps:get(session,P),region_transfer_failed),do_leave(St,Id);
        ({expiry,Old,Reply},St) -> expiry_result(St,Old,Reply);
        ({apply,_,Plan,_,#{kind:=join}=Context},St) -> finish_join(apply_ground_effects(St,maps:get(ground,Plan),maps:get(events,Plan)),Context,maps:get(player,Plan));
        ({failed,_,Reason,#{kind:=join}=Context},St) -> logger:warning("regional join commit failed: ~p",[Reason]),reject_join(St,Context);
        ({apply,_,_,_,#{kind:=logout,player:=Id}},St) -> leave_ready(interrupt_commands(St,Id),Id);
        ({failed,_,stale_runtime,_},_) -> exit(storage_owner_replaced);
        ({failed,_,_,#{kind:=logout,player:=Id}},St) ->
            schedule_logout(St,Id,1000),St;
        ({apply,_,Plan,_,#{kind:=death,player:=Id}=Context},St) ->
            maybe_handoff_if_present(finish_transfer_leave(death_result(apply_death(interrupt_commands(St,Id),Plan),Context,{ok,[]}),Id),Id);
        ({failed,_,stale_runtime,_},_) -> exit(storage_owner_replaced);
        ({failed,_,Reason,#{kind:=death,player:=Id}=Context},St) ->
            finish_transfer_leave(death_result(St,Context,{error,Reason}),Id);
        ({apply,_,Plan,_,#{kind:=trade}=C},St)->trade_committed(St,Plan,C);
        ({failed,_,_,#{kind:=trade}=C},St)->trade_failed(St,C);
        ({apply,_,Plan,_,#{kind:=pvp_hit}=C},St)->combat_pvp_committed(St,Plan,C);
        ({failed,_,Reason,#{kind:=pvp_hit}=C},St)->combat_pvp_failed(St,C,Reason);
        ({apply,_,Plan,_,#{kind:=K}=C},St) when K=:=combat_begin;K=:=combat_hit->combat_committed(St,Plan,C);
        ({failed,_,Reason,#{kind:=K}=C},St) when K=:=combat_begin;K=:=combat_hit->combat_failed(St,C,Reason);
        ({apply,_,Plan,_,#{kind:=animal_sim}=Context},St)->
            Next=apply_ground_effects(St,maps:get(ground,Plan),maps:get(events,Plan)),
            case Context of #{text:=Text,position:={X,Y}}->broadcast_object(Next,{floor(X),floor(Y)},{log,Text});_->ok end,Next;
        ({failed,_,_,#{kind:=animal_sim}},St)->yonder_metrics:add(animal_sim_conflicts),St;
        ({apply,_,Plan,_,#{kind:=animal_attack,player:=Id}=Context},St)->
            Applied=apply_economy(St,Plan),P0=maps:get(Id,Applied#state.players),
            Broken=maps:get(broken,Context,false),P=P0,
            Next=put_player(Applied,P),push_condition(P),
            combat_log(Next,P,maps:get(text,Context)),combat_equipment_lost(P,maps:get(before,Plan)),
            notify_owner(P,[{skills,P},{inventory,P},combat_message(P)]),
            notify_owner(P,[{combat_outcome,maps:get(attacker,Context,0),maps:get(sequence,Context,0),Id,maps:get(hit,Context,0.0),Broken}]),
            yonder_metrics:observe(combat_impact,(combat_now()-maps:get(started,Context,combat_now()))*1000),
            case yonder_condition:is_dead(maps:get(condition,P)) of true->death_state(do_respawn(Next,P));false->Next end;
        ({failed,_,_,#{kind:=animal_attack}},St)->St;
        ({apply,_,#{next:=N},_,#{kind:=vessel_checkpoint}},St) ->
            put_ground_item(St,N);
        ({failed,_,_,#{kind:=vessel_checkpoint}},St) -> St;
        ({apply,_,Plan,_,#{kind:=decay}=Context},St) ->
            finish_decay(apply_decay(St,Plan),Context);
        ({failed,_,stale_runtime,_},_) -> exit(storage_owner_replaced);
        ({failed,_,_,#{kind:=decay}=Context},St) ->
            case Context of
                #{from:=From,player:=Id}->gen_server:reply(From,{error,<<"Item decay could not be saved">>}),finish_transfer_leave(St,Id);
                _->St
            end;
        ({apply,_,Plan,_,#{kind:=_,player:=Id}=Context},St) ->
            Next=apply_economy(St,Plan),
            Player=maps:get(Id,Next#state.players),
            Msgs=current_messages(maps:get(messages,Plan),Player),
            notify_owner(Player,[{command_revision,yonder_store_pg:player_revision(Id)},combat_message(Player)]),
            finish_transfer_leave(economy_result(Next,Plan,Context,{ok,Msgs}),Id);
        ({failed,_,stale_runtime,_},_) -> exit(storage_owner_replaced);
        ({failed,_,Reason,#{kind:=_,player:=Id}=Context},St) ->
            logger:warning("economic commit failed: ~p",[Reason]),
            Cleared=case maps:get(combat_equipment,Context,false) of
                true->Current=maps:get(Id,St#state.players),put_player(St,Current#{combat=>maps:remove(equipping,combat_state(Current))});false->St end,
            finish_transfer_leave(economy_result(Cleared,#{},Context,{error,<<"Action could not be saved; please try again">>}),Id);
        ({apply,_,Plan,_,#{from:=From,extra:=Extra,player:=Id}},St) ->
            Next=apply_transfer(St,Plan),
            Player=maps:get(Id,Next#state.players),
            %% Inventory serialization uses the current player too; a transfer
            %% must not send an obsolete pose/condition snapshot to its owner.
            Msgs=[case M of {inventory,_}->{inventory,Player}; _->M end ||
                M<-Extra++maps:get(messages,Plan)],
            gen_server:reply(From,{ok,Msgs}),
            finish_transfer_leave(Next,Id);
        ({failed,_,stale_runtime,_},_) -> exit(storage_owner_replaced);
        ({failed,_,Reason,#{from:=From,player:=Id}},St) ->
            logger:warning("transfer commit failed: ~p",[Reason]),
            gen_server:reply(From,{error,<<"Transfer could not be saved; please try again">>}),
            finish_transfer_leave(St,Id);
        ({uncertain,Token,_},St) ->
            erlang:send_after(1000,self(),{retry_commit,Token}),St;
        ({refresh,_,_},_) ->
            %% A receipt may predate later durable changes. Reuse the existing
            %% supervised recovery path instead of publishing a tentative plan.
            exit(storage_replay_requires_reload)
    end,State,yonder_store_pg:commit_message(Message)).
retry_expiry(State,UntilByKey) ->
    maps:foreach(fun(XY,Until)->
        case maps:get(XY,State#state.forage_until,none) of
            Until->yonder_expiry:replace(State#state.forage_expiry,XY,Until,Until);
            _->ok
        end
    end,UntilByKey).
expiry_result(State,Old,{ok,_}) ->
    Keys=[XY || {XY,#{until_ms:=Until}}<-maps:to_list(Old),maps:get(XY,State#state.forage_until,none)=:=Until],
    State#state{forage_until=maps:without(Keys,State#state.forage_until)};
expiry_result(State,Old,_) ->
    retry_expiry(State,maps:map(fun(_,#{until_ms:=Until})->Until end,Old)),State.

current_messages(Messages,Player) ->
    Safe=[M||M<-Messages,case M of {container,Cid,_,_}->maps:get(open_container,Player,none)=:=Cid;_->true end],
    Current=[case M of {Tag,_} when Tag=:=inventory; Tag=:=skills; Tag=:=player_condition -> {Tag,Player}; _->M end || M<-Safe],
    case lists:keymember(skills,1,Messages) of
        true->Current++[queue_message(action_queue,Player)]; false->Current end.

finish_transfer_leave(State,Id) ->
    case maps:get(Id,State#state.players) of
        #{leaving:=true} -> do_leave(State,Id);
        _ -> State
    end.

apply_transfer(State,#{player:=PlannedPlayer,ground:=Ground,events:=Events}=Plan) ->
    Current = maps:get(maps:get(id,PlannedPlayer),State#state.players),
    {ok,Player} = yonder_transfer:apply_player(Current,Plan),
    apply_ground_effects(put_player(State,Player#{command_revision_floor=>yonder_store_pg:player_revision(maps:get(id,Player))}),Ground,Events).

apply_ground_effects(State,Ground,Events) ->
    State1 = lists:foldl(fun
        ({put,Item},St) ->
            Id = maps:get(id,Item),
            St#state{mine_tiles=yonder_mining:index_put(St#state.mine_tiles,Item),items=(St#state.items)#{Id=>Item},
                items_by_chunk=replace_item_index(St#state.items_by_chunk,St#state.items,Id,Item)};
        ({delete,Id},St) ->
            yonder_animal_sim:remove(St#state.animal_index,Id),
            Item = maps:get(Id,St#state.items),
            St#state{mine_tiles=yonder_mining:index_remove(St#state.mine_tiles,Item),items=maps:remove(Id,St#state.items),
                items_by_chunk=drop_item_index(St#state.items_by_chunk,Id,Item)}
    end,State,Ground),
    VesselState=vessel_sync(State1,Ground,State),
    Structural=lists:any(fun({put,I})->not maps:is_key(animal,I);
        ({delete,Id})->not maps:is_key(animal,maps:get(Id,State#state.items,#{})) end,Ground),
    Indexed=case Structural of true->VesselState#state{expansion_walls=yonder_expansion:blocked_edges(VesselState#state.items),locked_doors=yonder_lock:door_locks(VesselState#state.items)};false->VesselState end,
    Refreshed=refresh_changed_ground_containers(refresh_lock_players(Indexed),State,Ground),
    lists:foldl(fun
        ({spawn,Item},St) ->
            broadcast_object(St,{maps:get(tile_x,Item),maps:get(tile_y,Item)},{item_spawned,Item}),
            combat_animal_event(St,State,Item),St;
        ({remove,Item},St) ->
            Id = maps:get(id,Item), St1 = close_container_id(St,Id),
            broadcast_chunks(St1,yonder_expansion_storage:chunks(Item),{item_removed,Id}), St1;
        ({container,Id,Item},St) ->
            case lists:any(fun({put,Root})->contains_container(Root,Id);(_)->false end,Ground) of
                true->St;false->refresh_container_viewers(St,Id,Item) end
    end,Refreshed,Events).

%% The complete plan is retained before returning to the simulation mailbox.
commit_economy(State,Plan) -> {await_economy,Plan,State}.

submit_economy(State,Plan0,Context0) ->
    Plan=attach_command(Plan0),Context=command_context(Plan,maps:merge(Context0,maps:with([combat_equipment],Plan))),
    case yonder_store_pg:submit_economy(Plan,Context) of
        {ok,_} -> {noreply,State};
        {error,Reason} ->
            logger:warning("economic admission failed: ~p",[Reason]),
            {noreply,economy_result(State,Plan,Context,{error,<<"Action could not be saved; please try again">>})}
    end.

apply_economy(State,#{player:=After}=Plan) ->
            Current = maps:get(maps:get(id,After),State#state.players),
            {ok,Applied} = yonder_economy:apply_player(Current,Plan),
            VesselApplied=case maps:get(vessel_action,Plan,false) andalso (maps:get(ship_id,Current,0)=/=maps:get(ship_id,After,0) orelse maps:get(vessel_station,Plan,false)) of
                true->maps:merge(Applied,maps:with([ship_id,ship_local,x,y,z,mine_cell,locomotion],After));
                false->case maps:get(vessel_action,Plan,false) andalso maps:get(ship_id,Current,0)>0 of
                    true->Local=maps:get(ship_local,Current),NextLocal=maps:get(ship_local,After,Local),
                        Applied#{ship_local=>Local#{rowing=>maps:get(rowing,NextLocal,false)}};
                    false->Applied end end,
            Settled=case maps:get(settled_inventory,Plan,false) andalso
                    maps:get(open_container,Current,none)=:=maps:get(open_container,maps:get(before,Plan),none) of
                true -> VesselApplied#{open_container=>maps:get(open_container,After,none)};
                false -> VesselApplied
            end,
            Condition0=apply_condition_delta(maps:get(condition,Settled),maps:get(condition_delta,Plan,#{})),
            Condition1=case maps:find(animal_wound,Plan) of error->Condition0;{ok,Hit}->
                {_,Hurt}=yonder_condition:apply_damage(Condition0,maps:get(wound_part,Plan,torso),Hit,#{type=>maps:get(wound_type,Plan,bite)}),Hurt end,
            WithCondition=Settled#{condition=>Condition1},
            WithConsumption=case {maps:get(consume_progress,Plan,false),maps:get(busy,WithCondition,none)} of
                {true,#{consume:=_}=Busy}->WithCondition#{busy=>Busy#{consume=>maps:get(consume,maps:get(busy,After))}};
                _->WithCondition
            end,
            ChangedPlayer = case maps:get(condition_changed,Plan,false) of
                true -> WithConsumption#{condition=>yonder_condition:consume_stamina(maps:get(condition,WithConsumption),
                    maps:get(economic_stamina_cost,After,0.0))};
                false -> WithConsumption
            end,
            Player0=case maps:get(combat_equipment,Plan,false) of
                true->ChangedPlayer#{combat=>maps:remove(equipping,combat_state(ChangedPlayer))};false->ChangedPlayer end,
            Revision=yonder_store_pg:player_revision(maps:get(id,Current)),
            Player=Player0#{equipment=>yonder_combat:equipment(Player0),command_revision_floor=>yonder_command_revision:advance(
                maps:get(command_revision_floor,Current,Revision),Revision,Plan)},
            Terrain = maps:get(terrain,Plan),
            Corners = lists:foldl(fun({XY,_,New},Acc) -> yonder_terrain:put(XY,New,Acc) end,
                State#state.corners,Terrain),
            Buried = lists:foldl(fun(Old,Acc) ->
                Key = {maps:get(tile_x,Old),maps:get(tile_y,Old)},
                [Old|Rest] = maps:get(Key,Acc),
                case Rest of [] -> maps:remove(Key,Acc); _ -> Acc#{Key=>Rest} end
            end,State#state.buried,maps:get(buried,Plan)),
            Buried1 = lists:foldl(fun(Item,Acc) ->
                Key = {maps:get(tile_x,Item),maps:get(tile_y,Item)},
                Acc#{Key=>maps:get(Key,Acc,[])++[Item]}
            end,Buried,maps:get(bury,Plan,[])),
            Walls = lists:foldl(fun({Edge,Type,Q},Acc) -> Acc#{Edge=>{Type,Q}} end,
                State#state.walls,maps:get(walls,Plan,[])),
            WallIndex = lists:foldl(fun({Edge,Type,Q},Acc) ->
                add_wall_index(Acc,Edge,{Type,Q},State#state.width,State#state.height)
            end,State#state.walls_by_chunk,maps:get(walls,Plan,[])),
            Cooldowns = lists:foldl(fun({XY,Old,New},Acc) ->
                yonder_expiry:replace(State#state.forage_expiry,XY,Old,New),Acc#{XY=>New}
            end,State#state.forage_until,maps:get(cooldowns,Plan,[])),
            State1 = put_player(State#state{corners=Corners,distant=lists:foldl(fun({{X,Y},_,New},Far)->yonder_distant:update(Far,X,Y,New) end,
                    State#state.distant,Terrain),buried=Buried1,
                terrain_cache=invalidate_terrain(State,Terrain),
                walls=Walls,walls_by_chunk=WallIndex,forage_until=Cooldowns},Player),
            StateTrees = lists:foldl(fun
                ({Old,gone},St) -> apply_tree_removal(St,Old);
                ({_,New},St) -> apply_tree_update(St,New)
            end,State1,maps:get(trees,Plan,[])),
            Legacy=maps:get(legacy_remove,Plan,[]),
            RemovedKeys=[E||{E,_}<-Legacy],
            lists:foreach(fun({E,_})->broadcast_chunks(StateTrees,yonder_map:chunks_for_wall(E,StateTrees#state.width,StateTrees#state.height),{wall_removed,E}) end,Legacy),
            WithoutLegacy=StateTrees#state{walls=maps:without(RemovedKeys,StateTrees#state.walls),
                walls_by_chunk=maps:map(fun(_,M)->maps:without(RemovedKeys,M) end,StateTrees#state.walls_by_chunk)},
            State2 = refresh_terrain_players(vessel_apply_control(apply_ground_effects(WithoutLegacy,maps:get(ground,Plan),maps:get(events,Plan)),Plan),
                [XY || {XY,_,_} <- Terrain]),
            lists:foreach(fun({{X,Y},_,New}) ->
                broadcast_chunks(State2,yonder_map:chunks_for_corner(X,Y,State2#state.width,State2#state.height),
                    {corners_updated,[{X,Y,yonder_map:corner_height(New),yonder_map:corner_material(New)}]})
            end,Terrain),
            lists:foreach(fun({Edge,Type,Q}) ->
                broadcast_chunks(State2,yonder_map:chunks_for_wall(Edge,State2#state.width,State2#state.height),
                    {wall_placed,Edge,Type,Q})
            end,maps:get(walls,Plan,[])),
            %% Closing a removed container may have changed this player too.
            CurrentPlayer = maps:get(maps:get(id,Player),State2#state.players),
            {State3,_} = schedule_followup(State2,CurrentPlayer),
            State3.

economy_result(State,_,#{kind:=strength,player:=Id,effort:=Spent},Result)->
    P=maps:get(Id,State#state.players),
    case Result of {ok,Msgs}->yonder_metrics:add(case Spent>0 of true->strength_training_commits;false->strength_decay_commits end),notify_owner(P,Msgs),put_player(State,P#{strength_effort=>max(0.0,maps:get(strength_effort,P,0.0)-Spent)});_->State end;
economy_result(State,_,#{kind:=climbing,player:=Id,seconds:=Seconds},Result) ->
    P=maps:get(Id,State#state.players),
    case Result of
        {ok,Msgs}->notify_owner(P,Msgs),put_player(State,P#{climb_seconds=>max(0.0,maps:get(climb_seconds,P,0.0)-Seconds)});
        _->State end;
economy_result(State,Plan,#{kind:=call,from:=From,player:=Id},Result) ->
    Player=maps:get(Id,State#state.players),
    case {Result,maps:get(continuation,Plan,none)} of
        {{ok,Msgs},{give,Item}} -> notify_owner(Player,Msgs),gen_server:reply(From,{ok,Item}),State;
        {{ok,Msgs},{resume,Request,Now}} ->
            notify_owner(Player,Msgs),with_command(Plan,fun()->resumed_call(resume_preflight(Request,From,State,Now),From) end);
        {{ok,_},{forage,X,Y}} ->
            with_command(Plan,fun()->handle_continued_call(start_or_run(State,Player,4,{forage_tile,X,Y}),From) end);
        {{ok,_},{error,Reason}} -> gen_server:reply(From,{error,Reason}),State;
        _ -> gen_server:reply(From,Result),State
    end;
economy_result(State,_,#{kind:=sip,player:=Id},_Result) ->
    Player=maps:get(Id,State#state.players),
    case maps:get(busy,Player,none) of
        #{finish_mode:=Mode}-> {_,Next}=finish_consume(State,Player,Mode),Next;
        _->notify_owner(Player,[{inventory,Player},{player_condition,Player}]),State
    end;
economy_result(State,_,#{kind:=consume}=Context,Result) ->
    case {Result,maps:find(command,Context)} of
        {{error,_},{ok,Command}}->fail_command(State,Command,#{delivery=>consume,context=>Context});
        _->complete_command(State,Context,finish_consumption(State,Context,Result),1)
    end;
economy_result(State,_,#{kind:=settlement,player:=Id},Result) ->
    case Result of {ok,Msgs}->notify_owner(maps:get(Id,State#state.players),Msgs); _->ok end,State;
economy_result(State,Plan0,#{kind:=job,action:=Act,player:=Id}=Context,Result) ->
    Plan=maps:merge(Plan0,maps:with([command],Context)),
    case {Result,maps:get(continuation,Plan,none)} of
        {{ok,_},{error,Reason}} -> complete_command(State,Plan,finish_job(State,Id,Act,1,[{error,Reason}]),2);
        {{ok,Msgs},_} -> complete_command(State,Plan,finish_job(State,Id,Act,0,Msgs),1);
        {{error,Reason},_} -> command_job_failure(State,Plan,Id,Act,Reason)
    end.
handle_continued_call({reply,Reply,State},From) -> gen_server:reply(From,Reply),State;
handle_continued_call({await_economy,Plan,State},From) ->
    {noreply,Next}=submit_economy(State,Plan,#{kind=>call,from=>From,player=>maps:get(id,maps:get(before,Plan))}),Next.

do_open(State, Player, {contained, Id}) ->
    case yonder_vessel_cargo:find(world_view(State),Id) of
        {ok,{Ship,Item}}->case maps:get(open_container,Player,none)=:=maps:get(id,Ship) andalso
                yonder_vessel_actions:in_reach(Player,Ship) of
            true->open_container(State,Player,Id,Item,false);
            false->{reply,{error,<<"Open nearby deck cargo first">>},State} end;
        none->{reply,{error,<<"Nothing to open">>},State}
    end;
do_open(State, Player, {item, Id}) ->
    State1 = settle_ground(State, Id),
    P1 = maps:get(maps:get(id, Player), State1#state.players, Player),
    case maps:get(Id, State1#state.items, undefined) of
        undefined ->
            {reply, {error, <<"Nothing there">>}, State1};
        Item ->
            open_container(State1, P1, Id, Item, true)
    end;
do_open(State, Player, {inv, Id}) ->
    {P1, Extra} = settle_player_items(Player),
    State1 = put_player(State, P1),
    case yonder_player:item_by_id(P1, Id) of
        {ok, Item} ->
            case open_container(State1, P1, Id, Item, false) of
                {reply, {ok, Msgs}, State2} ->
                    {reply, {ok, Extra ++ Msgs}, State2};
                Other ->
                    Other
            end;
        none ->
            {reply, {error, <<"No such item">>}, State1}
    end;
do_open(State, _Player, _) ->
    {reply, {error, <<"Nothing to open">>}, State}.

open_container(State, _Player, _Id, #{vessel:=_}, _NeedReach) ->
    {reply,{error,<<"Use the ship’s individual hold actions">>},State};
open_container(State, Player, Id, Item, NeedReach) ->
    case {yonder_item:is_container(Item),yonder_lock:source_allowed(world_view(State),Player,Item)} of
        {false,_} -> {reply,{error,<<"That cannot be opened">>},State};
        {true,false} -> {reply,{error,<<"You need a matching key">>},State};
        {true,true} ->
            InReach = (not NeedReach) orelse
                yonder_context:item_in_reach(world_view(State), Player, Item),
            case InReach of
                false ->
                    {reply, {error, <<"Too far away">>}, State};
                true ->
                    P1 = Player#{open_container => Id},
                    State1 = put_player(State, P1),
                    {reply, {ok, [container_msg(Id, Item)]}, State1}
            end
    end.

container_msg(Id, #{vessel:=_}=Item) ->
    {container,Id,<<"Deck cargo and animals">>,[C||C<-yonder_item:contents(Item),maps:is_key(ship_local,C)]};
container_msg(Id, Item) ->
    {container, Id, yonder_item:display_name(Item), yonder_fluids:view(Item)}.

start_bury(State, #{mine_cell:=Cell}, _) when Cell=/=0 ->
    {reply,{error,<<"Bury corpses in surface soil">>},State};
start_bury(State, Player, Id) ->
    case yonder_player:selected_item(Player) of
        {ok, #{id := ToolId, type := T}} when T=:=shovel;T=:=metal_shovel ->
            case maps:get(Id, State#state.items, undefined) of
                #{type := corpse} = Item ->
                    case yonder_context:item_in_reach(world_view(State), Player, Item) of
                        true ->
                            start_or_run(State, Player, 12, {bury, Id, ToolId});
                        false ->
                            {reply, {error, <<"Too far away">>}, State}
                    end;
                _ ->
                    {reply, {error, <<"Nothing to bury">>}, State}
            end;
        _ ->
            {reply, {error, <<"You need a shovel">>}, State}
    end.

finish_bury(State, Player, Id, ToolId) ->
    case still_shovel(Player,ToolId) of
        false -> {error,<<"Activate a shovel first">>,State};
        true ->
            case maps:get(Id,State#state.items,undefined) of
                #{type:=corpse}=Old ->
                    case yonder_context:item_in_reach(world_view(State),Player,Old) of
                        false -> {error,<<"Too far away">>,State};
                        true -> finish_bury_reachable(State,Player,Old,ToolId)
                    end;
                _ -> {error,<<"Nothing to bury">>,State}
            end
    end.

finish_bury_reachable(State,Player,Old,ToolId) ->
    case yonder_item:settle(Old,erlang:system_time(millisecond)) of
        {ok,#{type:=corpse}=Item} ->
            {ok,WearText,After} = yonder_player:apply_damage_id(Player,ToolId,?DIG_WEAR),
            Plan = yonder_economy:bury(Player,After,Old,Item),
            commit_economy(State,Plan#{messages=>[{inventory,After},
                {log,join_log(<<"You bury the corpse.">>,WearText)}]});
        gone ->
            %% Preserve corpse expiry, but publish its removal only after the
            %% cleanup commits. An expired corpse cannot consume shovel wear.
            Cleanup = (yonder_economy:bury(Player,Player,Old,Old))#{bury=>[]},
            commit_economy(State,Cleanup#{continuation=>{error,<<"Nothing to bury">>}})
    end.

maybe_close_container(State, Player) ->
    case maps:get(open_container, Player, none) of
        none ->
            {State, Player};
        Id ->
            case container_in_range(State, Player, Id) of
                true ->
                    {State, Player};
                false ->
                    close_player_container(State, Player, Id)
            end
    end.

container_in_range(State, Player, Id) ->
    case yonder_vessel_cargo:find(world_view(State),Id) of
        {ok,{I,C}}->yonder_lock:allowed(Player,I) andalso yonder_lock:allowed(Player,C) andalso yonder_vessel_actions:in_reach(Player,I);
        none->container_in_range_plain(State,Player,Id)
    end.
container_in_range_plain(State, Player, Id) ->
    case yonder_player:item_by_id(Player, Id) of
        {ok, I} ->
            yonder_lock:allowed(Player,I);
        none ->
            case maps:get(Id, State#state.items, undefined) of
                undefined ->
                    false;
                Item ->
                    yonder_lock:source_allowed(world_view(State),Player,Item) andalso yonder_context:item_in_reach(world_view(State), Player, Item)
            end
    end.

close_player_container(State, Player, Id) ->
    P1 = Player#{open_container => none},
    case maps:get(session, P1, undefined) of
        undefined -> ok;
        Sid -> yonder_session:push(Sid, {container_closed, Id})
    end,
    {put_player(State, P1), P1}.

close_container_id(State, Id) ->
    Ids = yonder_viewers:members(State#state.container_viewers, Id),
    lists:foldl(
        fun(Pid, St) ->
            case maps:get(Pid, St#state.players, undefined) of
                undefined ->
                    St;
                P ->
                    {St1, _} = close_player_container(St, P, Id),
                    St1
            end
        end,
        State,
        Ids
    ).

refresh_carried_container(Before,After) ->
    Cid=maps:get(open_container,After,none),
    case Cid=/=none andalso maps:get(inventory,Before,[])=/=maps:get(inventory,After,[]) andalso maps:get(open_container,Before,none)=:=Cid of
        false->ok;
        true->case {yonder_player:item_by_id(Before,Cid),yonder_player:item_by_id(After,Cid)} of
            {{ok,Old},{ok,New}}->case container_view_key(Cid,Old)=:=container_view_key(Cid,New) of
                true->ok;false->notify_owner(After,[container_msg(Cid,New)]) end;
            _->ok
        end
    end.

container_view_key(Id,Item) -> yonder_proto:encode(container_msg(Id,Item)).

%% Compare the actual wire view, ignoring internal aging timestamps. Recurse
%% through ship fittings so hold viewers also see autonomous cargo changes.
contains_container(I,Id) -> maps:get(id,I)=:=Id orelse
    lists:any(fun(C)->contains_container(C,Id) end,yonder_item:contents(I)).
refresh_changed_ground_containers(#state{container_viewers=Viewers}=State,_,_) when map_size(Viewers)=:=0 -> State;
refresh_changed_ground_containers(State,Before,Ground) ->
    lists:foldl(fun
        ({put,I},St)->refresh_changed_container(St,maps:get(maps:get(id,I),Before#state.items,none),I);
        ({delete,Id},St)->case maps:get(Id,Before#state.items,none) of
            none->St;Old->close_container_tree(St,Old) end
    end,State,Ground).
close_container_tree(State,I) ->
    lists:foldl(fun(C,St)->close_container_tree(St,C) end,
        close_container_id(State,maps:get(id,I)),yonder_item:contents(I)).
refresh_changed_container(State,Old,New) ->
    Id=maps:get(id,New),
    Next=case yonder_item:is_container(New) of
        false->case Old of none->State;_->close_container_tree(State,Old) end;
        true->case Old=/=none andalso container_view_key(Id,Old)=:=container_view_key(Id,New) of
            true->State;false->refresh_container_viewers(State,Id,New) end
    end,
    OldContents=case Old of none->[];_->yonder_item:contents(Old) end,
    NewContents=yonder_item:contents(New),
    Closed=lists:foldl(fun(C,St)->case lists:any(fun(N)->maps:get(id,N)=:=maps:get(id,C) end,NewContents) of
        true->St;false->close_container_tree(St,C) end end,Next,OldContents),
    lists:foldl(fun(C,St)->Previous=case [O||O<-OldContents,maps:get(id,O)=:=maps:get(id,C)] of
        [O]->O;[]->none end,refresh_changed_container(St,Previous,C) end,Closed,NewContents).

refresh_container_viewers(State, Id, Item) ->
    Msg=container_msg(Id,Item),
    lists:foldl(fun(Pid,St)->case maps:get(Pid,St#state.players,undefined) of
        #{session:=Sid}=P->case yonder_lock:source_allowed(#{items=>St#state.items},P,Item) of
            true->yonder_session:push(Sid,Msg),St;
            false->element(1,close_player_container(St,P,Id)) end;
        _->St end end,State,yonder_viewers:members(State#state.container_viewers,Id)).

%% Private access overlays never expose key identities. Only subscribed edges
%% are sent, and a new snapshot replaces the previous overlay in the client.
lock_player_access(State,P)->
    Chunks=maps:get(chunks,P,sets:new([{version,2}])),
    Blocked=maps:filter(fun({_,X,Y},_)->
        lists:any(fun(C)->sets:is_element(C,Chunks) end,[{X div 32,Y div 32},{max(0,X-1) div 32,Y div 32},{X div 32,max(0,Y-1) div 32}])
    end,yonder_lock:denied_edges(State#state.locked_doors,P)),
    case maps:get(lock_blocked,P,undefined)=:=Blocked of
        true->ok;false->notify_owner(P,[{lock_edges,lists:sort(maps:keys(Blocked))}]) end,
    Next=P#{lock_blocked=>Blocked},
    case maps:get(open_container,Next,none) of
        none->Next;
        Cid->case container_in_range(State,Next,Cid) of
            true->Next;
            false->notify_owner(Next,[{container_closed,Cid}]),Next#{open_container=>none,selected_water=>none} end end.
refresh_lock_players(State)->
    lists:foldl(fun(#{id:=_}=P,St)->put_player(St,lock_player_access(St,P));(_,St)->St end,State,maps:values(State#state.players)).

checksum_hex(Bin) when is_binary(Bin), byte_size(Bin) > 0 ->
    << <<(hex_digit(N bsr 4)), (hex_digit(N band 15))>> || <<N>> <= Bin >>;
checksum_hex(_) ->
    <<"unknown">>.

hex_digit(N) when N < 10 -> $0 + N;
hex_digit(N) -> $a + (N - 10).

format_status(Status)->maps:map(fun(state,_)->regional_state; (log,_)->[]; (_,V)->V end,Status).

-ifdef(TEST).
-include_lib("eunit/include/eunit.hrl").

lock_completion_revalidates_test()->
    Pick=yonder_item:new(10,lockpicks,80.0),Old=yonder_item:new(11,lock,80.0),New=yonder_item:new(12,lock,80.0),
    Chest=(yonder_item:new(13,chest,80.0))#{tile_x=>10,tile_y=>10,fitted_lock=>New},
    P0=yonder_player:new(<<"picker">>,{10.5,10.5}),
    P=P0#{id=>1,inventory=>[Pick],selected=>0,skills=>(maps:get(skills,P0))#{lockpicking=>40.0}},
    S=#state{width=32,height=32,items=#{13=>Chest},walls=#{}},
    ?assertMatch({error,_,S},plan_job(S,P,{lock,1252,{item,13},10,maps:get(id,Old)})),
    ?assertMatch({error,_,S},plan_job(S,P#{selected=>none},{lock,1252,{item,13},10,12})),
    ?assertEqual(0,yonder_item:damage(Pick)).

committed_container_refresh_test()->
    ets:new(yonder_chunk_subscribers,[named_table,public,set]),
    put(yonder_region_identity,{{0,0},test}),
    try
    I=yonder_item:new(2,paper,60.0),
    C=(yonder_item:new(1,campfire,60.0))#{tile_x=>10,tile_y=>10,contents=>[I]},
    P=#{session=>self()},
    S=#state{width=32,height=32,items=#{1=>C},players=#{10=>P,11=>P},container_viewers=#{1=>#{10=>true,11=>true}}},
    New=C#{contents=>[I#{damage=>50}]},
    %% No explicit container event: ordinary committed replacements must notify
    %% both open viewers, including non-actors watching someone else's work.
    Updated=apply_ground_effects(S,[{put,New}],[]),
    [receive {push,{container,1,_,[#{damage:=50}]}}->ok after 100->?assert(false) end||_<-[1,2]],
    ?assertEqual(New,maps:get(1,Updated#state.items)),
    _=refresh_changed_ground_containers(Updated,Updated,[{put,New#{contents=>[I#{damage=>50,last_decay_ms=>9999}]}}]),
    receive {push,{container,_,_,_}}->?assert(false) after 0->ok end,
    %% A consumed item disappears without reopening the window.
    _=apply_decay(Updated,#{old=>New,next=>New#{contents=>[]}}),
    [receive {push,{container,1,_,[]}}->ok after 100->?assert(false) end||_<-[1,2]]
    after erase(yonder_region_identity),ets:delete(yonder_chunk_subscribers) end.

carried_ink_refresh_test()->
    Pen=(yonder_item:new(1,fountain_pen,60.0))#{ink_ul=>20,ink_ql=>60.0},
    P=#{inventory=>[Pen],open_container=>1,session=>self()},
    refresh_carried_container(P,P#{inventory=>[Pen#{ink_ul=>12}]}),
    receive {push,{container,1,_,[#{fluid_ul:=12}]}}->ok after 100->?assert(false) end,
    refresh_carried_container(P,P#{inventory=>[Pen#{last_decay_ms=>9999}]}),
    refresh_carried_container(P,P#{inventory=>[Pen#{ink_ul=>12}],open_container=>none}),
    receive {push,{container,_,_,_}}->?assert(false) after 0->ok end.

nested_container_refresh_test()->
    Child=yonder_item:new(3,rock,60.0),
    Hold=(yonder_item:new(2,ship_hold,60.0))#{contents=>[Child]},
    Root=(yonder_item:new(1,chest,60.0))#{contents=>[Hold]},
    S=#state{players=#{10=>#{session=>self()}},container_viewers=#{2=>#{10=>true}}},
    _=refresh_changed_container(S,Root,Root#{contents=>[Hold#{contents=>[]}]}),
    receive {push,{container,2,_,[]}}->ok after 100->?assert(false) end.

attached_pose_coalescing_test()->
    Before={player_moved,2,10.0,10.0,3.0,0.0},
    Carried={player_moved,2,11.0,12.0,3.0,0.0},
    Turned={player_moved,2,11.0,12.0,3.0,0.5},
    ?assertNot(passenger_pose_changed(#{ship_id=>1},Before,Carried)),
    ?assert(passenger_pose_changed(#{ship_id=>1},Before,Turned)),
    ?assert(passenger_pose_changed(#{ship_id=>0},Before,Carried)),
    ?assert(passenger_pose_changed(#{ship_id=>1},none,Carried)).

vessel_trim_hydration_and_control_test()->
    put(yonder_region_identity,{{0,0},1}),
    try
        Base=yonder_vessel:new(1,small_sailing_boat,{100.0,100.0},0.0,0),V=maps:get(vessel,Base),
        I=Base#{vessel=>V#{launched=>true,remaining=>[],helm=>2,anchored=>false,
            throttle=>0.7,rowing_effort=>0.4}},
        Hydrated=vessel_hydrate(#state{},#{1=>I}),
        #{1:=#{vessel:=Recovered}}=Hydrated#state.vessel_live,
        ?assertMatch(#{helm:=0,anchored:=true,speed:=0.0,throttle:=0.7,rowing_effort:=0.4},Recovered),
        Rowing=yonder_vessel:set_mode(I,rowing),
        State=#state{items=#{1=>I},vessel_live=#{1=>Rowing}},
        %% Background item updates must not replace the live propulsion settings.
        Synced=vessel_sync(State,[{put,I}],State),
        #{1:=#{vessel:=RV}}=Synced#state.vessel_live,
        ?assertMatch(#{mode:=rowing,throttle:=0.4,sail_trim:=0.7},RV),
        Sails=yonder_vessel:set_mode(Rowing,sailing),
        Controlled=vessel_apply_control(Synced,#{vessel_control=>true,ground=>[{put,Sails}]}),
        #{1:=#{vessel:=SV}}=Controlled#state.vessel_live,
        ?assertMatch(#{mode:=sailing,throttle:=0.7,rowing_effort:=0.4},SV)
    after erase(yonder_region_identity) end.

deck_walk_updates_pose_and_aoi_test()->
    lists:foreach(fun(T)->
        Hull=yonder_vessel:new(1,T,{100.0,100.0},0.0,0),
        {ok,Z}=yonder_vessel:deck_height(Hull,1.0,-0.04),
        Local=#{x=>1.0,y=> -0.04,z=>Z,slot=>0,rowing=>false},V=maps:get(vessel,Hull),
        Ship=Hull#{vessel=>V#{launched=>true,passengers=>#{2=>Local}}},
        P=(yonder_player:new(<<"deck-walker">>,{25.25,24.99}))#{id=>2,ship_id=>1,ship_local=>Local,z=>Z},
        S=#state{width=64,height=64,players=#{2=>P},items=#{1=>Ship},vessel_live=#{1=>Ship},
            aoi=yonder_aoi:insert(yonder_aoi:new(),2,25.25,24.99)},
        Next=vessel_player_move(S,P,0.0,1,0,0.1),Q=maps:get(2,Next#state.players),
        ?assert(abs(maps:get(y,Q)-25.04)<0.00001),
        ?assertEqual(Z,maps:get(z,Q)),
        ?assertEqual(maps:get(ship_local,Q),maps:get(2,maps:get(passengers,maps:get(vessel,maps:get(1,Next#state.vessel_live))))),
        ?assertEqual(yonder_aoi:insert(yonder_aoi:new(),2,25.25,25.04),Next#state.aoi)
    end,[caravel,carrack,galleon]).

mine_entrance_precedes_climbing_test() ->
    Old=application:get_env(yonder,mining),application:set_env(yonder,mining,#{enabled=>true}),
    try
        Corners=maps:from_list([{{X,Y},{100+max(0,Y-10)*80,rock,100}} ||
            X<-lists:seq(0,12),Y<-lists:seq(0,12)]),
        Mine=#{id=>99,type=>mine_section,tile_x=>10,tile_y=>10,
            mining=>#{floor=>10.0,rise=>0,dir=>0,entrance=>true,status=>open,
                collapse_at=>9999999999999,links=>#{}}},
        Items=#{99=>Mine},
        S=#state{width=12,height=12,corners=Corners,walls=#{},items=Items,
            mine_tiles=yonder_mining:index(Items)},
        P=(yonder_player:new(<<"entrance-test">>,{10.5,9.99}))#{mine_cell=>0},
        %% Crossing into steep terrain used to activate climbing before entry.
        Entered=apply_move(P,0.0,1,0,S,0.05),
        ?assertEqual(99,maps:get(mine_cell,Entered)),
        ?assertEqual(walking,yonder_locomotion:mode(Entered)),
        ?assertNot(maps:is_key(locomotion,Entered)),
        ?assertEqual(maps:get(condition,P),maps:get(condition,Entered)),
        ?assert(abs(maps:get(y,Entered)-10.015)<0.00001),
        Inside=apply_move(Entered,0.0,1,0,S,0.05),
        ?assertEqual(10.0,maps:get(floor_z,Inside)),
        Exited=apply_move(Inside,0.0,-1,0,S,0.1),
        ?assertEqual(0,maps:get(mine_cell,Exited)),
        %% A climber already at the mouth must also be able to enter.
        L=#{mode=>climbing,z=>10.13,peak=>10.13,vx=>0.0,vy=>0.0,vz=>0.0},
        Climber=P#{y=>10.01,locomotion=>L},
        ?assertEqual(99,maps:get(mine_cell,apply_move(Climber,0.0,1,0,S,0.05))),
        %% Closed, collapsed, and vertically separated entrances remain terrain.
        lists:foreach(fun(M)->
            Is=#{99=>Mine#{mining=>M}},Blocked=S#state{items=Is,mine_tiles=yonder_mining:index(Is)},
            Moved=apply_move(P,0.0,1,0,Blocked,0.05),
            ?assertEqual(0,maps:get(mine_cell,Moved)),
            ?assertEqual(climbing,yonder_locomotion:mode(Moved))
        end,[(maps:get(mining,Mine))#{status=>solid},(maps:get(mining,Mine))#{status=>rubble},
             (maps:get(mining,Mine))#{floor=>5.0}]),
        Wall=apply_move(P,0.0,1,0,S#state{walls=#{{h,10,10}=>true}},0.05),
        ?assertEqual(0,maps:get(mine_cell,Wall)),
        %% Airborne players cannot attach to an entrance beneath them.
        lists:foreach(fun(Mode)->
            Air=Climber#{locomotion=>L#{mode=>Mode,z=>12.05,peak=>12.05}},
            Fallen=apply_move(Air,0.0,1,0,S,0.05),
            ?assertEqual(0,maps:get(mine_cell,Fallen)),
            ?assertEqual(falling,yonder_locomotion:mode(Fallen))
        end,[walking,falling])
    after case Old of undefined->application:unset_env(yonder,mining);{ok,V}->application:set_env(yonder,mining,V) end end.

stream_pages_survive_animal_movement_test()->
    Animals=[{item,10},{item,20}],Trees=[{tree,I} || I<-lists:seq(1,130)],
    {First,0,After}=stream_object_page([],Animals,Trees,none),
    ?assertEqual(64,length(First)),
    %% One animal leaves and another enters before the cursor. Numeric offsets
    %% would skip or repeat trees; stable object keys preserve every tree.
    {Second,0,Next}=stream_object_page([],[{item,30}],Trees,After),
    {Third,1,_}=stream_object_page([],[],Trees,Next),
    ?assertEqual(Trees,[T || T={tree,_}<-First++Second++Third]),
    ?assertEqual(64,length(Second)),
    ?assertEqual({[],1,Next},stream_object_page([],[],[],Next)).

moving_animal_replica_eviction_test() ->
    T=yonder_animal_sim:new(),put(yonder_animal_index,T),
    put(yonder_store_pg,#{object_chunks=>#{}}),
    try
        Id=yonder_identity:entity(animal,1),
        Old=yonder_animal:new(Id,dog,{31.9,10.5},1000000,1),
        New=yonder_animal:locate(Old,{32.1,10.5}),
        Original=index_items(#{Id=>Old}),
        Loaded=replace_item_index(Original,#{Id=>Old},Id,New),
        S=#state{width=64,height=32,walls=#{},corners=retained_terrain,items=#{Id=>New},items_by_chunk=Loaded,animal_index=T},
        %% The new chunk loads first; refreshing the old one must neither keep
        %% an obsolete index entry nor evict the animal from its new chunk.
        Kept=refresh_replica_ready({objects,0,0},S),
        ?assertEqual(retained_terrain,Kept#state.corners),
        ?assertEqual(#{Id=>New},Kept#state.items),
        ?assertEqual(#{{1,0}=>#{Id=>true}},Kept#state.items_by_chunk),
        ?assertEqual([{Id}],ets:tab2list(T)),
        %% Live animal deltas refresh collision residency, not player streams.
        Stream=yonder_streams:start(yonder_streams:new(),42,[{0,0}]),
        Silent=refresh_replica_ready({animal_objects,0,0},S#state{streams=Stream,players=#{42=>#{chunks=>sets:from_list([{0,0}],[{version,2}])}}}),
        ?assertEqual(Stream,Silent#state.streams),
        ?assertEqual(retained_terrain,Silent#state.corners),
        ?assertEqual(#{Id=>New},Silent#state.items),
        Dropped=drop_object_chunk(Kept,{1,0}),
        ?assertEqual(#{},Dropped#state.items),
        ?assertEqual(#{},Dropped#state.items_by_chunk),
        ?assertEqual([],ets:tab2list(T)),
        %% Coalesced invalidations also tolerate a stale secondary index entry.
        Orphan=Dropped#state{items_by_chunk=#{{0,0}=>#{Id=>true}}},
        ?assertEqual(#{},(drop_object_chunk(Orphan,{0,0}))#state.items_by_chunk)
    after ets:delete(T),erase(yonder_animal_index),erase(yonder_store_pg) end.

stationary_terrain_and_turn_replication_test() ->
    Tables=[yonder_player_cells,yonder_chunk_subscribers,yonder_player_subscriptions,
            yonder_player_replicas,yonder_player_names,yonder_region_routes],
    [ets:new(T,[named_table,public,set]) || T<-Tables],
    put(yonder_region_identity,{{0,0},test}),
    ets:insert(yonder_region_routes,{{0,0},self(),test}),
    try
        P=(yonder_player:new(<<"ground-test">>,{0.0,0.0}))#{id=>1,session=>self()},
        C=maps:from_list([{{X,Y},{200,dirt,0}}||X<-[0,1,2,3],Y<-[0,1,2,3]]),
        S=#state{players=#{1=>P},width=3,height=3,corners=C,walls=#{},trees=#{},tree_at=#{},items=#{}},
        publish_replica(S,P),
        %% Internal-only updates must not resample terrain or republish a pose.
        Internal=P#{acked_seq=>42,seen=>sets:new([{version,2}])},
        Kept=put_player(S#state{corners=unavailable_terrain},Internal),
        ?assertEqual(42,maps:get(acked_seq,maps:get(1,Kept#state.players))),
        Fast=put_internal_player(S#state{corners=unavailable_terrain,checkpoints=retained_schedule},1,
            #{acked_seq=>43,moving=>true,seen=>sets:new([{version,2}]),replica_sent=>#{}}),
        ?assertEqual(retained_schedule,Fast#state.checkpoints),
        ?assertEqual(43,maps:get(acked_seq,maps:get(1,Fast#state.players))),
        ?assertEqual(maps:get(x,P),maps:get(x,maps:get(1,Fast#state.players))),
        {_,_,_,C1}=yonder_map:apply_dig(C,0,0),
        refresh_terrain_players(S#state{corners=C1},[{0,0}]),
        Z=yonder_player:z(P,C1,3,3),
        receive {push,{player_moved,1,0.0,0.0,Z,0.0}}->ok
        after 1000->error(stationary_owner_not_grounded) end,
        ?assertEqual(Z,maps:get(z,yonder_router:public(1))),
        %% Loading an edited replica also updates an idle owner.
        refresh_terrain_chunk_players(S#state{corners=C1},{0,0}),
        receive {push,{player_moved,1,0.0,0.0,Z,0.0}}->ok
        after 1000->error(replica_owner_not_grounded) end,
        Turned=apply_move(P#{x:=0.5,y:=0.5},1.5,0,0,S,0.05),
        ?assertEqual({0.5,0.5},{maps:get(x,Turned),maps:get(y,Turned)}),
        publish_replica(S,Turned),
        ?assertEqual(1.5,maps:get(yaw,yonder_router:public(1))),
        Underground=P#{mine_cell=>99,floor_z=>3.0},
        put_player(S,Underground),
        ?assertEqual(3.05,maps:get(z,yonder_router:public(1)))
    after
        [ets:delete(T)||T<-Tables],erase(yonder_region_identity),erase({yonder_router,published,1})
    end.

handoff_stream_resume_test() ->
    Tables=[yonder_player_cells,yonder_chunk_subscribers,yonder_player_subscriptions,
            yonder_player_replicas,yonder_player_names,yonder_region_routes],
    [ets:new(T,[named_table,public,bag]) || T<-Tables],
    Counter=atomics:new(1,[]),ets:insert(yonder_region_routes,{content_revision,Counter}),
    put(yonder_region_identity,{{0,0},test}),
    try
        P=(yonder_player:new(<<"handoff-test">>,{0.5,0.5}))#{id=>1,session=>self(),
            chunks=>sets:from_list([{0,0}],[{version,2}]),stream_ready=>false,
            seen=>sets:from_list([2],[{version,2}])},
        ets:insert(yonder_region_routes,{{0,0},self(),test}),
        Other=P#{id=>2,username=><<"helmsman">>},
        yonder_router:publish(Other,1.0),
        Corners=maps:from_list([{{X,Y},{10,dirt,0}} || X<-[0,1],Y<-[0,1]]),
        S=#state{players=#{1=>P},width=1,height=1,corners=Corners,items=#{},
            streams=yonder_streams:new(),stream_running=true},
        Saved={[{0,0},{1,0}],{[],false},0,2,sets:from_list([2,3],[{version,2}])},
        {noreply,Kept}=handle_cast({resume_handoff,1,self(),42,none,Saved},S),
        %% The discarded admission snapshot already marked actor 2 seen, but
        %% the old region may have removed it from the actual client scene.
        receive {push,{player_joined,2,_,_,_,_,<<"helmsman">>}}->ok after 1000->error(missing_crew_reintroduction) end,
        receive {push,{player_left,3}}->ok after 1000->error(stale_actor_not_removed) end,
        ?assertEqual([2],sets:to_list(maps:get(seen,maps:get(1,Kept#state.players)))),
        Steady=observer_poses(1,Kept),
        ?assertEqual(maps:get(seen,maps:get(1,Kept#state.players)),maps:get(seen,maps:get(1,Steady#state.players))),
        receive {push,{player_joined,2,_,_,_,_,_}}->error(repeated_introduction) after 0->ok end,
        ?assertEqual(none,yonder_streams:next(Kept#state.streams)),
        ?assertMatch(#{acked_seq:=42,stream_ready:=true,distant_revision:=2},
            maps:get(1,Kept#state.players)),
        receive {push,{chunk_unload,1,0}}->ok after 1000->error(missing_departed_chunk_unload) end,
        receive {push,{chunk_unload,0,0}}->error(retained_chunk_unloaded) after 0->ok end,
        %% An edit while subscriptions change must invalidate the retained data.
        atomics:add(Counter,1,1),
        {noreply,Changed}=handle_cast({resume_handoff,1,self(),42,none,Saved},S),
        {1,distant,Rest}=yonder_streams:next(Changed#state.streams),
        ?assertMatch({1,{chunk,{0,0}},_},yonder_streams:next(Rest)),
        receive {push,{chunk_unload,1,0}}->ok after 1000->error(missing_departed_chunk_unload) end,
        receive {push,{chunk_unload,0,0}}->error(retained_chunk_unloaded) after 0->ok end
    after
        [ets:delete(T) || T<-Tables],erase(yonder_region_identity),
        erase({yonder_router,published,1}),erase({yonder_router,published,2})
    end.

%% Exercise the actual regional admission, FIFO dispatcher and cancellation,
%% with an empty storage gate and public-replica tables (no database needed).
action_queue_server_test() ->
    Tables=[yonder_player_cells,yonder_chunk_subscribers,yonder_player_subscriptions,
            yonder_player_replicas,yonder_player_names],
    [ets:new(T,[named_table,public,bag]) || T<-Tables],
    put(yonder_region_identity,{{0,0},test}),
    put(yonder_store_pg,#{world=><<"queue-test">>,commits=>yonder_commits:new()}),
    try
        P=(yonder_player:new(<<"queue-test">>,{0.5,0.5}))#{id=>1,session=>self(),busy=>working},
        Corners=maps:from_list([{{X,Y},{10,dirt,0}} || X<-[0,1],Y<-[0,1]]),
        S=#state{players=#{1=>P},width=1,height=1,corners=Corners,commands=yonder_commands:new()},
        Request={context_act,1,20,{0,0,0,0}},
        {reply,{ok,[{action_queued,1,1}]},S1}=maybe_queue(Request,S),
        ?assertMatch({reply,{error,_},S1},maybe_queue(Request,S1)),
        ?assertEqual(pass,maybe_queue({context_act,1,0,{0,0,0,0}},S1)),
        P1=maps:get(1,S1#state.players),Token=maps:get(queue_timer,P1),
        %% While an active action runs, no queued request can execute.
        S2=drain_queue(S1,1,Token),
        ?assertEqual(1,length(maps:get(action_queue,maps:get(1,S2#state.players)))),
        %% A full queue remains bounded even when the player is idle between actions.
        Idle=P1#{busy=>none},
        ?assertMatch({reply,{error,_},_},maybe_queue(Request,S1#state{players=#{1=>Idle}})),
        %% Changing the tool skips the first request without consuming materials;
        %% the second request stays in FIFO order until its own dispatch.
        E1=#{request=>Request,tool=>123}, E2=#{request=>{dig,1},tool=>456},
        Ready=Idle#{action_queue=>[E1,E2]},
        S3=drain_queue(S1#state{players=#{1=>Ready}},1,Token),
        P3=maps:get(1,S3#state.players),
        ?assertEqual([E2],maps:get(action_queue,P3)),
        ?assert(maps:get(queue_running,P3)),
        receive {{queue_reply,1},{error,<<"The activated tool changed">>}}->ok
        after 1000->error(missing_queue_failure) end,
        {reply,{ok,[]},S4}=stop_action(S3,P3),
        ?assertEqual([],maps:get(action_queue,maps:get(1,S4#state.players))),
        ?assertEqual(S4,drain_queue(S4,1,Token)),
        %% The cap is derived from authoritative skills on every request.
        Master=P#{skills=>#{mind=>100.0}},
        Full=lists:foldl(fun(_,Acc)->{reply,{ok,_},Next}=maybe_queue(Request,Acc),Next end,
                        S#state{players=#{1=>Master}},lists:seq(1,10)),
        ?assertMatch({reply,{error,_},Full},maybe_queue(Request,Full))
    after
        [ets:delete(T) || T<-Tables],erase(yonder_region_identity),erase(yonder_store_pg),
        erase({yonder_router,published,1})
    end.

storage_wait_session_fence_test() ->
    put(yonder_store_pg,#{world=><<"wait-test">>,rows=>#{1=>#{revision=>8}},commits=>yonder_commits:new()}),
    try
        Session=self(),Player=#{id=>1,session=>Session,leaving=>true},
        State=#state{players=#{1=>Player},commands=yonder_commands:new()},
        Request={select,1,0},Ref=make_ref(),
        ?assertEqual({noreply,State},handle_info(
            {after_storage,1,Session,Request,{self(),Ref},undefined},State)),
        receive {Ref,{error,<<"Session ended">>}}->ok after 1000->error(missing_leave_fence) end,
        %% A delayed request/completion must never run in a replacement life.
        Ref2=make_ref(),
        ?assertEqual({noreply,State},handle_info(
            {after_storage,1,old_session,Request,{self(),Ref2},undefined},State)),
        receive {Ref2,{error,<<"Session ended">>}}->ok after 1000->error(missing_session_fence) end,
        ?assertEqual({noreply,State},handle_info({after_storage_action,1,old_session,1},State))
    after erase(yonder_store_pg) end.
-endif.

animal_allocate(animal)->yonder_store_pg:next_animal_id();
animal_allocate(item)->yonder_store_pg:next_item_id().

animal_step(Id,State)->
    case maps:get(Id,State#state.items,none) of
        #{animal:=_}=I->
            case yonder_store_pg:pending_player(Id) of true->State;false->animal_step_ready(I,State) end;
        _->yonder_animal_sim:remove(State#state.animal_index,Id),State
    end.
animal_step_ready(#{id:=Id}=I,State)->
            {X,Y}=yonder_animal:position(I),
            Nearby=[P||P<-yonder_router:nearby(X,Y,State#state.width,State#state.height,yonder_animal:cfg(active_radius_m)/4),
                maps:get(mine_cell,P,0)=:=0],
            {Region,_}=get(yonder_region_identity),
            %% The closest observing player delegates simulation to its region.
            %% This also covers a border whose physical region is resident for
            %% distant players but has never loaded this animal's chunk.
            Authorized=case Nearby of []->false;_->
                Preferred=case maps:get(pursuit,maps:get(animal,I),#{}) of #{target:={player,Victim}}->Victim;_->0 end,
                [{_,_,Pid}|_]=lists:sort([{case maps:get(id,P)=:=Preferred of true->-1;false->(maps:get(x,P)-X)*(maps:get(x,P)-X)+(maps:get(y,P)-Y)*(maps:get(y,P)-Y) end,maps:get(id,P),maps:get(owner,P)}||P<-Nearby]),
                Pid=:=self() end,
            case Authorized of
                false->State;
                true->try
                    _=Region,
                    W=world_view(State),Now=erlang:system_time(millisecond),
                    case yonder_animal_sim:step(W#{animal_pressure=>yonder_router:pressure()},I,Nearby,Now) of
                        none->State;
                        {move,Old,New}->put(animal_move_batch,[{Old,New}|get(animal_move_batch)]),State;
                        {miss,Old,New,_Kind,MissVictim}->
                            Key={Id,maps:get(sequence,maps:get(pursuit,maps:get(animal,New))),maps:get(id,MissVictim)},
                            Text=yonder_combat:report(I,yonder_combat:verb(I),MissVictim,yonder_combat:body_part(Key),0.0,false),
                            _=yonder_store_pg:submit_animals([{Old,New}],#{text=>Text,position=>yonder_animal:position(I)}),State;
                        {attack,Old,New,animal,Prey,Hit}->
                            {Settled,Children}=yonder_animal:advance(Prey,Now),
                            case Children=:=[] andalso yonder_animal:next_due(Prey)>Now of
                                false->State;true->
                                    Key={Id,maps:get(sequence,maps:get(pursuit,maps:get(animal,New),#{}),0),maps:get(id,Prey)},
                                    Damage=case yonder_combat:roll(Key,hit)<yonder_combat:hit_chance(yonder_combat:animal_skill(I),yonder_combat:animal_skill(Prey)) of true->Hit;false->0.0 end,
                                    Damaged=yonder_pursuit:provoke_target(yonder_animal:damage(Settled,Damage,Now),{animal,Id},0,yonder_animal:position(I),Now),
                                    Pairs=case yonder_animal:alive(Damaged) of true->[{Prey,Damaged}];false->
                                        [{Prey,gone},{absent,yonder_animal:carcass(Prey,animal_allocate(item),Now)}] end,
                                    FedPredator=case yonder_animal:alive(Damaged) of true->New;false->yonder_animal:feed(New,Now,1.0) end,
                                    Text=yonder_combat:report(I,yonder_combat:verb(I),Prey,yonder_combat:body_part(Key),Damage,not yonder_animal:alive(Damaged)),
                                    _=yonder_store_pg:submit_animals([{Old,FedPredator}|Pairs],#{text=>Text,position=>yonder_animal:position(I)}),State end;
                        {attack,Old,New,player,Replica,Hit}->
                            VictimId=maps:get(id,Replica),
                            case maps:find(VictimId,State#state.players) of
                                {ok,P}->case player_storage_busy(State,VictimId) orelse maps:get(pending_death,P,false) orelse
                                    not yonder_animal_sim:can_attack_player(W,I,P) of
                                    true->State;false->
                                        Seq=maps:get(sequence,maps:get(pursuit,maps:get(animal,New),#{}),0),
                                        Key={Id,maps:get(combat_life,P,0),Seq,VictimId},Part=yonder_combat:body_part(Key),
                                        Raw=case yonder_combat:roll(Key,hit)<yonder_combat:hit_chance(yonder_combat:animal_skill(I),yonder_combat:skill(P,defence)) of
                                            true->Hit;false->0.0 end,
                                        {Blocked,Spent,Broken}=combat_defence(P,I,Raw),
                                        {Damage,Armoured}=yonder_equipment:protection(P,Part,Blocked),
                                        WoundType=case yonder_combat:verb(I) of <<"kicks">>->wound;_->bite end,
                                        {_,Hurt}=yonder_condition:apply_damage(yonder_condition:consume_stamina(maps:get(condition,P),Spent),Part,Damage,#{type=>WoundType}),
                                        Protected=case Spent>0 of true->
                                            yonder_expansion:wear(Armoured,yonder_combat:blocking_item(P));
                                            false->Armoured end,
                                        After=(yonder_combat:gain(Protected,defence))#{condition=>Hurt},
                                        Outcome=yonder_combat:report(I,yonder_combat:verb(I),P,Part,Damage,yonder_condition:is_dead(Hurt)),
                                        Text=case Spent>0 of true->iolist_to_binary([Outcome,io_lib:format(" ~s blocks ~.1f damage.",[yonder_combat:name(P),Spent])]);false->Outcome end,
                                        Plan=(condition_plan(P,After,#{}))#{expansion=>true,animal_wound=>Damage,wound_part=>Part,wound_type=>WoundType,
                                            expected_ground=>[{Id,Old}],ground=>[{put,New}],events=>[{spawn,New}]},
                                        _=yonder_store_pg:submit_economy(Plan,#{kind=>animal_attack,player=>VictimId,attacker=>Id,sequence=>Seq,
                                            hit=>Damage,text=>Text,broken=>Broken,started=>combat_now()-max(0,Now-maps:get(due,maps:get(pursuit,maps:get(animal,Old),#{}),Now))}),State end;
                                error->State end
                    end
                catch throw:{terrain_missing,_}->State;throw:{storage_busy,_}->State end
            end.

%% Only the router can remove a drained regional incarnation. Player departure
%% already checkpoints and commits before removing its local player record.
region_idle(State)->
    {Region,_}=get(yonder_region_identity),
    {Rx,Ry}=Region,
    Chunks=[{X,Y}||X<-lists:seq(max(0,Rx*8-1),Rx*8+8),Y<-lists:seq(max(0,Ry*8-1),Ry*8+8)],
    Region=/=maps:get(primary,yonder_router:boot()) andalso
    lists:all(fun(M)->map_size(M)=:=0 end,[State#state.players,State#state.joining,
        State#state.rejoins,State#state.joining_pins,State#state.terrain_waiting]) andalso
    yonder_commands:status(State#state.commands)=:=#{queries=>0,active=>0,bytes=>0} andalso
    maps:get(pending,yonder_store_pg:commit_status())=:=0 andalso
    maps:get(pending,yonder_store_pg:terrain_status())=:=0 andalso
    maps:get(pending,yonder_store_pg:object_status())=:=0 andalso
    maps:get(batches,yonder_live_checkpoints:status(State#state.checkpoints,erlang:monotonic_time(millisecond)))=:=0 andalso
    yonder_router:subscribers(Chunks)=:= [].

-include("yonder_combat_world.hrl").

-include("yonder_vessel_world.hrl").

-include("yonder_document_world.hrl").

-include("yonder_trade_world.hrl").
