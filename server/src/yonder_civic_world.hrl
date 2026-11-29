%% Contextual civic commands use a physical target for the entire action.
%% Forms supply only their small parameters; they never supply a remote site.
civic_context_request(State,P,A,Wire,Arg,Aux,Text)->
    T=yonder_context:decode_target(Wire),W=world_view(State),
    case lists:member(A,[2200,2235,2236,2237]) of
        true->View=case A of 2237->yonder_civic_court:view(W,P,T);_->yonder_civic_context:view(W,P,A,T) end,
            case View of
                {civic_state,Summary,Rows}->{reply,{ok,[{civic_context_state,A,Wire,Summary,Rows}]},State};
                {error,E}->{reply,{error,E},State}
            end;
        false->reject_if_busy(State,P,fun()->
            case civic_context_plan(State,P,A,Wire,Arg,Aux,Text) of
                {error,E}->{reply,{error,E},State};
                {ok,Plan}->Ms=case A of 2219->5000;2220->3000;_->yonder_civic_context:duration(A,P) end,
                    case Ms of
                        0->commit_economy(State,Plan);
                        _->start_timed(State,P,A,{civic_context,A,Wire,Arg,Aux,Text,yonder_water:selection(P)},Ms)
                    end
            end end)
    end.
civic_context_plan(State,P,A,Wire,Arg,Aux,Text)->
    W=world_view(State),T=yonder_context:decode_target(Wire),Now=erlang:system_time(millisecond),
    Result=case A of
        Court when Court=:=2219;Court=:=2220->yonder_civic_court:plan(W,P,A,T,Arg,Aux,Text,Now);
        _->yonder_civic_context:plan(W,P,A,T,Arg,Aux,Text,Now)
    end,
    case Result of
        {ok,Plan}->{ok,Plan#{messages=>maps:get(messages,Plan,[])++[{civic_context_state,A,Wire,<<"Saved">>,[]}]}};
        Error->Error
    end.
