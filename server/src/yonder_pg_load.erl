-module(yonder_pg_load).
-export([player/6,objects/5]).

%% Runs exclusively on a pool worker. Every page is byte/row bounded, and the
%% entire recovered inventory has a separate bound before reaching an owner.
player(C,W,G,User,Spawn,NewRow) ->
    case player_id(C,W,G,User,NewRow) of
        not_found->not_found;
        {ok,Id}->load_player(C,W,G,User,Spawn,Id)
    end.
player_id(C,W,G,User,NewRow)->
    case yonder_pg:execute(C,{get_player_identity,W,G,User}) of
        {ok,Existing}->{ok,Existing};
        not_found when NewRow=:=none->not_found;
        not_found->case yonder_pg:execute(C,{create_player_identity,W,G,User,NewRow}) of
            {ok,Created,_}->{ok,Created};
            {error,CreateReason}->throw(CreateReason)
        end;
        {error,Reason}->throw(Reason)
    end.
load_player(C,W,G,User,Spawn,Id)->
    case get({yonder_pg,region_owner}) of
        {_,_}->case yonder_pg:execute(C,{recover_player,W,G,Id}) of ok->ok; {error,R}->throw(R) end;
        _->ok
    end,
    {ok,#{entity:=Row,checkpoint:=CP}}=yonder_pg:execute(C,{get_entity_state,W,G,Id}),
    {ok,Life}=yonder_checkpoints:restore(G,Row,CP),
    #{username:=User,skills:=Skills,inventory_order:=Order,selected:=Selected}=binary_to_term(maps:get(payload,Row),[safe]),
    {Children,Rows,_}=children(C,W,G,Row,0,maps:get(revision,Row),[],#{Id=>Row},#{Id=>true},64,1048576),
    true=map_size(Rows)=<1024,
    Index=maps:from_list([{maps:get(id,I),I} || I<-Children]),
    true=lists:sort(Order)=:=lists:sort(maps:keys(Index)),
    Slot=case Selected of none->none; _->true=lists:member(Selected,Order),length(lists:takewhile(fun(I)->I=/=Selected end,Order)) end,
    Data=(maps:remove(version,Life))#{username=>User,entity_id=>Id,owner_epoch=>maps:get(owner_epoch,Row),
        entity_revision=>maps:get(revision,Row),selected_water=>maps:get(selected_water,binary_to_term(maps:get(payload,Row),[safe]),none),
                strength_trained_at=>maps:get(strength_trained_at,binary_to_term(maps:get(payload,Row),[safe]),0),
                strength_decay_at=>maps:get(strength_decay_at,binary_to_term(maps:get(payload,Row),[safe]),0),
        skills=>maps:merge(maps:from_list([{S,1.0}||S<-yonder_catalogue:skills()]),Skills),
        equipment=>maps:get(equipment,binary_to_term(maps:get(payload,Row),[safe]),#{main_hand=>0,off_hand=>0}),inventory=>[maps:get(I,Index) || I<-Order],selected=>Slot},
    P=(maps:merge(yonder_player:new(User,Spawn),Data))#{condition=>yonder_condition:from_store(maps:get(condition,Data))},
    {ok,#{player=>P,rows=>Rows,checkpoint=>case CP of #{sequence:=Seq}->Seq; _->0 end}}.
children(_,_,_,_,_,_,_,_,_,0,_) -> throw(container_depth_budget);
children(C,W,G,#{id:=Id}=Parent,After,Revision,Acc,Rows,Seen,Depth,Budget) ->
    {ok,#{rows:=Page,revision:=Revision,next:=Next,more:=More}}=
        page_reply(yonder_pg:execute(C,{container_slice,W,G,Id,Revision,After,128,65536})),
    Cost=erlang:external_size(Page),
    case map_size(Rows)+length(Page)=<4096 andalso Cost=<Budget of true->ok; false->throw(inventory_read_budget) end,
    {Items,All,Left}=lists:foldl(fun(R,{Is,Rs,B})->
        I=maps:get(id,R),false=maps:is_key(I,Seen),
        #{item:=Body}=binary_to_term(maps:get(payload,R),[safe]),Item=yonder_item:canonical_surface(Body#{id=>I}),
        case yonder_lock:has_children(Item) of
            false->{[Item|Is],Rs#{I=>R},B};
            true->{Nested,Rs1,B1}=children(C,W,G,R,0,maps:get(revision,R),[],Rs#{I=>R},Seen#{I=>true},Depth-1,B),
                {[yonder_lock:restore(Item,yonder_transfer_pg:ordered_contents(maps:get(payload,R),Nested))|Is],Rs1,B1}
        end
    end,{[],Rows,Budget-Cost},Page),
    Added=Items++Acc,
    case More of false->{lists:reverse(Added),All,Left}; true->children(C,W,G,Parent,Next,Revision,Added,All,Seen,Depth,Left) end.

%% A chunk activation is bounded separately from each SQL page. Revisions on
%% every root page prevent combining different snapshots. Contained entities
%% are reconstructed on the worker; the owner never waits on recursive reads.
objects(C,W,G,X,Y)->
    {Surface,Rows,Budget,R}=roots(C,W,G,X,Y,surface,any,0,[],#{},4194304),
    {Buried,All,_,R}=roots(C,W,G,X,Y,buried,R,0,[],Rows,Budget),
    {ok,_,CooldownRows}=epgsql:equery(C,"SELECT x,y,revision,until_ms FROM yonder_tile_cooldowns"
        " WHERE world_id=$1 AND kind='forage' AND x >= $2 AND x < $2+32 AND y >= $3 AND y < $3+32 LIMIT 1024",[W,X*32,Y*32]),
    ReferenceValue=case yonder_mining:enabled() of false->none;true->
    {ok,_,[{Seed,1}]}=epgsql:equery(C,"SELECT geology_seed,geology_version FROM yonder_worlds WHERE id=$1",[W]),
    %% Immutable reference pages include the bounded generation halo. They never
    %% query or materialise the whole-world map, even at extreme coordinates.
    Reference=yonder_world_baseline:references(C,W,X,Y),
    {Seed,Reference} end,
    Value=#{surface=>Surface,buried=>Buried,rows=>All,revision=>R,geology=>ReferenceValue,
        cooldowns=>maps:from_list([{{Tx,Ty},#{revision=>Rev,until_ms=>U}} || {Tx,Ty,Rev,U}<-CooldownRows])},
    case erlang:external_size(Value)=<4194304 of true->{ok,Value}; false->throw(object_read_budget) end.
roots(C,W,G,X,Y,Location,Revision,After,Acc,Rows,Budget)->
    {ok,#{rows:=Page,revision:=R,next:=Next,more:=More}}=
        page_reply(yonder_pg:execute(C,{object_page,W,G,X,Y,Location,Revision,After,128,65536})),
    Cost=erlang:external_size(Page),
    case map_size(Rows)+length(Page)=<4096 andalso Cost=<Budget of true->ok; false->throw(object_read_budget) end,
    {Objects,All,Left}=lists:foldl(fun(#{id:=Id,kind:=Kind,payload:=Payload}=Row,{Os,Rs,B})->
        Body=case Kind of tree->yonder_tree_payload:decode(Payload); _->binary_to_term(Payload,[safe]) end,
        case Kind of
            K when K=:=animal;K=:=item->
                #{item:=LegacyItem}=Body,
                Item=yonder_item:canonical_surface(LegacyItem),
                case yonder_lock:has_children(Item) of
                    true->{Nested,Rs1,B1}=children(C,W,G,Row,0,maps:get(revision,Row),[],Rs#{Id=>Row},#{Id=>true},64,B),
                        {[{item,yonder_lock:restore(Item#{id=>Id},yonder_transfer_pg:ordered_contents(Payload,Nested))}|Os],Rs1,B1};
                    false->{[{item,Item#{id=>Id}}|Os],Rs#{Id=>Row},B}
                end;
            _->{[{Kind,Body}|Os],Rs#{Id=>Row},B}
        end
    end,{[],Rows,Budget-Cost},Page),
    case More of false->{lists:reverse(Objects++Acc),All,Left,R};
        true->roots(C,W,G,X,Y,Location,R,Next,Objects++Acc,All,Left) end.

%% A page overtaken by a committed mutation is a retryable snapshot conflict,
%% not a database outage. Preserve the typed reason across bundle assembly.
page_reply({error,Reason})->throw(Reason);
page_reply(Reply)->Reply.

-ifdef(TEST).
-include_lib("eunit/include/eunit.hrl").
page_conflict_preserves_retry_reason_test()->
    ?assertThrow(revision_conflict,page_reply({error,revision_conflict})),
    ?assertThrow(container_not_found,page_reply({error,container_not_found})),
    ?assertEqual({ok,#{revision=>3}},page_reply({ok,#{revision=>3}})).
-endif.
