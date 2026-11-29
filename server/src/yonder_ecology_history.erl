-module(yonder_ecology_history).
-export([new/0,revision/1,begin_change/2,finish_change/1,recover/3,charge/0]).

%% Bounded handoff history, shared by all regions. Most handoffs span no change
%% or a few chunks. A very old handoff falls back to its existing bounded set of
%% subscribed chunks. There is no entry for every chunk in the world.
-define(LIMIT,128).
charge()->32768.
new()->#{revision=>0,floor=>0,active=>none,entries=>[]}.
revision(#{revision:=R})->R.
begin_change(Key,#{active:=Key}=S)->S;
begin_change(Key,#{active:=Previous}=S) when Previous=/=none->
    append(Key,append(Previous,S#{active=>Key}));
begin_change(Key,S)->append(Key,S#{active=>Key}).
finish_change(#{active:=none}=S)->S;
finish_change(#{active:=Key}=S)->append(Key,S#{active=>none}).
append(Key,#{revision:=R,entries:=Entries}=S)->
    Added=[{R+1,Key}|Entries],
    case length(Added)>?LIMIT of
        false->S#{revision=>R+1,entries=>Added};
        true->{Keep,[{Dropped,_}]}=lists:split(?LIMIT,Added),
            S#{revision=>R+1,floor=>Dropped,entries=>Keep}
    end.
recover(From,Wanted,#{revision:=R,floor:=Floor}) when From<Floor;From>R->Wanted;
recover(From,Wanted,#{entries:=Entries,active:=Active})->
    Changed=[Key||{Revision,Key}<-Entries,Revision>From],
    Keys=case Active of none->Changed;_->[Active|Changed] end,
    case lists:member(all,Keys) of
        true->Wanted;
        false->[Key||Key<-Wanted,lists:member(Key,Keys)]
    end.

-ifdef(TEST).
-include_lib("eunit/include/eunit.hrl").
handoff_recovers_only_changed_chunks_test()->
    A={1,1},B={2,2},Wanted=[A,B],S0=new(),
    S1=begin_change(A,S0),
    ?assertEqual([A],recover(revision(S1),Wanted,S1)),
    ?assertEqual([],recover(0,[B],S1)),
    ?assertEqual(S1,begin_change(A,S1)),
    S2=finish_change(S1),
    ?assertEqual([A],recover(revision(S1),Wanted,S2)),
    ?assertEqual([],recover(revision(S2),Wanted,S2)),
    S3=finish_change(begin_change(B,S2)),
    ?assertEqual(Wanted,recover(0,Wanted,S3)),
    ?assertEqual([B],recover(revision(S2),Wanted,S3)).
interrupted_delivery_remains_recoverable_test()->
    A={1,1},B={2,2},S1=begin_change(A,new()),
    S2=begin_change(B,S1),
    ?assertEqual([A,B],recover(revision(S1),[A,B],S2)).
history_is_bounded_test()->
    S=lists:foldl(fun(I,A)->finish_change(begin_change({I,I},A)) end,new(),lists:seq(1,200)),
    ?assertEqual(128,length(maps:get(entries,S))),
    ?assertEqual([{1,1}],recover(0,[{1,1}],S)),
    ?assertEqual([],recover(revision(S),[{1,1}],S)),
    %% Include retained term overhead, not only the external serialization.
    ?assert(erts_debug:flat_size(S)*erlang:system_info(wordsize)<charge()).
-endif.
