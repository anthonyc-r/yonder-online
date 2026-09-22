document_request(State,P,Op,Id,Aux,Text,From)->
    case yonder_document_actions:accessible(world_view(State),P,Id) of
        none when Op=/=5->{reply,{error,<<"Document or material is not accessible">>},State};
        _->
            {W,G}=yonder_store_pg:world_identity(),N=yonder_document_actions:read_page(Op,case Op of 17->Text;_->Aux end),
            Context=#{phase=>document,player=>maps:get(id,P),session=>maps:get(session,P),
                request=>{Op,Id,Aux,Text},from=>From,command=>get({?MODULE,command})},
            case yonder_commands:request(State#state.commands,{document_read,W,G,Id,N},Context) of
                {ok,_,Commands}->{noreply,State#state{commands=Commands}};
                _->{reply,{error,<<"Document storage busy">>},State} end
    end.
document_loaded(State,#{player:=Pid,session:=Session,request:={Op,Id,Aux,Text},from:=From}=Context,Reply)->
    Previous=get({?MODULE,command}),put({?MODULE,command},maps:get(command,Context,undefined)),
    try
        Result=case {maps:get(Pid,State#state.players,none),Reply} of
            {#{session:=Session}=P,{ok,Page}}->
                case Op of
                    15->case yonder_document_actions:accessible(world_view(State),P,Id) of
                        {ok,#{print_job:=J}}->case maps:get(owner,J)=:=Pid of
                            true->{reply,{ok,[{print_progress,Id,maps:get(done,J),maps:get(pages,J)}]},State};
                            false->{reply,{error,<<"This press is working for another player">>},State} end;
                        _->{reply,{ok,[{print_progress,Id,0,0}]},State} end;
                    Preview when Preview=:=11;Preview=:=12->
                        case yonder_document_actions:plan(world_view(State),P,Op-9,Id,Aux,Text,Page,erlang:system_time(millisecond)) of
                            {ok,#{civic:=[{documents,[{save,_,_,Draft}]}|_],player:=After}}->
                                Msg=yonder_document_actions:view(world_view(State),After,Id,1,Draft,1),
                                %% Echo preview terms so delayed replies cannot approve a newer draft.
                                Echo = <<(integer_to_binary(Op-11))/binary,":",Text/binary>>,
                                {reply,{ok,[setelement(9,Msg,Echo)]},State};
                            {error,E}->{reply,{error,E},State} end;
                    0->try {reply,{ok,[yonder_document_actions:view(world_view(State),P,Id,max(1,Aux),Page,0)]},State}
                        catch _:_->{reply,{error,<<"Document is no longer accessible">>},State} end;
                    _->case yonder_document_actions:plan(world_view(State),P,Op,Id,Aux,Text,Page,erlang:system_time(millisecond)) of
                        {ok,Plan}->case lists:member(Op,[1,2,3,5,6,8,9,10,13,14,17,18]) of
                            false->commit_economy(State,Plan);
                            true->case maps:get(busy,P,none) of
                                none->Ms=yonder_document_actions:duration(Op,P,Text),
                                    Job={document,Op,Id,Aux,Text,Page},
                                    SelectedJob=case Op of
                                        Copy when Copy=:=6;Copy=:=17->{document_selected,Job,yonder_water:selection(P)};
                                        _->Job end,
                                    start_timed(State,P,1130+Op,SelectedJob,Ms);
                                _->{reply,{error,<<"You are busy">>},State} end end;
                        {error,E}->{reply,{error,E},State} end end;
            _->{reply,{error,<<"Document unavailable or session ended">>},State} end,
        case finish_call(Result,From) of
            {reply,R,Next}->gen_server:reply(From,R),Next;
            {noreply,Next}->Next end
    after case Previous of undefined->erase({?MODULE,command});_->put({?MODULE,command},Previous) end end.
