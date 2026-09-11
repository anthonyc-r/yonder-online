-module(yonder_combat_queue).
-export([new/0,put/4,remove/2,due/3,size/1]).
%% One indexed deadline per actor; replacing input cannot grow retained work.
new()->{gb_trees:empty(),#{}}.
put(Q,Id,At,Seq)->
    {Tree,Index}=remove(Q,Id),Key={At,Id,Seq},
    {gb_trees:enter(Key,Id,Tree),Index#{Id=>Key}}.
remove({Tree,Index},Id)->case maps:take(Id,Index) of
    error->{Tree,Index};{Key,Rest}->{gb_trees:delete_any(Key,Tree),Rest} end.
due(Q,Now,Limit)->take(Q,Now,Limit,[]).
take(Q,_,0,Acc)->{lists:reverse(Acc),Q};
take({Tree,Index}=Q,Now,N,Acc)->case gb_trees:is_empty(Tree) of
    true->{lists:reverse(Acc),Q};false->case gb_trees:smallest(Tree) of
        {{At,Id,Seq},_} when At=<Now->take(remove({Tree,Index},Id),Now,N-1,[{At,Id,Seq}|Acc]);
        _->{lists:reverse(Acc),Q} end end.
size({_,Index})->map_size(Index).
