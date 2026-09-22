trade_prepare(State,T,Id)->
    try
        P=maps:get(Id,State#state.players),false=player_storage_busy(State,Id),
        none=maps:get(busy,P,none),false=maps:is_key(handoff,P),true=combat_alive(P),
        [Peer]=maps:keys(maps:remove(Id,maps:get(sides,T))),V=yonder_router:public(Peer),true=yonder_trade:near(P,V),
        true=is_process_alive(maps:get(session,P)),true=maps:get(session,P)=:=maps:get(session,maps:get(Id,maps:get(sides,T))),
        Owner=maps:get(owner,V),Tid=maps:get(id,T),M=monitor(process,Owner),
        yonder_store_pg:hold_checkpoints([Id]),Owner!{trade_exchange,self(),T,P,yonder_store_pg:combat_rows(P)},
        State#state{trade_pending=(State#state.trade_pending)#{Tid=>#{player=>Id,monitor=>M}}}
    catch _:_ ->yonder_trade:finished(maps:get(id,T),error),State end.
trade_exchange(State,Source,T,P,Rows)->
    Tid=maps:get(id,T),Id=maps:get(id,P),
    try
        [Peer]=maps:keys(maps:remove(Id,maps:get(sides,T))),V=maps:get(Peer,State#state.players),
        Live=yonder_router:public(Id),true=maps:get(owner,Live)=:=Source,true=yonder_trade:near(Live,V),
        true=maps:get(session,Live)=:=maps:get(session,P),true=is_process_alive(maps:get(session,P)),
        false=player_storage_busy(State,Peer),none=maps:get(busy,V,none),false=maps:is_key(handoff,V),true=combat_alive(V),
        true=is_process_alive(maps:get(session,V)),true=maps:get(session,V)=:=maps:get(session,maps:get(Peer,maps:get(sides,T))),
        {PN,VN}=yonder_trade:exchange(P,V,T,fun yonder_store_pg:next_item_id/0),
        Other=yonder_economy:plan(P,PN,[]),
        Plan0=(yonder_economy:plan(V,VN,[]))#{trade_exchange=>Other,trade_id=>Tid,pvp_rows=>Rows},
        Plan=case Source=:=self() of true->yonder_store_pg:release_checkpoints([Id]),Plan0;false->Plan0#{pvp_owner=>{Id,{maps:get(region,Live),maps:get(token,Live)}}} end,
        Context=#{kind=>trade,player=>Peer,source=>Source,trade=>Tid,borrowed_rows=>maps:keys(Rows)},
        case yonder_store_pg:submit_economy(Plan,Context) of
            {ok,_}->case Source=:=self() of
                true->State;
                false->yonder_store_pg:combat_import_rows(Rows),M=monitor(process,Source),
                    State#state{trade_pending=(State#state.trade_pending)#{Tid=>#{role=>target,player=>Peer,monitor=>M}}} end;
            {error,_}->Source!{trade_result,Tid,error},State end
    catch _:_ ->Source!{trade_result,Tid,error},State end.
trade_committed(State,Plan,Context)->
    Other=maps:get(trade_exchange,Plan),Source=maps:get(source,Context),Tid=maps:get(trade,Context),
    Next=apply_economy(State,Plan),P=maps:get(maps:get(player,Context),Next#state.players),
    notify_owner(P,[{inventory,P},combat_message(P),{command_revision,yonder_store_pg:player_revision(maps:get(id,P))}]),
    Rows=yonder_store_pg:combat_rows(maps:get(player,Other)),
    case Source=:=self() of
        true->trade_result(Next,Tid,{ok,Other,Rows});
        false->Source!{trade_result,Tid,{ok,Other,Rows}},Keep=maps:keys(yonder_store_pg:combat_rows(P)),
            yonder_store_pg:combat_forget_rows(maps:get(borrowed_rows,Context)--Keep),trade_release(Next,Tid) end.
trade_failed(State,Context)->
    maps:get(source,Context)!{trade_result,maps:get(trade,Context),error},
    case maps:get(source,Context)=:=self() of true->State;false->yonder_store_pg:combat_forget_rows(maps:get(borrowed_rows,Context)),trade_release(State,maps:get(trade,Context)) end.
trade_result(State,Tid,Result)->
    case maps:take(Tid,State#state.trade_pending) of
        error->State;
        {#{player:=Id,monitor:=M},Rest}->
            demonitor(M,[flush]),
            Next=case Result of
                {ok,Plan,Rows}->yonder_store_pg:combat_import_rows(Rows),S=apply_economy(State,Plan),P=maps:get(Id,S#state.players),
                    notify_owner(P,[{inventory,P},combat_message(P),{command_revision,yonder_store_pg:player_revision(Id)}]),yonder_trade:finished(Tid,ok),S;
                _->yonder_trade:finished(Tid,error),State end,
            yonder_store_pg:release_checkpoints([Id]),Next#state{trade_pending=Rest}
    end.

trade_release(State,Tid)->
    case maps:take(Tid,State#state.trade_pending) of
        {#{monitor:=M},Rest}->demonitor(M,[flush]),State#state{trade_pending=Rest};
        error->State end.
