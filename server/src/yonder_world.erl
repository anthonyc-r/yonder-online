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
    set_condition/3, set_speed/2,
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
    trap_index = #{},
    items,
    trees = #{},
    forage_until = #{},
    players = #{},
    equipment_metadata = #{},
    names = #{},
    sessions = #{},
    aoi,
    walls_by_chunk = #{},
    items_by_chunk = #{},
    pile_index = undefined,
    trees_by_chunk = #{},
    tree_at = #{},
    tree_occupancy = [],
    climate,
    buried = #{},
    motion,
    motion_tick_us,
    motion_continue_pending = false,
    terrain_wait_cursor = none,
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
    animal_index, animal_cursor = '$end_of_table', animal_residency = none,
    idle_since = undefined, retiring = false,
    locomotion_active = #{},
    vessel_live = #{}, vessel_sent = #{}, vessel_saved = #{}, vessel_handoffs = #{},
    rappel_releases = #{},
    motion_work = none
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

set_speed(Username, Multiplier) when is_number(Multiplier),Multiplier>=0.1,Multiplier=<20 ->
    gen_server:call(yonder_router:named(Username), {set_speed, Username, float(Multiplier)});
set_speed(_, _) -> {error, bad_speed_multiplier}.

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
    %% Terrain/object replies can be large. Keep queued messages outside the
    %% simulation heap so each player update's GC does not traverse them.
    process_flag(message_queue_data,off_heap),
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
            erlang:send_after(25, self(), motion_wake),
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
                corners = Corners, distant = maps:get(distant,Loaded), walls = Walls, expansion_walls=yonder_expansion:blocked_edges(Items),locked_doors=yonder_lock:door_locks(Items), trap_index=yonder_trap:index(Items), items = Items, mine_tiles=yonder_mining:index(Items), trees = Trees,
                forage_until = Forage, forage_expiry = yonder_expiry:new(Forage),
                aoi = yonder_aoi:new(),
                walls_by_chunk = index_walls(Walls, W, H),
                items_by_chunk = index_items(Items),
                pile_index = yonder_pile_index:new(Items),
                trees_by_chunk = index_trees(Trees),
                tree_at = yonder_map:index_trees_by_tile(Trees),
                tree_occupancy = maps:get(tree_occupancy,Loaded),
                climate = yonder_router:climate(),
                buried = yonder_store:load_buried()
            }};
        {error, Reason} ->
            {stop, {world_load_failed, Name, Reason}}
    end.

handle_call({timed_action,Sent,Request},From,State)->
    yonder_metrics:observe(action_mailbox_wait,erlang:monotonic_time(microsecond)-Sent),
    handle_call(Request,From,State);
handle_call(Request,From,State)->dispatch_call(Request,From,service_motion(State)).
dispatch_call(_,_,#state{retiring=true}=State)->{reply,{error,<<"Join storage busy; please rejoin">>},State};
dispatch_call({regional_request,Request},From,State) -> handle_local_call(Request,From,State);
dispatch_call({session_join,_,_}=Request,From,State) ->
    whereis(yonder_router)!{'$gen_call',From,Request},{noreply,State};
dispatch_call(Request,From,State) -> handle_local_call(Request,From,State).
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
handle_unblocked_call({command,_,_,_,{context_act,_,A,_}},_From,State) when A>=1960,A=<1975 ->
    {reply,{error,<<"Emotes are transient; use a context action">>},State};
handle_unblocked_call({command,Id,Wire,Revision,Request},From,State) ->
    begin_command(State,Id,Wire,Revision,Request,From);
handle_unblocked_call(Request,From,State) ->
    try handle_ready_call(Request,From,State)
    catch throw:{storage_busy,_}->{reply,{error,<<"Storage busy; please try again">>},State};
        throw:{terrain_missing,_}->{reply,{error,<<"Nearby terrain is loading; please retry">>},State} end.
handle_ready_call(Request,From,State) ->
    with_queued_tool(Request,From,State,fun()->handle_selected_call(Request,From,State) end).
handle_selected_call(Request,From,State) ->
    case maybe_queue(Request, State) of
        pass -> handle_immediate_call(Request, From, State);
        Queued -> Queued
    end.
handle_immediate_call(Request,From,State) ->
    resume_preflight(Request,From,State,erlang:system_time(millisecond)).

%% Multi-endpoint transfers may need separate inventory and ground settlements.
%% Resume preflight at the same timestamp until every endpoint has committed.
resume_preflight(Request,From,State,Now) ->
    with_queued_tool(Request,From,State,fun()->resume_selected_preflight(Request,From,State,Now) end).
resume_selected_preflight(Request,From,State,Now) ->
    case action_environment(Request,State) of
        none->resume_preflight_ready(Request,From,State,Now);
        {Player,Keys}->case yonder_store_pg:height_request(terrain_player_pins(State,Player)) of
            false->wait_preflight(Request,From,State,Player,Now);
            true->case with_player_environment(Player,Keys,
                    fun()->resume_preflight_ready(Request,From,State,Now) end) of
            {ready,Result}->Result;
            pending->wait_preflight(Request,From,State,Player,Now)
            end
        end
    end.
resume_preflight_ready(Request,From,State,Now) ->
    case preflight(Request,From,State,Now) of
        ready -> dispatch_call(Request,From,State,Now);
        {ready,Prepared} -> dispatch_call(Prepared,From,State,Now);
        Other -> Other
    end.
%% Real actions may sample both actor and reachable target tiles. Keep their
%% existing bounded neighborhood stable through validation and mutation plans.
%% Probes, chat and status reads must not admit or pin nine environment pages.
action_environment({context_act,_,A,_},_) when A>=1960,A=<1975->none;
action_environment(Request,State) when is_tuple(Request),tuple_size(Request)>=2->
    Physical=lists:member(element(1,Request),[forage,craft,drop,drop_items,drop_pile,fill_retry,place,dig,select,
        animal_command,combat,trade,container_command,container_transfer,pour_fluid,identity,document,civic,civic_context,
        context_query,context_act]),
    case {Physical,maps:get(element(2,Request),State#state.players,none)} of
        {true,Player} when is_map(Player)->{Player,terrain_near(State,Player)};
        _->none
    end;
action_environment(_,_) ->none.
with_player_environment(#{mine_cell:=Mine},_,Fun) when Mine>0->{ready,Fun()};
with_player_environment(_,Keys,Fun)->yonder_environment_cache:with_motion(Keys,Fun).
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
                {deferred,Token,Next}->
                    yonder_metrics:add(command_admission_deferred),erlang:send_after(25,self(),{retry_command,Token}),
                    {noreply,State#state{commands=Next}};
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
join_loaded(State,Context,not_found)->create_join(State,Context);
join_loaded(State,Context,{ok,Loaded}) ->
    case is_process_alive(maps:get(session,Context)) of
        false->reject_join(State,Context);
        true->
            Base=yonder_store_pg:accept_player(Loaded),
            wait_join_terrain(State,Context,Base)
    end;
join_loaded(State,Context,Error) -> logger:warning("regional join load failed: ~p",[Error]),reject_join(State,Context).
create_join(State,#{user:=User,session:=Session,deadline:=Deadline}=Context)->
    case maps:get(User,State#state.joining,none)=:=Session of
        false->State;
        true->case is_process_alive(Session) andalso erlang:monotonic_time(millisecond)<Deadline of
            false->reject_join(State,Context);
            true->try
                Query=yonder_store_pg:create_player_request(User,
                    yonder_civic_service:spawn_position({State#state.spawn_x,State#state.spawn_y})),
                case yonder_commands:request(State#state.commands,Query,Context) of
                    {ok,_,Commands}->State#state{commands=Commands};
                    {error,_,_}->reject_join(State,Context)
                end
            catch throw:{storage_busy,identities}->
                erlang:send_after(20,self(),{retry_join_creation,Context}),State
            end
        end
    end.
wait_join_terrain(State,#{user:=User,mode:=Mode}=Context,Base) ->
    case join_residency(State,Base,Mode) of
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
%% Staged joins publish no object pages here. Require the same authoritative
%% collision footprint as movement; unrelated loose-object refreshes must not
%% hold a handoff between owners. Missing/structurally invalidated collision
%% pages still block, and mines/vessels retain motion_near's wider footprint.
join_residency(State,Base,staged)->yonder_store_pg:motion_request(motion_near(State,Base));
join_residency(State,Base,immediate)->yonder_store_pg:terrain_request(terrain_interest(State,Base)).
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
                                case dispatch_call(Request,{self(),{durable_reply,Command,From}},Active) of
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
        {deferred,Token,Next}->yonder_metrics:add(command_completion_deferred),erlang:send_after(1000,self(),{retry_command,Token}),
            State#state{commands=Next};
        {error,_,_}->exit(command_completion_requires_reload)
    end.
%% An economic commit already completes its command journal atomically. Do not
%% admit a redundant completion write or retain a whole player in that queue.
committed_reply(State,From,Reply,Plan,Context)->
    case {From,maps:find(command,Plan),yonder_commands:completion(Plan,Context)} of
        {{Owner,{durable_reply,Command,Original}},{ok,Command},{true,Status}} when Owner=:=self()->
            yonder_metrics:add(command_completion_in_commit),
            gen_server:reply(Original,append_ack(Reply,command_ack(Command,Status))),
            State#state{commands=yonder_commands:retire(State#state.commands,command_key(Command))};
        _->gen_server:reply(From,Reply),State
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
preflight({context_act,_,A,_},_,_,_) when A>=1960,A=<1975->ready;
%% Only the server creates this continuation, after validating the original
%% pile. Keep its tile binding through commits without opening a pane yet.
preflight({context_act,Id,6,_,#{pile_open:=_}=Binding}=Request,From,State,Now)->
    with_player(State,Id,fun(Player)->
        case prepared_pile(State,Player,Binding) of
            {ok,_,Items}->preflight_sources([{ground,maps:get(id,I)}||I<-Items],Request,From,State,Player,Now);
            {error,E}->{reply,{error,E},State}
        end
    end);
preflight({fill_retry,Id,ItemId,Corner}=Request,From,State,Now)->
    case maps:get(Id,State#state.players,none) of
        P when is_map(P)->fill_residency_at(yonder_player:item_by_id(P,ItemId),Corner,Request,From,State,P,Now);
        _->ready
    end;
preflight({drop,Id}=Request,From,State,Now)->
    case maps:get(Id,State#state.players,none) of
        P when is_map(P)->fill_residency(yonder_player:selected_item(P),Request,From,State,P,Now);
        _->ready
    end;
preflight({drop_items,Id,Ids}=Request,From,State,Now)->
    batch_drop_residency(Id,Ids,none,Request,From,State,Now);
preflight({drop_items,Id,Ids,Corner}=Request,From,State,Now)->
    batch_drop_residency(Id,Ids,Corner,Request,From,State,Now);
preflight({drop_pile,Id,_}=Request,From,State,Now)->
    case maps:get(Id,State#state.players,none) of
        P when is_map(P)->preflight_source(inventory,Request,From,State,P,Now);
        _->ready end;
preflight({forage,Id}=Request,From,State,_Now)->
    case maps:get(Id,State#state.players,none) of
        P when is_map(P)->forage_residency(Request,From,State,P,trunc(maps:get(x,P)),trunc(maps:get(y,P)));
        _->ready
    end;
preflight({context_act,Id,A,{12,_,_,_,Parent,_}}=Request,From,State,Now) when A=/=0->
    case maps:get(Id,State#state.players,none) of P when is_map(P)->preflight_sources([inventory,{ground,Parent}],Request,From,State,P,Now);_->ready end;
preflight({context_act,Id,A,Wire}=Request,From,State,Now) when A=:=1402;A=:=1920;A=:=1944;A>=1947,A=<1952->
    case maps:get(Id,State#state.players,none) of
        P when is_map(P)->Sources=case yonder_context:decode_target(Wire) of {item,Parent}->[inventory,{ground,Parent}];_->[inventory] end,
            preflight_sources(Sources,Request,From,State,P,Now);
        _->ready end;
preflight({context_act,Id,A,Wire}=Request,From,State,Now) when A=:=1930;A=:=1931;A=:=1940;A=:=1942;A=:=1943->
    case {maps:get(Id,State#state.players,none),yonder_context:decode_target(Wire)} of
        {P,{item,Parent}} when is_map(P)->preflight_sources([inventory,{ground,Parent}],Request,From,State,P,Now);_->ready end;
preflight({context_act,Id,4,Wire}=Request,From,State,_Now)->
    case {maps:get(Id,State#state.players,none),yonder_context:decode_target(Wire)} of
        {P,{tile,X,Y}} when is_map(P)->forage_residency(Request,From,State,P,X,Y);
        _->ready
    end;
preflight({identity,Id,_,Target,_,_}=Request,From,State,Now)->
    case maps:get(Id,State#state.players,undefined) of
        undefined->ready;P->Ground=case maps:is_key(Target,State#state.items) of true->[{ground,Target}];false->[] end,
            preflight_sources([inventory|Ground],Request,From,State,P,Now) end;
preflight({civic_context,Id,_,Wire,_,_,_}=Request,From,State,Now)->
    case maps:get(Id,State#state.players,none) of
        P when is_map(P)->Sources=case yonder_context:decode_target(Wire) of
            {item,Target}->[inventory,{ground,Target}];_->[inventory] end,
            preflight_sources(Sources,Request,From,State,P,Now);
        _->ready end;
preflight({document,Id,_,Target,Aux,_}=Request,From,State,Now)->
    case maps:get(Id,State#state.players,undefined) of
        undefined->ready;
        P->Ground=lists:usort([I||I<-[Target,Aux,maps:get(open_container,P,none)],maps:is_key(I,State#state.items)]),
            preflight_sources([inventory|[{ground,I}||I<-Ground]],Request,From,State,P,Now) end;
preflight({container_transfer,Id,Source,Target,Items}=Request,From,State,Now)->
    case maps:get(Id,State#state.players,undefined) of
        undefined->ready;
        P->Ground=lists:usort(lists:append([case Cid of
            0->[];
            _->case yonder_pile:is_id(Cid) of
                true->case Cid=:=Source of true->Items;false->[] end;
                false->case yonder_player:item_by_id(P,Cid) of
                    {ok,_}->[];none->[container_root_id(State,P,Cid)] end end
            end||Cid<-[Source,Target]])),
            preflight_sources([inventory|[{ground,I}||I<-Ground]],Request,From,State,P,Now) end;
preflight({container_command,Id,Op,Cid,Item}=Request,From,State,Now) when Op>0 ->
    case maps:get(Id,State#state.players,undefined) of
        undefined->ready;
        P->Sources=case maps:is_key(open_pile,P) andalso maps:get(open_container,P,none)=:=Cid of
                true->case Op of 2->[inventory,{ground,Item}];_->[inventory] end;
                false->[inventory,{ground,container_root_id(State,P,Cid)}] end,
            preflight_sources(Sources,Request,From,State,P,Now) end;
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
            SelectedWater=case yonder_water:selection(P) of {water,{Cid,_}}->Cid;_->none end,
            Ground=lists:usort([I||I<-[Target,SelectedWater,maps:get(open_container,P,none)],maps:is_key(I,State#state.items)]),
            preflight_sources([inventory|[{ground,I}||I<-Ground]],Request,From,State,P,Now) end;
preflight({context_act,Id,Act,Wire}=Request,From,State,Now) when Act=:=1;Act=:=2;Act=:=5;Act=:=6;Act=:=31;Act=:=920;Act=:=1946 ->
    case maps:get(Id,State#state.players,undefined) of
        undefined -> ready;
        Player ->
            case yonder_store_pg:pending_player(Id) of
                true -> ready;
                false ->
                    Target=yonder_context:decode_target(Wire),
                    Source=case Target of
                        {inv,_}->inventory;
                        {contained,Child}->case maps:get(open_container,Player,none) of
                            none->none;
                            Cid->case maps:is_key(open_pile,Player) of
                                true->{ground,Child};
                                false->case yonder_surface_container:parent_id(Player,Cid) of
                                none->case yonder_player:item_by_id(Player,Cid) of {ok,_}->inventory;none->{ground,Cid} end;
                                Parent->{ground,Parent} end end
                        end;
                        {pile,Anchor} when Act=:=6->{pile,Anchor};
                        {pile,_}->none;
                        {item,Item}->{ground,Item};
                        {deck_item,Ship,_}->{ground,Ship};
                        _->none
                    end,
                    case {Act,Target} of
                        {2,{inv,ItemId}}->
                            case fill_residency(yonder_player:item_by_id(Player,ItemId),Request,From,State,Player,Now) of
                                ready->preflight_source(Source,Request,From,State,Player,Now);
                                Waiting->Waiting
                            end;
                        _->preflight_source(Source,Request,From,State,Player,Now)
                    end
            end
    end;
preflight(_,_,_,_) -> ready.

container_root_id(State,P,Cid)->case yonder_surface_container:parent_id(P,Cid) of
    none->case yonder_vessel_cargo:find(world_view(State),Cid) of {ok,{Ship,_}}->maps:get(id,Ship);none->Cid end;
    Parent->Parent end.

batch_drop_residency(Id,Ids,Corner0,Request,From,State,Now)->
    case maps:get(Id,State#state.players,none) of
        P when is_map(P)->
            Corner=case Corner0 of none->yonder_map:nearest_corner(maps:get(x,P),maps:get(y,P),State#state.width,State#state.height);_->Corner0 end,
            case [I||ItemId<-Ids,{ok,I}<-[yonder_player:item_by_id(P,ItemId)],
                    yonder_map:fillable(maps:get(type,I)),yonder_item:weight(I)>=yonder_map:dig_kg()] of
                [I|_]->fill_residency_at({ok,I},Corner,Request,From,State,P,Now);
                []->ready end;
        _->ready
    end.

fill_residency({ok,Item},Request,From,State,P,Now)->
    Corner=yonder_map:nearest_corner(maps:get(x,P),maps:get(y,P),State#state.width,State#state.height),
    fill_residency_at({ok,Item},Corner,Request,From,State,P,Now);
fill_residency(_,_,_,_,_,_)->ready.

fill_residency_at({ok,Item},{X,Y},Request,From,State,P,Now)->
    case maps:get(ship_id,P,0)=:=0 andalso maps:get(mine_cell,P,0)=:=0 andalso
            yonder_map:fillable(maps:get(type,Item)) andalso yonder_item:weight(Item)>=yonder_map:dig_kg() of
        false->ready;
        true->
            Keys=yonder_map:chunks_for_corner(X,Y,State#state.width,State#state.height),
            Dirty=lists:any(fun(K)->ets:member(yonder_replica_dirty,{self(),K}) end,Keys),
            case Dirty orelse yonder_store_pg:terrain_pending(Keys) orelse
                    not yonder_store_pg:terrain_request(Keys) of
                false->ready;
                true->wait_preflight(Request,From,State,P,Now)
            end
    end;
fill_residency_at(_,_,_,_,_,_,_)->ready.

%% One continuation per active session request, with a fixed deadline and
%% settlement timestamp. Re-plan from current state after a conflicting commit;
%% never retain a stale material output or extend the deadline on each retry.
wait_preflight(Request,From,State,P,Now)->
    Mono=erlang:monotonic_time(millisecond),
    Deadline=case get({?MODULE,preflight_deadline}) of undefined->Mono+3000;D->D end,
    case Mono<Deadline of
        false->{reply,{error,<<"Item storage busy; please try again">>},State};
        true->erlang:send_after(20,self(),{retry_preflight,maps:get(id,P),maps:get(session,P),
            Request,From,get({?MODULE,command}),Now,Deadline}),{noreply,State}
    end.
%% Replica invalidation removes cooldowns with the object page. A missing
%% page must never turn into an authoritative "unused tile" reservation.
%% Settle only the reachable target page, preserving this session/command.
forage_residency(Request,From,State,P,X,Y)->
    Reach=yonder_map:tile_reach(maps:get(x,P),maps:get(y,P),X,Y,State#state.width,State#state.height),
    case not Reach orelse (yonder_store_pg:terrain_request([{X div 32,Y div 32}]) andalso
            not yonder_store_pg:cooldown_pending({X,Y}) andalso yonder_store_pg:cooldown_request({X,Y})) of
        true->ready;
        false->erlang:send_after(20,self(),{after_storage,maps:get(id,P),maps:get(session,P),Request,From,
            get({?MODULE,command})}),{noreply,State}
    end.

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
preflight_source({pile,Id},Request,From,State,Player,Now) ->
    case maps:is_key(Id,State#state.items) of
        false->ground_residency(Request,From,State,Player);
        true->case yonder_pile:open(world_view(State),Player,{pile,Id}) of
            {ok,Bound,_}->
                Binding=#{pile_open=>{maps:get(open_container,Bound),maps:get(open_pile,Bound)},
                    session=>maps:get(session,Player)},
                Prepared=erlang:append_element(Request,Binding),
                case preflight(Prepared,From,State,Now) of
                    ready->{ready,Prepared};
                    Waiting->Waiting
                end;
            {error,E}->{reply,{error,E},State}
        end
    end;
preflight_source({ground,Id},Request,From,State,Player,Now) ->
    case maps:get(Id,State#state.items,undefined) of
        undefined -> ground_residency(Request,From,State,Player);
        Old -> case maps:get(type,Old,none)=:=handcart andalso yonder_store_pg:pending_player(Id) of
            true->wait_preflight(Request,From,State,Player,Now);
            false->preflight_ground_settlement(Old,Request,From,State,Player,Now)
        end
    end;
preflight_source(_,_,_,_,_,_) -> ready.

%% Cart motion and cargo commands share its world identity. Let an admitted
%% trailing-pose write finish before planning a load/unload or handle action.
preflight_ground_settlement(Old,Request,From,State,Player,Now)->
    case settled_ground(Old,Now) of
            unchanged -> ready;
            Next ->
                Context=attach_command(#{kind=>decay,from=>From,request=>Request,now=>Now,player=>maps:get(id,Player)}),
                case yonder_store_pg:submit_decay(Old,Next,Context) of
                    {ok,_}->{noreply,State};
                    {error,Reason} when Reason=:=busy;Reason=:=conflict_in_flight->
                        wait_preflight(Request,From,State,Player,Now);
                    {error,Reason}->
                        logger:warning("ground settlement admission failed: ~p",[Reason]),
                        {reply,{error,<<"Item storage busy; please try again">>},State}
                end
    end.

%% Missing ground objects are authoritative only after the reachable object
%% pages are resident. A replica refresh can otherwise reject a just-dropped
%% item as "too far away". The one-tile reach occupies at most four chunks;
%% unknown target IDs never trigger a world-wide object lookup or region load.
ground_residency(Request,From,State,Player)->
    W=State#state.width,H=State#state.height,
    {Tx,Ty}=yonder_map:tile_of(maps:get(x,Player),maps:get(y,Player),W,H),
    Keys=lists:usort([{X div 32,Y div 32}||X<-lists:seq(max(0,Tx-1),min(W-1,Tx+1)),
        Y<-lists:seq(max(0,Ty-1),min(H-1,Ty+1))]),
    case yonder_store_pg:terrain_request(Keys) of
        true->ready;
        false->erlang:send_after(20,self(),{after_storage,maps:get(id,Player),maps:get(session,Player),
            Request,From,get({?MODULE,command})}),{noreply,State}
    end.

world_call({environment_recover,Id,X,Y},_,State)->
    case maps:get(Id,State#state.players,none) of
        #{chunks:=Chunks,session:=Sid}->case sets:is_element({X,Y},Chunks) of
            true->yonder_environment_cache:send_snapshot(Sid,{X,Y}),yonder_metrics:add(environment_recovery);false->ok end;
        _->ok end,
    {reply,{ok,[]},State};
world_call({ecology_recover,Id,X,Y}=Request,From,State)->
    case maps:get(Id,State#state.players,none) of
        #{chunks:=Chunks,session:=Sid}->case sets:is_element({X,Y},Chunks) of
            true->case yonder_ecology_cache:peek({X,Y}) of
                {R,S}->send_ecology_snapshot(Sid,X,Y,R,S),{reply,{ok,[]},State};
                pending->
                    %% A rendered chunk can outlive server residency. Recover
                    %% this subscribed page through existing bounded admission;
                    %% no object collection or terrain stream is restarted.
                    case maps:get(ecology,maps:get(context,yonder_router:boot()),false) of
                        true->yonder_store_pg:request_chunk({X,Y}),
                            erlang:send_after(20,self(),{after_storage,Id,Sid,Request,From,undefined}),
                            {noreply,State};
                        false->{reply,{ok,[]},State}
                    end;
                none->{reply,{ok,[]},State}
            end;
            false->{reply,{ok,[]},State} end;
        _->{reply,{ok,[]},State}
    end;

world_call(Request,From,State) ->
    Original=case Request of
        {context_act,Id,6,Wire,#{pile_open:=_}}->{context_act,Id,6,Wire};
        _->Request
    end,
    case locomotion_blocks(Original,State) of
        true->{reply,{error,<<"You need stable footing first">>},State};
        false->world_call_ready(Request,From,rest_request(State,Original)) end.

locomotion_blocks(Request,State) when is_tuple(Request),tuple_size(Request)>=2 ->
    Physical=case Request of
        {identity,_,1400,_,_,_}->false;
        {civic_context,_,A,_,_,_,_}->not lists:member(A,[2200,2235,2236,2237]);
        {context_act,_,A,_} when A>=1960,A=<1975->false;
        {context_act,_,A,_} when A=:=1984;A=:=1985->false;
        {context_act,_,Act,_}->Act=/=0 andalso Act=/=1;
        _->lists:member(element(1,Request),[identity,forage,craft,drop,drop_items,drop_pile,fill_retry,place,dig,animal_command,combat]) end,
    Player=maps:get(element(2,Request),State#state.players,#{}),
    RopeWork=case Request of
        {context_act,_,RopeAction,_} when RopeAction=:=1980;RopeAction=:=1986->yonder_locomotion:mode(Player)=:=climbing;
        _->false end,
    CartStop=case Request of
        {context_act,_,5,Wire}->case yonder_context:decode_target(Wire) of
            {item,CartId}->CartId>0 andalso CartId=:=yonder_cart:id(Player);_->false end;
        _->false end,
    (Physical andalso yonder_locomotion:unstable(Player) andalso not RopeWork andalso not CartStop) orelse
        (yonder_locomotion:submerged(Player) andalso diving_land_request(Request,Player));
locomotion_blocks(_,_) -> false.

%% Terrain work assumes feet on the surface. A diver's XY can be beside a bank
%% while their body is many metres below it. Inventory work and seabed gathering
%% remain available; their existing item/target checks supply physical reach.
diving_land_request({context_act,_,2,Wire},P)->
    case yonder_context:decode_target(Wire) of {inv,Id}->diving_fill_item(P,Id);_->false end;
diving_land_request({context_act,_,A,Wire},_)->diving_land_action(A,yonder_context:decode_target(Wire));
diving_land_request({civic_context,_,A,_,_,_,_},_)->not lists:member(A,[2200,2235,2236,2237]);
diving_land_request({drop,_},P)->case yonder_player:selected_item(P) of {ok,I}->diving_fill_item(P,maps:get(id,I));_->false end;
diving_land_request({drop_items,_,Ids},P)->lists:any(fun(Id)->diving_fill_item(P,Id) end,Ids);
diving_land_request({drop_items,_,Ids,_},P)->lists:any(fun(Id)->diving_fill_item(P,Id) end,Ids);
diving_land_request(Request,_)->lists:member(element(1,Request),[forage,dig,place,fill_retry]).
diving_fill_item(P,Id)->case yonder_player:item_by_id(P,Id) of
    {ok,I}->yonder_map:fillable(maps:get(type,I)) andalso yonder_item:weight(I)>=yonder_map:dig_kg();_->false end.
diving_land_action(A,_) when A=:=0;A=:=1;A=:=2;A=:=3;A=:=5;A=:=6;A=:=8;A=:=10;A=:=11;A=:=2100->false;
diving_land_action(_,{inv,_})->false;
diving_land_action(_,{contained,_})->false;
diving_land_action(_,{tile,_,_})->true;
diving_land_action(_,{edge,_,_,_})->true;
diving_land_action(_,{wall,_,_,_})->true;
diving_land_action(_,{tree,_})->true;
diving_land_action(_,{mine,_,_})->true;
diving_land_action(A,_)->lists:member(A,[4,7,9,12,13,1435]) orelse
    (A>=400 andalso A=<436) orelse (A>=500 andalso A=<629) orelse
    (A>=700 andalso A=<717) orelse (A>=900 andalso A=<949) orelse
    (A>=1420 andalso A=<1425) orelse (A>=1440 andalso A=<1444) orelse
    (A>=1460 andalso A=<1465) orelse (A>=1600 andalso A=<1621).
diving_land_job({civic_context,_,_,_,_,_,_})->true;
diving_land_job({expansion,A,T,_})->diving_land_action(A,T);
diving_land_job({craft_project,A,T,_})->diving_land_action(A,T);
diving_land_job({improvement,A,T,_})->diving_land_action(A,T);
diving_land_job(Job)->lists:member(element(1,Job),[forage_tile,dig_tile,bury,chop_tree,chop_felled,quarry,mining]).

world_call_ready({respawn,Id},From,State)->
    world_call_ready({respawn,Id,spawn},From,State);
world_call_ready({respawn,Id,Mode},_From,State) when Mode=:=spawn;Mode=:=body ->
    case maps:get(Id,State#state.players,none) of
        #{awaiting_respawn:=true,respawn_confirmed:=true}->{reply,{ok,[]},State};
        #{awaiting_respawn:=true}=P->
            case Mode=:=spawn orelse maps:get(remaining_ms,maps:get(death_info,P,#{}),0)>0 of
                true->Confirmed=P#{respawn_confirmed=>true,respawn_mode=>Mode},
                    {reply,{ok,[]},death_state(do_respawn(put_player(State,Confirmed),Confirmed))};
                false->{reply,{ok,[yonder_death_reason:message(P),{error,<<"New player protection is not available for this death.">>}]},State}
            end;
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
            {BaseWelcomed,Welcome}=yonder_starter:first_login(Base1),
            BaseStarted=yonder_playtime:start(maps:without([rest,rest_pending,rest_revision],BaseWelcomed),erlang:monotonic_time(millisecond)),
            BaseClean=case maps:get(awaiting_respawn,BaseStarted,false) of
                true->prepare_death(BaseStarted);false->BaseStarted end,
            Base0=case ets:take(yonder_combat_handoffs,Id) of
                [{Id,SessionPid,Epoch,Until,{C,Life}}]->
                    case Epoch+1=:=maps:get(owner_epoch,Base1) andalso Until>combat_now() of true->BaseClean#{combat=>C,combat_life=>Life};false->BaseClean end;
                _->BaseClean end,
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
            StateSettled = case Mode of
                staged -> State;
                immediate -> lists:foldl(fun(C,St)->settle_chunk_items(St,C) end,
                    State,sets:to_list(Wanted))
            end,
            {NearbySeen,Snap} = nearby_player_snapshot(StateSettled,Base),
            NearbyIds = sets:to_list(NearbySeen),
            Player0 = (clear_container_binding(Base))#{
                id => Id, rest_revision=>yonder_rest:next_revision(),
                combat_life => maps:get(combat_life,Base,maps:get(owner_epoch,Base)),
                command_revision_floor => yonder_store_pg:player_revision(Id),
                session => SessionPid,
                username => Username,
                chunks => Wanted,
                streaming => Mode =:= staged,
                stream_ready => false,
                lock_blocked => undefined,
                seen => NearbySeen,
                open_container => none
            },
            erlang:monitor(process, SessionPid),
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
                fun(Oid,Acc)->observer_membership(Acc,Oid,Id,join,JoinMsg) end,
                State1b#state{locomotion_active=(State1b#state.locomotion_active)#{Id=>true}},
                NearbyIds
            ),
            {reply, {ok, Id, PJoin1#{welcome=>Welcome,simulation_owner=>self(),command_scope=>yonder_store_pg:world_identity(),entity_revision=>yonder_store_pg:player_revision(Id)}, Snap, Distant1, Climate, Chunks, Z}, State2}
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
world_call_ready({drop_pile,Id,Ids},_From,State)->
    with_player(State,Id,fun(P)->drop_pile_items(State,P,Ids) end);
world_call_ready({drop_items,Id,Ids},From,State)->
    case maps:get(Id,State#state.players,none) of
        P when is_map(P)->
            Corner=yonder_map:nearest_corner(maps:get(x,P),maps:get(y,P),State#state.width,State#state.height),
            world_call_ready({drop_items,Id,Ids,Corner},From,State);
        _->{reply,{error,<<"No such player">>},State}
    end;
world_call_ready({drop_items,Id,Ids,Corner},_From,State)->
    with_player(State,Id,fun(P)->reject_if_busy(State,P,fun()->
        case yonder_map:in_range({maps:get(x,P),maps:get(y,P)},Corner,1.5) of
            false->{reply,{error,<<"You moved away">>},State};
            true->case yonder_drop:plan((world_view(State))#{drop_corner=>Corner},P,Ids,
                    drop_pose(State,P),decay_now(),fun yonder_store:next_item_id/0) of
                {error,E}->{reply,{error,E},State};
                {ok,Plan}->
                    WithRetry=case maps:get(terrain,Plan) of
                        []->Plan;
                        _->{X,Y}=Corner,Keys=yonder_map:chunks_for_corner(X,Y,State#state.width,State#state.height),
                            Deadline=case get({?MODULE,preflight_deadline}) of undefined->erlang:monotonic_time(millisecond)+3000;D->D end,
                            Plan#{fill_retry=>{{drop_items,Id,Ids,Corner},decay_now(),Deadline,Keys}}
                    end,
                    pack_job(commit_economy(State,WithRetry))
            end
        end
    end) end);
world_call_ready({fill_retry,Id,ItemId,{X,Y}=Corner},_From,State)->
    with_player(State,Id,fun(P)->reject_if_busy(State,P,fun()->
        case yonder_map:in_range({maps:get(x,P),maps:get(y,P)},Corner,1.5) andalso
                maps:get(ship_id,P,0)=:=0 andalso maps:get(mine_cell,P,0)=:=0 of
            false->{reply,{error,<<"You moved away">>},State};
            true->case yonder_player:item_by_id(P,ItemId) of
                {ok,Item}->case yonder_map:fillable(maps:get(type,Item)) of
                    true->do_fill_drop(State,P,Item,{X,Y});
                    false->{reply,{error,<<"No such soil">>},State} end;
                none->{reply,{error,<<"No such item">>},State}
            end
        end
    end) end);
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
world_call_ready({container_transfer,Id,Source,Target,Items},_From,State)->
    with_player(State,Id,fun(P)->reject_if_busy(State,P,fun()->
        case yonder_container_batch:plan(world_view(State),P,Source,Target,Items,decay_now()) of
            {ok,Plan}->commit_economy(State,Plan);
            {error,E}->{reply,{error,E},State} end end) end);
world_call_ready({container_command,Id,0,Cid,_},_From,State)->
    with_player(State,Id,fun(P)->
        case maps:get(open_container,P,none) of
            Cid->{Next,_}=close_player_container(State,P,Cid),{reply,{ok,[]},Next};
            _->{reply,{ok,[]},State} end end);
world_call_ready({container_command,Id,Op,Cid,Item},_From,State)->
    with_player(State,Id,fun(P)->reject_if_busy(State,P,fun()->
        case container_command_allowed(P,Op,Cid) of
            false->{reply,{error,<<"Open that container first">>},State};
            true->case Op of
                1->store_in_open_container(State,P,Cid,Item);
                2->do_take_contained(State,P,Item)
            end
        end end) end);
world_call_ready({pour_fluid,Id,Source,Target,Type},_From,State)->
    with_player(State,Id,fun(P)->reject_if_busy(State,P,fun()->
        case yonder_fluids:plan(world_view(State),P,Source,Target,Type,fun yonder_store_pg:next_item_id/0,erlang:system_time(millisecond)) of
            {ok,Plan}->commit_economy(State,Plan);
            {error,E}->{reply,{error,E},State} end end) end);
world_call_ready({identity,Id,A,Target,Tool,Text},_From,State)->
    with_player(State,Id,fun(P)->start_identity(State,P,A,Target,Tool,Text) end);
world_call_ready({document,Id,Op,Target,Arg,Text},From,State)->
    with_player(State,Id,fun(P)->document_request(State,P,Op,Target,Arg,Text,From) end);
world_call_ready({civic_context,Id,A,Wire,Arg,Aux,Text},_From,State)->
    with_player(State,Id,fun(P)->civic_context_request(State,P,A,Wire,Arg,Aux,Text) end);
world_call_ready({civic,Id,Op,Target,_Arg,_Text},_From,State)->
    with_player(State,Id,fun(P)->case Op of
        0->{reply,{ok,[yonder_civic_service:view(P,world_view(State),Target)]},State};
        24->civic_context_request(State,P,2236,{4,0,0,0,Target},0,0,<<>>);
        _->{reply,{error,<<"Use the relevant item or building's context menu">>},State}
    end end);
world_call_ready({context_query, PlayerId, Token, Wire}, _From, State) ->
    with_player(State, PlayerId, fun(Player) ->
        Target = yonder_context:decode_target(Wire),
        Acts = case Target of
            {pile,_}->yonder_pile:actions(world_view(State),Player,Target);
            _->yonder_identity_actions:actions(world_view(State),Player,Target) ++ yonder_document_actions:actions(world_view(State),Player,Target) ++ yonder_context:actions(world_view(State), Player, Target) ++ yonder_expansion:actions(world_view(State),Player,Target) ++ yonder_animal_actions:actions(world_view(State),Player,Target) ++ yonder_vessel_actions:actions(world_view(State),Player,Target) ++ yonder_civic_context:actions(world_view(State),Player,Target) ++ yonder_civic_court:actions(world_view(State),Player,Target)
        end,
        {reply, {ok, [{context_menu, Token, order_context_actions(Acts)}]}, State}
    end);
world_call_ready({context_act,PlayerId,Act,Wire},_From,State) when Act>=1960,Act=<1975 ->
    with_player(State,PlayerId,fun(Player)->do_emote(State,Player,Act,yonder_context:decode_target(Wire)) end);
world_call_ready({context_act,Id,6,_,#{pile_open:=_}=Binding},_From,State)->
    with_player(State,Id,fun(Player)->reject_if_busy(State,Player,fun()->
        case prepared_pile(State,Player,Binding) of
            {ok,Bound,Items}->{reply,{ok,[pile_msg(maps:get(open_container,Bound),Items)]},put_player(State,Bound)};
            {error,E}->{reply,{error,E},State}
        end
    end) end);
world_call_ready({context_act, PlayerId, Act, Wire}, _From, State) ->
    with_player(State, PlayerId, fun(Player) ->
        Target = yonder_context:decode_target(Wire),
        case Act=:=0 orelse Act=:=1932 orelse (Act=:=743 andalso is_tuple(Target) andalso element(1,Target)=:=player) orelse yonder_context:can_examine(world_view(State),Player,Target) of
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
world_call_ready({set_speed, Username, Multiplier}, _From, State) ->
    debug_set_speed(State, Username, Multiplier);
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

handle_cast(Message,State)->dispatch_cast(Message,service_motion(State)).

dispatch_cast({resume_handoff,Id,Sid,SourceAck,Latest,Stream},State)->
    case maps:get(Id,State#state.players,none) of
        #{session:=Sid}=P->
            Current=maps:get(acked_seq,P,none),
            Ack=case SourceAck of none->Current; _->case yonder_motion:newer(SourceAck,Current) of true->SourceAck; false->Current end end,
            %% A newly received input may reach ETS before this cast. Preserve
            %% that slot and any acknowledgement the destination already sent.
            case Latest of
                {Seq,Yaw,Fwd,Strafe,V,At}->
                    Existing=case ets:lookup(State#state.motion,Id) of [{Id,_,E,_,_,_,_,_}]->E; []->none end,
                    case yonder_motion:newer(Seq,Existing) andalso
                        (Ack=:=none orelse Seq=:=Ack orelse yonder_motion:newer(Seq,Ack)) of
                        true->yonder_motion:submit(State#state.motion,Id,Sid,Seq,Yaw,Fwd,Strafe,V,At); false->ok end;
                none->ok end,
            {Have,Pending,Revision,DistantRevision,SourceSeen,DebugSpeed}=Stream,
            Wanted=prioritise_chunks(sets:to_list(maps:get(chunks,P)),{maps:get(x,P),maps:get(y,P)}),
            [yonder_session:push(Sid,{chunk_unload,X,Y}) || {X,Y}<-Have--Wanted],
            {PhysicalRevision,TreeRevision}=case Revision of {PR,TR}->{PR,TR};PR->{PR,0} end,
            Streams=case yonder_router:content_revision()=:=PhysicalRevision of
                true->Resumed=yonder_streams:resume(State#state.streams,Id,Wanted,Have,Pending),
                    yonder_streams:recover_trees(Resumed,Id,yonder_router:tree_recovery(TreeRevision,Wanted));
                false->yonder_streams:start(State#state.streams,Id,Wanted)
            end,
            %% The admission snapshot was not sent. Staged observers emit no
            %% membership changes until activation, so the source's final seen
            %% set describes the retained client scene, including crew removals.
            Next=put_player(State,P#{debug_speed=>DebugSpeed,acked_seq=>Ack,stream_ready:=true,distant_revision=>DistantRevision,
                seen=>SourceSeen,replica_sent=>#{},rest_sent=>#{}}),
            ResumedState=kick_stream(observer_poses(Id,Next#state{streams=Streams},true)),
            yonder_metrics:add(region_handoffs_completed),
            {noreply,ResumedState};
        _->{noreply,State}
    end;
dispatch_cast({stream_ready,Id,Sid}, State) ->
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
dispatch_cast({combat_input,Id,Session,Op,Seq,Target},State)->
    case maps:get(Id,State#state.players,none) of
        #{session:=Session}=P->case yonder_motion:newer(Seq,maps:get(combat_input_seq,P,none)) andalso
                not maps:is_key(handoff,P) andalso not maps:is_key(pending_death,P) andalso not maps:get(leaving,P,false) andalso
                (Op=:=0 orelse not yonder_locomotion:unstable(P)) of
            true->P1=P#{combat_input_seq=>Seq},S=put_player(State,P1),
                {reply,Reply,Next}=combat_control(S,P1,Op,Target),
                case Reply of {error,E}->notify_owner(P,[{error,E}]);_->ok end,{noreply,Next};
            false->{noreply,State} end;
        _->{noreply,State} end;
dispatch_cast({leave, PlayerId}, State) ->
    {noreply, combat_disconnect(State, PlayerId)};
%% Debug/probe API; TCP sessions replace ETS slots directly and never cast per packet.
dispatch_cast({move, Id, Yaw, Fwd, Strafe}, State) ->
    case maps:get(Id, State#state.players, undefined) of
        #{session := Session} ->
            Seq = erlang:unique_integer([positive]) band 16#ffffffff,
            yonder_motion:submit(State#state.motion, Id, Session, Seq, Yaw, Fwd, Strafe,
                                 erlang:monotonic_time(microsecond));
        _ -> ok
    end,
    {noreply, State};
dispatch_cast({metrics_probe, Pid, Ref, Sent}, State) ->
    Pid ! {metrics_probe, Ref, Sent},
    {noreply, State};
dispatch_cast(_Msg, State) ->
    {noreply, State}.

handle_info({yonder_db,_,{error,stale_region_owner}}=Message,State)->dispatch_info(Message,State);
handle_info(continue_motion,State)->dispatch_info(continue_motion,service_motion(State#state{motion_continue_pending=false}));
handle_info(motion_tick,State)->dispatch_info(motion_tick,State);
handle_info(Message,State)->
    Ready=service_motion(State),Started=erlang:monotonic_time(microsecond),
    Result=dispatch_info(Message,Ready),
    Key=case Message of
        {yonder_cache,_,_}->region_cache_handler;
        terrain_tick->region_terrain_handler;
        residency_tick->region_residency_handler;
        _->region_other_handler end,
    Elapsed=erlang:monotonic_time(microsecond)-Started,
    yonder_metrics:observe(Key,Elapsed),yonder_metrics:observe(message_metric(Message),Elapsed),Result.

message_metric({yonder_db,_,_})->region_db_reply;
message_metric({yonder_cache,_,_})->region_cache_reply;
message_metric({condition_tick,_})->region_condition_tick;
message_metric({action_complete,_,_})->region_action_complete;
message_metric({after_storage,_,_,_,_,_})->region_storage_retry;
message_metric({after_storage_action,_,_,_})->region_action_retry;
message_metric({retry_preflight,_,_,_,_,_,_,_})->region_preflight_retry;
message_metric(continue_poses)->region_pose_slice;
message_metric({combat_snapshots,_,_})->region_observer_metadata;
message_metric(stream_chunk)->region_stream_slice;
message_metric(checkpoint_tick)->region_checkpoint_tick;
message_metric(terrain_tick)->region_terrain_tick;
message_metric(residency_tick)->region_residency_tick;
message_metric(_)->region_misc_message.

dispatch_info({trade_prepare,T,Id},State)->{noreply,trade_prepare(State,T,Id)};
dispatch_info({trade_exchange,Source,T,P,Rows},State)->{noreply,trade_exchange(State,Source,T,P,Rows)};
dispatch_info({trade_result,Tid,Result},State)->{noreply,trade_result(State,Tid,Result)};
dispatch_info({pvp_request,Source,Ref,P,C,Rows},State)->
    {noreply,combat_pvp_request(State,Source,Ref,P,C,Rows)};
dispatch_info({pvp_result,Ref,Result},State)->
    {noreply,combat_pvp_result(State,Ref,Result)};
dispatch_info({'DOWN',Monitor,process,_,_}=Message,State)->
    case lists:any(fun(E)->maps:get(monitor,E,none)=:=Monitor end,maps:values(State#state.combat_pending)++maps:values(State#state.trade_pending)) of
        true->exit(combat_owner_lost);
        false->handle_ready_info(Message,State) end;
dispatch_info({after_storage,Id,Session,Request,From,Command}=Message,State)->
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
dispatch_info({retry_preflight,Id,Session,Request,From,Command,Now,Deadline},State)->
    case maps:get(Id,State#state.players,none) of
        #{session:=Session}=P->
            case maps:get(leaving,P,false) orelse not is_process_alive(Session) of
                true->gen_server:reply(From,{error,<<"Session ended">>}),{noreply,State};
                false->with_command(#{command=>Command},fun()->
                    put({?MODULE,preflight_deadline},Deadline),
                    try
                        Result=try case player_storage_busy(State,Id) of
                            true->wait_preflight(Request,From,State,P,Now);
                            false->resume_preflight(Request,From,State,Now)
                        end catch
                            throw:{storage_busy,_}->{reply,{error,<<"Storage busy; please try again">>},State};
                            throw:{terrain_missing,_}->{reply,{error,<<"Nearby terrain is loading; please retry">>},State}
                        end,
                        {noreply,resumed_call(Result,From)}
                    after erase({?MODULE,preflight_deadline}) end
                end)
            end;
        _->gen_server:reply(From,{error,<<"Session ended">>}),{noreply,State}
    end;
dispatch_info({action_complete,Id,Seq}=Message,State)->
    case maps:get(Id,State#state.players,none) of
        #{session:=Session,busy:=#{seq:=Seq}} ->
            case player_storage_busy(State,Id) of
                true->erlang:send_after(20,self(),{after_storage_action,Id,Session,Seq}),{noreply,State};
                false->handle_ready_info(Message,State)
            end;
        _->{noreply,State}
    end;
dispatch_info({after_storage_action,Id,Session,Seq},State)->
    case maps:get(Id,State#state.players,none) of
        #{session:=Session}->dispatch_info({action_complete,Id,Seq},State);
        _->{noreply,State}
    end;
dispatch_info({yonder_db,_,{error,stale_region_owner}},_State) ->
    exit(storage_region_owner_replaced);
dispatch_info(Message,State) -> handle_ready_info(Message,State).
handle_ready_info(Message,State) ->
    Id=case Message of {action_complete,I,_}->I; {condition_tick,I}->I;
        {handoff_ready,I,_,_}->I; {handoff_drain,I,_}->I; _->none end,
    case maps:get(Id,State#state.players,none) of
        P when is_map(P)->
            case message_residency(State,P,Message) of
                false->erlang:send_after(20,self(),Message),{noreply,State};
                true->Keys=case Message of
                    {action_complete,_,_}->terrain_near(State,P);
                    _->motion_near(State,P) end,
                    case with_player_environment(P,Keys,fun()->world_info(Message,State) end) of
                        {ready,Result}->Result;
                        pending->erlang:send_after(20,self(),Message),{noreply,State}
                    end
            end;
        _->world_info(Message,State)
    end.

message_residency(State,P,{handoff_ready,_,_,_})->
    yonder_store_pg:motion_request(motion_near(State,P));
message_residency(State,P,{handoff_drain,_,_})->
    yonder_store_pg:motion_request(motion_near(State,P));
message_residency(State,P,{condition_tick,_})->
    %% Physiology samples local heights for swimming; it does not consume
    %% distant loose-object rows. Retain authoritative collision/mine data
    %% for any resulting death or locomotion transition, just as movement does.
    yonder_store_pg:motion_request(motion_near(State,P));
message_residency(State,#{busy:=#{seq:=Seq,job:={forage_tile,X,Y}}}=P,{action_complete,_,Seq})->
    %% Cooldown reservation already committed when the timer started. Finishing
    %% foraging reads the target material and actor height, then adds inventory.
    yonder_store_pg:height_request(lists:usort(player_height_pages(State,P)++tile_read_pages(State,X,Y)));
message_residency(State,#{busy:=#{seq:=Seq,job:=Job}}=P,{action_complete,_,Seq})
        when element(1,Job)=:=dig_tile;element(1,Job)=:=quarry->
    %% The bounded completion continuation settles its own extraction footprint.
    yonder_store_pg:height_request(player_height_pages(State,P));
message_residency(State,P,_)->yonder_store_pg:terrain_request(terrain_near(State,P)).
player_height_pages(State,P)->tile_read_pages(State,trunc(maps:get(x,P)),trunc(maps:get(y,P))).

world_info({drain_queue,Id,Token},State)->
    {noreply,drain_queue(State,Id,Token)};
world_info({{queue_reply,Id},Reply},State)->
    case maps:get(Id,State#state.players,none) of
        P when is_map(P)->
            Msgs=case Reply of {ok,M}->M; {error,E}->[{error,E}] end,
            notify_owner(P,Msgs),
            {noreply,arm_queue(put_player(State,(maps:remove(queue_selection,P))#{queue_running=>false}),Id)};
        _->{noreply,State}
    end;
world_info({{durable_reply,Command,From},Reply},State) ->
    {noreply,durable_reply(State,Command,From,Reply)};
world_info({retry_command,Token},State) ->
    case yonder_commands:retry(Token,State#state.commands) of
        {ok,Next}->{noreply,State#state{commands=Next}};
        {expired,Context,Next}->{noreply,command_effect({command_result,Context,{error,admission_timeout}},State#state{commands=Next})};
        {deferred,Delay,Next}->erlang:send_after(Delay,self(),{retry_command,Token}),{noreply,State#state{commands=Next}};
        {error,_,_}->erlang:send_after(1000,self(),{retry_command,Token}),{noreply,State}
    end;
world_info({retry_join_creation,Context},State)->{noreply,create_join(State,Context)};
world_info({rest_support_changed,Actor,Support},State)->{noreply,rest_wake_support(State,Actor,Support)};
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
world_info({ecology_tree_prepare,Sender,Ref,Key,Ids},State)->
    Sender!{ecology_tree_prepared,Ref,self(),yonder_store_pg:tree_delivery_stamp(Key,Ids)},
    {noreply,State};
world_info({ecology_tree_apply,Sender,Ref,Stamp,Key,Rows},State)->
    case yonder_store_pg:accept_tree_delivery(Stamp,Key,Rows) of
        {ok,Changes,Resident}->
            Next=lists:foldl(fun(R,S)->apply_ecology_tree(S,Key,R,Resident) end,State,Changes),
            Sender!{ecology_tree_applied,Ref,self(),ok},{noreply,Next};
        Error->Sender!{ecology_tree_applied,Ref,self(),Error},{noreply,State}
    end;
world_info(checkpoint_tick, State) ->
    CP = yonder_live_checkpoints:tick(State#state.checkpoints,State#state.players,
        erlang:monotonic_time(millisecond)),
    erlang:send_after(250,self(),checkpoint_tick),
    {noreply,State#state{checkpoints=CP}};
world_info({yonder_db,_,_}=Reply,State) ->
    CooldownState=case yonder_store_pg:cooldown_message(Reply) of
        {loaded,Key,#{until_ms:=0}}->
            ets:delete(State#state.forage_expiry,{maps:get(Key,State#state.forage_until,0),Key}),
            State#state{forage_until=maps:remove(Key,State#state.forage_until)};
        {loaded,Key,#{until_ms:=Until}}->
            yonder_expiry:replace(State#state.forage_expiry,Key,maps:get(Key,State#state.forage_until,0),Until),
            State#state{forage_until=(State#state.forage_until)#{Key=>Until}};
        none->State end,
    {noreply,command_message(Reply,commit_message(Reply,checkpoint_message(Reply,CooldownState)))};
world_info({yonder_cache,Ref,invalidated}=Message,State)->
    case maps:take(Ref,State#state.rappel_releases) of
        {{Line,Player},Remaining}->yonder_rappel_usage:release(Line,Player),
            {noreply,State#state{rappel_releases=Remaining}};
        error->Next=terrain_loaded(Message,State),{noreply,object_loaded(Message,Next)} end;
world_info({rappel_release_retry,Token},State)->
    case maps:take(Token,State#state.rappel_releases) of
        {{waiting,Line,Player},Remaining}->
            {noreply,queue_rappel_release(State#state{rappel_releases=Remaining},Token,Line,Player)};
        error->{noreply,State} end;
world_info({yonder_cache,_,_}=Message,State) ->
    Next=terrain_loaded(Message,State),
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
    case expansion_chunk_active({X,Y}) andalso get({expansion_wake,Id})=:=undefined of
        false->{noreply,State};
        true->put({expansion_wake,Id},{X,Y}),yonder_store_pg:request_objects({X,Y}),
           erlang:send_after(100,self(),{expansion_settle,Id,50}),{noreply,State}
    end;
world_info({expansion_settle,Id,N},State) ->
    case maps:find(Id,State#state.items) of
        {ok,I}->erase({expansion_wake,Id}),
            case expansion_item_active(I) of
                false->ok;
                true->Now=erlang:system_time(millisecond),
                    New=case yonder_item:settle(I,Now) of {ok,O}->O;{scrap,O}->O;gone->gone end,
                    _=yonder_store_pg:submit_decay(I,New,#{kind=>decay,now=>Now})
            end,{noreply,State};
        error when N>0->case get({expansion_wake,Id}) of
            {X,Y}->case expansion_chunk_active({X,Y}) of
                true->erlang:send_after(100,self(),{expansion_settle,Id,N-1});
                false->erase({expansion_wake,Id}) end;
            _->erase({expansion_wake,Id}) end,{noreply,State};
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
    {noreply,send_player_metadata(State,Sid,Id)};
world_info({combat_snapshots,Sid,Ids},State) when is_list(Ids),length(Ids)=<16 ->
    {noreply,lists:foldl(fun(Id,Acc)->send_player_metadata(Acc,Sid,Id) end,State,Ids)};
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
    Moved=lists:foldl(fun animal_step/2,State#state{animal_cursor=Cursor},Ids),
    Next=refresh_animal_handlers(Moved),
    case [Pair||{Old,_}=Pair<-erase(animal_move_batch),not yonder_store_pg:pending_player(maps:get(id,Old))] of
        []->ok;Pairs->_=yonder_store_pg:submit_animals(Pairs) end,
    Elapsed=erlang:monotonic_time(microsecond)-Start,
    yonder_metrics:observe(animal_tick,Elapsed),
    %% Include slice work in the 50 ms cadence. Never enqueue catch-up ticks.
    erlang:send_after(max(1,50-Elapsed div 1000),self(),animal_tick),{noreply,Next};
world_info(expansion_tick, State) ->
    Now=erlang:system_time(millisecond),
    Candidates=[I || I<-maps:values(State#state.items),expansion_item_active(I),
        case I of
            #{vessel:=#{heat_due:=Due}}->Now>=Due;
            #{type:=T} when T=:=rabbit;T=:=deer->false;
            _->case maps:is_key(crop,I) of
                true->maps:get(crop_damage,I,100)<100 andalso Now-maps:get(crop_at,I,0)>=3600000;
                false->(yonder_decay:structural(I) andalso Now-yonder_item:last_decay_ms(I)>=3600000) orelse (maps:get(lit,I,false) orelse maps:get(render_temperature,I,maps:get(temperature,I,20.0))>20.0)
                    andalso Now-maps:get(thermal_tick,I,maps:get(heat_tick,I,maps:get(heat_at,I,0)))>=30000
            end
        end],
    lists:foreach(fun(I)->N=case yonder_item:settle(I,Now) of {ok,O}->O;{scrap,O}->O;gone->gone end,case N=:=I of true->ok;false->_=yonder_store_pg:submit_decay(I,N,#{kind=>decay,now=>Now}) end end,lists:sublist(lists:sort(fun(A,B)->maps:get(thermal_tick,A,maps:get(heat_tick,A,maps:get(crop_at,A,maps:get(wander_at,A,yonder_item:last_decay_ms(A)))))=<maps:get(thermal_tick,B,maps:get(heat_tick,B,maps:get(crop_at,B,maps:get(wander_at,B,yonder_item:last_decay_ms(B))))) end,Candidates),8)),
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

world_info({ecology_ready,_}=Message,State)->
    {noreply,terrain_loaded(Message,State)};
world_info(pose_tick, State) ->
    Next=case State#state.pose_work of
        []->publish_slice(State#state{pose_work=maps:keys(State#state.players),pose_far=not State#state.pose_far});
        _->State
    end,
    erlang:send_after(100,self(),pose_tick),{noreply,Next};
world_info(continue_poses, State) ->
    {noreply,publish_slice(State)};
world_info(motion_wake,State)->
    %% One wakeup at a time; busy mailboxes are serviced by callback entry.
    erlang:send_after(25,self(),motion_wake),{noreply,State};
world_info(motion_tick, #state{motion_work=none}=State) ->
    {noreply,start_motion(State)};
world_info(motion_tick, State)->{noreply,motion_slice(State)};
world_info(continue_motion,State)->{noreply,State};
world_info({retry_commit,Token},State) ->
    case yonder_store_pg:retry_commit(Token) of
        ok -> {noreply,State};
        {error,not_retryable} -> {noreply,State};
        {error,admission_timeout} -> {noreply,commit_message({commit_admission_expired,Token},State)};
        {deferred,Delay} -> erlang:send_after(Delay,self(),{retry_commit,Token}),{noreply,State};
        {error,_} -> erlang:send_after(1000,self(),{retry_commit,Token}),{noreply,State}
    end;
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

step_move_ready_body(State0, PlayerId, Yaw, Fwd, Strafe, Dt) ->
    State=case maps:is_key(PlayerId,State0#state.players) of true->rest_move(State0,PlayerId,Fwd,Strafe);false->State0 end,
    case maps:get(PlayerId, State#state.players, undefined) of
        undefined ->
            State;
        #{leaving:=true} -> State;
        #{pending_death:=true} -> State;
        #{rest:=_} when Fwd==0,Strafe==0 -> State;
        #{ship_id:=Ship}=Player when Ship=/=0 -> vessel_player_move(State,Player,Yaw,Fwd,Strafe,Dt);
        Player ->
            {PAdv, OldC} = touch_condition(State, Player, fun(C) -> C end),
            case maps:get(pending_death,PAdv,false) orelse yonder_condition:is_dead(maps:get(condition, PAdv, #{})) of
                true ->
                    death_state(do_respawn(State,PAdv));
                false ->
                    X0 = maps:get(x, PAdv),
                    Y0 = maps:get(y, PAdv),
                    Proposed = apply_move(PAdv, Yaw, Fwd, Strafe, State, Dt),
                    {TrapState,MovedP} = trap_move(State,PAdv,Proposed),
                    DX=maps:get(x,MovedP)-X0,DY=maps:get(y,MovedP)-Y0,
                    Eligible=(Fwd=/=0 orelse Strafe=/=0) andalso yonder_locomotion:mode(PAdv)=/=falling andalso yonder_locomotion:mode(MovedP)=/=falling andalso not lists:any(fun(WalkP)->maps:get(mine_cell,WalkP,0)=:=0 andalso yonder_map:swimming(State#state.corners,maps:get(x,WalkP),maps:get(y,WalkP),State#state.width,State#state.height) end,[PAdv,MovedP]),
                    M=yonder_map:tile_metres(),
                    DZ=case yonder_locomotion:mode(MovedP)=:=climbing orelse yonder_locomotion:mode(PAdv)=:=climbing of
                        true->yonder_player:z(MovedP,State#state.corners,State#state.width,State#state.height)-yonder_player:z(PAdv,State#state.corners,State#state.width,State#state.height);false->0.0 end,
                    P1=case yonder_store_pg:pending_player(PlayerId) of true->MovedP;false->yonder_strength:travel(MovedP,math:sqrt((DX*DX+DY*DY)*M*M+DZ*DZ),Eligible) end,
                    X1 = maps:get(x, P1),
                    Y1 = maps:get(y, P1),
                    State1 = locomotion_effects(put_player(TrapState, P1), PlayerId, Player),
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
                    Moving = clamp_dir(Fwd) /= 0.0 orelse clamp_dir(Strafe) /= 0.0 orelse maps:get(swim_vertical,P4,0.0)/=0.0,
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
    {Next,Rest}=yonder_router:with_nearby_snapshot(Started+2000,fun()->
        work_slice(State#state.pose_work,State,fun observer_poses/2,16,Started+2000) end),
    case Rest of []->ok; _->self()!continue_poses end,
    yonder_metrics:observe(pose_tick,erlang:monotonic_time(microsecond)-Started),Next#state{pose_work=Rest}.

%% Each region owns publication to its own observers. Boundary replicas are
%% compact coalesced poses; no remote worker writes a viewer's seen set.
observer_poses(Id,State)->observer_poses(Id,State,false).
observer_poses(Id,State,RefreshMetadata)->case maps:get(Id,State#state.players,undefined) of
    undefined->State;
    #{leaving:=true}->State;
    #{streaming:=true,stream_ready:=false}->State;
    P->
        X=maps:get(x,P),Y=maps:get(y,P),Sid=maps:get(session,P),
        Nearby=[V || #{id:=Other}=V<-yonder_router:nearby(X,Y,State#state.width,State#state.height),Other=/=Id,players_reachable(State,P,V)],
        Seen=sets:from_list([maps:get(id,V) || V<-Nearby],[{version,2}]),OldSeen=maps:get(seen,P,sets:new([{version,2}])),
        [yonder_session:push(Sid,{player_left,Other}) || Other<-sets:to_list(sets:subtract(OldSeen,Seen))],
        OldSent=maps:get(replica_sent,P,#{}),OldPostures=maps:get(rest_sent,P,#{}),
        {Rows,Sent,Metadata,Postures}=lists:foldl(fun(#{id:=Other,x:=Ox,y:=Oy,z:=Oz,yaw:=Yaw,username:=Name,owner:=Owner}=Replica,{Rs,Vs,Ms,Ps})->
            {Pose,_}=PoseRow=yonder_router:pose_row(Replica),
            Posture=yonder_rest:message(Replica),
            Known=sets:is_element(Other,OldSeen),
            NextMetadata=case not Known orelse RefreshMetadata of
                true->Ms#{Owner=>[Other|maps:get(Owner,Ms,[])]};false->Ms end,
            {NextRows,NextSent}=case Known of
                false->yonder_session:push(Sid,{player_joined,Other,Ox,Oy,Oz,Yaw,Name}),
                    yonder_session:push(Sid,Posture),
                    {Rs,Vs#{Other=>Pose}};
                true->case maps:get(Other,OldPostures,none)=/=Posture of
                    true->yonder_session:push(Sid,Pose),yonder_session:push(Sid,Posture),{Rs,Vs#{Other=>Pose}};
                    false->case passenger_pose_changed(Replica,maps:get(Other,OldSent,none),Pose) andalso
                        (State#state.pose_far orelse yonder_map:in_range({X,Y},{Ox,Oy},12.5)) of
                    true->{[PoseRow|Rs],Vs#{Other=>Pose}};
                    false->{Rs,Vs#{Other=>maps:get(Other,OldSent,none)}}
                end end
            end,
            {NextRows,NextSent,NextMetadata,Ps#{Other=>Posture}}
        end,{[],#{},#{},#{}},Nearby),
        maps:foreach(fun(Owner,Ids)->request_player_metadata(Owner,Sid,Ids) end,Metadata),
        push_pose_pages(Sid,Rows),put_internal_player(State,Id,#{seen=>Seen,replica_sent=>Sent,
            rest_sent=>Postures})
end.
%% Membership changes wait behind the staged snapshot/resume boundary. This
%% also avoids expensive gameplay refreshes for observer bookkeeping alone.
observer_membership(State,Viewer,Other,Kind,Message)->
    case maps:get(Viewer,State#state.players,none) of
        none->State;
        #{streaming:=true,stream_ready:=false}->State;
        P->yonder_session:push(maps:get(session,P),Message),
            Before=maps:get(seen,P,sets:new([{version,2}])),
            Seen=case Kind of join->sets:add_element(Other,Before);leave->sets:del_element(Other,Before) end,
            put_internal_player(State,Viewer,#{seen=>Seen})
    end.
request_player_metadata(_,_,[])->ok;
request_player_metadata(Owner,Sid,Ids)->
    {Batch,Rest}=lists:split(min(16,length(Ids)),Ids),
    Owner!{combat_snapshots,Sid,Batch},request_player_metadata(Owner,Sid,Rest).
send_player_metadata(State,Sid,Id)->
    case maps:get(Id,State#state.players,none) of
        P when is_map(P)->
            %% Combat contains a live countdown; only equipment presentation
            %% is shared between observers while its complete inputs match.
            yonder_session:push(Sid,combat_message(P)),
            {Message,Next}=equipment_metadata(State,P),
            yonder_session:push(Sid,Message),Next;
        _->State
    end.
equipment_metadata(State,#{id:=Id}=P)->
    Key={Id,maps:get(owner_epoch,P,0),maps:get(appearance_revision,P,0),
        maps:get(inventory,P,[]),maps:get(equipment,P,#{}),yonder_animal_handling:mount_id(P),yonder_cart:id(P)},
    case maps:get(Id,State#state.equipment_metadata,none) of
        {Key,Message}->{Message,State};
        _->Message=yonder_equipment:message(P),
            {Message,State#state{equipment_metadata=(State#state.equipment_metadata)#{Id=>{Key,Message}}}}
    end.
%% Player visibility only needs durable mine cells. Building a complete world
%% view here would scan all resident items to project ship passengers once per
%% nearby player, including observers standing on ordinary surface terrain.
players_reachable(State,P,V)->
    yonder_mining:items_reachable(#{items=>State#state.items},P,V).
%% Hull snapshots carry attached positions once per ship. Keep ordinary pose
%% packets for facing changes and detachments, rather than N moving bodies.
passenger_pose_changed(#{ship_id:=Ship}, {player_moved,Id,_,_,_,Yaw}, {player_moved,Id,_,_,_,Yaw}) when Ship=/=0->false;
passenger_pose_changed(_,Previous,Pose)->Previous=/=Pose.
push_pose_pages(_,[])->ok;
push_pose_pages(Sid,Rows)->Page=lists:sublist(Rows,256),yonder_session:push_poses(Sid,Page),
    push_pose_pages(Sid,lists:nthtail(length(Page),Rows)).

%% Yield between small groups so player actions and commit replies cannot sit
%% behind an entire busy region's simulation. Read each held intent immediately
%% before applying it: an input arriving during a sweep supersedes the old one.
%% The retained work list contains only existing player identities.
%% At most one bounded movement slice before each message. Every message still
%% executes, including storage completions and actions. A single continuation
%% keeps an unfinished sweep progressing when the mailbox becomes idle.
service_motion(#state{motion_tick_us=At}=State) when not is_integer(At)->State;
service_motion(#state{retiring=true}=State)->State;
service_motion(#state{motion_work=none,motion_tick_us=At}=State)->
    case erlang:monotonic_time(microsecond)-At>=25000 of true->start_motion(State);false->State end;
service_motion(State)->motion_slice(State).
start_motion(State)->
    Now=erlang:monotonic_time(microsecond),Start=max(State#state.motion_tick_us,Now-100000),
    Ids=ets:select(State#state.motion,[{{'$1','_','_','_','_','_','_','_'},[],['$1']}]),
    Inputs=maps:from_keys(Ids,true),
    Active=[I||I<-maps:keys(State#state.locomotion_active),not maps:is_key(I,Inputs)],
    yonder_metrics:observe(motion_start_lateness,max(0,Now-State#state.motion_tick_us-25000)),
    motion_slice(State#state{motion_tick_us=Now,motion_work={Ids++Active,Start,Now,yonder_condition:config_snapshot()}}).
work_slice([],State,_,_,_)->{State,[]};
work_slice(Ids,State,_,0,_)->{State,Ids};
work_slice([Id|Rest],State,Fun,N,Deadline)->
    Next=Fun(Id,State),
    case erlang:monotonic_time(microsecond)>=Deadline of
        true->{Next,Rest};false->work_slice(Rest,Next,Fun,N-1,Deadline) end.

motion_slice(#state{motion_work=none}=State)->State;
motion_slice(#state{motion_work={Ids,Start,Began,Config}}=State)->
    SliceAt=erlang:monotonic_time(microsecond),
    {Moved,Rest}=yonder_climate:with_temperature_clock(fun()->yonder_condition:with_config(Config,fun()->
        work_slice(Ids,State,fun(Id,Acc)->
            Now=erlang:monotonic_time(microsecond),
            case ets:lookup(Acc#state.motion,Id) of
                [Entry]->motion_step(Entry,Start,Now,Acc);
                []->case maps:is_key(Id,Acc#state.locomotion_active) of
                    true->autonomous_motion(Acc,Id,Start,Now);false->Acc end
            end
        end,16,SliceAt+2000) end) end),
    yonder_metrics:observe(motion_slice,erlang:monotonic_time(microsecond)-SliceAt),
    case Rest of
        []->Now=erlang:monotonic_time(microsecond),Next=vessel_tick(Moved,Start,Now),
            yonder_metrics:observe(motion_tick,erlang:monotonic_time(microsecond)-Began),
            Next#state{motion_work=none};
        _->case Moved#state.motion_continue_pending of false->self()!continue_motion;true->ok end,
            Moved#state{motion_work={Rest,Start,Began,Config},motion_continue_pending=true}
    end.

motion_step({Id, Session, Seq, _, _, _, _, _} = Entry, Start, Now, State) ->
    case maps:get(Id, State#state.players, undefined) of
        #{handoff:=_} -> State;
        #{session:=Session}=Previous ->
            %% Poll held intents at 40 Hz for bounded acknowledgement latency,
            %% but do not simulate an unchanged walking intent twice as often.
            %% Each player's own clock preserves elapsed travel across skips.
            Last=max(Now-100000,maps:get(last_simulated_us,Previous,Start)),
            Due=maps:get(acked_seq,Previous,none)=/=Seq orelse Now-Last>=50000 orelse yonder_locomotion:active(Previous),
            case Due of false->State;true->
                Checked={self(),yonder_store_pg:residency_epoch(),trunc(maps:get(x,Previous)),trunc(maps:get(y,Previous)),maps:get(ship_id,Previous,0),maps:get(mine_cell,Previous,0)},
                Cached=maps:get(motion_residency,Previous,none)=:=Checked,
                Keys=motion_near(State,Previous),
                case Cached orelse yonder_store_pg:motion_request(Keys) of
                    false->yonder_metrics:add(movement_waiting_for_residency),State;
                    true->Move=fun()->
                        Ready=case Cached of true->State;false->put_internal_player(State,Id,#{motion_residency=>Checked}) end,
                        motion_ready(Entry,Last,Now,Ready,Previous) end,
                        Result=case maps:get(mine_cell,Previous,0)>0 of
                            true->{ready,Move()};false->yonder_environment_cache:with_motion(Keys,Move) end,
                        case Result of {ready,Moved}->Moved;
                            pending->yonder_metrics:add(movement_waiting_for_residency),State end
                end end;
        _->ets:delete_object(State#state.motion,Entry),State
    end.
motion_ready({Id,Session,Seq,Yaw,Fwd,Strafe,Vertical,Received}=Entry,Start,Now,State,Previous)->
            StepStart = erlang:monotonic_time(microsecond),
            Active=yonder_locomotion:active(Previous),
            Dt = case Active of true->(Now-Start)/1000000;false->yonder_motion:step_seconds(maps:get(moving, Previous, false), Start, Now, Received) end,
            Fresh=Now-Received<250000,
            InputState=put_internal_player(State,Id,#{swim_vertical=>case Fresh of true->max(-1.0,min(1.0,Vertical/127));false->0.0 end}),
            State1 = step_move_ready(InputState, Id, Yaw, case Fresh of true->Fwd;false->0 end, case Fresh of true->Strafe;false->0 end, Dt),
            P = maps:get(Id, State1#state.players),
            Z = yonder_player:z(P, State1#state.corners, State1#state.width, State1#state.height),
            case maps:get(acked_seq, P, none) =:= Seq of
                false ->
                    yonder_session:push(Session, {input_ack, Seq, maps:get(x,P), maps:get(y,P), Z, maps:get(yaw,P)}),
                    yonder_metrics:add(movement_acknowledged),
                    yonder_metrics:observe(input_to_simulation, erlang:monotonic_time(microsecond)-Received);
                true -> yonder_session:push(Session,{player_moved,Id,maps:get(x,P),maps:get(y,P),Z,maps:get(yaw,P)})
            end,
            Inactive = Now-Received >= 250000 orelse (Fwd =:= 0 andalso Strafe =:= 0 andalso Vertical =:= 0),
            case Inactive of
                true -> ets:delete_object(State#state.motion, Entry);
                false -> ok
            end,
            yonder_metrics:observe(movement_processing, erlang:monotonic_time(microsecond)-StepStart),
            maybe_handoff(put_internal_player(State1,Id,#{acked_seq => Seq, moving => not Inactive,last_simulated_us=>Now}),Id).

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
    Player=yonder_cart:normalize(yonder_animal_handling:normalize(case Changed of true->yonder_strength:refresh(RawPlayer);false->RawPlayer end)),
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
put_changed_player(State, #{id := Id, username := Name} = InputPlayer) ->
    OpenPlayer=case maps:get(open_container,InputPlayer,none) of none->clear_container_binding(InputPlayer);_->InputPlayer end,
    RawPlayer=yonder_rest:normalize(OpenPlayer),
    Previous=maps:get(Id,State#state.players,#{}),
    release_changed_rappel(Previous,RawPlayer),
    case yonder_rest:public(Previous)=:=yonder_rest:public(RawPlayer) of
        true->ok;false->notify_owner(RawPlayer,[yonder_rest:message(RawPlayer)]) end,
    InventoryChanged=maps:get(equipment,Previous,#{})=/=maps:get(equipment,RawPlayer,#{}) orelse maps:get(inventory,Previous,[])=/=maps:get(inventory,RawPlayer,[]),
    AppearanceChanged=(InventoryChanged orelse yonder_cart:id(Previous)=/=yonder_cart:id(RawPlayer) orelse yonder_animal_handling:mount_id(Previous)=/=yonder_animal_handling:mount_id(RawPlayer)) andalso yonder_equipment:render_key(Previous)=/=yonder_equipment:render_key(RawPlayer),
    Presented=case AppearanceChanged of true->RawPlayer#{equipment=>yonder_equipment:normalize(RawPlayer),appearance_revision=>maps:get(appearance_revision,Previous,0)+1};false->RawPlayer end,
    Player=lock_player_access(State,Presented),
    case maps:is_key(session,Player) of false->ok;true->
        case yonder_cart:id(Previous)=/=yonder_cart:id(Player) orelse maps:get(burden,Previous,none)=/=maps:get(burden,Player,none) orelse maps:get(mount,Previous,#{})=/=maps:get(mount,Player,#{}) of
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

rappel_claim(#{rappel_recovery_pending:=Line})->{Line,recover};
rappel_claim(#{busy:=#{job:={rappel_recover,_,Line}}})->{Line,recover};
rappel_claim(#{busy:=#{job:={rappel_travel,#{id:=Line}}}})->{Line,travel};
rappel_claim(_)->none.
release_changed_rappel(Before,After)->
    case {rappel_claim(Before),rappel_claim(After)} of
        {Same,Same}->ok;
        {none,_}->ok;
        {{Line,_},_}->yonder_rappel_usage:release(Line,maps:get(id,Before))
    end.
clear_rappel_recovery(State,Id)->
    case maps:get(Id,State#state.players,none) of
        #{rappel_recovery_pending:=_}=P->put_player(State,maps:remove(rappel_recovery_pending,P));
        _->State end.
defer_rappel_recovery_release(State,Id)->
    case maps:get(Id,State#state.players,none) of
        #{rappel_recovery_pending:=Line}=P->
            %% applied/2 sent the shared-cache invalidation from this owner.
            %% Its FIFO barrier guarantees every remote dirty flag is present
            %% before this lease permits another region to start climbing.
            Deferred=State#state{players=(State#state.players)#{Id=>maps:remove(rappel_recovery_pending,P)}},
            queue_rappel_release(Deferred,make_ref(),Line,Id);
        _->State end.
queue_rappel_release(State,Token,Line,Player)->
    case yonder_read_cache:invalidate([]) of
        {ok,_,Ref}->State#state{rappel_releases=(State#state.rappel_releases)#{Ref=>{Line,Player}}};
        {error,busy}->erlang:send_after(20,self(),{rappel_release_retry,Token}),
            State#state{rappel_releases=(State#state.rappel_releases)#{Token=>{waiting,Line,Player}}};
        _->exit(rappel_cache_barrier_unavailable)
    end.
rappel_resident(State,Line)->
    case maps:get(Line,State#state.items,none) of
        #{rappel:=_}=I->Keys=yonder_expansion_storage:chunks(I),
            not lists:any(fun object_replica_dirty/1,Keys) andalso yonder_store_pg:terrain_request(Keys);
        _->false end.

replica_fields(P)->{maps:get(x,P,absent),maps:get(y,P,absent),maps:get(yaw,P,absent),
    maps:get(session,P,absent),maps:get(username,P,absent),maps:get(chunks,P,absent),
    maps:get(mine_cell,P,absent),maps:get(floor_z,P,absent),maps:get(ship_id,P,0),
    yonder_cart:id(P),yonder_animal_handling:replica(P),yonder_rest:public(P),maps:get(owner_epoch,P,absent),maps:get(combat_life,P,absent),maps:get(locomotion,P,absent),maps:get(pending_death,P,false)}.

%% Surface elevation is derived state: changing soil must update stationary
%% owners and observers, including players in another region loading a replica.
refresh_terrain_players(State,[]) -> State;
refresh_terrain_players(State,Coordinates) ->
    refresh_grounded_players(State,fun(P) ->
        {Tx,Ty}=yonder_map:tile_of(maps:get(x,P),maps:get(y,P),State#state.width,State#state.height),
        lists:any(fun({X,Y})->X>=Tx andalso X=<Tx+1 andalso Y>=Ty andalso Y=<Ty+1 end,Coordinates)
    end).
refresh_terrain_chunk_players(State,Key) ->
    %% Only the four corners under this player can change its height. Waking
    %% every player with this page anywhere in a 3x3 residency neighbourhood
    %% creates unrelated pose traffic and autonomous simulation work.
    refresh_grounded_players(State,fun(P) -> lists:member(Key,player_height_pages(State,P)) end).
refresh_grounded_players(StateBefore,Affected) ->
    State=maps:fold(fun(_,P,S)->case maps:is_key(rest,P) andalso Affected(P) of
        true->rest_stand(S,P);false->S end end,StateBefore,StateBefore#state.players),
    Active=maps:fold(fun(Id,P,Acc) ->
        case Affected(P) of
            false -> Acc;
            true ->
                yonder_metrics:add(terrain_pose_refreshes),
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
            Saved=yonder_cart:normalize(yonder_animal_handling:normalize(Advanced#{busy=>none,condition_timer=>none,leaving=>true})),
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
            State#state{equipment_metadata=maps:remove(PlayerId,State#state.equipment_metadata)};
        {Player, Players} ->
            release_changed_rappel(Player,#{}),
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
                equipment_metadata=maps:remove(PlayerId,State#state.equipment_metadata),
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
                fun(Oid,Acc)->observer_membership(Acc,Oid,PlayerId,leave,LeftMsg) end,
                State1,
                sets:to_list(maps:get(seen, Player, sets:new([{version,2}])))
            )
    end.

%% Only the simulation scheduler supplies elapsed time; packet rate cannot add steps.
apply_move(#{busy:=#{job:={rappel_travel,Travel},rappel_started:=Started}}=Player,_Yaw,_Fwd,_Strafe,State,_Dt)->
    try yonder_rappel:step(rappel_view(State),Player,Travel,erlang:monotonic_time(millisecond)-Started)
    catch throw:{expansion,E}->L=maps:get(locomotion,Player),
        Player#{locomotion=>L#{mode=>falling},locomotion_events=>[{rappel_stopped,E}]} end;
apply_move(Player, Yaw, Fwd, Strafe, State, Dt) ->
    Fn=clamp_dir(Fwd),Sn=clamp_dir(Strafe),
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
            Probe=case yonder_animal_handling:mount_id(Player)=:=0 andalso map_size(State#state.mine_tiles)>0 andalso not lists:member(yonder_locomotion:mode(Player),[falling,diving]) of
                false->none;
                true->{PX,PY}=intended_position(Player,Yaw,Fn,Sn,Dt,State),
                    case maps:is_key({floor(PX),floor(PY)},State#state.mine_tiles) of
                        true->{PX,PY};false->none end end,
            Entry=case Probe of
                none->Player;
                {X,Y}->Ground=Sample(maps:get(x,Player),maps:get(y,Player)),
                    Z=maps:get(z,maps:get(locomotion,Player,#{}),maps:get(z,Ground)),
                    case Z=<maps:get(z,Ground)+0.20 of
                        false->Player;
                        true->{MX,MY}=Collide({maps:get(x,Player),maps:get(y,Player)},{X,Y}),
                            yonder_mining:move(world_view(State),Player,MX,MY,erlang:system_time(millisecond)) end end,
            case maps:get(mine_cell,Entry,0) of
                0->MineAt=fun(X0,Y0)->maps:is_key({floor(X0),floor(Y0)},State#state.mine_tiles) end,
                    case yonder_animal_handling:mount_id(Player) of
                        0->yonder_locomotion:step(Player,Yaw,Fn,Sn,Dt,Sample,Collide);
                        _->yonder_animal_handling:step(Player,Yaw,Fn,Sn,Dt,Sample,Collide,MineAt) end;
                _->maps:without([locomotion,locomotion_events],Entry) end;
        _ ->
            {X,Y}=intended_position(Player,Yaw,Fn,Sn,Dt,State),
            yonder_mining:move(world_view(State),maps:remove(locomotion,Player),X,Y,erlang:system_time(millisecond)) end,
    Clean=case maps:get(locomotion_events,Moved,[]) of []->maps:remove(locomotion_events,Moved);_->Moved end,
    Tx=floor(maps:get(x,Clean)),Ty=floor(maps:get(y,Clean)),
    case maps:get(mine_cell,Clean,0)=:=0 andalso
         (Tx=/=floor(maps:get(x,Player)) orelse Ty=/=floor(maps:get(y,Player))) andalso
         yonder_ecology_cache:footing(Tx,Ty) band 128=/=0 of
        true->yonder_road_traffic:observe(Tx,Ty,erlang:system_time(second) div 60);false->ok end,
    Clean#{yaw=>Yaw,last_move_us=>erlang:monotonic_time(microsecond),moving=>Fn/=0.0 orelse Sn/=0.0 orelse maps:get(swim_vertical,Player,0.0)/=0.0,
        swimming_moving=>maps:get(x,Clean)=/=maps:get(x,Player) orelse maps:get(y,Clean)=/=maps:get(y,Player) orelse
            maps:get(z,maps:get(locomotion,Clean,#{}),0.05)=/=maps:get(z,maps:get(locomotion,Player,#{}),0.05)}.

%% Surface locomotion calculates its own displacement. Only an underground
%% step or a possible mine opening needs this separate unconstrained probe.
intended_position(Player,Yaw,Fn,Sn,Dt,State)->
    Speed=yonder_condition:move_speed(player_condition(Player))*yonder_locomotion:speed_scale(Player)*2/yonder_map:tile_metres(),
    N=max(1.0,math:sqrt(Fn*Fn+Sn*Sn)),T=max(0.0,min(0.1,Dt)),
    yonder_map:clamp_pos(maps:get(x,Player)+(math:sin(Yaw)*Fn+math:cos(Yaw)*Sn)*Speed*T/N,
        maps:get(y,Player)+(math:cos(Yaw)*Fn-math:sin(Yaw)*Sn)*Speed*T/N,State#state.width,State#state.height).

autonomous_motion(State,Id,Start,Now) ->
    case maps:get(Id,State#state.players,none) of
        #{handoff:=_}->State;
        #{leaving:=true}->State;
        #{pending_death:=true}->State;
        P when is_map(P)->Keys=motion_near(State,P),case yonder_store_pg:motion_request(Keys) of
            false->State;
            true->Move=fun()->Last=max(Now-100000,maps:get(last_simulated_us,P,Start)),
                Idle=put_internal_player(State,Id,#{swim_vertical=>0.0}),
                Moved=step_move_ready(Idle,Id,maps:get(yaw,P),0,0,(Now-Last)/1000000),
                Next=put_internal_player(Moved,Id,#{last_simulated_us=>Now}),
                Current=maps:get(Id,Next#state.players),
                Z=yonder_player:z(Current,Next#state.corners,Next#state.width,Next#state.height),
                OldZ=yonder_player:z(P,State#state.corners,State#state.width,State#state.height),
                case {maps:get(x,P),maps:get(y,P),OldZ}=:={maps:get(x,Current),maps:get(y,Current),Z} of
                    true->ok;false->notify_owner(Current,[{player_moved,Id,maps:get(x,Current),maps:get(y,Current),Z,maps:get(yaw,Current)}]) end,
                maybe_handoff(Next,Id) end,
                Result=case maps:get(mine_cell,P,0)>0 of true->{ready,Move()};
                    false->yonder_environment_cache:with_motion(Keys,Move) end,
                case Result of {ready,Ready}->Ready;pending->State end end;
        _->State#state{locomotion_active=maps:remove(Id,State#state.locomotion_active)} end.

locomotion_effects(State,Id,Previous) ->
    P=maps:get(Id,State#state.players),
    case yonder_locomotion:mode(P)=:=yonder_locomotion:mode(Previous) andalso
        yonder_condition:stamina_zero(maps:get(condition,P))=:=yonder_condition:stamina_zero(maps:get(condition,Previous)) andalso
        maps:get(locomotion_events,P,[])=:=[] of
        true->save_motion_progress(State,Id);
        false->locomotion_effects(State,Id) end.

locomotion_effects(State,Id) ->
    P=maps:get(Id,State#state.players),
    [notify_owner(P,[{log,case E of grip_lost-><<"You lose your grip!">>;
        {rappel_stopped,Reason}->Reason;
        {landed,D}->iolist_to_binary(io_lib:format("You fall and suffer ~B damage.",[round(D)])) end}]) || E<-lists:reverse(maps:get(locomotion_events,P,[]))],
    S0=put_player(State,maps:remove(locomotion_events,P)),
    NeedsStop=not climbing_rope_work(P) andalso yonder_locomotion:unstable(P) andalso (maps:get(busy,P,none)=/=none orelse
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
        true->S2;false->save_motion_progress(S2,Id) end.

%% Establishing and recovering a rope are possible while gripping the slope.
%% Ordinary climbing still supplies stamina drain and a fall still interrupts
%% the action. Other timed jobs retain their usual stable-footing requirement.
rappel_handling_job(1980,{expansion,1980,{tile,_,_},_})->true;
rappel_handling_job(1986,{rappel_recover,{item,Line},Line})->true;
rappel_handling_job(_,_) ->false.
climbing_rope_work(#{busy:=#{job:={rappel_travel,_}}}=P)->
    yonder_locomotion:mode(P)=:=climbing;
climbing_rope_work(#{busy:=#{action_id:=Act,job:=Job}}=P)->
    yonder_locomotion:mode(P)=:=climbing andalso rappel_handling_job(Act,Job);
climbing_rope_work(_)->false.

save_motion_progress(State,Id) ->
    Climbing=save_motion_skill(State,Id,climbing,climb_seconds),
    save_motion_skill(Climbing,Id,swimming,swim_seconds).

save_motion_skill(State,Id,SkillKey,SecondsKey) ->
    P=maps:get(Id,State#state.players),Seconds=maps:get(SecondsKey,P,0.0),Period=yonder_locomotion:cfg(skill_seconds),
    Count=trunc(Seconds/Period),
    case Count>0 andalso not player_storage_busy(State,Id) andalso not maps:is_key(handoff,P) andalso not maps:get(leaving,P,false) of
        false->State;
        true->Skills=maps:get(skills,P),Old=maps:get(SkillKey,Skills,1.0),
            New=lists:foldl(fun(_,V)->yonder_craft:tick_skill(V) end,Old,lists:seq(1,min(Count,1000))),
            Spent=min(Count,1000)*Period,After=P#{skills=>Skills#{SkillKey=>New},SecondsKey=>Seconds-Spent},
            Plan=yonder_economy:plan(P,After,[{skills,After}]),
            case yonder_store_pg:submit_economy(Plan,#{kind=>motion_skill,player=>Id,seconds=>Spent,seconds_key=>SecondsKey}) of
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

do_emote(State,Player,Act,Target)->
    %% Target and audience use fenced cross-region replicas; no economic plan,
    %% action queue, condition mutation or replayable acknowledgement is made.
    W=#{players=>State#state.players,items=>State#state.items,corners=>State#state.corners,width=>State#state.width,height=>State#state.height},
    case yonder_emote:prepare(W,Player,Act,Target) of
        {error,Reason}->{reply,{error,Reason},State};
        {ok,Event,Actor,Other}->
            case yonder_emote:claim(maps:get(id,Player),erlang:monotonic_time(millisecond)) of
                false->{reply,{error,<<"Wait a moment before another emote">>},State};
                true->Nearby=yonder_router:nearby(maps:get(x,Actor),maps:get(y,Actor),State#state.width,State#state.height,3.0),
                    yonder_session:push_many(yonder_emote:recipients(W,Actor,Other,Nearby),Event),
                    {reply,{ok,[]},State} end
    end.

do_context_act(State,Player,A,Target) when A=:=1984;A=:=1985 ->
    case maps:get(busy,Player,none)=:=none andalso maps:get(target,combat_state(Player))=:=0 of
        false->{reply,{error,<<"Finish your current action or combat first">>},State};
        true->case yonder_rappel:travel(world_view(State),Player,A,Target) of
            {error,E}->{reply,{error,E},State};
            {ok,Travel}->case yonder_rappel_usage:claim(maps:get(id,Travel),maps:get(id,Player),travel) of
                {error,E}->{reply,{error,E},State};
                ok->case rappel_resident(State,maps:get(id,Travel)) of
                    true->start_timed(State,Player,A,{rappel_travel,Travel},maps:get(duration,Travel));
                    false->yonder_rappel_usage:release(maps:get(id,Travel),maps:get(id,Player)),
                        {reply,{error,<<"The rope changed; please try again">>},State} end end end end;
do_context_act(State,Player,1986,{item,Line}=Target)->
    reject_if_busy(State,Player,fun()->case yonder_expansion:check(world_view(State),Player,1986,Target) of
        {error,E}->{reply,{error,E},State};
        ok->case yonder_rappel_usage:claim(Line,maps:get(id,Player),recover) of
            {error,E}->{reply,{error,E},State};
            ok->Result=case rappel_resident(State,Line) of
                true->start_or_run(State,Player,1986,{rappel_recover,Target,Line});
                false->{reply,{error,<<"The rope changed; please try again">>},State} end,
                case Result of
                {reply,{ok,_},_}=Started->Started;
                Rejected->yonder_rappel_usage:release(Line,maps:get(id,Player)),Rejected end end
    end end);
do_context_act(State,_Player,A,{pile,_}) when A=/=0,A=/=1,A=/=6 ->
    {reply,{error,<<"Open the pile to choose an item">>},State};
do_context_act(State,Player,A,Target) when A=:=1930;A=:=1931 ->rest_start(State,Player,A,Target);
do_context_act(State,Player,1932,_)->{reply,{ok,[]},rest_stand(State,Player)};
do_context_act(State,Player,1402,{_,Id})->
    Tool=case yonder_player:selected_item(Player) of {ok,I}->maps:get(id,I);_->0 end,
    start_identity(State,Player,1402,Id,Tool,<<>>);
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
do_context_act(State,Player,Act,{contained,Id}) when Act>=740,Act=<742;Act>=744,Act=<747;Act>=770,Act=<777 ->
    do_context_act(State,Player,Act,{item,Id});
do_context_act(State,Player,Act,{item,Id}) when Act>=740,Act=<742;Act>=744,Act=<747;Act>=770,Act=<777 ->
    case yonder_animal_actions:plan(world_view(State),Player,Act,Id,0,<<>>,erlang:system_time(millisecond),fun(_)->0 end) of
        {error,E}->{reply,{error,E},State};
        {ok,_}->Tool=case yonder_player:selected_item(Player) of {ok,I}->maps:get(id,I);_->none end,
            start_or_run(State,Player,Act,{animal,Act,Id,Tool}) end;
%% Preserve the earlier quarry action ID as an alias. Both entry points must
%% use the physical, revision-checked mutation; neither can mint loose rock.
do_context_act(State,Player,Act,Target) when Act=:=717;Act=:=436 ->
    case yonder_quarry:check(world_view(State),Player,Target) of
        {error,E}->{reply,{error,E},State};
        ok->{ok,Tool}=yonder_player:selected_item(Player),{tile,Tx,Ty}=Target,
            Corner=yonder_map:tile_nearest_corner(maps:get(x,Player),maps:get(y,Player),Tx,Ty),
            start_or_run(State,Player,717,{quarry,Target,maps:get(id,Tool),Corner})
    end;
do_context_act(State,Player,430,Target)->
    %% Earlier clay extraction also predates physical digging. Keep its wire
    %% ID, but route it through the ordinary soil/bedrock and atomic wear rules.
    View=world_view(State),
    case yonder_context:dig_tile(View,Player,Target) of
        {ok,Tx,Ty}->case yonder_map:face_material(maps:get(corners,View),Tx,Ty) of
            clay->start_dig(State,Player,Tx,Ty);
            _->{reply,{error,<<"Choose a clay deposit">>},State}
        end;
        error->{reply,{error,dig_fail_reason(View,Player,Target)},State}
    end;
do_context_act(State,Player,Act,Target) when Act>=700,Act=<716 ->
    case yonder_mining:check(world_view(State),Player,Act,Target) of
        {error,E}->{reply,{error,E},State};
        ok->Tool=case yonder_player:selected_item(Player) of {ok,I}->maps:get(id,I);_->none end,
            start_or_run(State,Player,Act,{mining,Act,Target,Tool})
    end;
do_context_act(State,Player,A,{surface_item,_,_,_}=Target) when A=:=1942;A=:=1943 ->
    case yonder_surface:rotation_start(world_view(State),Player,A,Target) of
        {ok,Signature}->start_or_run(State,Player,A,{surface_rotate,A,Target,Signature});
        {error,E}->{reply,{error,E},State}
    end;
do_context_act(State,Player,A,Target) when A=:=1949;A=:=1950 ->
    case yonder_vase:start(world_view(State),Player,A,Target) of
        {ok,Signature}->start_or_run(State,Player,A,{vase_flowers,A,Target,Signature});
        {error,E}->{reply,{error,E},State}
    end;
do_context_act(State,Player,A,Target) when A=:=1951;A=:=1952 ->
    Module=case A of 1951->yonder_sundial;1952->yonder_bell end,
    case Module:start(world_view(State),Player,Target) of
        {ok,Signature}->start_or_run(State,Player,A,{world_prop,Module,Target,Signature});
        {error,E}->{reply,{error,E},State}
    end;
do_context_act(State,Player,1948,Target) ->
    case yonder_serving:draw_start(world_view(State),Player,Target) of
        {ok,Signature}->start_or_run(State,Player,1948,{draw_water,Target,Signature});
        {error,E}->{reply,{error,E},State}
    end;
do_context_act(State,Player,1920,Target) ->
    case yonder_dice:signature(world_view(State),Player,Target) of
        {ok,Signature}->start_or_run(State,Player,1920,{dice,Target,Signature});
        {error,E}->{reply,{error,E},State}
    end;
do_context_act(State,Player,A,{surface_item,_,_,_}=Target) when A=:=1945;A=:=1946 ->
    reject_if_busy(State,Player,fun()->do_surface_consume(State,Player,A,Target) end);
do_context_act(State,Player,1946,Target) ->
    reject_if_busy(State,Player,fun()->do_vessel_drink(State,Player,Target) end);
do_context_act(State,Player,2160,Target) ->
    case yonder_craft_project:signature(world_view(State),Player,Target) of
        {ok,Signature}->start_or_run(State,Player,2160,{craft_project,2160,Target,Signature});
        {error,E}->{reply,{error,E},State}
    end;
do_context_act(State,Player,2161,Target) ->
    case yonder_improvement:signature(world_view(State),Player,Target) of
        {ok,Signature}->start_or_run(State,Player,2161,{improvement,2161,Target,Signature});
        {error,E}->{reply,{error,E},State}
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
            BaseText = case yonder_trap:concealed(world_view(State1),Player1,Target) of true-><<"Disturbed material and unusual lashings. Search for traps to inspect them.">>;false->yonder_context:examine(world_view(State1), Player1, Target) end,
            AnimalInfo=case Target of {item,AnimalId}->case maps:get(AnimalId,State1#state.items,none) of
                #{animal:=_}->[yonder_animal_actions:info(world_view(State1),Player1,AnimalId,erlang:system_time(millisecond))];_->[] end;_->[] end,
            Detail=yonder_expansion:describe(world_view(State1),Player1,Target,erlang:system_time(millisecond)),
            Text= <<BaseText/binary,Detail/binary>>,
            {reply, {ok, [{log, Text} | Extra++AnimalInfo]}, State1}
    end;
do_context_act(State, Player, 2, {inv, Id}) ->
    reject_if_busy(State, Player, fun() -> drop_item_id(State, Player, Id) end);
do_context_act(State, Player, 31, {inv, Id}) ->
    drop_pile_items(State,Player,[Id]);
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
do_context_act(State,Player,5,{deck_item,_,Id}=Target)->
    reject_if_busy(State,Player,fun()->case yonder_vessel_deck:resolve(world_view(State),Player,Target) of
        {ok,Ship,_,_}->case yonder_vessel_deck:take(world_view(State),Player,Ship,Id) of
            {ok,Plan}->pack_job(commit_economy(State,Plan));{error,E}->{reply,{error,E},State} end;
        {error,E}->{reply,{error,E},State} end end);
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
queue_actor({context_act,_,A,_}) when A>=1960,A=<1975->none;
queue_actor({context_act,Id,Act,_}) when Act =/= 0, Act =/= 1, Act =/= 6, Act =/= 743, Act =/= 920 -> Id;
queue_actor({container_command,Id,Op,_,_}) when Op>0->Id;
queue_actor({container_transfer,Id,_,_,_})->Id;
queue_actor({pour_fluid,Id,_,_,_})->Id;
queue_actor({identity,_,1400,_,_,_})->none;
queue_actor({identity,Id,_,_,_,_})->Id;
queue_actor({document,Id,Op,_,_,_}) when Op>0,Op=<10;Op=:=13;Op=:=14;Op>=16,Op=<18->Id;
queue_actor({civic_context,_,A,_,_,_,_}) when A=:=2200;A=:=2235;A=:=2236;A=:=2237->none;
queue_actor({civic_context,Id,_,_,_,_,_})->Id;
queue_actor({civic,Id,Op,_,_,_}) when Op>0,Op=/=24->Id;
queue_actor({animal_command,Id,_,_,_,_})->Id;
queue_actor({forage,Id}) -> Id;
queue_actor({craft,Id}) -> Id;
queue_actor({dig,Id}) -> Id;
queue_actor({drop,Id}) -> Id;
queue_actor({drop_items,Id,_}) -> Id;
queue_actor({drop_items,Id,_,_}) -> Id;
queue_actor({drop_pile,Id,_}) -> Id;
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
                            Tool=queue_tool(Request,P,State),
                            Entry=attach_command(queue_entry(Request,Tool,P)),
                            P1=P#{action_queue=>Q++[Entry]},
                            Next=arm_queue(put_player(State,P1),Id),
                            {reply,{ok,[queue_message(action_queued,P1)]},Next}
                    end
                end)
            end;
        _->pass
    end.
queue_message(Kind,P)->{Kind,length(maps:get(action_queue,P,[])),yonder_mind:capacity(P)}.
%% Container drags name their source item explicitly. Moving the activated
%% item first must not invalidate the remaining items in the same selection.
queue_tool({container_command,_,_,_,_},_)->none;
queue_tool({container_transfer,_,_,_,_},_)->none;
queue_tool({drop_items,_,_},_)->none;
queue_tool({drop_items,_,_,_},_)->none;
queue_tool({drop_pile,_,_},_)->none;
queue_tool({forage,_},_)->none;
queue_tool({context_act,_,A,_},_) when A=:=4;A=:=1920;A>=1930,A=<1932;
        A=:=1942;A=:=1943;A>=1950,A=<1952->none;
queue_tool({context_act,_,2,{6,_,_,_,_}},_)->none;
queue_tool({context_act,_,31,{6,_,_,_,_}},_)->none;
queue_tool({context_act,_,2,{9,_,_,_,_}},_)->none;
queue_tool(_,P)->yonder_water:selection(P).
%% A tool's own Repair action needs no activated helper. Check the target
%% again when dequeuing, while keeping activation checks for other repairs.
queue_tool({context_act,_,1402,Wire}=Request,P,State)->
    Target=case yonder_context:decode_target(Wire) of
        {K,Id} when K=:=inv;K=:=item;K=:=contained->
            case yonder_player:item_by_id(P,Id) of
                {ok,I}->I;none->maps:get(Id,State#state.items,#{}) end;
        _->#{}
    end,
    case yonder_item_identity:tool_repair_skill(Target) of
        none->queue_tool(Request,P);_->none end;
queue_tool(Request,P,_State)->queue_tool(Request,P).
queue_entry(Request,Tool,P)->
    Entry=#{request=>Request,tool=>Tool},
    case {Request,yonder_player:item_by_id(P,Tool)} of
        {{context_act,_,2160,_},{ok,I}}->Entry#{repeat_material=>
            #{type=>maps:get(type,I),material=>yonder_item:material(I),dye=>maps:get(dye,I,0)}};
        _->Entry
    end.
queue_action_tool(W,P,#{tool:=Tool}=Entry)->
    case yonder_action_tool:available(W,P,Tool) of
        true->{ok,Tool};
        false->case maps:find(repeat_material,Entry) of
            {ok,Material}->case [maps:get(id,I)||I<-maps:get(inventory,P),
                    #{type=>maps:get(type,I),material=>yonder_item:material(I),dye=>maps:get(dye,I,0)}=:=Material,
                    yonder_item:damage(I)<100] of
                [Next|_]->{ok,Next};
                []->{error,iolist_to_binary([<<"The ">>,yonder:item_name(maps:get(type,Material)),
                    <<" used for this queued action is no longer in your inventory">>])}
            end;
            error->{error,<<"The tool or material is no longer available">>}
        end
    end.
%% Preflight may suspend for residency or decay commits. Bind its saved item
%% again on resume, keyed by the exact caller so unrelated UI requests still
%% inspect the player's current activation.
with_queued_tool(Request,From,State,Fun) when is_tuple(Request),tuple_size(Request)>=2->
    case maps:get(element(2,Request),State#state.players,none) of
        #{queue_running:=true,queue_selection:=#{from:=From,tool:=Tool}}=P->
            case yonder_action_tool:available(world_view(State),P,Tool) of
                false->{reply,{error,<<"The tool or material is no longer available">>},State};
                true->Previous=get({?MODULE,queue_dispatch}),put({?MODULE,queue_dispatch},true),
                    try yonder_action_tool:with(P,Tool,Fun)
                    after case Previous of undefined->erase({?MODULE,queue_dispatch});_->put({?MODULE,queue_dispatch},Previous) end end
            end;
        _->Fun()
    end;
with_queued_tool(_,_,_,Fun)->Fun().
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
                                    Result=case queue_action_tool(world_view(S1),P1,Entry) of
                                        {ok,Tool}->yonder_action_tool:with(P1,Tool,fun()->
                                            Dispatch=put_player(S1,P1#{queue_selection=>#{from=>CallFrom,tool=>Tool}}),
                                            handle_local_call(maps:get(request,Entry),CallFrom,Dispatch) end);
                                        {error,E}->{reply,{error,E},S1}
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

start_or_run(State,Player,Act,Job)->
    Allowed=yonder_locomotion:mode(Player)=:=climbing andalso rappel_handling_job(Act,Job),
    case yonder_locomotion:unstable(Player) andalso not Allowed of
        true->{reply,{error,<<"You need stable footing first">>},State};
        false->start_or_run_footing(State,Player,Act,Job)
    end.
start_or_run_footing(State, #{combat:=#{target:=Target}}, _Act, _Job) when Target=/=0 ->
    {reply,{error,<<"Disengage before starting work">>},State};
start_or_run_footing(State, Player, Act, Job) ->
    case yonder_locomotion:submerged(Player) andalso diving_land_job(Job) of
        true->{reply,{error,<<"You need stable footing first">>},State};
        false->start_or_run_ready(State,Player,Act,Job)
    end.
start_or_run_ready(State, Player, Act, Job) ->
    Duration=case Job of {identity,1402,Id,_,_}->{ok,Timing}=yonder_identity_actions:repair_timing(world_view(State),Player,Id),maps:get(total_ms,Timing);
        {craft_project,2160,T,_}->max(1,round(yonder_craft_project:duration(world_view(State),Player,T)*yonder_condition:stamina_duration_scale(Player)));
        {expansion,A,T,_} when A>=1600,A=<1621->yonder_trap:duration(world_view(State),Player,A,T);_->yonder_context:duration_ms(Act,Player) end,
    case {Duration, maps:get(busy, Player, none)} of
        {0, _} ->
            pack_job(run_job(State, Player, Job));
        {_, Busy} when Busy =/= none ->
            {reply, {error, <<"You are busy">>}, State};
        {Ms, _} ->
            start_timed(State, Player, Act, Job, Ms)
    end.

order_context_actions(Acts)->
    {Examine,Rest}=lists:partition(fun({A,_})->A=:=1 end,Acts),
    {Name,Other}=lists:partition(fun({A,_})->A=:=1400 end,Rest),
    Examine++Name++Other.

start_identity(State,P,A,Id,Tool,Text)->
    case yonder_identity_actions:validate(world_view(State),P,A,Id,Text,Tool) of
        ok when A=:=1400->pack_job(run_job(State,P,{identity,A,Id,Tool,Text}));
        ok->start_or_run(State,P,A,{identity,A,Id,Tool,Text});
        {error,E}->{reply,{error,E},State} end.

%% Intermediate commits keep the original action/sequence and progress bar.
%% Only the last checkpoint completes the durable client command.
repair_tick(State,#{id:=Id,busy:=#{job:=Job,repair:=R}=Busy}=P)->
    case maps:get(pending,R,false) orelse erlang:monotonic_time(millisecond)<maps:get(due,R) of
        true->State;
        false->case run_action_job(State,P,Job,Busy) of
            {await_economy,Raw,Pending}->
                Last=maps:get(remaining,R)=:=1,
                Plan=case Last of true->maps:merge(yonder_mind:complete(Raw),maps:with([command],Busy));false->Raw end,
                Held=put_player(Pending,P#{busy=>Busy#{repair=>R#{pending=>true}}}),
                {noreply,Next}=submit_economy(Held,Plan,#{kind=>repair,player=>Id,busy=>Busy,last=>Last}),Next;
            {error,E,S}->repair_failed(S,P,Busy,E)
        end
    end.
repair_failed(State,P,Busy,Reason)->
    {Unblocked,_}=touch_condition(State,P#{busy=>none},fun(C)->yonder_condition:set_blocked(C,false) end),
    command_job_failure(put_player(State,Unblocked),Busy,maps:get(id,P),1402,Reason).
repair_result(State,Plan,#{player:=Id,busy:=#{seq:=Seq,job:={identity,1402,Target,Tool,Text},repair:=R}=Busy,last:=Last},Result)->
    case maps:get(Id,State#state.players,none) of
        #{busy:=#{seq:=Seq,repair:=_}}=P->
            case Result of
                {error,E}->repair_failed(State,P,Busy,E);
                {ok,Msgs}->case Last of
                    true->{Unblocked,_}=touch_condition(State,P#{busy=>none},fun(C)->yonder_condition:set_blocked(C,false) end),
                        Next=put_player(State,Unblocked),
                        complete_command(State,Plan,finish_job(Next,Id,1402,0,Msgs),1);
                    false->
                        notify_owner(P,[M||M<-Msgs,element(1,M)=/=log]),
                        case maps:get(leaving,P,false) orelse maps:is_key(handoff,P) of
                            true->repair_failed(State,P,Busy,<<"Repair interrupted; completed work was saved">>);
                            false->case yonder_action_tool:with(P,maps:get(tool,Busy,Tool),fun()->
                                    yonder_identity_actions:validate(world_view(State),P,1402,Target,Text,Tool) end) of
                                {error,E}->repair_failed(State,P,Busy,E);
                                ok->Due=maps:get(due,R)+maps:get(interval,R),
                                    Ref=erlang:send_after(max(1,Due-erlang:monotonic_time(millisecond)),self(),{action_complete,Id,Seq}),
                                    put_player(State,P#{busy=>Busy#{ref=>Ref,repair=>R#{remaining=>maps:get(remaining,R)-1,due=>Due}}})
                            end
                        end
                end
            end;
        _->State %% Cancelled/disconnected while a completed increment saved.
    end.

start_timed(State, Player, Act, Job, Ms) ->
    Rate = yonder_condition:stamina_drain_rate(Act),
    {PCost, _} = touch_condition(State, Player, fun(C) ->
        yonder_condition:set_blocked(C, true, Rate)
    end),
    Seq = maps:get(action_seq, PCost, 0) + 1,
    Id = maps:get(id, PCost),
    Repair=case Job of {identity,1402,Target,_,_}->
        {ok,R}=yonder_identity_actions:repair_timing(world_view(State),Player,Target),
        R#{due=>erlang:monotonic_time(millisecond)+maps:get(interval,R)};_->none end,
    Ref = erlang:send_after(case Repair of none->Ms;_->maps:get(interval,Repair) end, self(), {action_complete, Id, Seq}),
    B0=#{seq => Seq, action_id => Act, job => Job, ref => Ref,tool=>timed_tool(State,Player,Job)},
    B1=case Repair of none->B0;_->B0#{repair=>Repair} end,
    {B,TimedPlayer}=case Job of
        {rappel_travel,_}->{B1#{rappel_started=>erlang:monotonic_time(millisecond)},PCost#{
            locomotion=>#{mode=>climbing,z=>yonder_player:z(PCost,State#state.corners,State#state.width,State#state.height),
                peak=>yonder_player:z(PCost,State#state.corners,State#state.width,State#state.height),vx=>0.0,vy=>0.0,vz=>0.0}}};
        _->{B1,PCost} end,
    PBusy = TimedPlayer#{
        busy => attach_command(B),
        action_seq => Seq
    },
    {State1, P1} = schedule_followup(State, PBusy),
    Label = case Act of 750->{ok,Bait}=yonder_fishing:bait(Player), <<"Fishing with ",(yonder_item:display_name(Bait))/binary>>;_->yonder_context:action_label(Act) end,
    MotionMessages=case Job of {rappel_travel,_}->[yonder_locomotion:message(P1)];_->[] end,
    {reply, {ok, [{action_started, Act, Ms, Label}, {player_condition, P1}]++MotionMessages}, State1}.

timed_tool(State,P,{identity,1402,Id,_,_})->
    queue_tool({context_act,maps:get(id,P),1402,{6,0,0,0,Id}},P,State);
timed_tool(_,_,{forage_tile,_,_})->none;
timed_tool(_,_,{world_prop,_,_,_})->none;
timed_tool(_,_,{surface_rotate,_,_,_})->none;
timed_tool(_,_,{dice,_,_})->none;
timed_tool(_,_,{rest,_,_,_})->none;
timed_tool(_,_,{rappel_travel,_})->none;
timed_tool(_,_,{rappel_recover,_,_})->none;
timed_tool(_,_,{vase_flowers,1950,_,_})->none;
timed_tool(_,P,_)->yonder_water:selection(P).

complete_action(State, PlayerId, Seq) ->
    case maps:get(PlayerId, State#state.players, undefined) of
        #{busy:=#{seq:=Seq,repair:=_}}=RepairPlayer->repair_tick(State,RepairPlayer);
        #{busy := #{seq := Seq, job := {consume, _}}} = Player ->
            {Msgs, State1} = finish_consume(State, Player, complete),
            notify_owner(Player, Msgs),
            State1;
        #{busy := #{seq := Seq, job := Job, action_id := Act}=OriginalBusy} = Player ->
            Busy=field_completion_state(State,Player,terrain_completion_state(State,Player,OriginalBusy)),
            case defer_terrain_completion(State,Player,Busy) of
                {wait,Waiting}->Waiting;
                Readiness->
                    %% Recovery keeps its exclusive lease until storage has
                    %% removed the line and returned the original rope.
                    PClear = case Job of
                        {rappel_recover,_,Line}->Player#{busy:=none,rappel_recovery_pending=>Line};
                        _->Player#{busy:=none} end,
                    {PUnblock, _} = touch_condition(State, PClear, fun(C) ->
                        yonder_condition:set_blocked(C, false)
                    end),
                    State1 = put_player(State, PUnblock),
                    Outcome=case Readiness of
                        {error,Error}->{error,Error,State1};
                        ready->command_job(State1,PUnblock,Job,Busy);
                        {ready,Soil}->put({?MODULE,field_action},Soil),
                            try command_job(State1,PUnblock,Job,Busy)
                            after erase({?MODULE,field_action}) end end,
                    case Outcome of
                        {await_economy,Plan,Pending} ->
                            Context=#{kind=>job,action=>Act,player=>PlayerId},
                            TerrainContext=case maps:is_key(terrain_retry,Busy) of
                                true->Context#{terrain_retry=>Busy};false->Context end,
                            RetryContext=case maps:is_key(field_retry,Busy) of
                                true->TerrainContext#{field_retry=>Busy};false->TerrainContext end,
                            {noreply,Next}=submit_economy(Pending,Plan,RetryContext),Next;
                        {ok, M, S} -> finish_job(clear_rappel_recovery(S,PlayerId),PlayerId,Act,0,M);
                        {error, Reason, S} -> command_job_failure(clear_rappel_recovery(S,PlayerId),Busy,PlayerId,Act,Reason)
                    end
            end;
        _ -> State
    end.

field_completion_state(_,_,#{field_retry:=_}=Busy)->Busy;
field_completion_state(State,Player,#{job:=Job}=Busy)->
    Managed=case field_job_target(State,Job) of
        {X,Y}->yonder_habitat:managed(X,Y);_->false end,
    case Managed of
        false->Busy;
        true->Seed=rand:export_seed_s(rand:seed_s(exsss,
            {rand:uniform(1 bsl 58),rand:uniform(1 bsl 58),rand:uniform(1 bsl 58)})),
            Busy#{field_retry=>#{session=>maps:get(session,Player),seed=>Seed},
                field_deadline=>erlang:monotonic_time(millisecond)+3000}
    end;
field_completion_state(_,_,Busy)->Busy.

field_job_target(_,{forage_tile,X,Y})->{X,Y};
field_job_target(State,{expansion,A,T,_})->case yonder_field:action(A) of
    true->yonder_field:target(world_view(State),T);false->none end;
field_job_target(_,_) ->none.

terrain_completion_state(_,_,#{terrain_retry:=_}=Busy)->Busy;
terrain_completion_state(State,Player,#{job:=Job}=Busy)->
    case terrain_job_corner(Player,Job) of
        none->Busy;
        {X,Y}=Corner->
            %% One private roll stream per completed action. Retries use the
            %% same rolls without rewinding randomness used by other players.
            Seed=rand:export_seed_s(rand:seed_s(exsss,
                {rand:uniform(1 bsl 58),rand:uniform(1 bsl 58),rand:uniform(1 bsl 58)})),
            ReadKeys=case Job of {dig_tile,Tx,Ty,_}->tile_read_pages(State,Tx,Ty);_->[] end,
            Busy#{terrain_retry=>#{corner=>Corner,session=>maps:get(session,Player),seed=>Seed,
                keys=>lists:usort(ReadKeys++yonder_map:chunks_for_corner(X,Y,State#state.width,State#state.height)),
                deadline=>erlang:monotonic_time(millisecond)+3000}}
    end.
terrain_job_corner(_,{quarry,_,_,Corner})->Corner;
terrain_job_corner(Player,{dig_tile,Tx,Ty,_})->
    yonder_map:tile_nearest_corner(maps:get(x,Player),maps:get(y,Player),Tx,Ty);
terrain_job_corner(_,_) ->none.

defer_terrain_completion(State,Player,#{terrain_retry:=Retry,seq:=Seq}=Busy)->
    #{keys:=Keys,deadline:=Deadline}=Retry,
    Waiting=lists:any(fun(K)->ets:member(yonder_replica_dirty,{self(),K}) end,Keys)
        orelse yonder_store_pg:terrain_pending(Keys) orelse not yonder_store_pg:terrain_request(Keys),
    case {Waiting,erlang:monotonic_time(millisecond)<Deadline} of
        {false,_}->ready;
        {true,false}->
            logger:warning("terrain completion residency deadline: ~p",[yonder_store_pg:terrain_blockers(Keys)]),
            {error,<<"Nearby terrain is busy; please try again">>};
        {true,true}->
            Ref=erlang:send_after(20,self(),{action_complete,maps:get(id,Player),Seq}),
            {P,_}=touch_condition(State,Player,fun(C)->yonder_condition:set_blocked(C,false) end),
            {Next,_}=schedule_followup(State,P#{busy=>Busy#{ref=>Ref}}),{wait,Next}
    end;
defer_terrain_completion(State,Player,Busy)->defer_field_completion(State,Player,Busy).

defer_field_completion(State,Player,#{job:=Job,seq:=Seq}=Busy)->
    XY=field_job_target(State,Job),
    case XY of
        {X,Y}->case yonder_habitat:managed(X,Y) of
            false->ready;
            true->Deadline=maps:get(field_deadline,Busy,erlang:monotonic_time(millisecond)+3000),
                case erlang:monotonic_time(millisecond)>=Deadline of
                    true->{error,<<"The soil is busy; please try again">>};
                    false->case yonder_ecology_cache:action({maps:get(id,Player),Seq},X,Y,erlang:system_time(second) div 60) of
                        {ready,{ok,Soil}}->{ready,Soil};
                        {ready,not_found}->ready;
                        {ready,{error,_}}->{error,<<"The soil could not be read; please try again">>};
                        _->Ref=erlang:send_after(20,self(),{action_complete,maps:get(id,Player),Seq}),
                            {P,_}=touch_condition(State,Player,fun(C)->yonder_condition:set_blocked(C,false) end),
                            {Next,_}=schedule_followup(State,P#{busy=>Busy#{ref=>Ref,field_deadline=>Deadline}}),{wait,Next}
                    end
                end
        end;
        none->ready
    end;
defer_field_completion(_,_,_)->ready.

retry_field_action(State,#{player:=Id,field_retry:=#{seq:=Seq,field_deadline:=Deadline,
    field_retry:=#{session:=Session}}=Busy})->
    case maps:get(Id,State#state.players,none) of
        #{session:=Session,action_seq:=Seq,busy:=none}=P->
            case not maps:get(leaving,P,false) andalso is_process_alive(Session) andalso
                 erlang:monotonic_time(millisecond)<Deadline of
                false->false;
                true->Ref=erlang:send_after(20,self(),{action_complete,Id,Seq}),
                    yonder_metrics:add(ecology_action_retries),
                    {true,put_player(State,P#{busy=>Busy#{ref=>Ref}})} end;
        _->false end.

retry_terrain_action(State,#{kind:=job,player:=Id,terrain_retry:=Busy},Reason)
  when Reason=:=terrain_revision_conflict;Reason=:=conflict_in_flight;Reason=:=busy->
    #{seq:=Seq,terrain_retry:=#{keys:=Keys,deadline:=Deadline,session:=Session}}=Busy,
    case maps:get(Id,State#state.players,none) of
        #{session:=Session,action_seq:=Seq,busy:=none}=P->
            case not maps:get(leaving,P,false) andalso is_process_alive(Session)
                    andalso erlang:monotonic_time(millisecond)<Deadline of
                false->false;
                true->
                    case Reason of terrain_revision_conflict->
                        [ets:insert(yonder_replica_dirty,{{self(),K},true})||K<-Keys];_->ok end,
                    Ref=erlang:send_after(20,self(),{action_complete,Id,Seq}),
                    yonder_metrics:add(terrain_action_retries),
                    {true,put_player(State,P#{busy=>Busy#{ref=>Ref}})}
            end;
        _->false
    end;
retry_terrain_action(State,#{kind:=call,from:=From,player:=Id,
        fill_retry:={Request,Now,Deadline,Keys}}=Context,Reason)
  when Reason=:=terrain_revision_conflict;Reason=:=conflict_in_flight;Reason=:=busy->
    case Reason of terrain_revision_conflict->
        [ets:insert(yonder_replica_dirty,{{self(),K},true})||K<-Keys];_->ok end,
    Next=with_command(Context,fun()->
        put({?MODULE,preflight_deadline},Deadline),
        try resumed_call(wait_preflight(Request,From,State,maps:get(Id,State#state.players),Now),From)
        after erase({?MODULE,preflight_deadline}) end
    end),{true,Next};
retry_terrain_action(_,_,_)->false.

command_job(State,Player,Job,Busy) ->
    put({?MODULE,command},maps:get(command,Busy,none)),
    SavedSeed=case Busy of
        #{terrain_retry:=#{seed:=Seed}}->
            Current=rand:export_seed(),rand:seed(Seed),Current;
        #{field_retry:=#{seed:=Seed}}->
            Current=rand:export_seed(),rand:seed(Seed),Current;
        _->none end,
    try
        Result=case Busy of
            #{terrain_retry:=#{corner:=Corner}}->
                case terrain_job_corner(Player,Job)=:=Corner of
                    true->run_action_job(State,Player,Job,Busy);
                    false->{error,<<"The selected digging corner changed">>,State} end;
            _->run_action_job(State,Player,Job,Busy) end,
        case Result of
            {await_economy,Plan,Next}->{await_economy,attach_command(Plan),Next};
            Other->Other
        end
    after erase({?MODULE,command}),case SavedSeed of
        none->ok;
        undefined->erase(rand_seed);
        _->rand:seed(SavedSeed)
    end end.
command_job_failure(StateBefore,Busy,Id,Act,Reason) ->
    State=rest_abort(StateBefore,maps:get(Id,StateBefore#state.players)),
    case maps:find(command,Busy) of
        {ok,Command}->fail_command(State,Command,#{delivery=>job,player=>Id,action=>Act,reason=>Reason});
        error->finish_job(State,Id,Act,1,[{error,Reason}])
    end.

finish_job(StateBefore,PlayerId,Act,Status,Msgs) ->
            State2=rest_abort(StateBefore,maps:get(PlayerId,StateBefore#state.players)),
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

run_action_job(State,Player,Job,#{tool:=Tool})->
    case yonder_action_tool:available(world_view(State),Player,Tool) of
        true->yonder_action_tool:with(Player,Tool,fun()->run_job(State,Player,Job) end);
        false->{error,<<"The tool or material is no longer available">>,State}
    end;
run_action_job(State,Player,Job,_)->run_job(State,Player,Job).

run_job(State,Player,Job) ->
    case yonder_locomotion:submerged(Player) andalso diving_land_job(Job) of
        true->{error,<<"You need stable footing first">>,State};
        false->try plan_job(State,Player,Job)
            catch throw:{storage_busy,_}->{error,<<"Storage busy; please try again">>,State} end
    end.

plan_job(State,Player,{rappel_recover,Target,Line})->
    case yonder_rappel_usage:recover_ready(Line,maps:get(id,Player)) of
        false->{error,<<"The rope is in use; wait for the climbers to finish">>,State};
        true->case yonder_rappel:plan(world_view(State),Player,1986,Target,
                erlang:system_time(millisecond),fun yonder_store:next_item_id/0,roll) of
            {ok,Plan}->commit_economy(State,Plan);
            {error,E}->{error,E,State} end
    end;
plan_job(State,Player,{rappel_travel,Travel})->
    %% The timed action and motion clock share the same route and duration.
    %% Snap only the final substep before ending the normal progress bar.
    try yonder_rappel:step(rappel_view(State),Player#{busy=>#{}},
            Travel,maps:get(duration,Travel)) of
        Moved->Id=maps:get(id,Player),NextP=Moved#{busy=>none},
            S0=put_player(State,NextP),
            S1=S0#state{aoi=yonder_aoi:move(S0#state.aoi,Id,maps:get(x,Player),maps:get(y,Player),maps:get(x,NextP),maps:get(y,NextP)),
                dirty_poses=(S0#state.dirty_poses)#{Id=>true}},
            S2=case yonder_map:chunk_of(maps:get(x,Player),maps:get(y,Player))=:=yonder_map:chunk_of(maps:get(x,NextP),maps:get(y,NextP)) of
                true->S1;false->refresh_chunks(S1,Id) end,
            Msg={player_moved,Id,maps:get(x,NextP),maps:get(y,NextP),maps:get(z,maps:get(locomotion,NextP)),maps:get(yaw,NextP)},
            commit_economy(S2,yonder_economy:plan(NextP,NextP,[Msg,{log,<<"You reach the end of the rappel line.">>}]))
    catch throw:{expansion,E}->{error,E,State} end;
plan_job(State,Player,{world_prop,Module,T,Signature})->
    case Module:plan(world_view(State),Player,T,Signature,erlang:system_time(millisecond)) of
        {ok,Plan}->commit_economy(State,Plan);{error,E}->{error,E,State}
    end;
plan_job(State,Player,{vase_flowers,A,T,Signature})->
    case yonder_vase:plan(world_view(State),Player,A,T,Signature,erlang:system_time(millisecond)) of
        {ok,Plan}->commit_economy(State,Plan);{error,E}->{error,E,State}
    end;
plan_job(State,Player,{draw_water,T,Signature})->
    case yonder_serving:draw_plan(world_view(State),Player,T,Signature,erlang:system_time(millisecond),fun yonder_store:next_item_id/0) of
        {ok,Plan}->commit_economy(State,Plan);{error,E}->{error,E,State}
    end;
plan_job(State,Player,{surface_rotate,A,T,Signature})->
    case yonder_surface:rotation_plan(world_view(State),Player,A,T,Signature,erlang:system_time(millisecond)) of
        {ok,Plan}->commit_economy(State,Plan);{error,E}->{error,E,State}
    end;
plan_job(State,Player,{dice,T,Signature})->
    W=world_view(State),
    case yonder_dice:signature(W,Player,T) of
        {ok,Signature}->case yonder_expansion:plan(W,Player,1920,T,erlang:system_time(millisecond),
                fun()->error(unexpected_dice_allocation) end,roll) of
            {ok,Plan}->commit_economy(State,Plan);{error,E}->{error,E,State} end;
        {ok,_}->{error,<<"The die moved or another roll changed it">>,State};
        {error,E}->{error,E,State}
    end;
plan_job(State,Player,{rest,A,T,Signature})->rest_plan(State,Player,A,T,Signature);
plan_job(State,Player,{identity,A,Id,Tool,Text})->
    W=world_view(State),
    case yonder_identity_actions:validate(W,Player,A,Id,Text,Tool) of
        {error,E}->{error,E,State};
        ok->case yonder_identity_actions:plan(W,Player,A,Id,Text,erlang:system_time(millisecond),roll) of
            {error,E}->{error,E,State};
            {ok,Plan}->commit_economy(State,Plan) end end;
plan_job(State,Player,{lock,A,T,Tool,LockId})->
    W=world_view(State),
    case yonder_water:selection(Player)=:=Tool andalso yonder_lock:target_lock(W,Player,T)=:=LockId of
        false->{error,<<"The activated item or fitted lock changed">>,State};
        true->case yonder_lock:plan(W,Player,A,T,erlang:system_time(millisecond),fun yonder_store:next_item_id/0,roll) of
            {ok,Plan}->commit_economy(State,Plan);{error,E}->{error,E,State} end end;
plan_job(State,Player,{civic_context,A,Wire,Arg,Aux,Text,Tool})->
    case yonder_water:selection(Player)=:=Tool of
        false->{error,<<"The activated item changed">>,State};
        true->case civic_context_plan(State,Player,A,Wire,Arg,Aux,Text) of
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
plan_job(State,Player,{quarry,{tile,Tx,Ty}=Target,Tool,Corner})->
    Current=yonder_map:tile_nearest_corner(maps:get(x,Player),maps:get(y,Player),Tx,Ty),
    case {yonder_player:selected_item(Player),Current} of
        {{ok,#{id:=Tool}},Corner}->
            case yonder_quarry:plan(world_view(State),Player,Target,erlang:system_time(millisecond),fun yonder_store:next_item_id/0) of
                {ok,Plan}->commit_economy(State,Plan);{error,E}->{error,E,State} end;
        {{ok,#{id:=Tool}},_}->{error,<<"The selected quarry corner changed">>,State};
        _->{error,<<"The activated tool changed">>,State}
    end;
plan_job(State,Player,{mining,Act,Target,Tool}) ->
    Selected=case yonder_player:selected_item(Player) of {ok,I}->maps:get(id,I);_->none end,
    case Selected=:=Tool of false->{error,<<"The activated tool changed">>,State};true->
        case yonder_mining:plan(world_view(State),Player,Act,Target,erlang:system_time(millisecond),fun yonder_store:next_item_id/0) of
            {ok,Plan}->commit_economy(State,Plan);{error,E}->{error,E,State} end end;
plan_job(State,Player,{craft_project,2160,Target,Signature}) ->
    W=world_view(State),
    case yonder_craft_project:validate_signature(W,Player,Target,Signature) of
        {error,E}->{error,E,State};
        ok->case yonder_expansion:plan(W,Player,2160,Target,erlang:system_time(millisecond),fun yonder_store:next_item_id/0,roll) of
            {ok,Plan}->commit_economy(State,Plan);
            {error,E}->{error,E,State}
        end
    end;
plan_job(State,Player,{improvement,2161,Target,Signature}) ->
    W=world_view(State),
    case yonder_improvement:validate_signature(W,Player,Target,Signature) of
        {error,E}->{error,E,State};
        ok->case yonder_expansion:plan(W,Player,2161,Target,erlang:system_time(millisecond),fun yonder_store:next_item_id/0,roll) of
            {ok,Plan}->commit_economy(State,Plan);
            {error,E}->{error,E,State}
        end
    end;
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
                    Face = yonder_habitat:surface(world_view(State),Tx,Ty),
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
    Surface=yonder_habitat:surface(world_view(State),Tx,Ty),
    %% Generated habitats reserve their recovery atomically with the outcome.
    %% Failed/cancelled actions (including wet salt crust) must not exhaust them.
    Exhaust=case yonder_habitat:managed(Tx,Ty) of
        true->0;
        false->case yonder_habitat:forageable(Surface) of
            true->yonder_habitat:recovery(Surface)*60000;
            false->yonder_context:exhaust_ms() end end,
    case Exhaust of
        Ms when is_integer(Ms), Ms > 0 ->
            Until = erlang:system_time(millisecond)+Ms,
            Old = maps:get({Tx,Ty},State#state.forage_until,none),
            Plan = (yonder_economy:plan(Player,Player,[]))#{cooldowns=>[{{Tx,Ty},Old,Until}]},
            commit_economy(State,Plan);
        _ -> {ok,[],State}
    end.

finish_forage_tile(State, Player, Tx, Ty) ->
    Face = yonder_habitat:surface(world_view(State),Tx,Ty),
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
            Now = erlang:system_time(millisecond),
            %% Roll and allocate each find before submitting one durable plan.
            %% Bonus items share the action's skill gain and habitat recovery.
            Rolls = [forage_item(Face,Tx,Ty,Skill,Skills0,Now) || _<-lists:seq(1,forage_count(Skill))],
            Items = [I || I<-Rolls,I=/=empty],
            P1 = lists:foldl(fun(I,P)->yonder_player:add_item(P,I) end,P0,Items),
            Messages = case Items of
                [] -> [{skills,P1},{log,<<"You find nothing.">>}];
                _ -> [{inventory,P1},{skills,P1}]++[{log,forage_log(I)} || I<-Items]
            end,
            Plan = yonder_economy:plan(Player,P1,Messages),
            commit_economy(State,yonder_habitat:attach(Plan,Tx,Ty,Face,Now))
    end.

forage_count(Skill) -> 1+trunc(max(0.0,min(100.0,Skill))/10).

forage_item(Face,Tx,Ty,Skill,Skills,Now) ->
    case yonder_habitat:regional_forage(yonder_expansion:forage(Face,Skill),Tx,Ty) of
        empty -> empty;
        Type ->
            Ql = yonder_craft:roll_quality(Skill),
            ItemId = yonder_store:next_item_id(),
            case Type of
                garden_seed -> yonder_gardening:forage(ItemId,maps:get(gardening,Skills,1.0),Ql,Now);
                _ -> yonder_item:new(ItemId,Type,Ql,yonder_item:roll_weight(Type))
            end
    end.

forage_log(Item) ->
    iolist_to_binary(io_lib:format("You forage a ~s, QL ~.1f, ~.2f kg",
        [yonder_item:display_name(Item),maps:get(quality,Item),yonder_item:weight(Item)])).

%% Rope movement only needs resident surface collision and its own item. The
%% general action view also projects vessel passengers by scanning items, so it
%% must not be built on every climber's movement step.
rappel_view(State)->
    #{corners=>State#state.corners,walls=>State#state.walls,
      expansion_walls=>State#state.expansion_walls,locked_doors=>State#state.locked_doors,
      items=>State#state.items,trees=>State#state.trees,tree_at=>State#state.tree_at,
      width=>State#state.width,height=>State#state.height}.

world_view(State) ->
    #{
        corners => State#state.corners,
        climate => State#state.climate,
        walls => State#state.walls,
        locked_doors => State#state.locked_doors,
        pile_index=>pile_index(State),
        items_by_chunk=>State#state.items_by_chunk,expansion_walls=>State#state.expansion_walls,
        trap_index=>State#state.trap_index,
        trap_players=>fun(X,Y)->yonder_router:nearby(X,Y,State#state.width,State#state.height,1.0) end,
        stored_items=>State#state.items,
        items => yonder_vessel_animals:project(maps:merge(State#state.items,State#state.vessel_live)), mine_tiles=>State#state.mine_tiles,
        trees => State#state.trees,
        tree_at => State#state.tree_at,
        players => State#state.players,
        width => State#state.width,
        height => State#state.height,
        spawn => {State#state.spawn_x,State#state.spawn_y},
        forage_until => State#state.forage_until,
        field_action => get({?MODULE,field_action})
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

drop_pile_items(State,Player,Ids)->
    reject_if_busy(State,Player,fun()->
        case yonder_drop:plan(world_view(State),Player,Ids,drop_pose(State,Player),
                decay_now(),fun yonder_store:next_item_id/0,pile) of
            {ok,Plan}->pack_job(commit_economy(State,Plan));
            {error,E}->{reply,{error,E},State}
        end
    end).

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
spawn_ordinary_drop(State, Player, #{type:=handcart}=Item) ->
    {X0,Y0}=yonder_cart:pose(maps:get(x,Player),maps:get(y,Player),maps:get(yaw,Player,0.0)),
    {X,Y}=yonder_map:clamp_pos(X0,Y0,State#state.width,State#state.height),
    commit_transfer(State,yonder_transfer:drop(Player,maps:get(id,Item),{floor(X),floor(Y),X-floor(X),Y-floor(Y)}),[]);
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
    do_fill_drop(State,Player,Item,{Cx,Cy}).
do_fill_drop(State,Player,Item,{Cx,Cy}) ->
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
                    Deadline=case get({?MODULE,preflight_deadline}) of
                        undefined->erlang:monotonic_time(millisecond)+3000;D->D end,
                    Retry={fill_retry,maps:get(id,Player),Id,{Cx,Cy}},
                    Keys=yonder_map:chunks_for_corner(Cx,Cy,State#state.width,State#state.height),
                    pack_job(commit_economy(State,Plan#{fill_retry=>{Retry,decay_now(),Deadline,Keys}}))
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
                    Knife = yonder_item_identity:crafted(yonder_item:new(
                        yonder_store:next_item_id(), crude_knife, KnifeQl
                    ),Player,erlang:system_time(millisecond)),
                    P2 = yonder_player:add_item(P1, Knife),
                    {ok, WearText, P3} = yonder_player:apply_wear_id(P2, ToolId, ?KNAP_DAMAGE),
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
            Item = yonder_item_identity:crafted(yonder_item:new(
                yonder_store:next_item_id(),
                Type,
                maps:get(quality, Product),
                maps:get(weight, Product),
                maps:get(material, Product, yonder_item:default_material(Type))
            ),Player,erlang:system_time(millisecond)),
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
    yonder_player:apply_wear_id(Player, ToolId, maps:get(tool_wear, Recipe, 0));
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

apply_chop_tree(State, Player, OldTree, ToolId) ->
    %% Background lateness must not reduce a player's timber yield. Settle only
    %% this tree's independent age, retaining its stored preimage for the same
    %% atomic revision check as damage, output and tool wear.
    Tree=yonder_ecology_trees:mature(OldTree,erlang:system_time(millisecond)),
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
    {ok, WearText, P2} = yonder_player:apply_wear_id(P1, ToolId, ?CHOP_WEAR),
    {NewTree,Ground,Events,Text} = case {Kind, maps:get(damage,Tree1) >= 100} of
        {stump,true} -> {gone,[],[],<<"You destroy the stump.">>};
        {tree,true} -> fell_outcome(Tree1,ToolQl,Skill);
        {stump,false} -> {Tree1,[],[],<<"You chop the stump.">>};
        {tree,false} -> {Tree1,[],[],<<"You chop the pine tree.">>}
    end,
    Plan = yonder_economy:plan(Player,P2,
        [{inventory,P2},{skills,P2},{log,join_log(Text,WearText)}]),
    commit_economy(State,Plan#{trees=>[{OldTree,NewTree}],ground=>Ground,events=>Events,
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
    {ok, WearText, P2} = yonder_player:apply_wear_id(P1, ToolId, ?CHOP_WEAR),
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

%% Delivery is revision-fenced against a bounded fresh read. Retain ordinary
%% tree events and resident collision indices, with no terrain invalidation or
%% stream restart. Each region publishes only to its own current subscribers.
apply_ecology_tree(State,Key,#{id:=Id,deleted:=Deleted,payload:=Payload},Resident)->
    Tree=yonder_tree_payload:decode(Payload),Tx=maps:get(tile_x,Tree),Ty=maps:get(tile_y,Tree),
    Msg=case Deleted of true->{tree_removed,Id};false->{tree_spawned,Tree} end,
    Pids=yonder_router:local_subscribers(Key),yonder_session:push_many(Pids,Msg),
    yonder_metrics:add(ecology_tree_emitted_bytes,length(Pids)*byte_size(yonder_proto:encode(Msg))),
    case Resident of
        false->State;
        true->case Deleted of
            true->State#state{trees=maps:remove(Id,State#state.trees),
                trees_by_chunk=drop_tree_index(State#state.trees_by_chunk,Id,Tree),
                tree_at=case maps:get({Tx,Ty},State#state.tree_at,none) of Id->maps:remove({Tx,Ty},State#state.tree_at);_->State#state.tree_at end};
            false->State#state{trees=(State#state.trees)#{Id=>Tree},
                trees_by_chunk=add_tree_index(State#state.trees_by_chunk,Id,Tree),
                tree_at=(State#state.tree_at)#{{Tx,Ty}=>Id}}
        end
    end.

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
    {NewH, _NewMat, ItemType, DugCorners} =
        yonder_map:apply_dig(State#state.corners, Cx, Cy),
    {_,_,RockH}=yonder_terrain:get({Cx,Cy},DugCorners),
    Corners=case NewH=:=RockH of
        true->Geology=yonder_habitat:geology(min(Cx,State#state.width-1),min(Cy,State#state.height-1)),
            yonder_terrain:put({Cx,Cy},{NewH,Geology,RockH},DugCorners);
        false->DugCorners end,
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
    {ok, WearText, P3} = yonder_player:apply_wear_id(P2, ToolId, ?DIG_WEAR),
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
    Items = [scene_item(State,I)||I<-maps:values(yonder_pile_index:chunk(pile_index(State),Chunk))],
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

terrain_loaded(Message,State)->
    case yonder_store_pg:terrain_message(Message) of
        {loaded,X,Y,Chunk}->
            Age=State#state.terrain_clock+1,
            Loaded = State#state{corners=yonder_terrain:install(State#state.corners,X,Y,Chunk),terrain_clock=Age,
                terrain_age=gb_trees:insert(Age,{X,Y},gb_trees:from_orddict(
                    [{A,K}||{A,K}<-gb_trees:to_list(State#state.terrain_age),K=/={X,Y}]))},
            refresh_terrain_chunk_players(Loaded,{X,Y});
        _->State
    end.

motion_near(State,P)->
    Speed=yonder_locomotion:speed_scale(P),
    case maps:get(ship_id,P,0)=:=0 andalso maps:get(mine_cell,P,0)=:=0 andalso
            2*1.1*max(yonder_condition:cfg(max_move_speed),yonder_condition:cfg(exhausted_move_speed))*Speed=<60 andalso
            yonder_locomotion:cfg(climb_speed)*Speed=<60 of
        true->yonder_motion:resident_chunks(maps:get(x,P),maps:get(y,P),State#state.width,State#state.height);
        false->terrain_near(State,P)
    end.

terrain_near(State,P) ->
    {Cx,Cy}=yonder_map:chunk_of(maps:get(x,P),maps:get(y,P)),
    [{X,Y} || X<-lists:seq(max(0,Cx-1),min((State#state.width-1) div 32,Cx+1)),
        Y<-lists:seq(max(0,Cy-1),min((State#state.height-1) div 32,Cy+1))].
%% Retain movement's authoritative footprint for idle surface actors under
%% pressure. Pinning nine pages per actor alone exhausts the shared terrain
%% budget in a dispersed world, leaving no room for joins or stream reads.
%% Work and large construction keep their previous halo: house extensions
%% inspect the whole plan, and shore-side vessel placement inspects the hull.
terrain_player_pins(State,P)->
    Command=case State#state.commands of
        #{active:=_,queries:=_}=Commands->yonder_commands:pending_actor(Commands,maps:get(id,P,none));
        _->false end,
    Wide=maps:get(busy,P,none)=/=none orelse maps:get(action_queue,P,[])=/=[] orelse
        maps:get(leaving,P,false) orelse maps:get(pending_death,P,false) orelse
        maps:get(target,maps:get(combat,P,#{}),0)=/=0 orelse Command orelse
        terrain_building_tool(P) orelse terrain_structure_near(State,P),
    case Wide of true->terrain_near(State,P);false->motion_near(State,P) end.
terrain_building_tool(P)->
    maps:is_key(vessel_preview,P) orelse case yonder_player:selected_item(P) of
        {ok,#{type:=T}}->lists:member(T,[mallet,metal_hammer,keel,stem_piece]) orelse yonder_vessel:is_vessel(T);
        _->false
    end.
terrain_structure_near(State,P)->
    lists:any(fun(Key)->lists:any(fun(Id)->
        case maps:get(Id,State#state.items,none) of
            #{tiles:=[_|_]}->true;
            #{vessel:=_}->true;
            _->false
        end
    end,maps:keys(maps:get(Key,State#state.items_by_chunk,#{}))) end,terrain_near(State,P)).
terrain_interest(State,P)->terrain_seams(State,yonder_map:interest_chunks(maps:get(x,P),maps:get(y,P),State#state.width,State#state.height)).
terrain_seams(State,Chunks)->lists:usort([{X+Dx,Y+Dy} || {X,Y}<-Chunks,Dx<-[0,1],Dy<-[0,1],
    (X+Dx)*32<State#state.width,(Y+Dy)*32<State#state.height]).
terrain_tick(State) ->
    Wait=State#state.terrain_waiting,
    Keys=lists:sort(maps:keys(Wait)),
    {Before,After}=lists:splitwith(fun(K)->K=<State#state.terrain_wait_cursor end,Keys),
    {Next,_}=work_slice(After++Before,State,fun(User,Acc)->
        {Context,Base}=maps:get(User,Wait),
        St=Acc#state{terrain_wait_cursor=User,terrain_waiting=maps:remove(User,Acc#state.terrain_waiting)},
        case is_process_alive(maps:get(session,Context)) andalso erlang:monotonic_time(millisecond)<maps:get(deadline,Context) of
            true->wait_join_terrain(St,Context,Base); false->reject_join(St,Context)
        end
    end,2,erlang:monotonic_time(microsecond)+2000),
    #{pages:=Pages,pending:=Pending,limit:=Limit}=yonder_store_pg:terrain_status(),
    case yonder_router:pressure(terrain) orelse yonder_ecology_cache:pressure()
            orelse Pages+Pending>=Limit-8 of
        true->
            {SpawnX,SpawnY}=yonder_civic_service:spawn_position({State#state.spawn_x,State#state.spawn_y}),Spawn=#{x=>SpawnX,y=>SpawnY},
            Active=lists:append([terrain_player_pins(Next,P) || P<-maps:values(Next#state.players)]),
            Joining=lists:append([case maps:get(mode,C) of immediate->terrain_interest(Next,P); staged->motion_near(Next,P) end ||
                {C,P}<-maps:values(maps:merge(Next#state.terrain_waiting,Next#state.joining_pins))]),
            Streaming=terrain_seams(Next,yonder_streams:resident_chunks(Next#state.streams)),
            Pins=maps:from_keys(terrain_near(Next,Spawn)++Active++Joining++Streaming++animal_residency_keys(Next),true),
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

object_loaded(Message,Original)->
    case yonder_store_pg:object_message(Message) of
        {loaded,Key,{Trees,Walls,Items,Buried,Cool},Replacing}->
            %% Keep the structural indexes until the complete replacement is
            %% installed, then compare old/new metadata once. No callback can
            %% observe the intermediate page removal.
            State=case Replacing of true->remove_object_chunk_raw(Original,Key);false->Original end,
            Added=maps:map(fun(_,#{until_ms:=U})->U end,Cool),
            maps:foreach(fun(K,U)->yonder_expiry:replace(State#state.forage_expiry,K,maps:get(K,State#state.forage_until,0),U) end,Added),
            Forage=maps:merge(State#state.forage_until,Added),Clock=State#state.object_clock+1,
            LoadedState=State#state{trees=maps:merge(State#state.trees,Trees),walls=maps:merge(State#state.walls,Walls),
                mine_tiles=maps:fold(fun(_,I,A)->yonder_mining:index_put(A,I) end,State#state.mine_tiles,Items),
                pile_index=maps:fold(fun(Id,I,A)->yonder_pile_index:replace(A,maps:get(Id,State#state.items,#{}),I) end,pile_index(State),Items),
                items=maps:merge(State#state.items,Items),buried=maps:merge(State#state.buried,Buried),
                trees_by_chunk=maps:fold(fun(I,T,A)->add_tree_index(A,I,T) end,State#state.trees_by_chunk,Trees),
                items_by_chunk=maps:fold(fun(I,T,A)->replace_item_index(A,State#state.items,I,T) end,State#state.items_by_chunk,Items),
                walls_by_chunk=maps:fold(fun(E,V,A)->add_wall_index(A,E,V,State#state.width,State#state.height) end,State#state.walls_by_chunk,Walls),
                tree_at=maps:merge(State#state.tree_at,yonder_map:index_trees_by_tile(Trees)),
                forage_until=Forage,
                object_age=gb_trees:insert(Clock,Key,gb_trees:from_orddict([{Age,K}||{Age,K}<-gb_trees:to_list(State#state.object_age),K=/=Key])),object_clock=Clock},
            Changed=lists:usort(maps:keys(Items)++maps:keys(maps:get(Key,Original#state.items_by_chunk,#{}))),
            Indexed=refresh_structure_indices(LoadedState,Original#state.items,Changed),
            refresh_changed_ground_containers(refresh_lock_players(vessel_hydrate(Indexed,Items)),State,[{put,I}||I<-maps:values(Items)]);
        _->Original
    end.
object_tick(State)->
    yonder_store_pg:refresh_stale_objects(),
    #{bytes:=Bytes,pending:=Pending,limit:=Limit}=yonder_store_pg:object_status(),
    #{pending:=Commits}=yonder_store_pg:commit_status(),
    case (yonder_router:pressure(objects) orelse Bytes+Pending*41943040>=Limit-83886080) andalso Commits=:=0 of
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
            evict_objects(State,maps:from_keys(terrain_near(State,Spawn)++Active++Joining++Streaming++animal_residency_keys(State),true),2)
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
    yonder_store_pg:forget_objects(Key),remove_object_chunk(State,Key).
remove_object_chunk(State,Key)->
    Dropped=remove_object_chunk_raw(State,Key),
    refresh_structure_indices(Dropped,State#state.items,maps:keys(maps:get(Key,State#state.items_by_chunk,#{}))).
remove_object_chunk_raw(State,Key)->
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
    Dropped=State#state{pile_index=lists:foldl(fun(Id,A)->yonder_pile_index:replace(A,maps:get(Id,State#state.items),#{}) end,pile_index(State),ItemIds),vessel_live=maps:without(ItemIds,State#state.vessel_live),mine_tiles=lists:foldl(fun(Id,A)->yonder_mining:index_remove(A,maps:get(Id,State#state.items)) end,State#state.mine_tiles,ItemIds),trees=maps:without(TreeIds,State#state.trees),items=maps:without(ItemIds,State#state.items),
                        walls=maps:without(WallKeys,State#state.walls),buried=maps:without(Tiles,State#state.buried),
                        trees_by_chunk=maps:remove(Key,State#state.trees_by_chunk),items_by_chunk=maps:remove(Key,State#state.items_by_chunk),
                        walls_by_chunk=WallIndex,tree_at=TreeAt,forage_until=maps:without(CoolKeys,State#state.forage_until)},
    Dropped.

refresh_replicas(State)->
    lists:foldl(fun(Key,Acc)->
        case yonder_store_pg:replica_pending(Key) of
            true->retain_replica_notice(Key),Acc;
            false->refresh_replica(Key,Acc)
        end
    end,State,yonder_router:invalidations()).

tile_read_pages(State,X,Y)->lists:usort([{min(Tx,State#state.width-1) div 32,
    min(Ty,State#state.height-1) div 32}||Tx<-[X,X+1],Ty<-[Y,Y+1]]).
refresh_replica(Key,State)->
    case yonder_store_pg:invalidate_replica(Key) of
        ok->refresh_replica_ready(Key,State);
        {error,_}->retain_replica_notice(Key),State end.
retain_replica_notice(Key)->yonder_router:retain_invalidation(Key).
%% Animal/object edits do not invalidate collision terrain or cancel terrain
%% reads. Continuous motion across a seam must not starve player movement.
refresh_replica_ready({cache_invalidated,Key},State)->refresh_replica_ready(Key,State);
refresh_replica_ready({cache_invalidated,Key,_Revision},State)->refresh_replica_ready(Key,State);
refresh_replica_ready({cooldowns,_,_},State)->State;
refresh_replica_ready({loose_objects,X,Y},State)->yonder_store_pg:request_objects({X,Y}),State;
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
refresh_replica_ready({X,Y},State)->
    %% Committed corner deltas already reached all subscribers. Keep complete
    %% client chunks and the charged server height page while its read runs.
    Affected=[{X+Dx,Y+Dy} || Dx<-[-1,0],Dy<-[-1,0],X+Dx>=0,Y+Dy>=0],
    Cache=lists:foldl(fun(K,C)->yonder_cache:invalidate(C,K) end,State#state.terrain_cache,Affected),
    kick_stream(State#state{terrain_cache=Cache,
        streams=yonder_streams:refresh_pending_terrain(State#state.streams,Affected)}).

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

send_ecology_snapshot(Sid,X,Y,R,Surface)->
    Packet= <<1,0,R:64/little,Surface/binary>>,
    yonder_session:push(Sid,{ecology,X,Y,Packet}).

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
                            Environment=case terrain_stream_ready(Next,C) of
                                true->yonder_environment_cache:snapshot(C);false->pending end,
                            case Environment of
                                {ready,EnvironmentSnapshot}->
                                    Epoch=erlang:unique_integer([positive,monotonic]),
                                    {Cx,Cy}=C,{Ox,Oy,Tw,Th}=yonder_map:chunk_rect(Cx,Cy,Next#state.width,Next#state.height),
                                    {Packed,Cache}=packed_chunk(Next,C,Ox,Oy,Tw,Th),
                                    yonder_session:push(Sid,{chunk_begin,Epoch,#{x=>Cx,y=>Cy,tw=>Tw,th=>Th,corners=>Packed,
                                        habitat=>yonder_terrain:habitat_page(Next#state.corners,Cx,Cy),walls=>[],items=>[],trees=>[]}}),
                                    yonder_environment_cache:send_snapshot(Sid,C,EnvironmentSnapshot),
                                    case yonder_ecology_cache:peek(C) of
                                        {ER,ES}->send_ecology_snapshot(Sid,Cx,Cy,ER,ES);_->ok end,
                                    Next#state{terrain_cache=Cache,streams=yonder_streams:continue_chunk(Streams,Id,C,Epoch,yonder_store_pg:stream_revision(C),0)};
                                pending->
                                    yonder_metrics:add(stream_waiting_for_residency),
                                    Player=maps:get(Id,Next#state.players),
                                    Jobs=yonder_streams:update(Streams,Id,prioritise_chunks(sets:to_list(maps:get(chunks,Player)),
                                        {maps:get(x,Player),maps:get(y,Player)}),[C]),
                                    erlang:send_after(2,self(),stream_chunk),Next#state{streams=Jobs,stream_running=true}
                            end;
                        {tree_page,C,After}->stream_trees(Next,Id,Sid,C,After);
                        {page,C,Epoch,Revision,Offset,After}->stream_objects(Next,Id,Sid,C,Epoch,Revision,Offset,After);
                        distant -> stream_distant(Next,Id,Sid,0);
                        {distant,Offset} -> stream_distant(Next,Id,Sid,Offset)
                    end,
                    yonder_metrics:observe(stream_chunk,erlang:monotonic_time(microsecond)-Started),
                    kick_stream(Result)
            end
    end.
terrain_stream_ready(State,Chunk)->
    Keys=terrain_seams(State,[Chunk]),
    %% A pending invalidation can precede its asynchronous page refresh.
    %% Starting a stale snapshot after the corner delta would undo that delta.
    not lists:any(fun(K)->ets:member(yonder_replica_dirty,{self(),K}) orelse object_replica_dirty(K) end,Keys)
        andalso yonder_store_pg:terrain_request(Keys).
object_replica_dirty({X,Y})->
    ets:member(yonder_replica_dirty,{self(),{objects,X,Y}}) orelse
        ets:member(yonder_replica_dirty,{self(),{animal_objects,X,Y}}) orelse
        ets:member(yonder_replica_dirty,{self(),{loose_objects,X,Y}}).

%% Recovery of ecological additions/maturation uses ordinary identity-based
%% tree events. It neither clears client terrain nor restarts object streams.
stream_trees(State,Id,Sid,Chunk,After)->
    case yonder_store_pg:objects_loaded(Chunk) of
        false->yonder_store_pg:request_objects(Chunk),
            erlang:send_after(2,self(),stream_chunk),
            State#state{stream_running=true,streams=yonder_streams:continue_trees(State#state.streams,Id,Chunk,After)};
        true->
            Keys=lists:sort(maps:keys(maps:get(Chunk,State#state.trees_by_chunk,#{}))),
            Remaining=[K||K<-Keys,After=:=none orelse K>After],Page=lists:sublist(Remaining,64),
            [yonder_session:push(Sid,{tree_spawned,maps:get(K,State#state.trees)})||K<-Page],
            yonder_metrics:add(ecology_tree_recovery_events,length(Page)),
            case length(Remaining)>64 of
                true->State#state{streams=yonder_streams:continue_trees(State#state.streams,Id,Chunk,lists:last(Page))};
                false->State end
    end.

stream_objects(State,Id,Sid,Chunk,Epoch,Revision,Offset,After)->
    %% Animal-only replica refreshes may retire the object bundle, but do not
    %% invalidate stationary scenery or its cursor. Wait without clearing the client.
    case not object_replica_dirty(Chunk) andalso yonder_store_pg:objects_loaded(Chunk) of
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
            SceneItems=yonder_pile_index:chunk(pile_index(State),Chunk),
            Items=[{item,I} || I<-lists:sort(maps:keys(SceneItems))],
            Trees=[{tree,I} || I<-lists:sort(maps:keys(maps:get(Chunk,State#state.trees_by_chunk,#{})))],
            {Page,Last,NextKey}=stream_object_page(Walls,Items,Trees,After),
            %% Cleanup is best effort, not a prerequisite for reading scenery.
            %% An expired corpse can legitimately contain more than the decay
            %% transaction's 64-row budget. Retrying that error here forever
            %% blocks this page and every neighbouring chunk behind it.
            %% Publish committed state; successful cleanup sends ordered deltas
            %% and invalidates unfinished pages when its commit is applied.
            Decays=[settle_stream_item(maps:get(I,SceneItems)) || {item,I}<-Page,not maps:is_key(pile_count,maps:get(I,SceneItems))],
            yonder_metrics:add(stream_cleanup_deferred,length([E || E={error,_}<-Decays])),
            Msg=#{x=>X,y=>Y,walls=>[{E,V} || {wall,E,V}<-Page],items=>[scene_item(State,maps:get(I,SceneItems)) || {item,I}<-Page],trees=>[maps:get(I,State#state.trees) || {tree,I}<-Page]},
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

broadcast_object(State,_,{item_spawned,I}) ->
    broadcast_chunks(State,yonder_expansion_storage:chunks(I),{item_spawned,scene_item(State,I)});
broadcast_object(State,{Tx,Ty},Msg) ->
    broadcast_chunks(State,[yonder_map:chunk_of(Tx,Ty)],Msg).
broadcast_chunks(_State,Chunks,Msg) ->
    yonder_session:push_many(yonder_router:subscribers(Chunks),Msg).

scene_item(State,#{mining:=_}=I)->
    yonder_mining:project_faces(#{width=>State#state.width,height=>State#state.height,
        spawn=>{State#state.spawn_x,State#state.spawn_y},items=>State#state.items,mine_tiles=>State#state.mine_tiles},I);
scene_item(_,I)->I.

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

nearby_player_snapshot(State,#{x:=X,y:=Y}=Player)->
    %% Keep the validated public maps from this observation. A second lookup
    %% can return none after a peer leaves or changes region ownership.
    Players=[P || P<-yonder_router:nearby(X,Y,State#state.width,State#state.height),
        players_reachable(State,Player,P)],
    {sets:from_list([maps:get(id,P)||P<-Players],[{version,2}]),snapshot(State,Players)}.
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
    case maps:get(mine_cell,Player,0)=:=0 andalso maps:get(ship_id,Player,0)=:=0 of
        true->yonder_environment_cache:load_player(Player,maps:get(x,Player),maps:get(y,Player));false->ok end,
    Swimming = maps:get(ship_id,Player,0)=:=0 andalso yonder_locomotion:mode(Player)=/=falling andalso maps:get(mine_cell,Player,0)=:=0 andalso yonder_map:swimming(
        State#state.corners,
        maps:get(x, Player, 0.0),
        maps:get(y, Player, 0.0),
        State#state.width,
        State#state.height
    ),
    Moving = case Swimming of true->maps:get(swimming_moving,Player,false);false->maps:get(moving,Player,false) end =:= true,
    PX=maps:get(x,Player),PY=maps:get(y,Player),
    Chunks=lists:usort([{max(0,floor(PX+DX)) div 32,max(0,floor(PY+DY)) div 32}||DX<-[-2,0,2],DY<-[-2,0,2]]),
    NearbyIds=lists:usort(lists:append([maps:keys(maps:get(K,State#state.items_by_chunk,#{}))||K<-Chunks])),
    ThermalIds=case maps:get(ship_id,Player,0) of 0->NearbyIds;ShipId->lists:usort([ShipId|NearbyIds]) end,
    Nearby=[I||Id<-ThermalIds,I<-[maps:get(Id,State#state.vessel_live,maps:get(Id,State#state.items,none))],is_map(I)],
    Elevation=yonder_map:height_at(State#state.corners,PX,PY,State#state.width,State#state.height),
    Thermal=yonder_thermal:context(Player,State#state.climate,Nearby,maps:merge(State#state.walls,State#state.expansion_walls),Elevation),
    Cond1 = Fun(yonder_condition:advance(Cond0, Dt, maps:get(ambient,Thermal,Ambient), Thermal#{
        swimming => Swimming,
        diving => yonder_locomotion:submerged(Player),
        swimming_skill => maps:get(swimming,maps:get(skills,Player,#{}),1.0),
        locomotion_active => yonder_locomotion:unstable(Player),
        moving => Moving
    })),
    {Player#{condition=>Cond1#{last_condition_us=>Now,storm_speed=>yonder_climate:storm_speed(maps:get(snow,Thermal))}},Cond0,Dt}.

touch_condition(State, Player, Fun) ->
    {Physiology,Cond0,Dt}=advance_condition(State,Player,Fun),
    case {is_consuming(Player),maps:find(id,Player)} of
        {true,{ok,Id}} ->
            case player_storage_busy(State,Id) of
                true -> {Physiology,Cond0};
                false ->
                    case consumption_plan(State,Physiology,Dt,progress) of
                        {error,E}->Busy=maps:get(busy,Physiology),{Physiology#{busy=>Busy#{consume_error=>E}},Cond0};
                        {ok,Plan}->Sipped=maps:get(player,Plan),
                            case maps:get(inventory,Physiology)=:=maps:get(inventory,Sipped) andalso
                                    maps:get(condition,Physiology)=:=maps:get(condition,Sipped) of
                                true->{Physiology,Cond0};
                                false->_=yonder_store_pg:submit_economy(Plan,command_context(Plan,#{kind=>sip,player=>Id})),
                                    {Physiology,Cond0}
                            end
                    end
            end;
        _ -> {Physiology,Cond0}
    end.

%% Every sip uses one economic plan: the owned source debit and nutrition
%% delta either both commit or neither does. Inventory eating keeps its path.
consumption_plan(State,P,Dt,Mode)->
    Busy=maps:get(busy,P),Cons=maps:get(consume,Busy),
    case maps:find(consume_error,Busy) of
        {ok,E}->{error,E};
        error->Result=case Cons of
            #{surface_source:=_,mass_left:=Left} when Left=<0.0->{ok,yonder_economy:plan(P,P,[]),Cons};
            #{surface_source:=_}->yonder_surface:consume_step(world_view(State),P,Cons,Dt,erlang:system_time(millisecond));
            #{vessel_source:=_,mass_left:=Left} when Left=<0.0->{ok,yonder_economy:plan(P,P,[]),Cons};
            #{vessel_source:=_}->yonder_drinking:step(world_view(State),P,Cons,Dt,erlang:system_time(millisecond));
            _->{Sipped,_}=sip_busy(P,Dt),{ok,yonder_economy:plan(P,Sipped,[]),maps:get(consume,maps:get(busy,Sipped))}
        end,
        case Result of
            {error,_}=Error->Error;
            {ok,SourcePlan,NextCons}->After0=maps:get(player,SourcePlan),
                After=After0#{busy=>case Mode of complete->none;_->Busy#{consume=>NextCons} end},
                Flags=case Mode of complete->#{consume_complete=>true};_->#{consume_progress=>true} end,
                Base=condition_plan(P,After,Flags),
                {ok,maps:merge(Base,maps:without([before,player,messages],SourcePlan))}
        end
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

schedule_followup(State, #{awaiting_respawn:=true,respawn_confirmed:=false}=Player) ->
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

%% An unrelated inventory commit must not cancel a confirmed death's retry.
followup_interval(#{awaiting_respawn:=true,respawn_confirmed:=true}) -> 1000;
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
    case yonder_condition:display_changed(OldC,NewC)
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
                            save_motion_progress(save_strength_progress(State2,PlayerId),PlayerId)
                    end
            end
    end.

do_vessel_drink(State,Player,Target)->
    {P0,_}=touch_condition(State,Player,fun(C)->C end),
    case yonder_drinking:start(world_view(State),P0,Target,erlang:system_time(millisecond)) of
        {error,E}->{reply,{error,E},State};
        {ok,Type,Cons,Ms}->begin_consume(State,P0,1946,Type,Cons,Ms)
    end.

do_surface_consume(State,Player,A,Target)->
    {P0,_}=touch_condition(State,Player,fun(C)->C end),
    case yonder_surface:consume_start(world_view(State),P0,A,Target,erlang:system_time(millisecond)) of
        {error,E}->{reply,{error,E},State};
        {ok,Type,Cons,Ms}->begin_consume(State,P0,A,Type,Cons,Ms)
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
        #{consume:=_,action_id:=Act,job:={consume,Type}}=Busy ->
            Id=maps:get(id,Player),
            case player_storage_busy(State,Id) of
                true -> {[],put_player(State,Player#{busy=>Busy#{finish_mode=>Mode}})};
                false ->
                    {Physiology,_,Dt}=advance_condition(State,Player,fun(C)->C end),
                    Seconds=case Mode of complete->1.0e9; _->Dt end,
                    case consumption_plan(State,Physiology,Seconds,complete) of
                        {error,E}->{[],consume_failure(State,Physiology,E)};
                        {ok,Plan0}->Context=command_context(Plan0,#{kind=>consume,player=>Id,mode=>Mode,action=>Act,type=>Type}),
                            Plan=yonder_mind:complete(Plan0,Context),
                            case yonder_store_pg:submit_economy(Plan,Context) of
                                {ok,_}->{[],put_player(State,Physiology#{busy=>Busy#{finish_mode=>Mode}})};
                                {error,_}->{[],finish_consumption(State,Context,{error,unavailable})}
                            end
                    end
            end;
        _ -> {[],State}
    end.
consume_failure(State,#{busy:=#{action_id:=Act}=Busy}=P,Reason)->
    cancel_busy(P),Next=put_player(State,P#{busy=>none}),
    command_job_failure(Next,Busy,maps:get(id,P),Act,Reason).

finish_consumption(State,#{player:=Id,mode:=Mode,action:=Act,type:=Type},Result) ->
    Current=maps:get(Id,State#state.players),cancel_busy(Current),
    {Next,Player}=schedule_followup(State,Current#{busy=>none}),
    {Status,Log}=case Result of
        {ok,_}->{case Mode of cancel->1; _->0 end,{log,consume_log(Type,Mode)}};
        _->{1,{error,<<"Consumption could not be saved; please try again">>}}
    end,
    notify_owner(Player,[{action_done,Act,Status},{inventory,Player},{skills,Player},queue_message(action_queue,Player),{player_condition,Player},Log]),Next.

stop_action(StateBefore, PlayerBefore) ->
    State0=rest_stand(StateBefore,PlayerBefore),Player0=maps:get(maps:get(id,PlayerBefore),State0#state.players),
    Stopped=Player0#{action_seq=>maps:get(action_seq,Player0,0)+1},
    State=clear_queue(State0,Stopped),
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

consume_finished(#{busy:=#{consume_error:=_}})->true;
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
    Waiting=prepare_death(Player#{awaiting_respawn=>true,respawn_confirmed=>false,pending_death=>true,
        busy=>none,condition_timer=>none,moving=>false,combat=>combat_default()}),
    Next=clear_queue(put_player(State#state{combat_queue=yonder_combat_queue:remove(State#state.combat_queue,Id)},Waiting),Waiting),
    notify_owner(Waiting,[yonder_death_reason:message(Waiting),{player_condition,Waiting}]),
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
prepare_death(Player) ->
    Player#{death_info=>yonder_death_reason:info(Player,erlang:monotonic_time(millisecond))}.

respawn_ready(State,Player,Now) ->
    {X,Y}=respawn_position(State,Player),
    case yonder_store_pg:terrain_request(terrain_near(State,#{x=>X,y=>Y})) of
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
    Respawned=yonder_playtime:retain_clock(Player,After),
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
                Respawned#{owner_epoch=>NewEpoch,combat_life=>NewEpoch,command_revision_floor=>yonder_store_pg:player_revision(Id)}),
            State2 = case maps:get(vessel_death,Plan,none) of
                none->apply_ground_effects(State1,[{put,Corpse}],[{spawn,Corpse}]);
                {_,Ship}->apply_ground_effects(State1,[{put,Ship}],[{spawn,Ship}]) end,
            State3 = refresh_player_aoi(refresh_chunks(State2,Id),Id),
            Current = maps:get(Id,State3#state.players),
            {State4,P1} = schedule_followup(State3,Current),
            Z = yonder_player:z(P1,State#state.corners,State#state.width,State#state.height),
            notify_owner(P1,[{player_respawned,X,Y,Z,maps:get(yaw,P1)},yonder_locomotion:message(P1),
                {player_condition,P1},{inventory,P1},yonder_equipment:message(P1),
                {log,case maps:get(respawn_mode,Before,spawn) of
                    body-><<"You respawn at your body. Right-click your corpse and open it to collect your belongings.">>;
                    spawn-><<"You return to spawn. Your belongings remain on your corpse.">> end}]),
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

respawn_position(_State,#{respawn_mode:=body}=Player) ->
    {maps:get(x,Player),maps:get(y,Player)};
respawn_position(State,_) ->
    {X,Y}=yonder_civic_service:spawn_position({State#state.spawn_x,State#state.spawn_y}),
    yonder_map:clamp_pos(X,Y,State#state.width,State#state.height).

death_plan(State,Player) ->
    yonder_vessel_deck:death(world_view(State),Player,yonder_death:plan(Player,yonder_store:next_item_id(),
        drop_pose(State,Player),respawn_position(State,Player),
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

debug_set_speed(State, Username, Multiplier) when is_number(Multiplier),Multiplier>=0.1,Multiplier=<20 ->
    case maps:get(Username,State#state.names,none) of
        none->{reply,{error,player_not_online},State};
        Id->P=maps:get(Id,State#state.players),
            case maps:get(handoff,P,none)=/=none orelse not maps:get(stream_ready,P,false)
                 orelse maps:get(leaving,P,false) of
                true->{reply,{error,player_in_transit},State};
                false->Next=P#{debug_speed=>float(Multiplier)},Message=yonder_locomotion:message(Next),
                    notify_owner(Next,[Message]),
                    {reply,{ok,float(Multiplier)},put_internal_player(State,Id,
                        #{debug_speed=>float(Multiplier),locomotion_sent=>Message,motion_residency=>none})}
            end
    end;
debug_set_speed(State, _, _) -> {reply,{error,bad_speed_multiplier},State}.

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
                pile_index = yonder_pile_index:replace(pile_index(State),Item,#{}),
                items = maps:remove(Id, State#state.items),
                trap_index=yonder_trap:index_replace(State#state.trap_index,Item,#{}),
                expansion_walls=maps:without(maps:keys(yonder_expansion:blocked_edges(#{Id=>Item})),State#state.expansion_walls),
                locked_doors=maps:without(maps:keys(yonder_lock:door_locks(#{Id=>Item})),State#state.locked_doors),
                items_by_chunk = drop_item_index(State#state.items_by_chunk, Id, Item)
            },
            State2 = rest_support_changed(refresh_lock_players(close_container_tree(State1, Item)),Item,#{}),
            case yonder_pile:eligible(Item) of
                true->broadcast_pile_changes(State2,State,[Id]);
                false->broadcast_chunks(State2,yonder_expansion_storage:chunks(Item),{item_removed,Id}) end,
            refresh_pile_viewers(State2,State)
    end.

put_ground_item(StateBefore, Item) ->
    Id = maps:get(id, Item),
    Old=maps:get(Id,StateBefore#state.items,#{}),
    State=rest_support_changed(StateBefore,Old,Item),
    Index=maps:merge(maps:without(maps:keys(yonder_expansion:blocked_edges(#{Id=>Old})),State#state.expansion_walls),yonder_expansion:blocked_edges(#{Id=>Item})),
    Next=State#state{pile_index=yonder_pile_index:replace(pile_index(State),Old,Item),items = (State#state.items)#{Id => Item},trap_index=yonder_trap:index_replace(State#state.trap_index,Old,Item),expansion_walls=Index,locked_doors=yonder_lock:door_locks((State#state.items)#{Id=>Item})},
    case maps:is_key(vessel,Item) of
        true->vessel_sync(Next#state{items_by_chunk=replace_item_index(State#state.items_by_chunk,State#state.items,Id,Item)},[{put,Item}],State);
        false->Next
    end.

settle_chunk_items(State, Chunk) ->
    Ids = [Id||{Id,I}<-maps:to_list(yonder_pile_index:chunk(pile_index(State),Chunk)),
        not maps:is_key(pile_count,I)],
    lists:foldl(fun(Id, St) -> settle_ground(St, Id) end, State, Ids).

settle_ground(State, Id) ->
    Now=decay_now(),
    case maps:get(Id,State#state.items,undefined) of
        undefined -> State;
        Old -> case settled_ground(Old,Now) of
            unchanged -> State;
            Next ->
                _=yonder_store_pg:submit_decay(Old,Next,#{kind=>decay,now=>Now}),State
        end
    end.
settle_stream_item(Old) ->
    Now=decay_now(),
    case settled_ground(Old,Now) of
        unchanged -> ok;
        gone -> yonder_store_pg:submit_decay(Old,gone,#{kind=>decay,now=>Now});
        Next ->
            %% Clock-only writes would restart a snapshot on every pass.
            %% Interaction preflight still settles the exact elapsed time.
            case item_vis(Old)=:=item_vis(Next) of
                true->ok;
                false->yonder_store_pg:submit_decay(Old,Next,#{kind=>decay,now=>Now})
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
    case Spilled of
        []->remove_ground_item(State,maps:get(id,Old));
        _->%% Publish the replacement roots together so an open pile never
            %% observes an empty tile between container decay and its spill.
            apply_ground_effects(State,[{delete,maps:get(id,Old)}|[{put,I}||I<-Spilled]],
                [{remove,Old}|[{spawn,I}||I<-Spilled]])
    end;
apply_decay(State,#{old:=Old,next:=New}=Plan) ->
    Base=put_ground_item(State,New),
    Spilled=decay_spills(Plan),
    Next=case yonder_item:is_container(Old) andalso not yonder_item:is_container(New) of
        true->apply_ground_effects(close_container_id(Base,maps:get(id,Old)),[{put,I}||I<-Spilled],[{spawn,I}||I<-Spilled]);
        false->apply_ground_effects(Base,[{put,I}||I<-Spilled],[{spawn,I}||I<-Spilled]) end,
    case item_vis(Old)=:=item_vis(New) of
        true->refresh_lock_players(Next);
        false->
            case pile_changed(State,Next,maps:get(id,New)) of
                true->broadcast_pile_changes(Next,State,[maps:get(id,New)]);
                false->broadcast_object(Next,{maps:get(tile_x,New),maps:get(tile_y,New)},{item_spawned,New}) end,
            refresh_pile_viewers(refresh_changed_container(refresh_lock_players(Next),Old,New),State)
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
    {maps:get(id, Item, undefined), maps:get(type, Item, undefined),yonder_pile:eligible(Item),
     yonder_item:damage(Item), maps:with([fitted_lock,temperature,render_temperature,lit,crop_damage,weight,quality,ink_ul,ink_ql,ink_damage,ox,oy,yaw,surface_turn,floral],Item),
     yonder_mining:visual_snapshot(Item),
     maps:without([last_decay_ms,decay_state],maps:get(construction,Item,#{})),
     [maps:map(fun(_,S)->maps:without([last_decay_ms,decay_state],S) end,maps:get(K,Item,#{})) || K<-[sections,roofs]],
     [item_vis(C) || C <- yonder_item:contents(Item)],
     [{N,item_vis(C)} || {N,C}<-maps:to_list(maps:get(surface_items,Item,#{}))],
     case maps:get(vase_flowers,Item,none) of F when is_map(F)->item_vis(F);_->none end}.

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
    Lost=[I || I<-maps:get(inventory,Before), settlement_spill_host(I),
        not lists:any(fun(N)->maps:get(id,N)=:=maps:get(id,I) andalso
            settlement_same_host(I,N) end,maps:get(inventory,After))],
    X=trunc(maps:get(x,Before)),Y=trunc(maps:get(y,Before)),
    Spilled=lists:append([settlement_spills(I#{tile_x=>X,tile_y=>Y},Before,After)||I<-Lost]),
    case Spilled of []->Plan;_->Plan#{expansion=>true,
        expected_ground=>[{maps:get(id,I),absent}||I<-Spilled],
        ground=>[{put,I}||I<-Spilled],events=>[{spawn,I}||I<-Spilled]} end.

settlement_spill_host(#{type:=ceramic_vase,vase_flowers:=F}) when is_map(F)->true;
settlement_spill_host(I)->yonder_item:is_container(I).
%% A surviving vase whose bouquet expired is still the same host. Only loss
%% of the vase releases its live attachment onto the ground.
settlement_same_host(#{type:=ceramic_vase},N)->maps:get(type,N,none)=:=ceramic_vase;
settlement_same_host(_,N)->yonder_item:is_container(N).
settlement_spills(#{type:=ceramic_vase}=I,P,After)->
    [C||C<-yonder_expansion:spill_contents(yonder_mining:locate(I,P)),
        yonder_player:item_by_id(After,maps:get(id,C))=:=none];
settlement_spills(I,_,_)->yonder_expansion:spill_contents(I).

%% A carried vase has no deck ownership row. Recover its surviving bouquet
%% into the player aboard a ship instead of spawning it beneath the deck.
recover_ship_vase_flowers(Old,Player,Now)->case maps:get(ship_id,Player,0)>0 of
    false->Player;
    true->lists:foldl(fun
        (#{type:=ceramic_vase,vase_flowers:=#{type:=bouquet}=F}=V,P)->
            case yonder_player:item_by_id(P,maps:get(id,V))=:=none andalso
                 yonder_player:item_by_id(P,maps:get(id,F))=:=none of
                true->case yonder_item:advance(F,Now,carried) of
                    {ok,#{type:=bouquet}=Live}->yonder_player:add_item(P,yonder_item:strip_world(Live));
                    _->P end;
                false->P end;
        (_,P)->P
    end,Player,Old)
    end.

plan_player_settlement(Player,Now) ->
    Old = maps:get(inventory, Player, []),
    {Settled, Logs} = yonder_player:settle_inventory(Player,Now),
    P1 = recover_ship_vase_flowers(Old,Settled,Now),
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

settle_examine(State,Player,{pile,_})->{State,Player,[]};
settle_examine(State,#{open_pile:=_}=Player,{contained,Id})->settle_examine(State,Player,{item,Id});
settle_examine(State,Player,{deck_item,Parent,_})->settle_examine(State,Player,{item,Parent});
settle_examine(State,Player,{surface_item,Parent,_,_})->settle_examine(State,Player,{item,Parent});
settle_examine(State, Player, {item, Id}) ->
    State1 = settle_ground(State, Id),
    P1 = maps:get(maps:get(id, Player), State1#state.players, Player),
    {State1, P1, []};
settle_examine(State, Player, {inv, _}) ->
    {P1, Msgs} = settle_player_items(Player),
    {put_player(State, P1), P1, Msgs};
settle_examine(State, #{open_container:=Cid,open_surface:={Parent,_,Cid}}=Player, {contained, _}) ->
    settle_examine(State,Player,{item,Parent});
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
        #{type:=handcart}=Item->case yonder_cart:plan(world_view(State1),Player,Item) of
            {ok,Plan}->commit_economy(State1,Plan);{error,E}->{reply,{error,E},State1} end;
        Item -> commit_transfer(State1, yonder_transfer:take_ground(world_view(State1),Player,Item), [])
    end.

container_command_allowed(P,Op,Cid)->
    maps:get(open_container,P,none)=:=Cid orelse
        (Op=:=1 andalso case yonder_player:item_by_id(P,Cid) of
            {ok,C}->yonder_item:is_container(C);none->false end).

store_in_open_container(State,#{open_container:=Cid,open_pile:=_}=P,Cid,Id)->
    commit_transfer(State,yonder_pile:store(world_view(State),P,Cid,Id,decay_now()),[]);
store_in_open_container(State,P,Cid,Id)->
    case store_container(State,P,Cid,Id) of
        {ok,Plan}->commit_economy(State,Plan);
        {error,E}->{reply,{error,E},State}
    end.

store_container(State,P,Cid,Id)->case yonder_surface_container:parent_id(P,Cid) of
    none->yonder_container:store(world_view(State),P,Cid,Id,decay_now());
    _->yonder_surface_container:store(world_view(State),P,Cid,Id,decay_now()) end.

do_take_contained(State, #{open_container:=Cid,open_pile:=_}=Player, Id) ->
    commit_transfer(State,yonder_pile:take(world_view(State),Player,Cid,Id),[]);
do_take_contained(State, #{open_container:=Cid,open_surface:={_,_,Cid}}=Player, Id) ->
    case yonder_surface_container:take(world_view(State),Player,Cid,Id,decay_now()) of
        {ok,Plan}->commit_economy(State,Plan);
        {error,E}->{reply,{error,E},State} end;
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
    {await_transfer,yonder_mind:complete(Plan),Extra,State}.

commit_message(Message,State) ->
    Effects=yonder_store_pg:commit_message(Message),
    Applied=lists:foldl(fun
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
            Revision={yonder_router:content_revision(),yonder_router:tree_revision()},
            Stream={sets:to_list(maps:get(chunks,P,sets:new([{version,2}]))),
                yonder_streams:checkpoint(St#state.streams,Id),Revision,maps:get(distant_revision,P,none),
                maps:get(seen,P,sets:new([{version,2}])),maps:get(debug_speed,P,1.0)},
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
        ({apply,_,Plan,_,#{kind:=trap_hit}=Context},St)->trap_committed(St,Plan,Context);
        ({failed,_,_,#{kind:=trap_hit}},St)->St;
        ({apply,_,Plan,_,#{kind:=animal_sim}=Context},St)->
            Next=apply_ground_effects(St,maps:get(ground,Plan),maps:get(events,Plan)),
            case Context of #{text:=Text,position:={X,Y}}->broadcast_object(Next,{floor(X),floor(Y)},{log,Text}),case maps:get(trap_alarm,Context,false) of true->broadcast_object(Next,{floor(X),floor(Y)},trap_alarm);false->ok end;_->ok end,Next;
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
        ({failed,_,terrain_revision_conflict,#{kind:=call,fill_retry:=_}=Context},St)->
            %% The transaction rolled back completely. Keep the original corner
            %% and deadline, refresh bounded replicas, then revalidate the fill.
            {true,Retried}=retry_terrain_action(St,Context,terrain_revision_conflict),Retried;
        ({failed,_,Reason,#{kind:=job,terrain_retry:=_}=Context},St)
          when Reason=:=terrain_revision_conflict;Reason=:=conflict_in_flight;Reason=:=busy->
            case retry_terrain_action(St,Context,Reason) of
                {true,Retried}->Retried;
                false->finish_transfer_leave(economy_result(St,#{},Context,
                    {error,<<"Nearby terrain is busy; please try again">>}),maps:get(player,Context))
            end;
        ({failed,_,Reason,#{kind:=job,field_retry:=_}=Context},St)
          when Reason=:=revision_conflict;Reason=:=conflict_in_flight;Reason=:=busy;Reason=:=habitat_changed->
            case retry_field_action(St,Context) of
                {true,Retried}->Retried;
                false->economy_result(St,#{},Context,{error,<<"The soil is busy; please try again">>}) end;
        ({failed,_,Reason,#{kind:=_,player:=Id}=Context},St) ->
            logger:warning("economic commit failed: reason=~p kind=~p action=~p",[Reason,maps:get(kind,Context),maps:get(action,Context,none)]),
            Cleared=case maps:get(combat_equipment,Context,false) of
                true->Current=maps:get(Id,St#state.players),put_player(St,Current#{combat=>maps:remove(equipping,combat_state(Current))});false->St end,
            ErrorText=case Reason of
                habitat_exhausted-><<"This habitat is recovering">>;
                habitat_changed-><<"The habitat changed; try again">>;
                habitat_unsuitable-><<"This ground is unsuitable for that plant">>;
                habitat_exposed_rock-><<"Exposed rock cannot support planting">>;
                habitat_established-><<"Plants are already established or recovering here">>;
                habitat_protected-><<"A building protects this ground">>;
                salt_wet-><<"The salt crust is wet; wait for dry conditions">>;
                quarry_building_protected-><<"A building protects this ground">>;
                quarry_mine_protected-><<"A mine opening or its required rock cover protects this ground">>;
                quarry_occupancy_budget-><<"Too many mine sections nearby to quarry safely">>;
                construction_ground_changed-><<"The ground changed; level the building site first">>;
                _-><<"Action could not be saved; please try again">>
            end,
            finish_transfer_leave(economy_result(Cleared,#{},Context,{error,ErrorText}),Id);
        ({apply,_,Plan,_,#{from:=From,extra:=Extra,player:=Id}=Context},St) ->
            Next=apply_transfer(St,Plan),
            Player=maps:get(Id,Next#state.players),
            %% Inventory serialization uses the current player too; a transfer
            %% must not send an obsolete pose/condition snapshot to its owner.
            Msgs=[case M of {inventory,_}->{inventory,Player}; _->M end ||
                M<-Extra++maps:get(messages,Plan)],
            Replied=committed_reply(Next,From,{ok,Msgs},Plan,Context),
            finish_transfer_leave(Replied,Id);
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
    end,State,Effects),
    Freed=lists:usort(lists:append([lists:append([yonder_map:chunks_for_corner(X,Y,State#state.width,State#state.height)
        ||{{X,Y},_,_}<-maps:get(terrain,Plan,[])])||{apply,_,Plan,_,_}<-Effects,is_map(Plan)])),
    wake_terrain_waiter(Applied,Freed).

%% Polling alone lets new immediate fills repeatedly beat an older timed
%% action. At a terrain reservation's release, give the oldest live waiter
%% one bounded attempt before admitting another mailbox request. Its ordinary
%% validation, fixed deadline, cancellation and commit budget still apply.
wake_terrain_waiter(State,[])->State;
wake_terrain_waiter(State,Keys)->
    case oldest_terrain_waiter(State#state.players,Keys,erlang:monotonic_time(millisecond)) of
        none->State;
        {_,Id,Seq,Ref}->
            erlang:cancel_timer(Ref),
            receive {action_complete,Id,Seq}->ok after 0->ok end,
            complete_action(State,Id,Seq)
    end.
oldest_terrain_waiter(Players,Keys,Now)->
    maps:fold(fun
        (Id,#{busy:=#{seq:=Seq,ref:=Ref,terrain_retry:=#{keys:=Waiting,deadline:=Deadline}}}=P,Best)
          when Deadline>Now->
            case not maps:get(leaving,P,false) andalso lists:any(fun(K)->lists:member(K,Keys) end,Waiting) of
                false->Best;
                true->Candidate={Deadline,Id,Seq,Ref},case Best of none->Candidate;_->min(Best,Candidate) end
            end;
        (_,_,Best)->Best
    end,none,Players).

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

%% Loose items and cooldown-driven chunk reloads cannot change building edges.
%% Check only changed identities before considering a full structure rebuild;
%% both old and new forms matter when an update removes its edge/sections.
refresh_structure_indices(StateBefore,Before,Ids)->
    State0=rest_invalidated(StateBefore,Before,Ids),
    TrapIndex=lists:foldl(fun(Id,A)->yonder_trap:index_replace(A,maps:get(Id,Before,#{}),maps:get(Id,State0#state.items,#{})) end,State0#state.trap_index,Ids),
    State=State0#state{trap_index=TrapIndex},
    case lists:any(fun(Id)->structure_source(maps:get(Id,Before,#{}))=/=
            structure_source(maps:get(Id,State#state.items,#{})) end,Ids) of
        false->State;
        true->yonder_metrics:add(structure_index_rebuilds),State#state{expansion_walls=yonder_expansion:blocked_edges(State#state.items),
            locked_doors=yonder_lock:door_locks(State#state.items)}
    end.
structure_source(#{edge:=E}=I)->{edge,E,maps:get(construction,I,#{})};
structure_source(I)->{sections,maps:get(sections,I,#{})}.

pile_index(#state{pile_index=undefined,items=Items})->yonder_pile_index:new(Items);
pile_index(#state{pile_index=Index})->Index.

pile_changed(Before,After,Id)->
    yonder_pile:eligible(maps:get(Id,Before#state.items,#{})) orelse
    yonder_pile:eligible(maps:get(Id,After#state.items,#{})).
broadcast_pile_changes(State,Before,Ids)->
    Changed=[Id||Id<-lists:usort(Ids),pile_changed(Before,State,Id)],
    Old=[I||Id<-Changed,{ok,I}<-[maps:find(Id,Before#state.items)]],
    New=[I||Id<-Changed,{ok,I}<-[maps:find(Id,State#state.items)]],
    {Removed,Put}=yonder_pile_index:changes(pile_index(Before),pile_index(State),Old,New),
    [broadcast_chunks(State,yonder_expansion_storage:chunks(I),{item_removed,maps:get(id,I)})||I<-Removed],
    [broadcast_object(State,{maps:get(tile_x,I),maps:get(tile_y,I)},{item_spawned,I})||I<-Put],
    ok.

refresh_animal_handlers(State)->
    W=#{items=>State#state.items},
    CartState=maps:fold(fun(_,P,St)->case maps:get(yonder_cart:id(P),State#state.items,unknown) of
        unknown->St;
        I->case maps:get(cart_puller,I,0)=:=maps:get(entity_id,P,maps:get(id,P)) of
            true->St;false->put_player(St,P#{cart_id=>0}) end end end,State,State#state.players),
    Handlers=[P||P<-maps:values(CartState#state.players),yonder_animal_handling:mount_id(P)>0 orelse
        maps:get(animal,maps:get(animal_lead,P,#{}),0)>0],
    lists:foldl(fun(P,St)->
        Next=yonder_animal_handling:refresh(W,P),Id=yonder_animal_handling:mount_id(Next),
        %% A missing horse may just be in a neighbouring page during handoff.
        %% Only end the ride after the complete local object view is current.
        Resolved=case Id=/=0 andalso not maps:is_key(Id,State#state.items) of
            false->Next;
            true->Keys=terrain_near(State,P),
                case not lists:any(fun object_replica_dirty/1,Keys) andalso yonder_store_pg:terrain_request(Keys) of
                    true->Next#{mount=>#{}};false->Next end end,
        put_player(St,Resolved)
    end,CartState,Handlers).

animal_relations_removed(State,[])->State;
animal_relations_removed(State,Ids)->
    maps:fold(fun(_,P,St)->
        CartP=case lists:member(yonder_cart:id(P),Ids) of true->P#{cart_id=>0};false->P end,
        Next=lists:foldl(fun({Key,Id},Acc)->case lists:member(Id,Ids) of true->Acc#{Key=>#{}};false->Acc end end,CartP,
            [{mount,yonder_animal_handling:mount_id(P)},{animal_lead,maps:get(animal,maps:get(animal_lead,P,#{}),0)}]),
        put_player(St,Next)
    end,State,State#state.players).

%% Player-only settlement has no ground access or container view to refresh.
%% This is also the common join path when carried items survive settlement.
apply_ground_effects(State,[],[]) -> State;
apply_ground_effects(State,Ground,Events) ->
    State1 = lists:foldl(fun
        ({put,Item},St) ->
            Id = maps:get(id,Item),
            St#state{pile_index=yonder_pile_index:replace(pile_index(St),maps:get(Id,St#state.items,#{}),Item),
                mine_tiles=yonder_mining:index_put(St#state.mine_tiles,Item),items=(St#state.items)#{Id=>Item},
                items_by_chunk=replace_item_index(St#state.items_by_chunk,St#state.items,Id,Item)};
        ({delete,Id},St) ->
            yonder_animal_sim:remove(St#state.animal_index,Id),
            Item = maps:get(Id,St#state.items),
            St#state{pile_index=yonder_pile_index:replace(pile_index(St),Item,#{}),
                mine_tiles=yonder_mining:index_remove(St#state.mine_tiles,Item),items=maps:remove(Id,St#state.items),
                items_by_chunk=drop_item_index(St#state.items_by_chunk,Id,Item)}
    end,State,Ground),
    VesselState=vessel_sync(State1,Ground,State),
    Changed=[case E of {put,I}->maps:get(id,I);{delete,Id}->Id end||E<-Ground],
    HandlingState=animal_relations_removed(VesselState,[Id||{delete,Id}<-Ground]),
    Indexed=refresh_structure_indices(HandlingState,State#state.items,Changed),
    Refreshed=refresh_changed_ground_containers(refresh_lock_players(Indexed),State,Ground),
    broadcast_pile_changes(Refreshed,State,Changed),
    lists:foldl(fun
        ({spawn,Item},St) ->
            case pile_changed(State,St,maps:get(id,Item)) of true->ok;
                false->broadcast_object(St,{maps:get(tile_x,Item),maps:get(tile_y,Item)},{item_spawned,Item}) end,
            combat_animal_event(St,State,Item),St;
        ({remove,Item},St) ->
            Id = maps:get(id,Item), St1 = close_container_id(St,Id),
            case pile_changed(State,St1,Id) of true->ok;
                false->broadcast_chunks(St1,yonder_expansion_storage:chunks(Item),{item_removed,Id}) end, St1;
        ({container,Id,Item},St) ->
            case lists:any(fun({put,Root})->contains_container(Root,Id);(_)->false end,Ground) of
                true->St;false->refresh_container_viewers(St,Id,Item) end
    end,Refreshed,Events).

%% The complete plan is retained before returning to the simulation mailbox.
commit_economy(State,Plan) -> {await_economy,Plan,State}.

submit_economy(State,Plan0,Context0) ->
    Plan=attach_command(yonder_mind:complete(Plan0,Context0)),Context=command_context(Plan,maps:merge(Context0,maps:with([combat_equipment,fill_retry],Plan))),
    case yonder_store_pg:submit_economy(Plan,Context) of
        {ok,_} -> {noreply,State};
        {error,Reason} ->
            case retry_economy_admission(State,Context,Reason) of
                {true,Retried}->{noreply,Retried};
                false->logger:warning("economic admission failed: ~p",[Reason]),
                    {noreply,economy_result(State,Plan,Context,{error,<<"Action could not be saved; please try again">>})}
            end
    end.

retry_economy_admission(State,Context,Reason)->
    case retry_terrain_action(State,Context,Reason) of
        {true,_}=Retry->Retry;
        false->case Context of
            #{kind:=job,field_retry:=_} when Reason=:=conflict_in_flight;Reason=:=busy->
                retry_field_action(State,Context);
            _->false end
    end.

apply_economy(State,#{player:=After}=Plan) ->
            Current = maps:get(maps:get(id,After),State#state.players),
            {ok,EconomicApplied} = yonder_economy:apply_player(Current,Plan),
            CartApplied=case maps:get(cart_action,Plan,false) of
                true->EconomicApplied#{cart_id=>yonder_cart:id(After)};false->EconomicApplied end,
            Applied=case maps:get(animal_handling,Plan,false) of
                true->maps:merge(CartApplied,maps:with([mount,animal_lead],After));false->CartApplied end,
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
            HurtPlayer=Settled#{condition=>Condition1#{trap_slow_until=>maps:get(trap_slow_until,Plan,maps:get(trap_slow_until,Condition1,0))}},
            WithCondition=case not yonder_condition:is_dead(Condition0) andalso yonder_condition:is_dead(Condition1) of
                true->case maps:get(trap_triggered,Plan,false) of
                    true->yonder_death_reason:record(HurtPlayer,trap,<<>>);
                    false->case maps:get(death_source,Plan,none) of
                        {Cause,Label}->yonder_death_reason:record(HurtPlayer,Cause,Label);_->HurtPlayer end end;
                false->HurtPlayer end,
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
            {TrapState,TrapPlayer}=trap_applied(State,Plan,Player0),
            Player=TrapPlayer#{equipment=>yonder_combat:equipment(Player0),command_revision_floor=>yonder_command_revision:advance(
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
            State1 = put_player(TrapState#state{corners=Corners,distant=lists:foldl(fun({{X,Y},_,New},Far)->yonder_distant:update(Far,X,Y,New) end,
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
            rest_apply(State3,Plan).

economy_result(State,Plan,#{kind:=repair}=Context,Result)->repair_result(State,Plan,Context,Result);
economy_result(State,_,#{kind:=strength,player:=Id,effort:=Spent},Result)->
    P=maps:get(Id,State#state.players),
    case Result of {ok,Msgs}->yonder_metrics:add(case Spent>0 of true->strength_training_commits;false->strength_decay_commits end),notify_owner(P,Msgs),put_player(State,P#{strength_effort=>max(0.0,maps:get(strength_effort,P,0.0)-Spent)});_->State end;
economy_result(State,_,#{kind:=motion_skill,player:=Id,seconds:=Seconds,seconds_key:=SecondsKey},Result) ->
    P=maps:get(Id,State#state.players),
    case Result of
        {ok,Msgs}->notify_owner(P,Msgs),put_player(State,P#{SecondsKey=>max(0.0,maps:get(SecondsKey,P,0.0)-Seconds)});
        _->State end;
economy_result(State,Plan,#{kind:=call,from:=From,player:=Id}=Context,Result) ->
    Player=maps:get(Id,State#state.players),
    case {Result,maps:get(continuation,Plan,none)} of
        {{ok,Msgs},{trap_open,Cid,_NeedReach}} ->
            case yonder_condition:is_dead(maps:get(condition,Player)) of
                true->death_state(do_respawn(committed_reply(State,From,{ok,Msgs},Plan,Context),Player));
                false->case yonder_water:source(world_view(State),Player,Cid) of
                    {ok,_,CurrentItem}->
                        {reply,{ok,Opened},OpenedState}=open_container_clear(State,Player,Cid,CurrentItem),
                        committed_reply(OpenedState,From,{ok,Msgs++Opened},Plan,Context);
                    none->committed_reply(State,From,{ok,Msgs},Plan,Context) end
            end;
        {{ok,Msgs},{give,Item}} -> notify_owner(Player,Msgs),gen_server:reply(From,{ok,Item}),State;
        {{ok,Msgs},{resume,Request,Now}} ->
            notify_owner(Player,Msgs),with_command(Plan,fun()->resumed_call(resume_preflight(Request,From,State,Now),From) end);
        {{ok,_},{forage,X,Y}} ->
            with_command(Plan,fun()->handle_continued_call(start_or_run(State,Player,4,{forage_tile,X,Y}),From) end);
        {{ok,_},{error,Reason}} -> committed_reply(State,From,{error,Reason},Plan,Context);
        {{ok,_},_}->committed_reply(State,From,Result,Plan,Context);
        _ -> gen_server:reply(From,Result),State
    end;
economy_result(State,_,#{kind:=sip,player:=Id},Result) ->
    Player=maps:get(Id,State#state.players),
    case {Result,maps:get(busy,Player,none)} of
        {{error,_},#{consume:=#{vessel_source:=_}}}->consume_failure(State,Player,<<"The water changed or could not be saved; please try again">>);
        {{error,_},#{consume:=#{surface_source:=_}}}->consume_failure(State,Player,<<"The serving changed or could not be saved; please try again">>);
        {_,#{finish_mode:=Mode}}->{_,Next}=finish_consume(State,Player,Mode),Next;
        _->notify_owner(Player,[{inventory,Player},{player_condition,Player}]),State
    end;
economy_result(State,_,#{kind:=consume}=Context,Result) ->
    case {Result,maps:find(command,Context)} of
        {{error,_},{ok,Command}}->fail_command(State,Command,#{delivery=>consume,context=>Context});
        _->complete_command(State,Context,finish_consumption(State,Context,Result),1)
    end;
economy_result(State,_,#{kind:=settlement,player:=Id},Result) ->
    case Result of {ok,Msgs}->notify_owner(maps:get(Id,State#state.players),Msgs); _->ok end,State;
economy_result(State0,Plan0,#{kind:=job,action:=Act,player:=Id}=Context,Result) ->
    State=case {Act,Result} of
        {1986,{ok,_}}->defer_rappel_recovery_release(State0,Id);
        {1986,_}->clear_rappel_recovery(State0,Id);
        _->State0 end,
    Plan=maps:merge(Plan0,maps:with([command],Context)),
    case {Result,maps:get(continuation,Plan,none)} of
        {{ok,_},{error,Reason}} -> complete_command(State,Plan,finish_job(State,Id,Act,1,[{error,Reason}]),2);
        {{ok,Msgs},_} ->
            Completed=complete_command(State,Plan,finish_job(State,Id,Act,0,Msgs),1),
            announce_die_roll(Completed,Plan),
            announce_bell(Completed,Plan),
            CP=maps:get(Id,Completed#state.players),
            case maps:get(trap_triggered,Plan,false) andalso yonder_condition:is_dead(maps:get(condition,CP)) of true->death_state(do_respawn(Completed,CP));false->Completed end;
        {{error,Reason},_} -> command_job_failure(State,Plan,Id,Act,Reason)
    end.
%% Only a newly committed job reaches this hook. Replayed receipts reload
%% state without applying the plan, and the actor receives the same log above.
announce_die_roll(State,#{die_roll_event:=#{text:=Text,origin:=#{x:=X,y:=Y}}=Event})->
    Nearby=yonder_router:nearby(X,Y,State#state.width,State#state.height,2.0),
    yonder_session:push_many(yonder_dice:recipient_sessions(Event,Nearby),{log,Text});
announce_die_roll(_,_) -> ok.
announce_bell(State,#{bell_event:=#{text:=Text,origin:=#{x:=X,y:=Y}}=Event})->
    Nearby=yonder_router:nearby(X,Y,State#state.width,State#state.height,2.0),
    Sessions=yonder_dice:recipient_sessions(Event,Nearby),
    yonder_session:push_many(Sessions,{log,Text}),yonder_session:push_many(Sessions,trap_alarm);
announce_bell(_,_) -> ok.
handle_continued_call({reply,Reply,State},From) -> gen_server:reply(From,Reply),State;
handle_continued_call({await_economy,Plan,State},From) ->
    {noreply,Next}=submit_economy(State,Plan,#{kind=>call,from=>From,player=>maps:get(id,maps:get(before,Plan))}),Next.

%% Revalidate current reach and life against surviving roots, not the original
%% anchor or visual threshold: either can disappear while decay commits.
prepared_pile(State,#{session:=Session}=Player,#{pile_open:={Cid,Key},session:=Session})->
    case maps:get(leaving,Player,false) orelse not is_process_alive(Session) of
        true->{error,<<"Session ended">>};
        false->
            Bound=(clear_container_binding(Player))#{open_container=>Cid,open_pile=>Key},
            case yonder_pile:source(world_view(State),Bound,Cid) of
                {ok,Items}->{ok,Bound,Items};
                none->case yonder_pile_index:count(pile_index(State),Key) of
                    0->{error,<<"That pile is empty">>};
                    _->{error,<<"That pile is out of reach">>}
                end
            end
    end;
prepared_pile(_,_,_)->{error,<<"Session ended">>}.

do_open(State,Player,{pile,_}=Target)->
    case yonder_pile:open(world_view(State),Player,Target) of
        {ok,Bound,Items}->{reply,{ok,[pile_msg(maps:get(open_container,Bound),Items)]},put_player(State,Bound)};
        {error,E}->{reply,{error,E},State}
    end;
do_open(State,Player,{deck_item,_,Id}=Target)->
    case yonder_vessel_deck:resolve(world_view(State),Player,Target) of
        {ok,_,Item,_}->open_container(State,Player,Id,Item,false);
        {error,E}->{reply,{error,E},State} end;
do_open(State, Player, {surface_item,_,_,_}=T) ->
    case yonder_surface_container:open(world_view(State),Player,T,decay_now()) of
        {ok,Bound,C}->{reply,{ok,[container_msg(maps:get(id,C),C)]},put_player(State,yonder_pile:clear(Bound))};
        {error,E}->{reply,{error,E},State} end;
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
                    trap_open(State,Player,Id,Item,NeedReach)
            end
    end.

open_container_clear(State,Player,Id,Item)->
    P1=(clear_container_binding(Player))#{open_container=>Id},
    {reply,{ok,[container_msg(Id,Item)]},put_player(State,P1)}.

container_msg(Id, #{vessel:=_}=Item) ->
    {container,Id,<<"Deck cargo and animals">>,[C||C<-yonder_item:contents(Item),maps:is_key(ship_local,C)]};
container_msg(Id, Item) ->
    {container, Id, yonder_item:display_name(Item), yonder_fluids:view(Item)}.

pile_msg(Id,Items)->{container,Id,<<"Pile of items">>,Items}.
clear_container_binding(P)->yonder_pile:clear(yonder_surface_container:clear(P)).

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
            {ok,WearText,After} = yonder_player:apply_wear_id(Player,ToolId,?DIG_WEAR),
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

container_in_range(State, #{open_container:=Id,open_pile:=_}=Player, Id) ->
    yonder_pile:in_range(world_view(State),Player,Id);
container_in_range(State, #{open_container:=Id,open_surface:={_,_,Id}}=Player, Id) ->
    yonder_surface_container:source(world_view(State),Player,Id)=/=none;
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
    P1 = (clear_container_binding(Player))#{open_container => none},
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
    lists:any(fun(C)->contains_container(C,Id) end,yonder_lock:children(I)).
refresh_changed_ground_containers(#state{container_viewers=Viewers}=State,_,_) when map_size(Viewers)=:=0 -> State;
refresh_changed_ground_containers(State,Before,Ground) ->
    Refreshed=lists:foldl(fun
        ({put,I},St)->refresh_changed_container(St,maps:get(maps:get(id,I),Before#state.items,none),I);
        ({delete,Id},St)->case maps:get(Id,Before#state.items,none) of
            none->St;Old->close_container_tree(St,Old) end
    end,State,Ground),
    refresh_pile_viewers(Refreshed,Before).

%% Piles are views over ground roots, so no synthetic identity enters storage.
%% Only changed subscribed groups need their contents encoded. Share each
%% comparison across viewers and use indexed reach checks on movement.
refresh_pile_viewers(State,Before)->
    maps:fold(fun(Cid,Viewers,St)->case yonder_pile:is_id(Cid) of
        false->St;
        true->case [P||Pid<-maps:keys(Viewers),{ok,P}<-[maps:find(Pid,St#state.players)],
                maps:get(open_container,P,none)=:=Cid,maps:is_key(open_pile,P)] of
            []->St;
            [First|_]->K=maps:get(open_pile,First),
                CurrentIndex=pile_index(St),PreviousIndex=pile_index(Before),
                case yonder_pile_index:version(CurrentIndex,K)=:=yonder_pile_index:version(PreviousIndex,K) of
                    true->St;
                    false->World=world_view(St),Items=yonder_pile_index:members(CurrentIndex,K),
                        Msg=pile_msg(Cid,Items),
                        Changed=yonder_proto:encode(Msg)=/=yonder_proto:encode(
                            pile_msg(Cid,yonder_pile_index:members(PreviousIndex,K))),
                        maps:fold(fun(Pid,_,Acc)->case maps:get(Pid,Acc#state.players,none) of
                            #{open_container:=Cid,open_pile:=K}=P->
                                case yonder_pile:in_range(World,P,Cid) of
                                    false->element(1,close_player_container(Acc,P,Cid));
                                    true->case Changed of true->notify_owner(P,[Msg]);false->ok end,Acc
                                end;
                            _->Acc end end,St,Viewers)
                end
        end end end,State,State#state.container_viewers).
close_container_tree(State,I) ->
    lists:foldl(fun(C,St)->close_container_tree(St,C) end,
        close_container_id(State,maps:get(id,I)),yonder_lock:children(I)).
refresh_changed_container(State,Old,New) ->
    Id=maps:get(id,New),
    Next=case yonder_item:is_container(New) of
        false->close_container_id(State,Id);
        true->case Old=/=none andalso container_view_key(Id,Old)=:=container_view_key(Id,New) of
            true->State;false->refresh_container_viewers(State,Id,New) end
    end,
    OldContents=case Old of none->[];_->yonder_lock:children(Old) end,
    NewContents=yonder_lock:children(New),
    Closed=lists:foldl(fun(C,St)->case lists:any(fun(N)->maps:get(id,N)=:=maps:get(id,C) end,NewContents) of
        true->St;false->close_container_tree(St,C) end end,Next,OldContents),
    lists:foldl(fun(C,St)->Previous=case [O||O<-OldContents,maps:get(id,O)=:=maps:get(id,C)] of
        [O]->O;[]->none end,refresh_changed_container(St,Previous,C) end,Closed,NewContents).

refresh_container_viewers(State, Id, Item) ->
    Msg=container_msg(Id,Item),
    lists:foldl(fun(Pid,St)->case maps:get(Pid,St#state.players,undefined) of
        #{session:=Sid}=P->Allowed=case yonder_surface_container:parent_id(P,Id) of
                none->yonder_lock:source_allowed(#{items=>St#state.items},P,Item);
                _->yonder_surface_container:source(world_view(St),P,Id)=/=none end,
            case Allowed of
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
            false->notify_owner(Next,[{container_closed,Cid}]),(clear_container_binding(Next))#{open_container=>none,selected_water=>none} end end.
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
cart_stop_while_climbing_or_falling_test()->
    lists:foreach(fun(Mode)->
        P=#{id=>1,cart_id=>10,locomotion=>#{mode=>Mode}},State=#state{players=#{1=>P}},
        ?assertNot(locomotion_blocks({context_act,1,5,{4,0,0,0,10}},State)),
        ?assert(locomotion_blocks({context_act,1,5,{4,0,0,0,11}},State)),
        ?assert(locomotion_blocks({context_act,1,2,{6,0,0,0,12}},State))
    end,[climbing,falling]).

rappel_handling_climbing_exception_keeps_other_work_and_falls_blocked_test()->
    P=(yonder_player:new(<<"slope recovery">>,{4.5,4.5}))#{id=>1,
        busy=>existing,locomotion=>#{mode=>climbing,z=>10.05}},
    S=#state{players=#{1=>P}},Job={rappel_recover,{item,11},11},
    Establish={expansion,1980,{tile,4,4},none},
    ?assertNot(locomotion_blocks({context_act,1,1986,{4,0,0,0,11}},S)),
    ?assertNot(locomotion_blocks({context_act,1,1980,{1,4,4,0,0}},S)),
    ?assert(locomotion_blocks({forage,1},S)),
    ?assertMatch({reply,{error,<<"You are busy">>},_},start_or_run(S,P,1986,Job)),
    ?assertMatch({reply,{error,<<"You are busy">>},_},start_or_run(S,P,1980,Establish)),
    ?assertMatch({reply,{error,<<"Disengage before starting work">>},_},
        start_or_run(S,P#{combat=>#{target=>2}},1986,Job)),
    [?assertMatch({reply,{error,<<"You need stable footing first">>},_},start_or_run(S,P,A,J))
        ||{A,J}<-[{1980,Job},{1986,Establish},{1980,{expansion,1980,{item,11},none}},
            {1986,{expansion,1986,{item,11},none}},
            {1986,{rappel_recover,{item,11},12}},{4,{forage_tile,4,4}}]],
    Recovering=P#{busy=>#{action_id=>1986,job=>Job}},
    ?assert(climbing_rope_work(Recovering)),
    ?assert(climbing_rope_work(P#{busy=>#{action_id=>1980,job=>Establish}})),
    ?assertNot(climbing_rope_work(P#{busy=>#{action_id=>4,job=>{forage_tile,4,4}}})),
    Falling=Recovering#{locomotion=>#{mode=>falling,z=>10.05}},
    ?assertNot(climbing_rope_work(Falling)),
    ?assert(locomotion_blocks({context_act,1,1986,{4,0,0,0,11}},S#state{players=#{1=>Falling}})),
    ?assert(locomotion_blocks({context_act,1,1980,{1,4,4,0,0}},S#state{players=#{1=>Falling}})),
    ?assertMatch({reply,{error,<<"You need stable footing first">>},_},start_or_run(S,Falling,1986,Job)),
    ?assertMatch({reply,{error,<<"You need stable footing first">>},_},start_or_run(S,Falling,1980,Establish)).

rappel_recovery_release_waits_for_cache_barrier_test()->
    {ok,Usage}=yonder_rappel_usage:start_link(),
    Admission=atomics:new(2,[]),ets:new(yonder_read_cache,[named_table,public,set]),
    ets:insert(yonder_read_cache,{handle,self(),Admission}),
    try
        ok=yonder_rappel_usage:claim(11,1,recover),
        P=#{id=>1,rappel_recovery_pending=>11},
        Deferred=defer_rappel_recovery_release(#state{players=#{1=>P}},1),
        ?assertNot(maps:is_key(rappel_recovery_pending,maps:get(1,Deferred#state.players))),
        ?assert(yonder_rappel_usage:recover_ready(11,1)),
        ?assertEqual(1,map_size(Deferred#state.rappel_releases)),
        Ref=receive {invalidate,_,R,[]}->R after 1000->error(no_cache_barrier) end,
        %% Departure cannot release the lease before another region has been
        %% told its old line replica is dirty: ownership moved to the barrier.
        release_changed_rappel(maps:get(1,Deferred#state.players),#{}),
        ?assert(yonder_rappel_usage:recover_ready(11,1)),
        {noreply,Released}=world_info({yonder_cache,Ref,invalidated},Deferred#state{players=#{}}),
        ?assertEqual(#{},Released#state.rappel_releases),
        ?assertNot(yonder_rappel_usage:recover_ready(11,1))
    after ets:delete(yonder_read_cache),gen_server:stop(Usage) end.

rappel_recovery_barrier_retries_busy_admission_test()->
    {ok,Usage}=yonder_rappel_usage:start_link(),
    Admission=atomics:new(2,[]),atomics:put(Admission,2,64),
    ets:new(yonder_read_cache,[named_table,public,set]),
    ets:insert(yonder_read_cache,{handle,self(),Admission}),
    try
        ok=yonder_rappel_usage:claim(11,1,recover),
        Deferred=defer_rappel_recovery_release(#state{players=#{1=>#{id=>1,rappel_recovery_pending=>11}}},1),
        ?assertEqual(64,atomics:get(Admission,2)),
        ?assert(yonder_rappel_usage:recover_ready(11,1)),
        ?assertEqual(1,map_size(Deferred#state.rappel_releases)),
        atomics:put(Admission,2,0),
        Retry=receive {rappel_release_retry,_}=M->M after 1000->error(no_cache_retry) end,
        {noreply,Waiting}=world_info(Retry,Deferred),
        ?assertEqual(1,map_size(Waiting#state.rappel_releases)),
        ?assert(yonder_rappel_usage:recover_ready(11,1)),
        Ref=receive {invalidate,_,R,[]}->R after 1000->error(no_cache_barrier) end,
        {noreply,_}=world_info({yonder_cache,Ref,invalidated},Waiting),
        ?assertNot(yonder_rappel_usage:recover_ready(11,1))
    after ets:delete(yonder_read_cache),gen_server:stop(Usage) end.

rappel_claim_rechecks_remote_replica_dirtiness_test()->
    ets:new(yonder_replica_dirty,[named_table,public,set]),
    Line=#{rappel=>#{path=>[{31.8,10.0,8.0},{32.1,10.0,4.0}]}},
    S=#state{items=#{11=>Line}},
    try lists:foreach(fun(Kind)->
        ets:insert(yonder_replica_dirty,{{self(),{Kind,1,0}},true}),
        %% Check every line footprint, including its remote side. No terrain
        %% storage call is necessary while the committed removal is dirty.
        ?assertNot(rappel_resident(S,11)),
        ets:delete_all_objects(yonder_replica_dirty)
    end,[objects,animal_objects,loose_objects])
    after ets:delete(yonder_replica_dirty) end.
confirmed_death_keeps_recovery_timer_test()->
    Ref=erlang:send_after(60000,self(),unused_death_retry),
    P=(yonder_player:new(<<"recover">>,{1.5,1.5}))#{id=>1,awaiting_respawn=>true,
        respawn_confirmed=>true,condition_timer=>Ref,condition_timer_ms=>1000},
    S=#state{players=#{1=>P}},
    try
        {_,Followed}=schedule_followup(S,P),
        ?assertEqual(Ref,maps:get(condition_timer,Followed)),
        ?assert(is_integer(erlang:read_timer(Ref)))
    after erlang:cancel_timer(Ref) end.

emotes_bypass_work_and_reject_replay_test()->
    Tables=[yonder_emote_cooldowns,yonder_player_replicas,yonder_region_routes,yonder_player_cells],
    [ets:new(T,[named_table,public,case T of yonder_player_cells->bag;_->set end])||T<-Tables],
    put(yonder_store_pg,#{world=><<"emote-test">>,commits=>yonder_commits:new()}),
    try
        P=(yonder_player:new(<<"Alice">>,{255.5,10.0}))#{id=>1,session=>self(),
            busy=>working,action_queue=>[queued],rest=>#{mode=>sitting},locomotion=>#{mode=>falling,z=>1.0}},
        Remote=#{id=>2,username=><<"Bob">>,session=>self(),x=>256.5,y=>10.0,z=>1.0,
            region=>{1,0},owner=>self(),token=>current},
        ets:insert(yonder_region_routes,{{1,0},self(),current}),ets:insert(yonder_player_replicas,{2,Remote}),
        ets:insert(yonder_player_cells,{yonder_map:aoi_cell(256.5,10.0),2,self()}),
        S=#state{players=#{1=>P},width=512,height=512},Request={context_act,1,1974,{5,0,0,0,2}},
        ?assertEqual(pass,maybe_queue(Request,S)),?assertEqual(none,action_environment(Request,S)),
        ?assertNot(locomotion_blocks(Request,S)),?assertEqual(S,rest_request(S,Request)),
        ForgedSurface={context_act,1,1974,{12,0,0,0,8,9}},
        ?assertEqual(ready,preflight(ForgedSurface,undefined,S,0)),
        ?assertMatch({reply,{error,<<"Choose another living player">>},S},handle_immediate_call(ForgedSurface,undefined,S)),
        ?assertMatch({reply,{error,_},S},handle_unblocked_call({command,1,<<0:128>>,0,Request},undefined,S)),
        ?assertEqual({reply,{ok,[]},S},world_call(Request,undefined,S)),
        receive {push,{emote,15,1,2,255.5,10.0,1.0,<<"Alice farts on Bob.">>}}->ok
        after 1000->error(missing_emote) end,
        ?assertMatch({reply,{error,<<"Wait a moment before another emote">>},S},world_call(Request,undefined,S)),
        ?assertMatch({reply,{error,_},S},world_call({context_act,1,1974,{4,0,0,0,2}},undefined,S)),
        receive {push,_}->error(duplicate_or_mutating_emote) after 0->ok end
    after erase(yonder_store_pg),[ets:delete(T)||T<-Tables] end.

pile_drop_queue_does_not_depend_on_activated_item_test()->
    P=(yonder_player:new(<<"dropper">>,{10.5,10.5}))#{inventory=>[yonder_item:new(11,dirt,20.0)],selected=>0},
    ?assertNotEqual(none,yonder_water:selection(P)),
    ?assertEqual(none,queue_tool({context_act,1,31,{6,0,0,0,12}},P)),
    ?assertEqual(none,queue_tool({drop_pile,1,[12,13]},P)).

submerged_land_work_is_blocked_without_blocking_diving_inventory_test()->
    Dirt=yonder_item:new(11,dirt,20.0),Pearl=yonder_item:new(12,white_pearl,20.0),
    P=(yonder_player:new(<<"diver">>,{10.5,10.5}))#{id=>1,inventory=>[Dirt,Pearl],selected=>0,
        locomotion=>#{mode=>diving,z=>-10.0}},S=#state{players=#{1=>P}},
    Tile={1,10,10,0,0},Edge={2,10,10,0,0},Inv={6,0,0,0,12},Ground={4,0,0,0,12},
    [begin ?assert(locomotion_blocks(R,S)),
        ?assertMatch({reply,{error,<<"You need stable footing first">>},_},world_call(R,unused,S))
     end||R<-[{forage,1},{dig,1},{place,1,{h,10,10}},
        {context_act,1,4,Tile},{context_act,1,9,Tile},{context_act,1,600,Edge},
        {context_act,1,414,Ground},{context_act,1,422,Ground},
        {drop,1},{drop_items,1,[11],{10,10}},{fill_retry,1,11,{10,10}}]],
    [?assertNot(locomotion_blocks(R,S))||R<-[{context_act,1,2100,Tile},
        {context_act,1,1,Tile},{context_act,1,2110,Inv},{context_act,1,10,Inv},
        {context_act,1,5,Ground},{context_act,1,6,Ground},{context_act,1,2,Inv},{drop_items,1,[12]},
        {context_act,1,31,{6,0,0,0,11}},{drop_pile,1,[11,12]}]],
    Surface=P#{locomotion=>#{mode=>walking,z=>0.05}},
    ?assertNot(locomotion_blocks({forage,1},S#state{players=#{1=>Surface}})).

land_work_started_above_water_cannot_complete_after_diving_test()->
    P=(yonder_player:new(<<"diver">>,{10.5,10.5}))#{locomotion=>#{mode=>diving,z=>-10.0}},
    %% Storage continuations can resume a requested action after the player dives.
    ?assertEqual({reply,{error,<<"You need stable footing first">>},#state{}},
        start_or_run(#state{},P,4,{forage_tile,10,10})),
    [?assertEqual({error,<<"You need stable footing first">>,#state{}},run_job(#state{},P,Job))
        ||Job<-[{forage_tile,10,10},{dig_tile,10,10,9},{chop_tree,1,9},
            {expansion,600,{edge,h,10,10},9},{expansion,422,{item,1},9}]],
    ?assertNot(diving_land_job({expansion,2100,{tile,10,10},none})),
    ?assertNot(diving_land_job({expansion,2110,{inv,1},none})),
    ?assertNot(diving_land_job({craft,20,1,9})).

player_only_settlement_preserves_existing_player_views_test()->
    Parent=self(),Ref=make_ref(),
    Session=spawn(fun()->receive
        stop->Parent!{Ref,unchanged};
        {push,Message}->Parent!{Ref,{unexpected,Message}}
    end end),
    Player=(yonder_player:new(<<"unchanged-neighbour">>,{10.5,10.5}))#{
        id=>10001,session=>Session,lock_blocked=>undefined},
    State=#state{players=#{10001=>Player}},
    %% A join without ground changes must not initialise another player's
    %% lock overlay, publish its replica, or require world/storage services.
    try
        ?assertEqual(State,apply_ground_effects(State,[],[])),
        ?assertEqual(undefined,get({yonder_router,published,10001})),
        Session!stop,
        receive {Ref,Result}->?assertEqual(unchanged,Result)
        after 1000->error(missing_view_check) end
    after Session!stop end.

expansion_dormancy_blocks_cached_items_and_delayed_wakes_test()->
    W= <<"dormant-world">>,Previous=get(yonder_store_pg),
    put(yonder_store_pg,#{world=>W,generation=>1}),
    I=#{id=>700,type=>furnace,tile_x=>10,tile_y=>10,lit=>true,thermal_tick=>0},
    S=#state{items=#{700=>I}},
    try
        yonder_simulation_interest:with_scope(W,[],fun()->
            ?assertNot(expansion_item_active(I)),
            ?assertEqual({noreply,S},world_info({expansion_wake,0,0,700},S)),
            ?assertEqual(undefined,get({expansion_wake,700})),
            put({expansion_wake,700},{0,0}),
            ?assertEqual({noreply,S},world_info({expansion_settle,700,50},S)),
            ?assertEqual(undefined,get({expansion_wake,700})),
            ?assertEqual({noreply,S},world_info(expansion_tick,S))
        end),
        yonder_simulation_interest:with_scope(W,[{0,0}],fun()->?assert(expansion_item_active(I)) end),
        yonder_simulation_interest:with_scope(W,[{1,0}],fun()->
            ?assert(expansion_item_active(#{tiles=>[{31,1},{32,1}],sections=>#{}}))
        end)
    after erase({expansion_wake,700}),case Previous of undefined->erase(yonder_store_pg);_->put(yonder_store_pg,Previous) end end.

surface_prop_turn_changes_visible_parent_test()->
    C=yonder_item:new(3,clay_lamp,80.0),I=(yonder_item:new(2,table,80.0))#{surface_items=>#{0=>C}},
    Turned=I#{surface_items=>#{0=>C#{surface_turn=>1}}},
    ?assertNotEqual(item_vis(I),item_vis(Turned)),
    ?assertEqual(item_vis(Turned),item_vis(Turned#{surface_items=>#{0=>C#{surface_turn=>1,thermal_tick=>123}}})).

mine_collapse_and_clear_publish_live_geometry_test()->
    Tables=[yonder_chunk_subscribers,yonder_player_replicas,yonder_region_routes],
    [ets:new(T,[named_table,public,set])||T<-Tables],
    Now=erlang:system_time(millisecond),
    Mine=#{floor=>90.0,rise=>0,dir=>0,entrance=>true,status=>open,links=>#{0=>3},
        mineral=>rock,support_until=>0,collapse_at=>Now-1,collapse_timing_version=>2,visual_at=>Now-1000},
    I=(yonder_item:new(2,mine_section,1.0))#{tile_x=>10,tile_y=>10,mining=>Mine},
    try
        ets:insert(yonder_chunk_subscribers,{{0,0},1,self()}),
        ets:insert(yonder_region_routes,{{0,0},self(),test}),
        ets:insert(yonder_player_replicas,{1,#{region=>{0,0},owner=>self(),token=>test,session=>self()}}),
        %% Movement already sees expired rubble. The committed transition must
        %% still notify a connected observer without a new snapshot or relog.
        ?assertEqual(rubble,yonder_mining:status(I,Now)),
        New=yonder_expansion:evolve(I,Now),
        Initial=#state{items=#{2=>I}},
        Collapsed=apply_decay(Initial,#{old=>I,next=>New}),
        receive {push,{item_spawned,#{id:=2,mining:=#{status:=rubble}}}}->ok
        after 100->?assert(false) end,
        ?assertEqual(New,maps:get(2,Collapsed#state.items)),
        Later=yonder_expansion:evolve(New,Now+1000),
        ?assertEqual(item_vis(New),item_vis(Later)),
        Quiet=apply_decay(Collapsed,#{old=>New,next=>Later}),
        receive {push,{item_spawned,_}}->?assert(false) after 0->ok end,
        Cleared=Later#{mining=>(maps:get(mining,Later))#{status=>open,visual_at=>Now+1000,
            collapse_at=>Now+1000+yonder_mining_config:get(unsupported_life_ms)}},
        _=apply_decay(Quiet,#{old=>Later,next=>Cleared}),
        receive {push,{item_spawned,#{id:=2,mining:=#{status:=open}}}}->ok
        after 100->?assert(false) end
    after [ets:delete(T)||T<-Tables] end.

vase_flower_visibility_tracks_identity_colour_condition_and_expiry_test()->
    F=(yonder_item:new(3,bouquet,80.0))#{floral=>#{colour=>{0.2,0.3,0.4}}},V=yonder_item:new(2,ceramic_vase,80.0),
    Full=V#{vase_flowers=>F},?assertNotEqual(item_vis(V),item_vis(Full)),
    [?assertNotEqual(item_vis(Full),item_vis(V#{vase_flowers=>Changed}))||Changed<-[
        F#{id=>4},F#{damage=>1},F#{floral=>#{colour=>{0.8,0.7,0.6}}}]],
    ?assertEqual(item_vis(Full),item_vis(V#{vase_flowers=>F#{last_decay_ms=>999999,decay_state=>{0,0.4}}})),
    Host=(yonder_item:new(5,table,80.0))#{surface_items=>#{0=>Full}},
    ?assertNotEqual(item_vis(Host),item_vis(Host#{surface_items=>#{0=>V}})).

vase_actions_preserve_sitting_test()->
    P=(yonder_player:new(<<"seated-florist">>,{10.5,10.5}))#{id=>1,rest=>#{mode=>sitting,support=>9}},
    S=#state{players=#{1=>P}},
    [?assertEqual(S,rest_request(S,{context_act,1,A,T}))||A<-[1949,1950],T<-[{4,0,0,0,2},{12,0,0,0,2,3}]].

fishing_preserves_sitting_but_worm_gathering_and_sleep_do_not_test()->
    Tables=[yonder_player_cells,yonder_chunk_subscribers,yonder_player_subscriptions,
        yonder_player_replicas,yonder_player_names,yonder_region_routes],
    [ets:new(T,[named_table,public,case lists:member(T,[yonder_player_cells,yonder_chunk_subscribers]) of true->bag;false->set end])||T<-Tables],
    put(yonder_region_identity,{{0,0},test}),
    try
        C=maps:from_list([{{X,Y},{case X=<3 of true->10;false-> -20 end,dirt,-30}}
            ||X<-lists:seq(0,12),Y<-lists:seq(0,12)]),
        Corners=C#{habitat_pages=>#{{0,0}=>binary:copy(<<85>>,256)}},
        P=(yonder_player:new(<<"seated-fisher">>,{3.1,4.5}))#{id=>1,session=>self(),selected=>0,
            inventory=>[yonder_item:new(2,fishing_rod,1),yonder_item:new(3,worms,1,0.05)],
            rest=>#{mode=>sitting,support=>9}},
        S=#state{width=12,height=12,corners=Corners,players=#{1=>P},items=#{}},
        Fish={context_act,1,750,{1,4,4,0,0}},
        ?assertEqual(S,rest_request(S,Fish)),
        ?assertEqual(ok,yonder_fishing:check(world_view(S),P,750,{tile,4,4})),
        ?assertMatch({error,_},yonder_fishing:check(world_view(S),P#{inventory=>[hd(maps:get(inventory,P))]},750,{tile,4,4})),
        ?assertMatch({error,_},yonder_fishing:check(world_view(S),P,750,{tile,2,4})),
        Gather=rest_request(S,{context_act,1,751,{1,2,4,0,0}}),
        ?assertEqual(standing,yonder_rest:mode(maps:get(1,Gather#state.players))),
        Sleeping=S#state{players=#{1=>P#{rest=>#{mode=>sleeping,support=>9}}}},
        Awake=rest_request(Sleeping,Fish),
        ?assertEqual(standing,yonder_rest:mode(maps:get(1,Awake#state.players)))
    after
        [ets:delete(T)||T<-Tables],erase(yonder_region_identity),erase({yonder_router,published,1})
    end.

carried_vase_settlement_releases_live_flowers_only_when_host_is_lost_test()->
    Now=decay_now(),F=(yonder_item:new(3,bouquet,80.0))#{last_decay_ms=>Now},
    V=(yonder_item:new(2,ceramic_vase,80.0))#{last_decay_ms=>Now,vase_flowers=>F},
    P=(yonder_player:new(<<"carried-florist">>,{10.5,10.5}))#{inventory=>[V#{damage=>100}],mine_cell=>27,floor_z=>-4.0},
    {After,Messages}=plan_player_settlement(P,Now),?assertEqual([],maps:get(inventory,After)),
    Plan=settlement_plan(P,After,Messages),[{put,Released}]=maps:get(ground,Plan),
    ?assertEqual(3,maps:get(id,Released)),?assertEqual(bouquet,maps:get(type,Released)),
    ?assertEqual({10,10},{maps:get(tile_x,Released),maps:get(tile_y,Released)}),
    ?assertEqual({27,-4.0},{maps:get(mine_cell,Released),maps:get(floor_z,Released)}),
    WithDeadFlowers=P#{inventory=>[V#{vase_flowers=>F#{damage=>100}}]},
    {Empty,Msgs}=plan_player_settlement(WithDeadFlowers,Now),
    [EmptyVase]=maps:get(inventory,Empty),?assertNot(maps:is_key(vase_flowers,EmptyVase)),
    ?assertEqual([],maps:get(ground,settlement_plan(WithDeadFlowers,Empty,Msgs),[])).

carried_vase_expiry_aboard_ship_recovers_same_flower_atomically_test()->
    Now=decay_now(),F=(yonder_item:new(yonder_identity:entity(item,3),bouquet,63.0))#{last_decay_ms=>Now,damage=>12,decay_state=>{12,12.375}},
    V=(yonder_item:new(yonder_identity:entity(item,2),ceramic_vase,80.0))#{last_decay_ms=>Now,vase_flowers=>F,damage=>100},
    Actor=yonder_identity:entity(player,1),
    P=(yonder_player:new(<<"deck-florist">>,{10.5,10.5}))#{id=>1,entity_id=>Actor,inventory=>[V],ship_id=>9},
    {After,Messages}=plan_player_settlement(P,Now),?assertEqual([F],maps:get(inventory,After)),
    Plan=settlement_plan(P,After,Messages),?assertEqual([],maps:get(ground,Plan,[])),
    Row=fun(Id,Kind,Parent,Payload)->#{id=>Id,kind=>Kind,container_id=>Parent,payload=>Payload,
        revision=>1,owner_epoch=>1,region_x=>0,region_y=>0,chunk_x=>0,chunk_y=>0,
        payload_version=>1,deleted=>false,buried=>false} end,
    Vid=maps:get(id,V),Fid=maps:get(id,F),Rows=#{
        Actor=>Row(Actor,player,null,yonder_transfer_pg:player_payload(P)),
        Vid=>Row(Vid,item,Actor,yonder_transfer_pg:item_payload(V)),
        Fid=>Row(Fid,item,Vid,yonder_transfer_pg:item_payload(F))},
    {ok,{mutate,_,_,_,_,_,_,Writes,_}}=yonder_expansion_pg:request(<<"world">>,1,<<"deck-vase">>,
        crypto:hash(sha256,<<"deck-vase">>),Plan,Rows,#{}),
    [FlowerRow]=[R||{put,R}<-Writes,maps:get(id,R)=:=Fid],
    ?assertEqual(Actor,maps:get(container_id,FlowerRow)),
    {Again,AgainMessages}=plan_player_settlement(After,Now),?assertEqual([F],maps:get(inventory,Again)),
    ?assertEqual([],maps:get(ground,settlement_plan(After,Again,AgainMessages),[])),
    {Empty,_}=plan_player_settlement(P#{inventory=>[V#{vase_flowers=>F#{damage=>100}}]},Now),
    ?assertEqual([],maps:get(inventory,Empty)).

surface_turn_preserves_sitting_and_own_support_rejection_test()->
    P=(yonder_player:new(<<"seated-turner">>,{10.5,10.5}))#{id=>1,rest=>#{mode=>sitting,support=>9}},
    S=#state{players=#{1=>P}},
    [?assertEqual(S,rest_request(S,{context_act,1,A,{12,0,0,0,2,3}}))||A<-[1942,1943]],
    [?assertEqual(S,rest_request(S,{context_act,1,A,{4,0,0,0,9}}))||A<-[1942,1943]].

rest_anchor_requires_clear_dry_walkable_approach_test()->
    P=(yonder_player:new(<<"rest-collision">>,{1.8,2.5}))#{id=>1},
    R=#{x=>2.1,y=>2.5},
    C=maps:from_list([{{X,Y},{40,dirt,20}}||X<-lists:seq(0,8),Y<-lists:seq(0,8)]),
    S=#state{width=8,height=8,corners=C,walls=#{},trees=#{},tree_at=#{},items=#{}},
    ?assert(rest_destination(S,P,R)),
    ?assertNot(rest_destination(S#state{walls=#{{v,2,2}=>{stone_wall,80.0}}},P,R)),
    ?assertNot(rest_destination(S,P,R#{x=>2.8})),
    Wet=maps:map(fun(_,_) -> {-20,dirt,-30} end,C),
    ?assertNot(rest_destination(S#state{corners=Wet},P,R)),
    Slope=C#{{2,2}=>{80,dirt,20},{2,3}=>{80,dirt,20}},
    ?assertNot(rest_destination(S#state{corners=Slope},P,R)),
    Tree=#{tile_x=>2,tile_y=>2,ox=>0.1,oy=>0.5,scale=>128},
    ?assertNot(rest_destination(S#state{tree_at=#{{2,2}=>99},trees=#{99=>Tree}},P,R)).


movement_progresses_between_busy_callbacks_without_continuation_backlog_test()->
    T=yonder_motion:new(),Now=erlang:monotonic_time(microsecond),
    [ets:insert(T,{I,self(),1,0.0,0,0,0,Now})||I<-lists:seq(1,100)],
    Initial=#state{motion=T,motion_tick_us=Now-25000,players=#{}},
    Refs=[make_ref()||_<-lists:seq(1,20)],
    try
        %% Do not consume the continuation until all other callbacks run:
        %% movement must still finish, and each foreground probe must reply.
        Final=lists:foldl(fun(Ref,S)->
            {noreply,Next}=handle_cast({metrics_probe,self(),Ref,Now},S),Next end,Initial,Refs),
        ?assertEqual(0,ets:info(T,size)),?assertEqual(none,Final#state.motion_work),
        [receive {metrics_probe,Ref,Now}->ok after 100->error(starved_foreground) end||Ref<-Refs],
        receive continue_motion->ok after 100->error(missing_continuation) end,
        receive continue_motion->error(duplicate_continuation) after 0->ok end,
        {noreply,Drained}=handle_info(continue_motion,Final),
        ?assertNot(Drained#state.motion_continue_pending)
    after ets:delete(T) end.

elapsed_slice_preserves_remaining_work_test()->
    %% An already expired budget still permits one item, then preserves the
    %% remainder in order. Successive slices eventually process everything.
    Work=lists:seq(1,30),F=fun(I,A)->[I|A] end,
    {Done,Rest}=work_slice(Work,[],F,16,erlang:monotonic_time(microsecond)-1),
    ?assertEqual([1],Done),?assertEqual(lists:seq(2,30),Rest),
    {All,[]}=work_slice(Rest,Done,F,30,erlang:monotonic_time(microsecond)+1000000),
    ?assertEqual(Work,lists:reverse(All)).

unchanged_structure_refresh_avoids_rebuild_test()->
    ets:new(yonder_metrics,[named_table,public,set]),
    Door=#{id=>1,edge=>{0,1,1},construction=>#{type=>wooden_door,progress=>1,required=>1,quality=>60.0}},
    Initial=#state{items=#{1=>Door},expansion_walls=yonder_expansion:blocked_edges(#{1=>Door}),locked_doors=#{}},
    try
        [begin New=Initial#state{items=#{1=>Door#{thermal_tick=>N}}},
            ?assertEqual(New,refresh_structure_indices(New,Initial#state.items,[1])) end||N<-lists:seq(1,100)],
        ?assertEqual([],ets:lookup(yonder_metrics,structure_index_rebuilds)),
        Open=Door#{construction=>(maps:get(construction,Door))#{open=>true}},
        Updated=refresh_structure_indices(Initial#state{items=#{1=>Open}},Initial#state.items,[1]),
        ?assertEqual(#{},Updated#state.expansion_walls),
        ?assertEqual([{structure_index_rebuilds,1}],ets:lookup(yonder_metrics,structure_index_rebuilds))
    after ets:delete(yonder_metrics) end.

loose_item_updates_preserve_structure_indices_test()->
    Edge={0,1,1},Lock=yonder_item:new(3,lock,40.0),
    Section=#{type=>wooden_door,progress=>1,required=>1,quality=>60.0,fitted_lock=>Lock},
    Door=#{id=>1,edge=>Edge,construction=>Section},Stick=yonder_item:new(2,stick,40.0),
    Items=#{1=>Door,2=>Stick},
    Initial=#state{items=Items,expansion_walls=yonder_expansion:blocked_edges(Items),
        locked_doors=yonder_lock:door_locks(Items)},
    ?assert(maps:is_key(Edge,Initial#state.expansion_walls)),
    ?assert(maps:is_key(Edge,Initial#state.locked_doors)),
    Loose=Initial#state{items=maps:remove(2,Items)},
    ?assertEqual(Loose,refresh_structure_indices(Loose,Items,[2])),
    OpenDoor=Door#{construction=>maps:remove(fitted_lock,Section#{open=>true})},
    Open=refresh_structure_indices(Initial#state{items=Items#{1=>OpenDoor}},Items,[1]),
    ?assertEqual(#{},Open#state.expansion_walls),?assertEqual(#{},Open#state.locked_doors),
    %% Old structure metadata still forces invalidation when a replacement
    %% loses those fields entirely, including page eviction of the last door.
    Removed=refresh_structure_indices(Initial#state{items=#{2=>Stick}},Items,[1]),
    ?assertEqual(#{},Removed#state.expansion_walls),?assertEqual(#{},Removed#state.locked_doors),
    Added=refresh_structure_indices(Removed#state{items=Items},Removed#state.items,[1]),
    ?assertEqual(Initial#state.expansion_walls,Added#state.expansion_walls),
    ?assertEqual(Initial#state.locked_doors,Added#state.locked_doors).

quarry_completion_keeps_selected_corner_test()->
    Pick=yonder_item:new(1,metal_pickaxe,50.0),
    P=(yonder_player:new(<<"quarry worker">>,{0.25,0.25}))#{inventory=>[Pick],selected=>0},
    S=#state{},
    %% The original corner was (1,1). Forced relocation inside the same tile
    %% must not redirect the delayed action or allocate any material output.
    ?assertEqual({error,<<"The selected quarry corner changed">>,S},
        plan_job(S,P,{quarry,{tile,0,0},1,{1,1}})).

terrain_release_gives_oldest_live_action_its_turn_test()->
    P=fun(Seq,Deadline,Keys)->#{busy=>#{seq=>Seq,ref=>make_ref(),terrain_retry=>#{keys=>Keys,deadline=>Deadline}}} end,
    Old=P(7,200,[{1,1}]),New=P(8,300,[{1,1}]),Other=P(9,150,[{2,2}]),
    Players=#{1=>Old,2=>New,3=>Other,4=>P(10,99,[{1,1}]),5=>(P(11,160,[{1,1}]))#{leaving=>true}},
    ?assertMatch({200,1,7,_},oldest_terrain_waiter(Players,[{1,1}],100)),
    ?assertMatch({150,3,9,_},oldest_terrain_waiter(Players,[{2,2}],100)),
    ?assertMatch({300,2,8,_},oldest_terrain_waiter(Players#{1=>#{busy=>none}},[{1,1}],100)),
    ?assertEqual(none,oldest_terrain_waiter(Players,[{9,9}],100)).

terrain_retry_retains_deadline_and_respects_cancellation_test()->
    ets:new(yonder_replica_dirty,[named_table,public,set]),
    P=yonder_strength:refresh((yonder_player:new(<<"digger">>,{10.75,10.75}))#{id=>1,
        session=>self(),action_seq=>7,busy=>none}),
    S=#state{width=32,height=32,players=#{1=>P}},
    Original=#{seq=>7,action_id=>9,job=>{dig_tile,10,10,99},command=>#{wire=><<1:128>>}},
    Busy=terrain_completion_state(S,P,Original),
    #{terrain_retry:=Retry}=Busy,#{deadline:=Deadline}=Retry,
    Context=#{kind=>job,player=>1,action=>9,terrain_retry=>Busy},
    try
        {true,Next}=retry_terrain_action(S,Context,terrain_revision_conflict),
        #{busy:=Waiting}=maps:get(1,Next#state.players),
        ?assertEqual(Retry,maps:get(terrain_retry,Waiting)),
        ?assertEqual(maps:get(command,Original),maps:get(command,Waiting)),
        ?assertEqual(Waiting,terrain_completion_state(Next,P,Waiting)),
        ?assertEqual([{{self(),{0,0}},true}],ets:tab2list(yonder_replica_dirty)),
        erlang:cancel_timer(maps:get(ref,Waiting)),
        ?assertNot(retry_terrain_action(S,Context#{terrain_retry=>Busy#{terrain_retry=>Retry#{deadline=>Deadline-3001}}},busy)),
        [?assertNot(retry_terrain_action(S#state{players=#{1=>Altered}},Context,busy))
            ||Altered<-[P#{action_seq=>8},P#{leaving=>true},P#{busy=>#{seq=>8}},P#{session=>none}]],
        ?assertNot(retry_terrain_action(S,Context,quarry_building_protected))
    after ets:delete(yonder_replica_dirty),receive {action_complete,1,7}->ok after 0->ok end end.

terrain_refresh_retains_height_and_objects_test()->
    S=#state{width=64,height=64,corners=charged_height_page,items=#{123=>unchanged},
        terrain_cache=yonder_cache:new(1048576),streams=yonder_streams:new(),terrain_age=gb_trees:from_orddict([{1,{0,0}}])},
    Refreshed=refresh_replica_ready({0,0},S),
    ?assertEqual(S#state.corners,Refreshed#state.corners),
    ?assertEqual(S#state.items,Refreshed#state.items),
    ?assertEqual(S#state.terrain_age,Refreshed#state.terrain_age),
    ?assertEqual([{1,1}],tile_read_pages(S,63,63)),
    ?assertEqual([{0,0}],tile_read_pages(S#state{width=32,height=32},31,31)).

conceptual_name_skips_work_queue_and_timer_test()->
    I=yonder_item:new(3,banner,80.0),
    P=(yonder_player:new(<<"keeper">>,{10.5,10.5}))#{id=>1,inventory=>[I],selected=>none,
        busy=>working,combat=>#{target=>9},locomotion=>#{mode=>climbing}},
    S=#state{players=#{1=>P},items=#{}},Request={identity,1,1400,3,0,<<"Dawn">>},
    ?assertEqual(none,queue_actor(Request)),?assertNot(locomotion_blocks(Request,S)),
    {await_economy,Plan,S}=start_identity(S,P,1400,3,0,<<"Dawn">>),
    ?assertEqual(working,maps:get(busy,maps:get(player,Plan))),
    ?assertNot(lists:keymember(action_started,1,maps:get(messages,Plan))).

lock_completion_revalidates_test()->
    Pick=yonder_item:new(10,lockpicks,80.0),Old=yonder_item:new(11,lock,80.0),New=yonder_item:new(12,lock,80.0),
    Chest=(yonder_item:new(13,chest,80.0))#{tile_x=>10,tile_y=>10,fitted_lock=>New},
    P0=yonder_player:new(<<"picker">>,{10.5,10.5}),
    P=P0#{id=>1,inventory=>[Pick],selected=>0,skills=>(maps:get(skills,P0))#{lockpicking=>40.0}},
    S=#state{width=32,height=32,corners=dry_item_fixture_corners(),items=#{13=>Chest},walls=#{}},
    ?assertMatch({error,_,S},plan_job(S,P,{lock,1252,{item,13},10,maps:get(id,Old)})),
    ?assertMatch({error,_,S},plan_job(S,P#{selected=>none},{lock,1252,{item,13},10,12})),
    ?assertEqual(0,yonder_item:damage(Pick)).

improvement_completion_revalidates_bound_material_and_target_test()->
    Now=erlang:system_time(millisecond),
    Stick=(yonder_item:new(10,stick,80.0))#{last_decay_ms=>Now+60000},
    Die=(yonder_item:new(11,carved_die,20.0))#{last_decay_ms=>Now+60000},
    P=(yonder_player:new(<<"improver">>,{10.5,10.5}))#{id=>1,inventory=>[Stick,Die],selected=>0},
    S=#state{width=32,height=32,corners=dry_item_fixture_corners(),items=#{},walls=#{}},T={inv,11},
    {ok,Signature}=yonder_improvement:signature(world_view(S),P,T),Job={improvement,2161,T,Signature},
    ?assertMatch({error,_,S},plan_job(S,P#{selected=>none},Job)),
    ?assertMatch({error,_,S},plan_job(S,P#{inventory=>[Stick#{id=>12},Die]},Job)),
    ?assertMatch({error,_,S},plan_job(S,P#{inventory=>[Stick,Die#{quality=>21.0}]},Job)),
    ?assertMatch({error,_,S},plan_job(S,P#{inventory=>[Stick]},Job)),
    ?assertEqual(0,yonder_item:damage(Die)).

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

surface_container_sibling_changes_keep_viewers_and_rows_refresh_test()->
    Now=erlang:system_time(millisecond)+60000,
    F=(yonder_item:new(3,bread,80.0))#{last_decay_ms=>Now},
    C=(yonder_item:new(2,reed_table_basket,80.0))#{contents=>[F],last_decay_ms=>Now},
    Cup=(yonder_item:new(4,wooden_cup,80.0))#{last_decay_ms=>Now},
    H=(yonder_item:new(1,table,80.0))#{tile_x=>10,tile_y=>10,last_decay_ms=>Now,surface_items=>#{1=>C,2=>Cup}},
    P0=(yonder_player:new(<<"surface-viewer">>,{10.5,10.5}))#{id=>10,session=>self(),lock_blocked=>#{}},
    W=#{width=>32,height=>32,corners=>dry_item_fixture_corners(),items=>#{1=>H}},
    {ok,P,_}=yonder_surface_container:open(W,P0,{surface_item,1,1,2},Now),
    S=#state{width=32,height=32,corners=dry_item_fixture_corners(),items=#{1=>H},players=#{10=>P},container_viewers=#{2=>#{10=>true}}},
    Other=H#{surface_items=>#{1=>C,2=>Cup#{damage=>1}}},
    Kept=refresh_changed_container(S#state{items=#{1=>Other}},H,Other),
    ?assertEqual(P,maps:get(10,Kept#state.players)),
    receive {push,{container_closed,_}}->?assert(false);{push,{container,_,_,_}}->?assert(false) after 0->ok end,
    Empty=Other#{surface_items=>#{1=>C#{contents=>[]},2=>Cup}},
    Updated=refresh_changed_container(Kept#state{items=#{1=>Empty}},Other,Empty),
    receive {push,{container,2,_,[]}}->ok after 100->?assert(false) end,
    Without=maps:remove(surface_items,Empty),
    Closed=refresh_changed_container(Updated#state{items=#{1=>Without}},Empty,Without),
    receive {push,{container_closed,2}}->ok after 100->?assert(false) end,
    ?assertEqual(none,maps:get(open_container,maps:get(10,Closed#state.players))),
    ?assertNot(maps:is_key(open_surface,maps:get(10,Closed#state.players))).

surface_open_transfers_and_inventory_meals_preserve_sitting_test()->
    Now=erlang:system_time(millisecond)+60000,
    F=(yonder_item:new(3,bread,80.0))#{last_decay_ms=>Now},
    C=(yonder_item:new(2,reed_table_basket,80.0))#{contents=>[F],last_decay_ms=>Now},
    H=(yonder_item:new(1,table,80.0))#{tile_x=>10,tile_y=>10,last_decay_ms=>Now,surface_items=>#{1=>C}},
    P0=(yonder_player:new(<<"seated-service">>,{10.5,10.5}))#{id=>10,inventory=>[F#{id=>4}],rest=>#{mode=>sitting,support=>8}},
    W=#{width=>32,height=>32,corners=>dry_item_fixture_corners(),items=>#{1=>H}},
    {ok,P,_}=yonder_surface_container:open(W,P0,{surface_item,1,1,2},Now),
    S=#state{width=32,height=32,corners=dry_item_fixture_corners(),items=#{1=>H},players=#{10=>P}},
    [?assertEqual(S,rest_request(S,Q))||Q<-[{context_act,10,6,{12,1,0,0,1,2}},
        {context_act,10,5,{9,0,0,0,3}},{container_command,10,2,2,3},{container_command,10,1,2,4},
        {container_transfer,10,2,0,[3]},{container_transfer,10,0,2,[4]},{context_act,10,10,{6,0,0,0,4}}]],
    ?assertEqual(1,container_root_id(S,P,2)),
    ?assertNot(rest_surface_transfer(S,10,2,99)).

world_props_use_current_climate_and_preserve_seated_reading_test()->
    P=(yonder_player:new(<<"world-props">>,{10.5,10.5}))#{id=>10,rest=>#{mode=>sitting,support=>8}},
    S=#state{width=32,height=32,players=#{10=>P},items=#{},climate=#{clock=>current}},
    ?assertEqual(#{clock=>current},maps:get(climate,world_view(S))),
    [?assertEqual(S,rest_request(S,{context_act,10,A,{4,0,0,0,1}}))||A<-[1951,1952]],
    Reading=S#state{players=#{10=>P#{busy=>#{job=>{world_prop,yonder_sundial,{item,1},signature}}}}},
    ?assertEqual(Reading,rest_move(Reading,10,0,0)),
    %% The movement rule stays limited to rest entry and these new props.
    Crafting=S#state{players=#{10=>(maps:remove(rest,P))#{busy=>#{job=>ordinary_craft}}}},
    ?assertEqual(Crafting,rest_move(Crafting,10,1,0)).

join_snapshot_retains_captured_peers_through_departure_and_handoff_test()->
    Tables=[yonder_player_cells,yonder_player_replicas,yonder_region_routes],
    [ets:new(T,[named_table,public,case T of yonder_player_cells->bag;_->set end])||T<-Tables],
    S=#state{width=512,height=512},Player=#{x=>10.5,y=>10.5},
    Cell=yonder_map:aoi_cell(10.5,10.5),
    Departing=#{id=>1,name=><<"departing">>,x=>10.5,y=>10.5,z=>1.0,yaw=>0.0,
        region=>{0,0},owner=>self(),token=>old},
    Moving=Departing#{id=>2,name=><<"moving">>,region=>{1,0}},
    try
        ets:insert(yonder_region_routes,[{{0,0},self(),old},{{1,0},self(),old}]),
        ets:insert(yonder_player_replicas,[{1,Departing},{2,Moving}]),
        [ets:insert(yonder_player_cells,{Cell,Id,self()})||Id<-[1,2]],
        {Seen,Snapshot}=nearby_player_snapshot(S,Player),
        ?assertEqual([1,2],lists:sort(sets:to_list(Seen))),
        %% Both changes can happen while ready_join builds the remaining reply.
        ets:delete(yonder_player_replicas,1),
        ets:insert(yonder_region_routes,{{1,0},self(),new}),
        ?assertEqual(none,yonder_router:public(1)),
        ?assertEqual(none,yonder_router:public(2)),
        {ok,[{zone_snapshot,Decoded}],<<>>}=yonder_proto:decode_frames(
            yonder_proto:encode({zone_snapshot,Snapshot})),
        Expected=[maps:with([id,name,x,y,z,yaw],P)||P<-[Departing,Moving]],
        ?assertEqual(lists:sort(Expected),lists:sort(maps:get(players,Decoded))),
        {EmptySeen,EmptySnapshot}=nearby_player_snapshot(S,Player),
        ?assertEqual([],sets:to_list(EmptySeen)),
        ?assertEqual([],maps:get(players,EmptySnapshot)),
        %% A later join sees the replacement publication, not the captured pose.
        Replacement=Moving#{token=>new,x=>11.5},
        ets:insert(yonder_player_replicas,{2,Replacement}),
        {NextSeen,NextSnapshot}=nearby_player_snapshot(S,Player),
        ?assertEqual([2],sets:to_list(NextSeen)),
        ?assertEqual([Replacement],maps:get(players,NextSnapshot))
    after [ets:delete(T)||T<-Tables] end.

player_visibility_floor_links_test()->
    Now=erlang:system_time(millisecond),
    S=#state{items=#{10=>#{mining=>#{status=>open,links=>#{north=>11,east=>12,west=>13}}},
        11=>#{mining=>#{status=>open}},12=>#{mining=>#{status=>rubble}},
        13=>#{mining=>#{status=>open,collapse_at=>Now-1,collapse_timing_version=>2}},14=>#{mining=>#{status=>open}}}},
    ?assert(players_reachable(S,#{},#{})),
    ?assertNot(players_reachable(S,#{},#{mine_cell=>10})),
    ?assert(players_reachable(S,#{mine_cell=>10},#{mine_cell=>10})),
    ?assert(players_reachable(S,#{mine_cell=>10},#{mine_cell=>11})),
    [?assertNot(players_reachable(S,#{mine_cell=>10},#{mine_cell=>I}))||I<-[0,12,13,14,99]],
    ?assertNot(players_reachable(S,#{},none)).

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

vessel_unattended_crew_test()->
    Hull=yonder_vessel:new(1,caravel,{100.0,100.0},0.0,0),V=maps:get(vessel,Hull),
    Ship=Hull#{vessel=>V#{helm=>0,passengers=>#{2=>#{}}}},
    P=(yonder_player:new(<<"crew">>,{25.0,25.0}))#{id=>2,ship_id=>1,session=>self()},
    ?assert(vessel_has_crew(Ship,#{2=>P})),
    ?assertNot(vessel_has_crew(Ship,#{})),
    ?assertNot(vessel_has_crew(Ship,#{2=>maps:remove(session,P)})),
    ?assertNot(vessel_has_crew(Ship,#{2=>P#{leaving=>true}})),
    ?assertNot(vessel_has_crew(Ship,#{2=>P#{pending_death=>true}})),
    ?assertNot(vessel_has_crew(Ship,#{2=>P#{ship_id=>0}})).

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

preflight_retry_keeps_fixed_deadline_test()->
    S=#state{},P=#{id=>1,session=>self()},Now=1234,
    try
        ?assertEqual({noreply,S},wait_preflight(request,from,S,P,Now)),
        Deadline=receive {retry_preflight,1,_,request,from,undefined,Now,D}->D
            after 1000->error(missing_retry) end,
        put({?MODULE,preflight_deadline},Deadline),
        ?assertEqual({noreply,S},wait_preflight(request,from,S,P,Now)),
        receive {retry_preflight,1,_,request,from,undefined,Now,Deadline}->ok
            after 1000->error(deadline_extended) end,
        put({?MODULE,preflight_deadline},erlang:monotonic_time(millisecond)-1),
        ?assertEqual({reply,{error,<<"Item storage busy; please try again">>},S},
            wait_preflight(request,from,S,P,Now)),
        Ref=make_ref(),
        ?assertEqual({noreply,S},handle_info({retry_preflight,1,old_session,request,
            {self(),Ref},undefined,Now,Deadline},S)),
        receive {Ref,{error,<<"Session ended">>}}->ok after 1000->error(stale_session_retried) end
    after erase({?MODULE,preflight_deadline}) end.

foreground_environment_wait_preserves_request_and_probe_test()->
    Tab=ets:new(yonder_environment_cache,[named_table,public,set]),
    P=(yonder_player:new(<<"environment-action">>,{48.5,48.5}))#{id=>1,session=>self()},
    S=#state{width=128,height=128,players=#{1=>P},items=#{}},
    Request={context_query,1,71,unused_target},Now=123456,
    put(yonder_store_pg,#{chunks=>maps:from_keys(terrain_near(S,P),loaded)}),
    try
        ?assertEqual({noreply,S},resume_preflight(Request,from,S,Now)),
        receive {retry_preflight,1,Sid,Request,from,undefined,Now,_}->?assertEqual(self(),Sid)
            after 1000->error(environment_action_not_retried) end,
        %% A probe nonce equal to an actor ID must never wait for their pages.
        ?assertEqual({reply,{ok,[{probe_reply,1}]},S},resume_preflight({probe,1},from,S,Now)),
        ?assertEqual({ready,underground},with_player_environment(P#{mine_cell=>7},
            terrain_near(S,P),fun()->underground end))
    after ets:delete(Tab),erase(yonder_store_pg),erase({yonder_environment_cache,urgent}) end.

foreground_terrain_wait_precedes_environment_test()->
    Tab=ets:new(yonder_environment_cache,[named_table,public,set]),
    P=(yonder_player:new(<<"terrain-action">>,{48.5,48.5}))#{id=>1,session=>self()},
    S=#state{width=128,height=128,players=#{1=>P},items=#{}},
    Request={context_query,1,72,unused_target},Now=123457,
    put(yonder_store_pg,#{chunks=>#{},terrain_reads=>#{},terrain_limit=>0}),
    try
        ?assertEqual({noreply,S},resume_preflight(Request,from,S,Now)),
        receive {retry_preflight,1,_,Request,from,undefined,Now,_}->ok
            after 1000->error(terrain_action_not_retried) end,
        ?assertEqual(undefined,get({yonder_environment_cache,urgent}))
    after ets:delete(Tab),erase(yonder_store_pg),erase({yonder_environment_cache,urgent}) end.

active_animal_waits_for_environment_test()->
    Tables=[yonder_environment_cache,yonder_player_replicas,yonder_player_cells,yonder_region_routes],
    [ets:new(T,[named_table,public,set])||T<-Tables],
    P=#{id=>1,x=>48.5,y=>48.5,region=>{0,0},token=>test,owner=>self()},
    ets:insert(yonder_player_replicas,{1,P}),
    ets:insert(yonder_player_cells,{yonder_map:aoi_cell(48.5,48.5),1,self()}),
    ets:insert(yonder_region_routes,{{0,0},self(),test}),
    I=yonder_animal:new(2,deer,{49.5,48.5},123456,1),
    S=#state{width=128,height=128,items=#{2=>I}},
    Keys=terrain_near(S,#{x=>49.5,y=>48.5}),
    put(yonder_store_pg,#{chunks=>maps:from_keys(Keys,loaded),object_chunks=>maps:from_keys(Keys,loaded)}),
    try
        Waiting=animal_step_ready(I,S),
        ?assertMatch(#{id:=2,keys:=Keys},Waiting#state.animal_residency),
        ?assertEqual(S,Waiting#state{animal_residency=none}),
        ?assertEqual(lists:sort(Keys),
            lists:sort(maps:keys(get({yonder_environment_cache,urgent}))))
    after [ets:delete(T)||T<-Tables],erase({yonder_environment_cache,urgent}),erase(yonder_store_pg) end.

animal_residency_survives_pressure_and_yields_to_peers_test()->
    Tables=[yonder_environment_cache,yonder_player_replicas,yonder_player_cells,yonder_region_routes],
    [ets:new(T,[named_table,public,set])||T<-Tables],
    P=#{id=>1,x=>48.5,y=>48.5,region=>{0,0},token=>test,owner=>self()},
    ets:insert(yonder_player_replicas,{1,P}),
    ets:insert(yonder_player_cells,{yonder_map:aoi_cell(48.5,48.5),1,self()}),
    ets:insert(yonder_region_routes,{{0,0},self(),test}),
    Now=erlang:system_time(millisecond),
    I0=yonder_animal:new(2,deer,{70.5,48.5},Now,1),
    I=I0#{animal=>(maps:get(animal,I0))#{ai_at=>Now+60000}},
    Other=yonder_animal:new(3,deer,{48.5,70.5},Now,2),
    S=#state{width=128,height=128,items=#{2=>I,3=>Other},walls=#{},
        corners=yonder_terrain:new(128,128),terrain_cache=yonder_cache:new(4096)},
    Cold=#{chunks=>#{},object_chunks=>#{},terrain_reads=>#{},object_reads=>#{},object_retry=>#{},
        object_bytes=>0,object_limit=>0,terrain_limit=>0},
    put(yonder_store_pg,Cold),Identity=erase(yonder_region_identity),
    try
        Waiting=animal_step_ready(I,S),Lease=Waiting#state.animal_residency,
        ?assertMatch(#{id:=2},Lease),Keys=maps:get(keys,Lease),?assertEqual(9,length(Keys)),
        ?assertNot(lists:member({3,1},motion_near(S,P))),?assert(lists:member({3,1},Keys)),
        ?assertEqual(undefined,get({yonder_environment_cache,urgent})),
        ?assertEqual(Lease,(animal_step_ready(I,Waiting))#state.animal_residency),
        %% Only readiness is legal for another cold animal: this context has
        %% no admission fields, so any attempted read would fail this check.
        put(yonder_store_pg,#{chunks=>#{},object_chunks=>#{}}),
        ?assertEqual(Lease,(animal_step_ready(Other,Waiting))#state.animal_residency),
        %% Model asynchronous terrain replies followed by pressure eviction.
        %% The pending animal retains all its pages until simulation can resume.
        put(yonder_store_pg,Cold#{chunks=>maps:from_keys(Keys,loaded),object_chunks=>maps:from_keys(Keys,loaded)}),
        Evicted=lists:foldl(fun(_,Acc)->evict_terrain(Acc,
            maps:from_keys(animal_residency_keys(Acc),true),32) end,
            Waiting#state{terrain_age=gb_trees:from_orddict(lists:zip(lists:seq(1,9),Keys)),terrain_clock=9},lists:seq(1,4)),
        ?assertEqual(Keys,lists:sort(maps:keys(maps:get(chunks,get(yonder_store_pg))))),
        [ets:insert(yonder_environment_cache,{K,1,yonder_environment:empty(),0})||K<-Keys],
        ?assertEqual(none,(animal_step_ready(I,Evicted))#state.animal_residency),
        %% A timed-out first animal yields once, so the next cold peer gets a
        %% bounded turn even when every AI slice starts with the same IDs.
        put(yonder_store_pg,Cold),Expired=Waiting#state{animal_residency=Lease#{deadline=>erlang:monotonic_time(millisecond)-1}},
        Yielded=animal_step_ready(I,Expired),?assertEqual(none,Yielded#state.animal_residency),
        ?assertMatch(#{id:=3},(animal_step_ready(Other,Yielded))#state.animal_residency),
        %% A ready predecessor cannot consume the expired animal's yield.
        ReadyI=yonder_animal:locate(I#{id=>4},{48.5,48.5}),ReadyKeys=terrain_near(S,P),
        put(yonder_store_pg,Cold#{chunks=>maps:from_keys(ReadyKeys,loaded),object_chunks=>maps:from_keys(ReadyKeys,loaded)}),
        [ets:insert(yonder_environment_cache,{K,1,yonder_environment:empty(),0})||K<-ReadyKeys],
        Preceded=animal_step_ready(ReadyI,Expired#state{items=(Expired#state.items)#{4=>ReadyI}}),
        ?assertEqual(#{yield=>2},Preceded#state.animal_residency),
        AfterYield=animal_step_ready(I,Preceded),?assertEqual(none,AfterYield#state.animal_residency),
        ?assertMatch(#{id:=3},(animal_step_ready(Other,AfterYield))#state.animal_residency),
        Dead=I#{animal=>(maps:get(animal,I))#{health=>0}},
        ?assertEqual([],animal_residency_keys(Waiting#state{items=#{2=>Dead}})),
        ?assertEqual([],animal_residency_keys(Waiting#state{items=#{}})),
        ets:delete(yonder_player_replicas,1),
        ?assertEqual([],animal_residency_keys(Waiting))
    after [ets:delete(T)||T<-Tables],erase(yonder_store_pg),erase({yonder_environment_cache,urgent}),
        case Identity of undefined->ok;_->put(yonder_region_identity,Identity) end end.

active_vessel_waits_for_environment_test()->
    Tables=[yonder_environment_cache,yonder_vessel_transits],
    [ets:new(T,[named_table,public,set])||T<-Tables],
    Base=yonder_vessel:new(1,rowboat,{194.0,194.0},0.0,0),V=maps:get(vessel,Base),
    I=Base#{vessel=>V#{launched=>true,remaining=>[],anchored=>false,helm=>2}},
    S=#state{width=128,height=128,vessel_live=#{1=>I}},
    try
        %% This returns before any collision or physiology reads, even without
        %% a loaded world/condition fixture to supply unsafe fallback values.
        ?assertEqual(S,vessel_step(S,1,0.1,1000000)),
        ?assertEqual(9,map_size(get({yonder_environment_cache,urgent})))
    after [ets:delete(T)||T<-Tables],erase({yonder_environment_cache,urgent}) end.

committed_vessel_ice_edits_are_unique_and_keep_event_time_test()->
    Parent=self(),Receiver=spawn(fun Receive()->receive
        {'$gen_call',From,{break_thin,X,Y,At}}->Parent!{thin_intent,X,Y,At},
            gen_server:reply(From,ok),Receive();
        stop->ok end end),
    true=register(yonder_environment_cache,Receiver),
    I=yonder_vessel:new(1,galleon,{128.0,128.0},0.4,0),
    Keys=yonder_vessel:swept_tiles(I,I),
    try
        %% No page is resident. Committed hull placement still submits every
        %% physical tile once; its conditional edit is resolved durably later.
        ok=vessel_open_thin_ice(I,I),
        Intents=[receive {thin_intent,X,Y,At}->{{X,Y},At}
            after 1000->error(missing_committed_ice_edit) end||_<-Keys],
        ?assertEqual(Keys,[K||{K,_}<-Intents]),
        ?assertEqual(1,length(lists:usort([At||{_,At}<-Intents]))),
        ?assert(length(Keys)<100),
        receive {thin_intent,_,_,_}->error(duplicate_ice_edit) after 0->ok end,
        %% Ordinary motion in unfrozen water must not enqueue database writes.
        Tab=ets:new(yonder_environment_cache,[named_table,public,set]),
        Pages=lists:usort([{X div 32,Y div 32}||{X,Y}<-Keys]),
        [ets:insert(Tab,{K,1,yonder_environment:empty(),0})||K<-Pages],
        try
            ?assertEqual({ready,ok},yonder_environment_cache:with_motion(Pages,
                fun()->vessel_open_thin_ice(I,I,snapshot) end)),
            receive {thin_intent,_,_,_}->error(unfrozen_vessel_write) after 0->ok end
        after ets:delete(Tab) end
    after unregister(yonder_environment_cache),Receiver!stop end.

field_admission_retry_preserves_deadline_and_sequence_test()->
    Deadline=erlang:monotonic_time(millisecond)+3000,
    Busy=#{seq=>7,field_deadline=>Deadline,field_retry=>#{session=>self(),seed=>original_seed}},
    Context=#{kind=>job,player=>1,field_retry=>Busy},
    P=yonder_strength:refresh((yonder_player:new(<<"forager">>,{10.5,10.5}))#{id=>1,
        session=>self(),action_seq=>7,busy=>none}),S=#state{width=32,height=32,players=#{1=>P}},
    lists:foreach(fun(Reason)->
        {true,Next}=retry_economy_admission(S,Context,Reason),
        Retried=maps:get(busy,maps:get(1,Next#state.players)),
        ?assertEqual(Busy,maps:remove(ref,Retried)),
        receive {action_complete,1,7}->ok after 1000->error(missing_retry) end
    end,[conflict_in_flight,busy]),
    ?assertEqual(false,retry_economy_admission(S,Context,storage_unavailable)),
    ?assertEqual(false,retry_economy_admission(S,Context#{field_retry=>Busy#{field_deadline=>Deadline-4000}},busy)),
    ?assertEqual(false,retry_economy_admission(S#state{players=#{1=>P#{action_seq=>8}}},Context,busy)).

forage_skill_thresholds_test()->
    lists:foreach(fun({Skill,Count})->
        {Before,Plan,_}=forage_test_plan(Skill),After=maps:get(player,Plan),
        Items=maps:get(inventory,After),Messages=maps:get(messages,Plan),
        ?assertEqual(Count,length(Items)),
        ?assertEqual(Count,length(lists:usort([maps:get(id,I)||I<-Items]))),
        ?assertEqual(yonder_craft:tick_skill(Skill),maps:get(foraging,maps:get(skills,After))),
        ?assertEqual(maps:remove(foraging,maps:get(skills,Before)),maps:remove(foraging,maps:get(skills,After))),
        ?assertEqual(1,length([M||{inventory,_}=M<-Messages])),
        ?assertEqual(1,length([M||{skills,_}=M<-Messages])),
        ?assertEqual(Count,length([M||{log,_}=M<-Messages]))
    end,[{1.0,1},{9.99,1},{10.0,2},{19.99,2},{20.0,3},{99.99,10},{100.0,11},{110.0,11}]).

forage_bonus_items_roll_independently_test()->
    rand:seed(exsss,{1,2,3}),
    {_,Plan,_}=forage_test_plan(100.0),Items=maps:get(inventory,maps:get(player,Plan)),
    ?assert(length(lists:usort([maps:get(type,I)||I<-Items]))>1),
    ?assertEqual(11,length(lists:usort([maps:get(quality,I)||I<-Items]))),
    ?assert(lists:all(fun(I)->yonder_item:weight(I)>0 andalso maps:get(quality,I)>=70.0 end,Items)).

forage_batch_has_one_atomic_projection_test()->
    Tab=ets:new(yonder_ecology_cache,[named_table,set]),
    ets:insert(Tab,{{0,0},{1,binary:copy(<<0>>,1024)}}),
    try
        {Before,Plan,Rows}=forage_test_plan(100.0),Actor=maps:get(entity_id,Before),
        PlayerRow=#{id=>Actor,kind=>player,container_id=>null,payload=>yonder_transfer_pg:player_payload(Before),
            revision=>1,owner_epoch=>1,region_x=>0,region_y=>0,chunk_x=>0,chunk_y=>0,payload_version=>1,deleted=>false},
        Args=[<<"world">>,1,<<"forage">>,crypto:hash(sha256,<<"forage">>),Plan,Rows#{Actor=>PlayerRow},#{}],
        {ok,{mutate,_,_,_,_,_,Locks,Changes,Receipt}}=Projection=apply(yonder_economy_pg,request,Args),
        ?assertEqual(12,length(Locks)),
        ?assertEqual(11,length([I||{put,#{kind:=item}=I}<-Changes])),
        ?assertEqual(1,length([P||{put,#{kind:=player}=P}<-Changes])),
        ?assertMatch([{ecology,0,0,{harvest,330,0},[],_,_}],[E||{ecology,_,_,_,_,_,_}=E<-Changes]),
        ?assertEqual(11,length(maps:get(items,binary_to_term(Receipt,[safe])))),
        %% Storage retries project the retained batch, with identical IDs and rolls.
        rand:uniform(),
        ?assertEqual(Projection,apply(yonder_economy_pg,request,Args)),
        {ok,Applied}=yonder_economy:apply_player(Before,Plan),
        ?assertEqual({error,revision_conflict},yonder_economy:apply_player(Applied,Plan))
    after ets:delete(Tab) end.

forage_test_plan(Skill)->
    P0=(yonder_player:new(<<"forager">>,{10.5,10.5}))#{id=>1,entity_id=>yonder_identity:entity(player,1)},
    P=P0#{skills=>(maps:get(skills,P0))#{foraging=>Skill}},
    S=#state{width=32,height=32,items=#{},walls=#{},players=#{1=>P},
        corners=maps:from_list([{{X,Y},{10,grass,0}}||X<-[10,11],Y<-[10,11]])},
    put(yonder_store_pg,#{rows=>#{}}),
    put({yonder_store_pg,ids,item},[yonder_identity:entity(item,N)||N<-lists:seq(1000,1127)]),
    try
        {await_economy,Plan,S}=finish_forage_tile(S,P,10,10),
        {P,Plan,maps:get(rows,get(yonder_store_pg))}
    after erase(yonder_store_pg),erase({yonder_store_pg,ids,item}) end.

completion_and_handoff_ignore_unrelated_loose_pages_test()->
    S=#state{width=128,height=128},
    P=#{id=>1,x=>48.5,y=>48.5,busy=>#{seq=>7,job=>{forage_tile,49,48}}},
    put(yonder_store_pg,#{chunks=>#{{1,1}=>loaded},object_chunks=>#{{1,1}=>2048},
        stale_objects=>#{{1,1}=>true}}),
    try
        ?assert(message_residency(S,P,{action_complete,1,7})),
        ?assert(message_residency(S,P,{handoff_ready,1,self(),make_ref()})),
        ?assert(message_residency(S,P,{handoff_drain,1,make_ref()})),
        ?assert(message_residency(S,P,{condition_tick,1})),
        Dig=P#{busy=>#{seq=>8,job=>{dig_tile,48,48,0}}},
        ?assert(message_residency(S,Dig,{action_complete,1,8})),
        Quarry=P#{busy=>#{seq=>9,job=>{quarry,rock,0,{48,48}}}},
        ?assert(message_residency(S,Quarry,{action_complete,1,9})),
        ?assertEqual([{0,0},{0,1},{1,0},{1,1}],player_height_pages(S,P#{x=>31.9,y=>31.9}))
    after erase(yonder_store_pg) end.

staged_join_uses_authoritative_motion_footprint_test()->
    S=#state{width=512,height=512},P=#{x=>227.265,y=>255.995},
    Keys=[{6,7},{6,8},{7,7},{7,8}],
    ?assertEqual(Keys,motion_near(S,P)),
    ?assertEqual(9,length(motion_near(S,P#{mine_cell=>1}))),
    ?assertEqual(9,length(motion_near(S,P#{ship_id=>1}))),
    put(yonder_store_pg,#{chunks=>maps:from_keys(Keys,loaded),
        object_chunks=>maps:from_keys(Keys,2048),stale_objects=>maps:from_keys(Keys++[{8,6},{8,7},{8,8}],true)}),
    try ?assert(join_residency(S,P,staged))
    after erase(yonder_store_pg) end.

terrain_eviction_uses_terrain_and_ecology_pressure_test()->
    Tables=[yonder_region_routes,yonder_ecology_cache],
    [ets:new(T,[named_table,public,set])||T<-Tables],
    Key={3,3},Previous=get(yonder_store_pg),Identity=get(yonder_region_identity),
    erase(yonder_region_identity),
    put(yonder_store_pg,#{chunks=>#{Key=>loaded},object_chunks=>#{Key=>1024},
        terrain_limit=>4096,commits=>yonder_commits:new(),terrain_reads=>#{},object_reads=>#{}}),
    S=#state{width=128,height=128,spawn_x=0.5,spawn_y=0.5,items=#{},
        streams=yonder_streams:new(),corners=yonder_terrain:new(128,128),
        terrain_cache=yonder_cache:new(4096),terrain_age=gb_trees:from_orddict([{1,Key}]),terrain_clock=1},
    try
        %% Heavy object reservations must not evict a healthy terrain page
        %% and force another ecology read for the same streamed location.
        ets:insert(yonder_region_routes,[{budget,true},{{budget,objects},true},{{budget,terrain},false}]),
        ets:insert(yonder_ecology_cache,{pressure,false}),
        ?assertEqual(S,terrain_tick(S)),
        ?assert(maps:is_key(Key,maps:get(chunks,get(yonder_store_pg)))),
        %% Ecology can fill before the larger terrain budget. Reclaim its
        %% unpinned terrain owner even with only one terrain page resident.
        ets:insert(yonder_ecology_cache,{pressure,true}),
        Evicted=terrain_tick(S),
        ?assertEqual(#{},maps:get(chunks,get(yonder_store_pg))),
        ?assert(gb_trees:is_empty(Evicted#state.terrain_age)),
        ?assert(maps:is_key(Key,maps:get(object_chunks,get(yonder_store_pg))))
    after
        [ets:delete(T)||T<-Tables],
        case Previous of undefined->erase(yonder_store_pg);_->put(yonder_store_pg,Previous) end,
        case Identity of undefined->erase(yonder_region_identity);_->put(yonder_region_identity,Identity) end
    end.

terrain_pressure_releases_idle_halo_but_retains_work_test()->
    S=#state{width=128,height=128,items=#{},commands=yonder_commands:new()},
    P=#{id=>1,x=>48.5,y=>48.5},Near=terrain_near(S,P),Motion=motion_near(S,P),
    ?assertEqual([{1,1}],terrain_player_pins(S,P)),
    lists:foreach(fun(Working)->?assertEqual(Near,terrain_player_pins(S,Working)) end,
        [P#{busy=>#{job=>construction}},P#{leaving=>true},P#{combat=>#{target=>7}},
         P#{mine_cell=>1},P#{ship_id=>1},P#{burden=>#{speed=>100.0}}]),
    Commands=yonder_commands:activate(S#state.commands,{{1,work},#{actor=>1,id=>work}}),
    ?assertEqual(Near,terrain_player_pins(S#state{commands=Commands},P)),
    Previous=get(yonder_store_pg),Identity=get(yonder_region_identity),
    erase(yonder_region_identity),
    put(yonder_store_pg,#{chunks=>maps:from_keys(Near,loaded),object_chunks=>maps:from_keys(Near,1024),
        commits=>yonder_commits:new(),terrain_reads=>#{},object_reads=>#{}}),
    try
        Evicted=evict_terrain(S#state{corners=yonder_terrain:new(128,128),terrain_cache=yonder_cache:new(4096),
            terrain_age=gb_trees:from_orddict(lists:zip(lists:seq(1,length(Near)),Near)),terrain_clock=length(Near)},
            maps:from_keys(terrain_player_pins(S,P),true),32),
        ?assertEqual(Motion,maps:keys(maps:get(chunks,get(yonder_store_pg)))),
        ?assertEqual(Near,lists:sort(maps:keys(maps:get(object_chunks,get(yonder_store_pg))))),
        ?assertEqual(Motion,[K||{_,K}<-gb_trees:to_list(Evicted#state.terrain_age)])
    after
        case Previous of undefined->erase(yonder_store_pg);_->put(yonder_store_pg,Previous) end,
        case Identity of undefined->erase(yonder_region_identity);_->put(yonder_region_identity,Identity) end
    end.

terrain_pressure_preserves_new_and_existing_construction_test()->
    S=#state{width=128,height=128,items=#{},commands=yonder_commands:new()},
    Mallet=yonder_item:new(20,mallet,80.0),
    P0=(yonder_player:new(<<"builder">>,{48.5,48.5}))#{id=>1,entity_id=>1,inventory=>[Mallet],selected=>0},
    P=P0#{skills=>(maps:get(skills,P0))#{construction=>100.0}},
    Keys=terrain_player_pins(S,P),?assertEqual(terrain_near(S,P),Keys),
    %% A new plan starts with one reachable tile; there is no hidden player
    %% floorplan. Extending an existing plan may inspect distant plan corners.
    World=terrain_pin_test_world(Keys),
    {ok,Started}=yonder_expansion:plan(World,P,410,{tile,49,48},1000,fun()->30 end,success),
    [{put,Draft}]=maps:get(ground,Started),
    Long=Draft#{tiles=>[{X,48}||X<-lists:seq(22,48)]},
    {ok,Extended}=yonder_expansion:plan(World#{items=>#{30=>Long}},P,411,{tile,49,48},1000,fun()->31 end,success),
    [{put,Finished}]=maps:get(ground,Extended),?assertEqual(28,length(maps:get(tiles,Finished))),
    Nearby=S#state{items=#{30=>Long},items_by_chunk=#{{1,1}=>#{30=>true}}},
    ?assertEqual(Keys,terrain_player_pins(Nearby,P#{selected=>none})),
    %% Placing the first hull can reach beyond the ordinary motion footprint
    %% before any vessel object exists. Activated components retain its halo.
    Keel=yonder_item:new(40,keel,80.0),Stem=yonder_item:new(41,stem_piece,80.0),
    Shipwright=P#{x=>27.5,inventory=>[Keel,Stem],selected=>0,vessel_preview=>#{pose=>{128.0,194.0,math:pi()/2}}},
    ShipKeys=terrain_player_pins(S,Shipwright),
    ?assertEqual(ShipKeys,terrain_player_pins(S,maps:remove(vessel_preview,Shipwright))),
    ?assertEqual(ShipKeys,terrain_player_pins(S,Shipwright#{inventory=>[yonder_item:new(43,rock,1.0)]})),
    ?assert(lists:member({1,1},ShipKeys)),?assertNot(lists:member({1,1},motion_near(S,Shipwright))),
    {ok,Built}=yonder_vessel_actions:plan(terrain_pin_test_world(ShipKeys),Shipwright,804,{inv,41},1000,fun()->42 end,validate),
    [{put,Ship}]=maps:get(ground,Built),?assertEqual(galleon,maps:get(type,Ship)),
    ?assertEqual(terrain_near(S,Shipwright),terrain_player_pins(S#state{items=#{42=>Ship},
        items_by_chunk=#{{1,1}=>#{42=>true}}},maps:remove(vessel_preview,Shipwright#{selected=>none}))).

terrain_pin_test_world(Keys)->
    #{width=>128,height=>128,items=>#{},walls=>#{},trees=>#{},
      corners=>maps:from_list([{{X,Y},{10,dirt,0}}||{Cx,Cy}<-Keys,
          X<-lists:seq(Cx*32,min(128,Cx*32+32)),Y<-lists:seq(Cy*32,min(128,Cy*32+32))])}.

terrain_pressure_spread_population_leaves_admission_headroom_test()->
    S=#state{width=2048,height=2048,items=#{},commands=yonder_commands:new()},
    Players=[#{id=>I,x=>16.0+((I-1) rem 23)*2016/23,y=>16.0+((I-1) div 23)*2016/23}||I<-lists:seq(1,500)],
    Count=fun(Pages)->
        Regions=lists:foldl(fun(P,A)->R=yonder_regions:from_tile({maps:get(x,P),maps:get(y,P)}),
            A#{R=>lists:usort(Pages(S,P)++maps:get(R,A,[]))} end,#{},Players),
        lists:sum([length(Ks)||Ks<-maps:values(Regions)])
    end,
    ?assertEqual(3917,Count(fun terrain_near/2)),
    ?assertEqual(796,Count(fun terrain_player_pins/2)).

forage_only_waits_for_its_own_pending_expiry_test()->
    ets:new(yonder_replica_dirty,[named_table,public,set]),
    State=#state{width=32,height=32},P=#{id=>1,session=>self(),x=>1.5,y=>1.5},
    put(yonder_store_pg,#{world=>world,commits=>yonder_commits:new(),
        chunks=>#{{0,0}=>loaded},object_chunks=>#{{0,0}=>loaded},
        expiry=>{make_ref(),make_ref(),#{{1,1}=>#{revision=>1,until_ms=>1}}}}),
    try
        ?assertEqual(ready,forage_residency(request,from,State,P,2,1)),
        ?assertEqual(ready,forage_residency(request,from,State,P,300,300)),
        ?assertEqual({noreply,State},forage_residency(request,from,State,P,1,1)),
        receive {after_storage,1,_,request,from,_}->ok after 1000->error(missing_retry) end
    after erase(yonder_store_pg),ets:delete(yonder_replica_dirty) end.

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
        Wide=S#state{width=128,height=128},
        ?assertEqual(Wide,refresh_terrain_chunk_players(Wide,{1,0})),
        receive {push,{player_moved,_,_,_,_,_}}->error(unrelated_page_woke_player) after 0->ok end,
        Seam=P#{x=>31.5,y=>31.5},
        SeamCorners=maps:from_list([{{X,Y},{200,dirt,0}}||X<-[31,32],Y<-[31,32]]),
        SeamState=Wide#state{players=#{1=>Seam},corners=SeamCorners},
        [begin
            Updated=refresh_terrain_chunk_players(SeamState,Page),
            ?assert(maps:is_key(1,Updated#state.locomotion_active)),
            receive {push,{player_moved,1,31.5,31.5,_,_}}->ok after 1000->error(seam_refresh_missed) end
        end||Page<-[{0,0},{0,1},{1,0},{1,1}]],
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

debug_speed_updates_prediction_without_persisting_stats_test()->
    P=(yonder_player:new(<<"speed-test">>,{10.0,10.0}))#{id=>1,session=>self(),stream_ready=>true,
        motion_residency=>cached},
    S=#state{players=#{1=>P},names=#{<<"speed-test">>=>1},width=128,height=128},
    {reply,{ok,5.0},Fast}=debug_set_speed(S,<<"speed-test">>,5),
    Boosted=maps:get(1,Fast#state.players),Message=yonder_locomotion:message(Boosted),
    receive {push,Message}->ok after 1000->error(missing_speed_update) end,
    ?assertEqual(P,maps:without([debug_speed,locomotion_sent],Boosted#{motion_residency=>cached})),
    ?assertEqual(none,maps:get(motion_residency,Boosted)),
    {_,Y}=intended_position(Boosted,0.0,1,0,0.1,S),?assert(abs(Y-10.25)<1.0e-6),
    yonder_condition:with_config(#{condition_max_move_speed=>2.0},fun()->
        Max=Boosted#{debug_speed=>20.0},
        ?assertEqual(terrain_near(S,Max),motion_near(S,Max))
    end),
    {reply,{ok,1.0},Reset}=debug_set_speed(Fast,<<"speed-test">>,1),
    NormalMessage=yonder_locomotion:message(P),
    receive {push,NormalMessage}->ok after 1000->error(missing_speed_reset) end,
    ?assertEqual(1.0,maps:get(debug_speed,maps:get(1,Reset#state.players))),
    [?assertEqual({reply,{error,bad_speed_multiplier},S},debug_set_speed(S,<<"speed-test">>,V))
        || V<-[0,-1,0.09,20.1,fast]],
    ?assertEqual({reply,{error,player_not_online},S},debug_set_speed(S,<<"offline">>,5)),
    Waiting=S#state{players=#{1=>P#{handoff=>{ticket,waiting}}}},
    ?assertEqual({reply,{error,player_in_transit},Waiting},debug_set_speed(Waiting,<<"speed-test">>,5)).

handoff_stream_resume_test() ->
    Tables=[yonder_player_cells,yonder_chunk_subscribers,yonder_player_subscriptions,
            yonder_player_replicas,yonder_player_names,yonder_region_routes],
    [ets:new(T,[named_table,public,case lists:member(T,[yonder_player_cells,yonder_chunk_subscribers]) of true->bag;false->set end]) || T<-Tables],
    Counter=atomics:new(1,[]),ets:insert(yonder_region_routes,{content_revision,Counter}),
    put(yonder_region_identity,{{0,0},test}),
    try
        P=(yonder_player:new(<<"handoff-test">>,{0.5,0.5}))#{id=>1,session=>self(),
            chunks=>sets:from_list([{0,0}],[{version,2}]),streaming=>true,stream_ready=>false,
            seen=>sets:from_list([2,4],[{version,2}])},
        ets:insert(yonder_region_routes,{{0,0},self(),test}),
        Other=P#{id=>2,username=><<"helmsman">>,stream_ready=>true},
        Arrival=Other#{id=>4,username=><<"arrival">>},
        yonder_router:publish(Other,1.0),yonder_router:publish(Arrival,1.0),
        Corners=maps:from_list([{{X,Y},{10,dirt,0}} || X<-[0,1],Y<-[0,1]]),
        S=#state{players=#{1=>P,2=>Other,4=>Arrival},width=1,height=1,corners=Corners,items=#{},
            streams=yonder_streams:new(),stream_running=true},
        %% Admission has not sent its snapshot. Neither a pose tick nor peer
        %% joins/leaves may change this staged observer's client membership.
        ?assertEqual(S,observer_poses(1,S)),
        ?assertEqual(S,observer_membership(S,1,2,leave,{player_left,2})),
        ?assertEqual(S,observer_membership(S,1,5,join,{player_joined,5,0.5,0.5,1.0,0.0,<<"staged">>})),
        receive {push,{player_left,2}}->error(staged_observer_published);
            {push,{player_joined,5,_,_,_,_,_}}->error(staged_observer_published);
            {combat_snapshots,_,_}->error(staged_metadata_requested) after 0->ok end,
        Saved={[{0,0},{1,0}],{[],false},0,2,sets:from_list([2,3],[{version,2}]),5.0},
        {noreply,Kept}=handle_cast({resume_handoff,1,self(),42,none,Saved},S),
        %% Retained peers need current metadata, not another introduction.
        %% Actor 4 was only in the discarded admission snapshot and is new.
        receive {push,{player_joined,2,_,_,_,_,_}}->error(retained_peer_reintroduced) after 0->ok end,
        receive {push,{player_joined,4,_,_,_,_,<<"arrival">>}}->ok after 1000->error(missing_new_introduction) end,
        receive {push,{player_left,3}}->ok after 1000->error(stale_actor_not_removed) end,
        receive {combat_snapshots,Sid,Ids}->
            ?assertEqual(self(),Sid),?assertEqual([2,4],lists:sort(Ids)),
            {noreply,WithMetadata}=world_info({combat_snapshots,Sid,Ids},Kept),
            ?assertEqual(Kept,WithMetadata#state{equipment_metadata=Kept#state.equipment_metadata})
        after 1000->error(missing_metadata_refresh) end,
        receive {push,{combat_state,0,2,_,_,_,_,_,_,_,_}}->ok after 1000->error(missing_retained_combat) end,
        receive {push,{equipment,2,_,_,_,_,_,_}}->ok after 1000->error(missing_retained_equipment) end,
        ?assertEqual([2,4],lists:sort(sets:to_list(maps:get(seen,maps:get(1,Kept#state.players))))),
        Steady=observer_poses(1,Kept),
        ?assertEqual(maps:get(seen,maps:get(1,Kept#state.players)),maps:get(seen,maps:get(1,Steady#state.players))),
        receive {push,{player_joined,_,_,_,_,_,_}}->error(repeated_introduction);
            {combat_snapshots,_,_}->error(repeated_metadata_request) after 0->ok end,
        ?assertEqual(none,yonder_streams:next(Kept#state.streams)),
        ?assertMatch(#{acked_seq:=42,stream_ready:=true,distant_revision:=2,debug_speed:=5.0},
            maps:get(1,Kept#state.players)),
        receive {push,{chunk_unload,1,0}}->ok after 1000->error(missing_departed_chunk_unload) end,
        receive {push,{chunk_unload,0,0}}->error(retained_chunk_unloaded) after 0->ok end,
        %% An earlier crew departure emitted player_left and removed that ID
        %% from the remaining crew's source seen set before its capture.
        CrewSaved=setelement(5,Saved,sets:from_list([3,4],[{version,2}])),
        {noreply,_}=handle_cast({resume_handoff,1,self(),42,none,CrewSaved},S),
        receive {push,{player_joined,2,_,_,_,_,<<"helmsman">>}}->ok after 1000->error(missing_crew_reintroduction) end,
        receive {combat_snapshots,_,CrewIds}->?assertEqual([2,4],lists:sort(CrewIds)) after 1000->error(missing_crew_metadata) end,
        %% An edit while subscriptions change must invalidate the retained data.
        atomics:add(Counter,1,1),
        {noreply,Changed}=handle_cast({resume_handoff,1,self(),42,none,Saved},S),
        {1,distant,Rest}=yonder_streams:next(Changed#state.streams),
        ?assertMatch({1,{chunk,{0,0}},_},yonder_streams:next(Rest)),
        receive {combat_snapshots,_,ChangedIds}->?assertEqual([2,4],lists:sort(ChangedIds)) after 1000->error(missing_changed_metadata) end,
        receive {push,{chunk_unload,1,0}}->ok after 1000->error(missing_departed_chunk_unload) end,
        receive {push,{chunk_unload,0,0}}->error(retained_chunk_unloaded) after 0->ok end
    after
        [ets:delete(T) || T<-Tables],erase(yonder_region_identity),
        erase({yonder_router,published,1}),erase({yonder_router,published,2}),erase({yonder_router,published,4})
    end.

observer_posture_updates_without_pose_changes_test()->
    Tables=[yonder_player_cells,yonder_chunk_subscribers,yonder_player_subscriptions,
        yonder_player_replicas,yonder_player_names,yonder_region_routes],
    [ets:new(T,[named_table,public,case lists:member(T,[yonder_player_cells,yonder_chunk_subscribers]) of true->bag;false->set end])||T<-Tables],
    Parent=self(),Tag=make_ref(),
    Session=spawn(fun Loop()->receive
        {push,Message}->Parent!{Tag,Message},Loop();
        barrier->Parent!{Tag,barrier},Loop();
        stop->Parent!{Tag,stopped}
    end end),
    Expect=fun(Expected)->receive {Tag,Message}->?assertEqual(Expected,Message)
        after 1000->error(missing_observer_message) end end,
    PeerId=700002,ViewerId=700001,put(yonder_region_identity,{{0,0},test}),
    try
        ets:insert(yonder_region_routes,{{0,0},self(),test}),
        Peer=(yonder_player:new(<<"resting-peer">>,{2.5,2.5}))#{id=>PeerId,session=>Session,chunks=>sets:new([{version,2}])},
        yonder_router:publish(Peer,1.0),Replica=yonder_router:public(PeerId),
        {Pose,_}=yonder_router:pose_row(Replica),
        Viewer=#{id=>ViewerId,session=>Session,x=>0.5,y=>0.5,
            seen=>sets:from_list([PeerId],[{version,2}]),replica_sent=>#{PeerId=>Pose},
            rest_sent=>#{PeerId=>yonder_rest:message(Replica)}},
        Initial=#state{players=#{ViewerId=>Viewer},width=32,height=32,items=#{}},
        ?assertEqual(Initial,observer_poses(ViewerId,Initial)),Session!barrier,Expect(barrier),
        Sitting=Peer#{rest=>#{mode=>sitting,support=>77,slot=>0,height=>0.4,yaw=>0.0},rest_revision=>2},
        yonder_router:publish(Sitting,1.0),Posture=yonder_rest:message(yonder_router:public(PeerId)),
        Changed=observer_poses(ViewerId,Initial),
        Expect(Pose),Expect(Posture),Session!barrier,Expect(barrier),
        ?assertEqual(#{PeerId=>Posture},maps:get(rest_sent,maps:get(ViewerId,Changed#state.players))),
        ?assertEqual(Changed,observer_poses(ViewerId,Changed)),Session!barrier,Expect(barrier),
        %% A new posture revision is observable even when position and the
        %% physical rest fields stay identical.
        yonder_router:publish(Sitting#{rest_revision=>3},1.0),
        Revised=yonder_rest:message(yonder_router:public(PeerId)),
        _=observer_poses(ViewerId,Changed),Expect(Pose),Expect(Revised),
        %% A new peer is introduced before its current posture, with the same
        %% metadata request and saved posture used on later publication ticks.
        NewViewer=Viewer#{seen=>sets:new([{version,2}]),replica_sent=>#{},rest_sent=>#{}},
        Introduced=observer_poses(ViewerId,Initial#state{players=#{ViewerId=>NewViewer}}),
        Expect({player_joined,PeerId,2.5,2.5,1.0,maps:get(yaw,Peer),<<"resting-peer">>}),Expect(Revised),
        ?assertEqual(#{PeerId=>Revised},maps:get(rest_sent,maps:get(ViewerId,Introduced#state.players))),
        receive {combat_snapshots,Session,[PeerId]}->ok after 0->error(missing_new_peer_metadata) end,
        Session!barrier,Expect(barrier)
    after Session!stop,receive {Tag,stopped}->ok after 1000->exit(Session,kill) end,
        [ets:delete(T)||T<-Tables],erase(yonder_region_identity),erase({yonder_router,published,PeerId}) end.

equipment_metadata_tracks_complete_inputs_test()->
    Shirt=yonder_item:new(101,clothing_torso,75.0,0.5),
    Ring=yonder_item:new(102,jewelry_ring,60.0,0.05),OtherRing=Ring#{id=>103},
    Inventory=[Shirt,Ring,OtherRing],Equipment=#{torso=>101,accessories=>#{left_fingers=>[102,103]}},
    P=(yonder_player:new(<<"metadata">>,{0.5,0.5}))#{id=>1,owner_epoch=>7,appearance_revision=>3,
        inventory=>Inventory,equipment=>Equipment},
    S=#state{players=#{1=>P}},
    {Initial,Cached}=equipment_metadata(S,P),
    ?assertEqual(yonder_equipment:message(P),Initial),
    ?assertEqual({Initial,Cached},equipment_metadata(Cached,P#{x=>8.0,combat=>#{due=>0}})),
    Gem=#{species=>1,weight=>0.001,natural_quality=>80.0,cut_quality=>75.0,setting_quality=>60.0},
    Variants=[P#{owner_epoch=>8},P#{appearance_revision=>4},
        P#{inventory=>[Shirt#{damage=>100},Ring,OtherRing]},
        P#{inventory=>[Shirt#{id=>104},Ring,OtherRing]},
        P#{inventory=>[Shirt,Ring#{gem_settings=>#{0=>Gem}},OtherRing]},
        P#{equipment=>Equipment#{torso=>0}},
        P#{equipment=>Equipment#{accessories=>#{left_fingers=>[103,102]}}},
        maps:remove(equipment,P)],
    Last=lists:foldl(fun(Current,_Acc)->
        {Message,Next}=equipment_metadata(Cached#state{players=#{1=>Current}},Current),
        ?assertEqual(yonder_equipment:message(Current),Message),
        ?assertEqual(1,map_size(Next#state.equipment_metadata)),Next
    end,Cached,Variants),
    Other=P#{id=>2},
    {OtherMessage,Two}=equipment_metadata(Last#state{players=(Last#state.players)#{2=>Other}},Other),
    ?assertEqual(2,element(2,OtherMessage)),?assertEqual(2,map_size(Two#state.equipment_metadata)).

equipment_metadata_keeps_combat_live_and_leaves_with_player_test()->
    Table=ets:new(yonder_player_replicas,[named_table,public,set]),Motion=yonder_motion:new(),
    P=(yonder_player:new(<<"metadata-lifecycle">>,{0.5,0.5}))#{id=>42,session=>self(),owner_epoch=>7,
        combat=>(combat_default())#{due=>combat_now()+60000}},
    S=#state{players=#{42=>P},motion=Motion,aoi=yonder_aoi:new(),streams=yonder_streams:new()},
    try
        {noreply,Cached}=world_info({combat_snapshot,self(),42},S),
        receive {push,{combat_state,0,42,_,_,_,_,_,Remaining,_,_}}->?assert(Remaining>0)
        after 0->error(missing_live_combat) end,
        Equipment=yonder_equipment:message(P),
        receive {push,Equipment}->ok after 0->error(missing_equipment) end,
        Current=P#{combat=>(combat_default())#{sequence=>2,due=>combat_now()-1}},
        {noreply,Again}=world_info({combat_snapshots,self(),[42]},Cached#state{players=#{42=>Current}}),
        receive {push,{combat_state,0,42,_,2,_,_,_,0,_,_}}->ok
        after 0->error(stale_cached_combat) end,
        receive {push,Equipment}->ok after 0->error(missing_reused_equipment) end,
        ?assertEqual(Cached#state.equipment_metadata,Again#state.equipment_metadata),
        %% Logout and land/vessel handoff all finish through leave_ready.
        Left=leave_ready(Again,42),
        ?assertEqual(#{},Left#state.players),?assertEqual(#{},Left#state.equipment_metadata),
        ?assertEqual({noreply,Left},world_info({combat_snapshot,self(),42},Left)),
        receive {push,{equipment,42,_,_,_,_,_,_}}->error(departed_player_equipment);
            {push,{combat_state,0,42,_,_,_,_,_,_,_,_}}->error(departed_player_combat) after 0->ok end
    after ets:delete(Table),ets:delete(Motion),erase({yonder_router,published,42}) end.

observer_pose_cache_preserves_wire_rows_for_each_viewer_test()->
    Tables=[yonder_player_cells,yonder_chunk_subscribers,yonder_player_subscriptions,
        yonder_player_replicas,yonder_player_names,yonder_region_routes,yonder_outbox],
    [ets:new(T,[named_table,public,case lists:member(T,[yonder_player_cells,yonder_chunk_subscribers]) of true->bag;false->set end])||T<-Tables],
    Other=spawn(fun()->receive stop->ok end end),
    First=ets:new(pose_outbox,[public,ordered_set]),Second=ets:new(pose_outbox,[public,ordered_set]),
    [ets:insert(yonder_outbox,{Sid,Tab,atomics:new(2,[])})||{Sid,Tab}<-[{self(),First},{Other,Second}]],
    put(yonder_region_identity,{{0,0},test}),
    try
        ets:insert(yonder_region_routes,{{0,0},self(),test}),
        Peer=(yonder_player:new(<<"visible-peer">>,{2.5,2.5}))#{id=>2,session=>self(),chunks=>sets:new([{version,2}])},
        yonder_router:publish(Peer,1.0),Replica=yonder_router:public(2),
        Viewer=#{id=>1,session=>self(),x=>0.5,y=>0.5,seen=>sets:from_list([2],[{version,2}]),
            replica_sent=>#{},rest_sent=>#{2=>yonder_rest:message(Replica)}},
        S=#state{players=#{1=>Viewer,3=>Viewer#{id=>3,session=>Other}},width=32,height=32,items=#{}},
        Next=observer_poses(3,observer_poses(1,S)),
        receive flush_outbox->ok after 0->error(missing_pose_wakeup) end,
        {Pose,Bin}=yonder_router:pose_row(Replica),
        [begin
            ?assertMatch([{{1,2},Bin,_,_}],ets:tab2list(Tab)),ets:delete_all_objects(Tab)
        end||Tab<-[First,Second]],
        ?assertEqual(Pose,maps:get(2,maps:get(replica_sent,maps:get(1,Next#state.players)))),
        Steady=observer_poses(3,observer_poses(1,Next)),
        ?assertEqual(0,ets:info(First,size)),?assertEqual(0,ets:info(Second,size)),
        yonder_router:publish(Peer#{yaw=>1.25},1.0),
        _=observer_poses(3,observer_poses(1,Steady)),
        Turned=yonder_proto:encode({player_moved,2,2.5,2.5,1.0,1.25}),
        [?assertMatch([{{1,2},Turned,_,_}],ets:tab2list(Tab))||Tab<-[First,Second]]
    after Other!stop,[ets:delete(T)||T<-[First,Second|Tables]],
        receive flush_outbox->ok after 0->ok end,
        erase(yonder_region_identity),erase({yonder_router,published,2}) end.

observer_metadata_batches_and_internal_membership_test()->
    Ids=lists:seq(10001,10033),request_player_metadata(self(),self(),Ids),
    Batches=[receive {combat_snapshots,Sid,[First|_]=Batch} when First>=10001 ->?assertEqual(self(),Sid),Batch
        after 1000->error(missing_metadata_batch) end||_<-[1,2,3]],
    ?assertEqual([16,16,1],[length(B)||B<-Batches]),
    ?assertEqual(Ids,lists:append(Batches)),
    %% These paths only update bookkeeping; no terrain, inventory or public
    %% publication is needed even when the viewer has active gameplay state.
    P=#{id=>1,session=>self(),streaming=>true,stream_ready=>true,
        seen=>sets:new([{version,2}]),busy=>working,rest=>#{mode=>sitting}},
    S=#state{players=#{1=>P}},Join={player_joined,2,0.5,0.5,1.0,0.0,<<"peer">>},
    Added=observer_membership(S,1,2,join,Join),
    ?assertEqual(P#{seen=>sets:from_list([2],[{version,2}])},maps:get(1,Added#state.players)),
    receive {push,Join}->ok after 1000->error(missing_join) end,
    ?assertEqual(S,observer_membership(Added,1,2,leave,{player_left,2})),
    receive {push,{player_left,2}}->ok after 1000->error(missing_leave) end.

closed_carried_container_drag_test()->
    Basket=yonder_item:new(1,reed_basket,50.0),Rock=yonder_item:new(2,rock,50.0),
    P=(yonder_player:new(<<"basket-owner">>))#{id=>7,inventory=>[Basket,Rock],selected=>1},
    ?assert(container_command_allowed(P,1,1)),
    ?assertNot(container_command_allowed(P,2,1)),
    ?assertNot(container_command_allowed(P,1,2)),
    ?assertNot(container_command_allowed(P,1,99)),
    ?assert(container_command_allowed(P#{open_container=>1},2,1)),
    ?assertEqual(queue_tool({container_command,7,1,1,2},P),
        queue_tool({container_command,7,1,1,2},P#{selected=>none})),
    [?assertEqual(none,queue_tool({context_act,7,2,{Kind,0,0,0,2}},Candidate))
        ||Kind<-[6,9],Candidate<-[P,P#{selected=>none}]],
    ?assertNotEqual(queue_tool({craft,7},P),queue_tool({craft,7},P#{selected=>none})).

container_batch_admission_is_one_plan_and_not_activation_bound_test()->
    Previous=get(yonder_store_pg),
    put(yonder_store_pg,#{world=><<"batch-test">>,commits=>yonder_commits:new()}),
    try
        Basket=yonder_item:new(1,chest,50.0),A=yonder_item:new(2,rock,50.0),B=yonder_item:new(3,stick,50.0),
        P=(yonder_player:new(<<"batch-owner">>))#{id=>7,inventory=>[Basket,A,B],selected=>1},
        S=#state{players=#{7=>P},items=#{},commands=yonder_commands:new()},Q={container_transfer,7,0,1,[2,3]},
        ?assertEqual(7,queue_actor(Q)),?assertEqual(none,queue_tool(Q,P)),
        ?assertEqual(none,queue_tool(Q,P#{selected=>none})),
        {await_economy,Plan,S}=world_call_ready(Q,none,S),
        [Loaded]=maps:get(inventory,maps:get(player,Plan)),
        LoadedContents=yonder_item:contents(Loaded),
        %% Admission pauses inventory decay at its own timestamp, which can be
        %% later than item creation. All other item fields and order must match.
        ?assertEqual([maps:remove(last_decay_ms,I)||I<-[A,B]],
            [maps:remove(last_decay_ms,I)||I<-LoadedContents]),
        AfterAdmission=erlang:system_time(millisecond),
        [?assert(yonder_item:last_decay_ms(After)>=yonder_item:last_decay_ms(Before)
            andalso yonder_item:last_decay_ms(After)=<AfterAdmission)
            ||{Before,After}<-lists:zip([A,B],LoadedContents)],
        ?assertEqual(P,maps:get(before,Plan)),
        ?assertMatch({reply,{error,_},S},world_call_ready({container_transfer,7,0,1,[2,99]},none,S)),
        Busy=S#state{players=#{7=>P#{busy=>working}}},
        ?assertEqual({reply,{error,<<"You are busy">>},Busy},world_call_ready(Q,none,Busy))
    after case Previous of undefined->erase(yonder_store_pg);_->put(yonder_store_pg,Previous) end end.

%% Exercise the actual regional admission, FIFO dispatcher and cancellation,
%% with an empty storage gate and public-replica tables (no database needed).
action_queue_server_test() ->
    Tables=[yonder_player_cells,yonder_chunk_subscribers,yonder_player_subscriptions,
            yonder_player_replicas,yonder_player_names],
    [ets:new(T,[named_table,public,case lists:member(T,[yonder_player_cells,yonder_chunk_subscribers]) of true->bag;false->set end]) || T<-Tables],
    put(yonder_region_identity,{{0,0},test}),
    put(yonder_store_pg,#{world=><<"queue-test">>,commits=>yonder_commits:new()}),
    try
        P=(yonder_player:new(<<"queue-test">>,{0.5,0.5}))#{id=>1,session=>self(),busy=>working,skills=>#{mind=>1.0}},
        Corners=maps:from_list([{{X,Y},{10,dirt,0}} || X<-[0,1],Y<-[0,1]]),
        S=#state{players=#{1=>P},items=#{},width=1,height=1,corners=Corners,commands=yonder_commands:new()},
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
        %% Losing the tool skips the first request without consuming materials;
        %% the second request stays in FIFO order until its own dispatch.
        E1=#{request=>Request,tool=>123}, E2=#{request=>{dig,1},tool=>456},
        Ready=Idle#{action_queue=>[E1,E2]},
        S3=drain_queue(S1#state{players=#{1=>Ready}},1,Token),
        P3=maps:get(1,S3#state.players),
        ?assertEqual([E2],maps:get(action_queue,P3)),
        ?assert(maps:get(queue_running,P3)),
        receive {{queue_reply,1},{error,<<"The tool or material is no longer available">>}}->ok
        after 1000->error(missing_queue_failure) end,
        {reply,{ok,[]},S4}=stop_action(S3,P3),
        ?assertEqual([],maps:get(action_queue,maps:get(1,S4#state.players))),
        ?assertEqual(maps:get(action_seq,P3,0)+1,maps:get(action_seq,maps:get(1,S4#state.players))),
        ?assertEqual(S4,drain_queue(S4,1,Token)),
        %% The cap is derived from authoritative skills on every request.
        Master=P#{skills=>#{mind=>50.0}},
        Full=lists:foldl(fun(_,Acc)->{reply,{ok,_},Next}=maybe_queue(Request,Acc),Next end,
                        S#state{players=#{1=>Master}},lists:seq(1,50)),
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
animal_handling_commit_updates_runtime_prediction_and_rope_drop_test()->
    Tables=[yonder_player_cells,yonder_chunk_subscribers,yonder_player_subscriptions,
        yonder_player_replicas,yonder_player_names,yonder_region_routes],
    [ets:new(T,[named_table,public,case lists:member(T,[yonder_player_cells,yonder_chunk_subscribers]) of true->bag;false->set end])||T<-Tables],
    Id=yonder_identity:entity(player,901),HorseId=yonder_identity:entity(animal,901),Now=erlang:system_time(millisecond),
    Rope=yonder_item:new(yonder_identity:entity(item,901),rope,80.0),
    P=yonder_strength:refresh((yonder_player:new(<<"riding-commit">>,{10.5,10.5}))#{id=>Id,entity_id=>Id,
        session=>self(),inventory=>[Rope],selected=>0,lock_blocked=>#{}}),
    Horse0=yonder_animal:new(HorseId,horse,{10.5,10.5},Now,901),
    Horse=Horse0#{animal=>(maps:get(animal,Horse0))#{owner=>Id}},
    S=#state{players=#{Id=>P},width=32,height=32,corners=dry_item_fixture_corners(),walls=#{},
        items=#{HorseId=>Horse},items_by_chunk=#{{0,0}=>#{HorseId=>true}}},
    PreviousStore=get(yonder_store_pg),PreviousRegion=get(yonder_region_identity),
    put(yonder_store_pg,#{world=><<"handling-commit">>,rows=>#{Id=>#{revision=>2}}}),
    put(yonder_region_identity,{{0,0},test}),ets:insert(yonder_region_routes,{{0,0},self(),test}),
    try
        {ok,Mount}=yonder_animal_handling:plan(world_view(S),P,746,Horse,Now),
        Mounted=apply_economy(S,Mount),Rider=maps:get(Id,Mounted#state.players),
        ?assertEqual(HorseId,yonder_animal_handling:mount_id(Rider)),
        ?assertEqual(HorseId,yonder_animal_handling:mount_id(yonder_router:public(Id))),
        ?assertEqual(1,maps:get(appearance_revision,Rider)),
        HorseSpeed=yonder_animal_handling:speed(Rider),
        receive {push,{locomotion,walking,HorseSpeed,_,_,_,0.0,HorseSpeed}}->ok after 100->error(missing_riding_speed) end,
        receive {push,{equipment,Id,_,1,_,_,0,HorseId}}->ok after 100->error(missing_mount_equipment) end,
        {ok,Dismount}=yonder_animal_handling:plan(world_view(Mounted),Rider,747,maps:get(HorseId,Mounted#state.items),Now),
        Dismounted=apply_economy(Mounted,Dismount),Walker=maps:get(Id,Dismounted#state.players),
        ?assertEqual(0,yonder_animal_handling:mount_id(Walker)),
        WalkingMessage=yonder_locomotion:message(Walker),
        receive {push,WalkingMessage}->ok after 100->error(missing_walking_speed) end,
        receive {push,{equipment,Id,_,2,_,_,0,0}}->ok after 100->error(missing_dismount_equipment) end,
        {ok,Lead}=yonder_animal_handling:plan(world_view(Dismounted),Walker,744,maps:get(HorseId,Dismounted#state.items),Now),
        Leading=apply_economy(Dismounted,Lead),Handler=maps:get(Id,Leading#state.players),
        ?assertMatch(#{animal:=HorseId},maps:get(animal_lead,Handler)),
        {ok,Drop}=yonder_transfer:drop(Handler,maps:get(id,Rope),{10,10,0.5,0.5},Now),
        Dropped=apply_transfer(Leading,Drop),Free=maps:get(Id,Dropped#state.players),
        ?assertEqual(#{},maps:get(animal_lead,Free)),
        ?assertEqual(#{},maps:get(animal_lead,yonder_router:public(Id))),
        {Released,stay}=yonder_animal_handling:sim(maps:get(HorseId,Dropped#state.items),[yonder_router:public(Id)],Now+1),
        ?assertEqual(0,maps:get(leader,maps:get(animal,Released),0)),
        cancel_condition_timer(Free),
        %% A committed Ride arriving after disconnect cannot resurrect the
        %% relation or fail economic application because runtime state changed.
        Departed=apply_economy(S#state{players=#{Id=>P#{leaving=>true}}},Mount),
        Gone=maps:get(Id,Departed#state.players),
        ?assertEqual(0,yonder_animal_handling:mount_id(Gone)),cancel_condition_timer(Gone)
    after
        case PreviousStore of undefined->erase(yonder_store_pg);_->put(yonder_store_pg,PreviousStore) end,
        case PreviousRegion of undefined->erase(yonder_region_identity);_->put(yonder_region_identity,PreviousRegion) end,
        erase({yonder_router,published,Id}),[ets:delete(T)||T<-Tables],
        animal_handling_test_drain()
    end.
animal_handling_test_drain()->receive {push,_}->animal_handling_test_drain() after 0->ok end.

queued_tool_resumes_with_original_item_without_changing_activation_test()->
    Shaft=yonder_item:new(11,shaft,80.0),Mallet=yonder_item:new(12,mallet,80.0),
    From={self(),make_ref()},Request={context_act,1,2160,{6,0,0,0,20}},
    P=(yonder_player:new(<<"queued-tool">>))#{id=>1,inventory=>[Shaft,Mallet],selected=>1,
        queue_running=>true,queue_selection=>#{from=>From,tool=>11}},
    S=#state{players=#{1=>P},items=#{}},
    ?assertEqual(11,with_queued_tool(Request,From,S,fun()->yonder_water:selection(P) end)),
    ?assertEqual(12,with_queued_tool(Request,{self(),make_ref()},S,fun()->yonder_water:selection(P) end)),
    ?assertEqual(12,yonder_water:selection(P)),
    ?assertEqual(undefined,get({?MODULE,queue_dispatch})),
    ?assertEqual(none,timed_tool(S,P,{forage_tile,0,0})),
    Missing=S#state{players=#{1=>P#{inventory=>[Mallet],selected=>0}}},
    ?assertMatch({reply,{error,_},Missing},with_queued_tool(Request,From,Missing,fun()->error(unexpected_dispatch) end)).

queued_cart_continuations_use_remaining_shafts_and_keep_new_activation_test()->
    R=yonder_catalogue:recipe(2030),Now=erlang:system_time(millisecond),
    Inv=[yonder_item:new(Id,T,80.0,Kg)||{Id,T,Kg}<-
        [{1,mallet,1.1},{2,metal_saw,1.0},{3,plank,20.0},{4,large_nail,0.5},{5,rope,0.5}]++
        [{Id,shaft,0.2}||Id<-lists:seq(100,119)]],
    P=(yonder_player:new(<<"cart-repeat">>,{10.5,10.5}))#{id=>1,inventory=>Inv,selected=>0,
        skills=>maps:from_list([{Skill,100.0}||Skill<-yonder_catalogue:skills()])},
    S=#state{players=#{1=>P},items=#{},width=32,height=32},W=world_view(S),Target={inv,999},
    Start=yonder_craft_project:start(W,P,R,{inv,3},Now,fun()->999 end,validate,yonder_economy:plan(P,P,[])),
    Ready=maps:get(player,Start),{ok,SawSlot}=yonder_player:item_index(Ready,2),Changed=Ready#{selected=>SawSlot},
    Entry=queue_entry({context_act,1,2160,{6,0,0,0,999}},100,Changed),
    %% The normal timer completion also keeps its admitted material when
    %% the player activates another tool during the progress bar.
    {ok,Signature}=yonder_action_tool:with(Changed,100,fun()->yonder_craft_project:signature(W,Changed,Target) end),
    ?assertMatch({await_economy,_,S},run_action_job(S,Changed,{craft_project,2160,Target,Signature},#{tool=>100})),
    Finished=lists:foldl(fun(Id,Before)->
        ?assertEqual({ok,Id},queue_action_tool(W,Before,Entry)),
        {ok,Plan}=yonder_action_tool:with(Before,Id,fun()->
            yonder_craft_project:plan(W,Before,Target,Now,fun()->error(unexpected_allocation) end,validate) end),
        ?assertEqual(Before,maps:get(before,Plan)),
        After=maps:get(player,Plan),
        ?assertEqual(none,yonder_player:item_by_id(After,Id)),
        ?assertMatch({ok,#{id:=2}},yonder_player:selected_item(After)),After
    end,Changed,lists:seq(100,119)),
    ?assertMatch({error,_},queue_action_tool(W,Finished,Entry)),
    {ok,Project}=yonder_player:item_by_id(Finished,999),
    ?assertEqual(21,maps:get(revision,maps:get(craft_project,Project))),
    ?assertMatch({error,_,S},run_action_job(S,Finished,{craft_project,2160,Target,Signature},#{tool=>100})).

structure_repair_keeps_activated_material_through_queue_and_completion_test()->
    Brick=yonder_item:new(1,brick,60.0),Other=yonder_item:new(2,brick,60.0),
    P=(yonder_player:new(<<"structure-repair-queue">>))#{inventory=>[Brick,Other],selected=>0},
    S=#state{},Request={context_act,7,1425,{2,10,10,0,0}},
    Material=queue_tool(Request,P,S),
    ?assertEqual(yonder_water:selection(P),Material),
    lists:foreach(fun(Changed)->
        ?assertNotEqual(Material,queue_tool(Request,Changed,S)),
        ?assertEqual({error,<<"The activated tool changed">>,S},
            plan_job(S,Changed,{expansion,1425,{edge,h,10,10},Material}))
    end,[P#{selected=>none},P#{selected=>1},P#{inventory=>[]}]).

tool_repair_queue_ignores_unrelated_activation_test()->
    Knife=(yonder_item:new(1,crafting_knife,60.0))#{damage=>12},
    Other=yonder_item:new(2,mallet,60.0),
    P=(yonder_player:new(<<"repair-queue">>))#{inventory=>[Knife,Other],selected=>none},
    Ground=Knife#{tile_x=>10,tile_y=>10},S=#state{items=#{1=>Ground}},
    [?assertEqual(none,queue_tool({context_act,7,1402,{Kind,0,0,0,1}},Candidate,S))
        ||Kind<-[4,6,9],Candidate<-[P,P#{selected=>0},P#{selected=>1}]],
    %% Furniture still uses its separately activated repair tool.
    Chest=(yonder_item:new(3,chest,60.0))#{damage=>12},
    WithChest=P#{inventory=>[Knife,Other,Chest]},
    Request={context_act,7,1402,{6,0,0,0,3}},
    ?assertNotEqual(queue_tool(Request,WithChest,S),queue_tool(Request,WithChest#{selected=>1},S)).

pile_stream_uses_summary_without_inspecting_members_test()->
    {Base,_}=pile_refresh_fixture(),Index=pile_index(Base),
    %% Poison the raw roots: a scenery read must use only the prepared index.
    S=Base#state{pile_index=Index,items=maps:map(fun(_,_) -> unread_member end,Base#state.items)},
    ?assertEqual(S,settle_chunk_items(S,{0,0})),
    ?assertEqual(S,stream_resident_objects(S,10,self(),{0,0},7,0,0,none)),
    receive {push,{object_page,7,0,1,#{items:=[#{id:=1,pile_count:=4}],walls:=[],trees:=[]}}}->ok
    after 100->error(missing_summary_page) end.

pile_scenery_deltas_never_leak_hidden_members_test()->
    Tables=[yonder_chunk_subscribers,yonder_player_replicas,yonder_region_routes],
    [ets:new(T,[named_table,public,set])||T<-Tables],
    put(yonder_region_identity,{{0,0},test}),
    ets:insert(yonder_region_routes,{{0,0},self(),test}),
    ets:insert(yonder_player_replicas,{99,#{region=>{0,0},owner=>self(),token=>test,session=>self()}}),
    ets:insert(yonder_chunk_subscribers,{{0,0},99,self()}),
    try
        {Fixture,_}=pile_refresh_fixture(),
        Three=maps:remove(4,Fixture#state.items),Fourth=maps:get(4,Fixture#state.items),
        S=Fixture#state{items=Three,pile_index=yonder_pile_index:new(Three),players=#{},container_viewers=#{}},
        Formed=apply_ground_effects(S,[{put,Fourth}],[{spawn,Fourth}]),
        Formation=pile_scene_events(),
        ?assertMatch([{item_removed,2},{item_removed,3},{item_spawned,#{id:=1,pile_count:=4}}],Formation),
        ?assertEqual(yonder_pile_index:chunk(pile_index(Formed),{0,0}),pile_apply_scene(Three,Formation)),
        Old=maps:get(2,Formed#state.items),New=Old#{quality=>22.0,damage=>17},
        Updated=apply_ground_effects(Formed,[{put,New}],[{spawn,New}]),
        ?assertEqual([],pile_scene_events()),
        Fifth=Fourth#{id=>5},Added=apply_ground_effects(Updated,[{put,Fifth}],[{spawn,Fifth}]),
        ?assertMatch([{item_spawned,#{id:=1,pile_count:=5}}],pile_scene_events()),
        Anchor=maps:get(1,Added#state.items),Taken=apply_ground_effects(Added,[{delete,1}],[{remove,Anchor}]),
        ?assertMatch([{item_removed,1},{item_spawned,#{id:=2,pile_count:=4}}],pile_scene_events()),
        Last=apply_ground_effects(Taken,[{delete,5}],[{remove,Fifth}]),
        Breakup=pile_scene_events(),
        ?assertEqual([2,3,4],[maps:get(id,I)||{item_spawned,I}<-Breakup]),
        ?assertEqual(yonder_pile_index:chunk(pile_index(Last),{0,0}),
            pile_apply_scene(yonder_pile_index:chunk(pile_index(Taken),{0,0}),Breakup))
    after erase(yonder_region_identity),[ets:delete(T)||T<-Tables] end.
pile_scene_events()->receive
    {push,{item_spawned,_}=M}->[M|pile_scene_events()];
    {push,{item_removed,_}=M}->[M|pile_scene_events()]
    after 0->[] end.
pile_apply_scene(Scene,Events)->lists:foldl(fun
    ({item_removed,Id},A)->maps:remove(Id,A);
    ({item_spawned,#{id:=Id}=I},A)->A#{Id=>I}
end,Scene,Events).

pile_committed_changes_refresh_all_viewers_test()->
    ets:new(yonder_chunk_subscribers,[named_table,public,set]),
    put(yonder_region_identity,{{0,0},test}),
    try
        {S,Cid}=pile_refresh_fixture(),
        Added=(yonder_item:new(5,rock,60.0))#{tile_x=>10,tile_y=>10,ox=>0.5,oy=>0.5},
        Dropped=apply_ground_effects(S,[{put,Added}],[]),
        pile_expect_rows(Cid,[1,2,3,4,5],2),
        %% The original anchor is only a UI handle. Removing it must leave
        %% every viewer bound to the same tile, with the remaining roots.
        Taken=apply_ground_effects(Dropped,[{delete,1}],[]),
        pile_expect_rows(Cid,[2,3,4,5],2),
        Small=apply_ground_effects(Taken,[{delete,2}],[]),
        pile_expect_rows(Cid,[3,4,5],2),
        ?assertEqual(Cid,maps:get(open_container,maps:get(10,Small#state.players))),
        Empty=apply_ground_effects(Small,[{delete,3},{delete,4},{delete,5}],[]),
        [receive {push,{container_closed,Cid}}->ok after 100->?assert(false) end||_<-[1,2]],
        [?assertEqual(none,maps:get(open_container,P))||P<-maps:values(Empty#state.players)],
        [?assertNot(maps:is_key(open_pile,P))||P<-maps:values(Empty#state.players)],
        ?assertEqual([],yonder_viewers:members(Empty#state.container_viewers,Cid))
    after erase(yonder_region_identity),ets:delete(yonder_chunk_subscribers) end.

pile_decay_refresh_and_container_switch_test()->
    ets:new(yonder_chunk_subscribers,[named_table,public,set]),
    put(yonder_region_identity,{{0,0},test}),
    try
        {S,Cid}=pile_refresh_fixture(),
        Old=maps:get(1,S#state.items),Changed=Old#{damage=>42},
        Aged=apply_decay(S,#{old=>Old,next=>Changed,spilled=>[]}),
        [receive {push,{container,Cid,_,[#{id:=1,damage:=42}|_]}}->ok after 100->?assert(false) end||_<-[1,2]],
        Gone=apply_decay(Aged,#{old=>Changed,next=>gone,spilled=>[]}),
        pile_expect_rows(Cid,[2,3,4],2),
        Basket=(yonder_item:new(6,reed_basket,60.0))#{tile_x=>10,tile_y=>10,ox=>0.5,oy=>0.5},
        WithBasket=Gone#state{items=(Gone#state.items)#{6=>Basket}},
        P=maps:get(10,WithBasket#state.players),
        {reply,{ok,[{container,6,_,[]}]},Switched}=open_container_clear(WithBasket,P,6,Basket),
        Next=maps:get(10,Switched#state.players),
        ?assertNot(maps:is_key(open_pile,Next)),
        ?assertEqual(6,maps:get(open_container,Next)),
        ?assertEqual([11],yonder_viewers:members(Switched#state.container_viewers,Cid)),
        ?assertEqual([10],yonder_viewers:members(Switched#state.container_viewers,6))
    after erase(yonder_region_identity),ets:delete(yonder_chunk_subscribers) end.

pile_context_does_not_expose_anchor_actions_test()->
    put(yonder_store_pg,#{world=><<"pile-menu">>,commits=>yonder_commits:new()}),
    try
        {S0,_}=pile_refresh_fixture(),
        Stick=(yonder_item:new(1,stick,60.0))#{tile_x=>10,tile_y=>10,ox=>0.5,oy=>0.5},
        P0=maps:get(10,S0#state.players),
        P=P0#{inventory=>[yonder_item:new(90,crude_knife,80.0)],selected=>0},
        S=S0#state{items=(S0#state.items)#{1=>Stick},players=(S0#state.players)#{10=>P}},
        Wire={14,0,0,0,1},
        {reply,{ok,[{context_menu,123,Acts}]},S}=world_call_ready({context_query,10,123,Wire},undefined,S),
        ?assertEqual([{1,<<"Examine">>},{6,<<"Open">>}],Acts),
        [?assertMatch({reply,{error,<<"Open the pile to choose an item">>},S},
            world_call_ready({context_act,10,A,Wire},undefined,S))
            ||A<-[2,5,20,1121,1126,1400,1402]]
    after erase(yonder_store_pg) end.

pile_open_preflight_survives_anchor_decay_test()->
    put(yonder_store_pg,#{world=><<"pile-open-decay">>,commits=>yonder_commits:new(),chunks=>#{{0,0}=>loaded}}),
    try
        {S0,_}=pile_refresh_fixture(),Now=erlang:system_time(millisecond),
        Items=maps:map(fun(_,I)->{ok,N}=yonder_item:settle(I#{mine_cell=>7},Now),N end,S0#state.items),
        P=(clear_container_binding(maps:get(10,S0#state.players)))#{open_container=>none,mine_cell=>7},
        S=S0#state{items=Items,players=#{10=>P},container_viewers=#{}},
        Request={context_act,10,6,{14,0,0,0,1}},
        {ready,Prepared}=preflight(Request,undefined,S,Now),
        %% Validation retains only a server-created continuation, with no pane
        %% or viewer binding while asynchronous member settlements commit.
        ?assertNot(maps:is_key(open_pile,maps:get(10,S#state.players))),
        ?assertEqual(#{},S#state.container_viewers),
        Remaining=maps:with([4],Items),
        Decayed=S#state{items=Remaining,pile_index=yonder_pile_index:new(Remaining)},
        ?assertNot(yonder_pile:can_examine(world_view(Decayed),P,{pile,1})),
        Ref=make_ref(),Context=#{from=>{self(),Ref},request=>Prepared,now=>Now,player=>10},
        Opened=finish_decay(Decayed,Context),
        Cid=maps:get(open_container,maps:get(10,Opened#state.players)),
        receive {Ref,{ok,[{container,Cid,_,[#{id:=4}]}]}}->ok
        after 100->error(pile_open_lost_after_anchor_decay) end,
        ?assertEqual([10],yonder_viewers:members(Opened#state.container_viewers,Cid)),
        %% Every continuation still checks the current player and world. The
        %% original binding cannot grant access after movement, death or a new
        %% session, and an empty pile produces its own error.
        Cases=[
            {Decayed#state{items=#{},pile_index=yonder_pile_index:new(#{})},<<"That pile is empty">>},
            {Decayed#state{players=#{10=>P#{x=>20.5}}},<<"That pile is out of reach">>},
            {Decayed#state{players=#{10=>P#{mine_cell=>8}}},<<"That pile is out of reach">>},
            {Decayed#state{players=#{10=>P#{pending_death=>true}}},<<"Waiting for recovery storage">>},
            {Decayed#state{players=#{10=>P#{busy=>working}}},<<"You are busy">>},
            {Decayed#state{players=#{10=>P#{locomotion=>#{mode=>falling}}}},<<"You need stable footing first">>}
        ],
        lists:foreach(fun({Changed,Error})->
            ?assertMatch({reply,{error,Error},Changed},resume_preflight_ready(Prepared,undefined,Changed,Now)),
            ?assertNot(maps:is_key(open_pile,maps:get(10,Changed#state.players)))
        end,Cases),
        {context_act,10,6,Wire,Binding}=Prepared,
        StaleSession={context_act,10,6,Wire,Binding#{session=>old_session}},
        ?assertMatch({reply,{error,<<"Session ended">>},Decayed},
            resume_preflight_ready(StaleSession,undefined,Decayed,Now))
    after erase(yonder_store_pg) end.

container_outside_pile_spills_resources_into_open_view_test()->
    ets:new(yonder_chunk_subscribers,[named_table,public,set]),
    put(yonder_region_identity,{{0,0},test}),
    try
        {S,Cid}=pile_refresh_fixture(),
        Child=yonder_item:new(20,rock,60.0),
        Chest=(yonder_item:new(5,chest,60.0))#{tile_x=>10,tile_y=>10,ox=>0.5,oy=>0.5,contents=>[Child]},
        Loaded=apply_ground_effects(S,[{put,Chest}],[]),
        receive {push,{container,Cid,_,_}}->error(container_joined_pile) after 0->ok end,
        Last=apply_ground_effects(Loaded,[{delete,2},{delete,3},{delete,4}],[]),
        pile_expect_rows(Cid,[1],2),
        Spilled=Child#{tile_x=>10,tile_y=>10,ox=>0.5,oy=>0.5},
        Decayed=apply_decay(Last,#{old=>Chest,next=>gone,spilled=>[Spilled]}),
        pile_expect_rows(Cid,[1,20],2),
        receive {push,{container_closed,_}}->?assert(false) after 0->ok end,
        [?assertEqual(Cid,maps:get(open_container,P))||P<-maps:values(Decayed#state.players)],
        ?assertEqual([10,11],lists:sort(yonder_viewers:members(Decayed#state.container_viewers,Cid)))
    after erase(yonder_region_identity),ets:delete(yonder_chunk_subscribers) end.

pile_refresh_fixture()->
    Items=maps:from_list([{N,(yonder_item:new(N,rock,60.0))#{tile_x=>10,tile_y=>10,ox=>0.5,oy=>0.5}}||N<-lists:seq(1,4)]),
    W=#{width=>32,height=>32,corners=>dry_item_fixture_corners(),items=>Items},
    Players=maps:from_list([begin
        P0=(yonder_player:new(integer_to_binary(N),{10.5,10.5}))#{id=>N,session=>self(),lock_blocked=>#{}},
        {ok,P,_}=yonder_pile:open(W,P0,{pile,1}),{N,P}
    end||N<-[10,11]]),
    Cid=maps:get(open_container,maps:get(10,Players)),
    {#state{width=32,height=32,corners=dry_item_fixture_corners(),items=Items,items_by_chunk=#{{0,0}=>maps:from_keys(maps:keys(Items),true)},
        players=Players,container_viewers=#{Cid=>#{10=>true,11=>true}}},Cid}.

dry_item_fixture_corners()->maps:from_list([{{X,Y},{10,grass,0}}||X<-[10,11],Y<-[10,11]]).

pile_expect_rows(_,_,0)->ok;
pile_expect_rows(Cid,Expected,N)->
    receive {push,{container,Cid,_,Rows}}->?assertEqual(Expected,[maps:get(id,I)||I<-Rows])
    after 100->?assert(false) end,
    pile_expect_rows(Cid,Expected,N-1).
-endif.

animal_allocate(animal)->yonder_store_pg:next_animal_id();
animal_allocate(item)->yonder_store_pg:next_item_id().

animal_step(Id,State)->
    case maps:get(Id,State#state.items,none) of
        #{type:=handcart}=I->
            case yonder_store_pg:pending_player(Id) of true->State;false->
                case yonder_cart:sim(#{width=>State#state.width,height=>State#state.height},I,erlang:system_time(millisecond)) of
                    none->State;Pair->put(animal_move_batch,[Pair|get(animal_move_batch)]),State end end;
        #{animal:=_}=I->
            case yonder_store_pg:pending_player(Id) of true->State;false->animal_step_ready(I,State) end;
        _->yonder_animal_sim:remove(State#state.animal_index,Id),animal_residency_release(State,Id)
    end.
animal_step_ready(#{id:=Id}=I,Original)->
    {State,Yield}=animal_residency_refresh(Original),
    case animal_observers(I,State) of
        {false,_}->animal_residency_release(State,Id);
        {true,Nearby}->
            {X,Y}=yonder_animal:position(I),Keys=terrain_near(State,#{x=>X,y=>Y}),
            case yonder_store_pg:terrain_ready(Keys) of
                false->animal_residency_wait(State,Id,Keys,Yield);
                true->case yonder_environment_cache:with_motion(Keys,
                        fun()->animal_step_environment(I,Nearby,State) end) of
                    {ready,Next}->animal_residency_release(Next,Id);
                    pending->animal_residency_wait(State,Id,Keys,Yield)
                end
            end
    end.
animal_observers(I,State)->
            {X,Y}=yonder_animal:position(I),
            Nearby=[P||P<-yonder_router:nearby(X,Y,State#state.width,State#state.height,yonder_animal:cfg(active_radius_m)/4),
                maps:get(mine_cell,P,0)=:=0],
            %% The closest observing player delegates simulation to its region.
            %% This also covers a border whose physical region is resident for
            %% distant players but has never loaded this animal's chunk.
            Authorized=case Nearby of []->false;_->
                A=maps:get(animal,I),
                Preferred=case maps:get(rider,A,0) of
                    0->case maps:get(pursuit,A,#{}) of #{target:={player,Victim}}->Victim;_->maps:get(leader,A,0) end;
                    Rider->Rider end,
                [{_,_,Pid}|_]=lists:sort([{case maps:get(id,P)=:=Preferred of true->-1;false->(maps:get(x,P)-X)*(maps:get(x,P)-X)+(maps:get(y,P)-Y)*(maps:get(y,P)-Y) end,maps:get(id,P),maps:get(owner,P)}||P<-Nearby]),
                Pid=:=self() end,
            {Authorized andalso yonder_animal:alive(I),Nearby}.

%% Terrain eviction must not strand an observed animal outside its observer's
%% movement pages. Keep one bounded acquisition per region until its next step;
%% ready animals can still run while it waits. Expiry yields to the next animal
%% in the normal cursor traversal instead of renewing the same cold request.
animal_residency_wait(State,Id,_,Id)->animal_residency_release(State,Id);
animal_residency_wait(#state{animal_residency=none}=State,Id,Keys,_)->
    animal_residency_wait(State#state{animal_residency=#{id=>Id,keys=>Keys,
        deadline=>erlang:monotonic_time(millisecond)+3000}},Id,Keys,none);
animal_residency_wait(#state{animal_residency=#{yield:=_}}=State,Id,Keys,_)->
    animal_residency_wait(State#state{animal_residency=none},Id,Keys,none);
animal_residency_wait(#state{animal_residency=#{id:=Id}}=State,Id,Keys,_)->
    yonder_store_pg:terrain_request(Keys),State;
animal_residency_wait(State,_,_,_)->State.
animal_residency_release(#state{animal_residency=#{id:=Id}}=State,Id)->State#state{animal_residency=none};
animal_residency_release(#state{animal_residency=#{yield:=Id}}=State,Id)->State#state{animal_residency=none};
animal_residency_release(State,_)->State.
animal_residency_refresh(#state{animal_residency=none}=State)->{State,none};
animal_residency_refresh(#state{animal_residency=#{yield:=Id}}=State)->{State,Id};
animal_residency_refresh(#state{animal_residency=#{id:=Id,keys:=Keys,deadline:=Deadline}}=State)->
    Valid=erlang:monotonic_time(millisecond)<Deadline andalso
        case maps:get(Id,State#state.items,none) of
            #{animal:=_}=I->{X,Y}=yonder_animal:position(I),
                Keys=:=terrain_near(State,#{x=>X,y=>Y}) andalso element(1,animal_observers(I,State));
            _->false
        end,
    case Valid of true->{State,none};false->{State#state{animal_residency=#{yield=>Id}},Id} end.
animal_residency_keys(State)->
    {Current,_}=animal_residency_refresh(State),
    case Current#state.animal_residency of #{keys:=Keys}->Keys;_->[] end.
animal_step_environment(#{id:=Id}=I,Nearby,State)->
                try
                    W=world_view(State),Now=erlang:system_time(millisecond),
                    case yonder_animal_sim:step(W#{animal_pressure=>yonder_router:pressure()},I,Nearby,Now) of
                        none->State;
                        {move,Old,New}->trap_animal_move(State,Old,New);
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
                                        Awake=rest_stand(State,P),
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
                                            death_source=>{animal_attack,yonder_combat:name(I)},
                                            expected_ground=>[{Id,Old}],ground=>[{put,New}],events=>[{spawn,New}]},
                                        _=yonder_store_pg:submit_economy(Plan,#{kind=>animal_attack,player=>VictimId,attacker=>Id,sequence=>Seq,
                                            hit=>Damage,text=>Text,broken=>Broken,started=>combat_now()-max(0,Now-maps:get(due,maps:get(pursuit,maps:get(animal,Old),#{}),Now))}),Awake end;
                                error->State end
                    end
                catch throw:{terrain_missing,_}->State;throw:{storage_busy,_}->State end.

%% Only the router can remove a drained regional incarnation. Player departure
%% already checkpoints and commits before removing its local player record.
expansion_chunk_active({X,Y})->
    {W,_}=yonder_store_pg:world_identity(),
    yonder_simulation_interest:active(W,X,Y).
expansion_item_active(I)->
    lists:any(fun expansion_chunk_active/1,yonder_expansion_storage:chunks(I)).

region_idle(State)->
    {Region,_}=get(yonder_region_identity),
    {Rx,Ry}=Region,
    Chunks=[{X,Y}||X<-lists:seq(max(0,Rx*8-1),Rx*8+8),Y<-lists:seq(max(0,Ry*8-1),Ry*8+8)],
    Region=/=maps:get(primary,yonder_router:boot()) andalso
    lists:all(fun(M)->map_size(M)=:=0 end,[State#state.players,State#state.joining,
        State#state.rejoins,State#state.joining_pins,State#state.terrain_waiting,State#state.rappel_releases]) andalso
    yonder_commands:status(State#state.commands)=:=#{queries=>0,active=>0,bytes=>0} andalso
    maps:get(pending,yonder_store_pg:commit_status())=:=0 andalso
    maps:get(pending,yonder_store_pg:terrain_status())=:=0 andalso
    maps:get(pending,yonder_store_pg:object_status())=:=0 andalso
    maps:get(batches,yonder_live_checkpoints:status(State#state.checkpoints,erlang:monotonic_time(millisecond)))=:=0 andalso
    yonder_router:subscribers(Chunks)=:= [].

-include("yonder_rest_world.hrl").
-include("yonder_combat_world.hrl").

-include("yonder_vessel_world.hrl").

-include("yonder_document_world.hrl").
-include("yonder_civic_world.hrl").

-include("yonder_trade_world.hrl").

-include("yonder_trap_world.hrl").
