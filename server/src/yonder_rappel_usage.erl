-module(yonder_rappel_usage).
-behaviour(gen_server).
-export([start_link/0,claim/3,release/2,release_owner/1,recover_ready/2]).
-export([init/1,handle_call/3,handle_cast/2,handle_info/2]).

%% Regional owners share these short-lived leases. A line supports concurrent
%% climbers, but recovery owns it exclusively through the storage commit. The
%% supervisor starts this service before every region, so losing its state also
%% fences all owners. Nothing calls this service from the movement clock.
start_link()->gen_server:start_link({local,?MODULE},?MODULE,[],[]).
claim(Line,Player,Mode) when Mode=:=travel;Mode=:=recover->
    gen_server:call(?MODULE,{claim,Line,Player,Mode}).
release(Line,Player)->gen_server:cast(?MODULE,{release,self(),Line,Player}).
release_owner(Owner)->gen_server:cast(?MODULE,{release_owner,Owner}).
recover_ready(Line,Player)->gen_server:call(?MODULE,{recover_ready,Line,Player}).

init([])->{ok,#{lines=>#{},owners=>#{}}}.
handle_call({claim,Line,Player,Mode},{Owner,_},State)->
    Lines=maps:get(lines,State),Key={Owner,Player},
    Current=maps:get(Line,Lines,#{mode=>Mode,holders=>#{}}),
    Holders=maps:get(holders,Current),
    Allowed=is_process_alive(Owner) andalso maps:get(mode,Current)=:=Mode andalso
        (Mode=:=travel orelse map_size(Holders)=:=0 orelse maps:is_key(Key,Holders)),
    case Allowed of
        false->{reply,{error,case maps:get(mode,Current) of
            recover-><<"Someone is recovering this rope">>;
            travel-><<"The rope is in use; wait for the climbers to finish">> end},State};
        true->Next=monitor_claim(State,Owner,Line,Player),
            {reply,ok,Next#{lines=>Lines#{Line=>Current#{holders=>Holders#{Key=>true}}}}}
    end;
handle_call({recover_ready,Line,Player},{Owner,_},State)->
    Ready=case maps:get(Line,maps:get(lines,State),none) of
        #{mode:=recover,holders:=Holders}->maps:is_key({Owner,Player},Holders) andalso map_size(Holders)=:=1;
        _->false end,
    {reply,Ready,State}.
handle_cast({release_owner,Owner},State)->
    %% The router sends this only after fencing the dead region and marking
    %% all its readers dirty. It can arrive before or after our own DOWN.
    Owners=maps:get(owners,State),
    case maps:take(Owner,Owners) of
        {#{ref:=Ref,claims:=Claims},Remaining}->
            erlang:demonitor(Ref,[flush]),
            Lines=maps:fold(fun({Line,Player},_,Acc)->remove_holder(Acc,Owner,Line,Player) end,
                maps:get(lines,State),Claims),
            {noreply,State#{lines=>Lines,owners=>Remaining}};
        error->{noreply,State} end;
handle_cast({release,Owner,Line,Player},State)->
    {noreply,release_claim(State,Owner,Line,Player)}.
handle_info({'DOWN',Ref,process,Owner,_},State)->
    Owners=maps:get(owners,State),
    case maps:get(Owner,Owners,none) of
        #{ref:=Ref,claims:=Claims}=Entry->
            %% A recovery may have committed immediately before its owner
            %% failed. Keep it exclusive until the router has invalidated the
            %% owner's read footprint; monitor ordering across recipients is
            %% not a publication barrier. Travel has no pending item removal.
            {Lines,Held}=maps:fold(fun({Line,Player}=Key,_,{Acc,Keep})->
                case maps:get(Line,Acc) of
                    #{mode:=recover}->{Acc,Keep#{Key=>true}};
                    _->{remove_holder(Acc,Owner,Line,Player),Keep} end
            end,{maps:get(lines,State),#{}},Claims),
            NextOwners=case map_size(Held) of
                0->maps:remove(Owner,Owners);
                _->Owners#{Owner=>Entry#{claims=>Held,dead=>true}} end,
            {noreply,State#{lines=>Lines,owners=>NextOwners}};
        _->{noreply,State}
    end;
handle_info(_,State)->{noreply,State}.

monitor_claim(State,Owner,Line,Player)->
    Owners=maps:get(owners,State),
    Entry=case maps:get(Owner,Owners,none) of
        none->#{ref=>erlang:monitor(process,Owner),claims=>#{}};
        Existing->Existing end,
    State#{owners=>Owners#{Owner=>Entry#{claims=>(maps:get(claims,Entry))#{{Line,Player}=>true}}}}.
release_claim(State,Owner,Line,Player)->
    Owners=maps:get(owners,State),
    NextOwners=case maps:get(Owner,Owners,none) of
        none->Owners;
        #{ref:=Ref,claims:=Claims}=Entry->
            Remaining=maps:remove({Line,Player},Claims),
            case map_size(Remaining) of
                0->erlang:demonitor(Ref,[flush]),maps:remove(Owner,Owners);
                _->Owners#{Owner=>Entry#{claims=>Remaining}} end
    end,
    State#{owners=>NextOwners,lines=>remove_holder(maps:get(lines,State),Owner,Line,Player)}.
remove_holder(Lines,Owner,Line,Player)->
    case maps:get(Line,Lines,none) of
        none->Lines;
        #{holders:=Holders}=Entry->case maps:remove({Owner,Player},Holders) of
            Empty when map_size(Empty)=:=0->maps:remove(Line,Lines);
            Remaining->Lines#{Line=>Entry#{holders=>Remaining}} end
    end.
