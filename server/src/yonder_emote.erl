-module(yonder_emote).
-export([catalogue/0,actions/3,prepare/4,recipients/4,claim/2,expire/1]).

%% Wire identity is stable; labels and complete sentences are server-owned.
%% Positions use four-metre tiles horizontally and metres vertically.
catalogue()->[
    {1960,1,<<"Smile">>,<<" smiles at ">>},
    {1961,2,<<"Laugh">>,<<" laughs with ">>},
    {1962,3,<<"Wave">>,<<" waves to ">>},
    {1963,4,<<"Cheer">>,<<" cheers for ">>},
    {1964,5,<<"Clap">>,<<" applauds ">>},
    {1965,6,<<"Bow">>,<<" bows to ">>},
    {1966,7,<<"Shrug">>,<<" shrugs at ">>},
    {1967,8,<<"Sigh">>,<<" sighs at ">>},
    {1968,9,<<"Gasp">>,<<" gasps at ">>},
    {1969,10,<<"Cry">>,<<" cries on ">>},
    {1970,11,<<"Grumble">>,<<" grumbles at ">>},
    {1971,12,<<"Yawn">>,<<" yawns at ">>},
    {1972,13,<<"Cough">>,<<" coughs at ">>},
    {1973,14,<<"Burp">>,<<" burps at ">>},
    {1974,15,<<"Fart">>,<<" farts on ">>},
    {1975,16,<<"Whack">>,<<" playfully whacks ">>}
].

actions(W,P,T)->case target(W,P,T) of
    {ok,_,_}->[{A,Label}||{A,_,Label,_}<-catalogue()];
    _->[] end.
prepare(W,P,A,T)->case lists:keyfind(A,1,catalogue()) of
    false->{error,<<"Unknown emote">>};
    {A,Id,_,Verb}->case target(W,P,T) of
        {error,_}=Error->Error;
        {ok,Actor,Other}->
            Name=bounded_name(maps:get(username,Actor)),To=bounded_name(maps:get(username,Other)),
            Text= <<Name/binary,Verb/binary,To/binary,".">>,
            {ok,{emote,Id,maps:get(id,Actor),maps:get(id,Other),maps:get(x,Actor),maps:get(y,Actor),maps:get(z,Actor),Text},Actor,Other}
        end end.

target(W,P,{player,Id}) when is_integer(Id),Id>0->
    Other=case maps:find(Id,maps:get(players,W,#{})) of
        {ok,Local}->Local;
        error->try yonder_router:public(Id) catch error:badarg->none end end,
    case live(P) andalso live(Other) andalso maps:get(id,P)=/=Id of
        false->{error,<<"Choose another living player">>};
        true->Actor=position(W,P),Target=position(W,Other),
            case near(W,Actor,Target,2.0) of
                true->{ok,Actor,Target};
                false->{error,<<"Move closer on the same level to emote">>} end
    end;
target(_,_,_)->{error,<<"Choose another living player">>}.

%% Use both participants explicitly so the owner is included even while its
%% router pose is being refreshed. Deduplicate sessions before broadcasting.
recipients(W,Actor,Target,Nearby)->
    lists:usort([maps:get(session,P)||P<-[Actor,Target|Nearby],live(P),near(W,Actor,P,3.0)]).
near(W,A,B,Radius)->
    yonder_mining:items_reachable(W,A,B) andalso
    abs(maps:get(z,A)-maps:get(z,B))=<2.0 andalso
    begin Dx=maps:get(x,A)-maps:get(x,B),Dy=maps:get(y,A)-maps:get(y,B),Dx*Dx+Dy*Dy=<Radius*Radius end.
position(_W,#{owner:=_,token:=_,z:=_}=P)->P;
position(W,P)->P#{z=>yonder_player:z(P,maps:get(corners,W,#{}),maps:get(width,W),maps:get(height,W))}.
live(#{session:=Sid}=P) when is_pid(Sid)->
    is_process_alive(Sid) andalso not maps:get(leaving,P,false) andalso
    not maps:get(pending_death,P,false) andalso not maps:get(awaiting_respawn,P,false) andalso
    not maps:is_key(disconnected_until,P) andalso not maps:is_key(handoff,P) andalso
    not (maps:get(streaming,P,false) andalso not maps:get(stream_ready,P,false)) andalso
    not yonder_condition:is_dead(maps:get(condition,P,yonder_condition:new()));
live(_)->false.
bounded_name(Name)->Clean= << <<C>> || <<C>><=Name,C>=32,C=<126 >>,
    binary:part(Clean,0,min(32,byte_size(Clean))).

%% A router-owned transient table survives region handoffs and quick rejoins.
%% Atomic admission prevents two owners from both accepting the same actor.
%% Only expiry timestamps are retained; events never enter durable storage.
claim(Id,Now)->claim(Id,Now,2).
claim(_Id,_Now,0)->false;
claim(Id,Now,Attempts)->case ets:insert_new(yonder_emote_cooldowns,{Id,Now+3000}) of
    true->true;
    false->case ets:lookup(yonder_emote_cooldowns,Id) of
        [{Id,Until}] when Until=<Now->
            case ets:select_replace(yonder_emote_cooldowns,[{{Id,Until},[],[{{Id,Now+3000}}]}]) of
                1->true;_->claim(Id,Now,Attempts-1) end;
        []->claim(Id,Now,Attempts-1);
        _->false end end.
expire(Now)->ets:select_delete(yonder_emote_cooldowns,[{{'_','$1'},[{'=<','$1',Now}],[true]}]),ok.
