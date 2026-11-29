#!/usr/bin/env escript
%%! +S 8:8
-mode(compile).
%% Diagnostic comparison against the pre-optimization algorithm. No database,
%% visibility changes, or capacity qualification; table data is disposable.
main([])->
    Root=filename:dirname(filename:dirname(filename:absname(escript:script_name()))),
    [true=code:add_patha(P)||P<-filelib:wildcard(filename:join(Root,"_build/default/lib/*/ebin"))],
    [ets:new(T,[named_table,public,Type])||{T,Type}<-[{yonder_player_cells,bag},
        {old_player_cells,bag},{yonder_player_replicas,set},{yonder_region_routes,set}]],
    Values=[begin X=192.5+(I rem 25)*5,Y=192.5+(I div 25)*6,Region=yonder_regions:from_tile({X,Y}),
        ets:insert(yonder_region_routes,{Region,self(),current}),
        V=#{id=>I,x=>X,y=>Y,z=>4.0,yaw=>0.0,username=><<"benchmark">>,name=><<"benchmark">>,
            session=>self(),combat_life=>1,combat_target=>0,pending_death=>false,awaiting_respawn=>false,
            ship_id=>0,leaving=>false,cell=>yonder_map:aoi_cell(X,Y),region=>Region,owner=>self(),token=>current,mine_cell=>0},
        ets:insert(yonder_player_replicas,{I,V}),
        ets:insert(yonder_player_cells,{yonder_map:aoi_cell(X,Y),I,self()}),
        ets:insert(old_player_cells,{{trunc(X) div 25,trunc(Y) div 25},I,self()}),V
    end||I<-lists:seq(1,500)],
    Queries=[{maps:get(x,V)+0.3,maps:get(y,V)+0.2,R}||V<-Values,R<-[8,25,32]],
    [begin A=lists:sort([maps:get(id,V)||V<-old(Q)]),A=lists:sort([maps:get(id,V)||V<-new(Q)]) end||Q<-Queries],
    [begin old(Q),new(Q) end||Q<-lists:sublist(Queries,100)],
    Trials=[begin
        Order=case N rem 2 of 0->[new,old];_->[old,new] end,
        maps:from_list([{Kind,measure(Kind,Queries)}||Kind<-Order])
    end||N<-lists:seq(1,5)],
    OldCandidates=lists:sum([length(lists:append([ets:lookup(old_player_cells,C)||C<-old_cells(Q)]))||Q<-Queries]),
    NewCandidates=lists:sum([length(lists:append([ets:lookup(yonder_player_cells,C)||C<-yonder_map:aoi_cells_near(X,Y,512,512,R)]))||{X,Y,R}<-Queries]),
    io:format("~s~n",[json:encode(#{diagnostic_only=>true,players=>500,queries_per_trial=>length(Queries),
        old_candidates=>OldCandidates,new_candidates=>NewCandidates,trials=>Trials})]).
measure(Kind,Queries)->
    garbage_collect(),{reductions,Before}=process_info(self(),reductions),
    {Us,Count}=timer:tc(fun()->lists:sum([length(case Kind of old->old(Q);new->new(Q) end)||Q<-Queries]) end),
    {reductions,After}=process_info(self(),reductions),#{microseconds=>Us,reductions=>After-Before,returned=>Count}.
new({X,Y,25})->yonder_router:nearby(X,Y,512,512);
new({X,Y,R})->yonder_router:nearby(X,Y,512,512,R).
old_cells({X,Y,25})->
    [{Cx,Cy}||Cy<-lists:seq(max(0,trunc(Y) div 25-1),min(511 div 25,trunc(Y) div 25+1)),
        Cx<-lists:seq(max(0,trunc(X) div 25-1),min(511 div 25,trunc(X) div 25+1))];
old_cells({X,Y,R})->
    [{Cx,Cy}||Cx<-lists:seq(max(0,floor(X-R) div 25),min(511 div 25,floor(X+R) div 25)),
        Cy<-lists:seq(max(0,floor(Y-R) div 25),min(511 div 25,floor(Y+R) div 25))].
old({X,Y,R}=Q)->
    Candidates=lists:append([ets:lookup(old_player_cells,C)||C<-old_cells(Q)]),
    {Values,_}=lists:foldl(fun({_,Id,Pid},{Acc,Owners})->
        case ets:lookup_element(yonder_player_replicas,Id,2,none) of
            #{region:=Region,owner:=Pid,token:=Token}=V->
                {Current,Next}=case maps:find(Region,Owners) of
                    {ok,Known}->{Known,Owners};
                    error->Known=ets:lookup(yonder_region_routes,Region),{Known,Owners#{Region=>Known}} end,
                case Current of [{Region,Pid,Token}]->{[V|Acc],Next};_->{Acc,Next} end;
            _->{Acc,Owners} end
    end,{[],#{}},Candidates),
    Visible=[V||V<-lists:reverse(Values),yonder_map:in_range({X,Y},{maps:get(x,V),maps:get(y,V)},R)],
    case R of 25->Visible;_->lists:sublist(Visible,512) end.
