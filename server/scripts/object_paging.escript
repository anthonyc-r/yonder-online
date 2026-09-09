#!/usr/bin/env escript
%%! +S 2:2
-mode(compile).
main([Directory]) ->
    Root=filename:dirname(filename:dirname(filename:absname(escript:script_name()))),
    [code:add_patha(P) || P<-filelib:wildcard(filename:join(Root,"_build/default/lib/*/ebin"))],
    {ok,fixture_pg,Bin}=compile:file(filename:join(Root,"scripts/fixture_pg.erl"),[binary,report_errors]),
    {module,fixture_pg}=code:load_binary(fixture_pg,"fixture_pg.erl",Bin),
    ok=application:load(yonder),{ok,_}=application:ensure_all_started(crypto),
    Path=filename:join(Directory,"paging.ymap"),
    Corners=maps:from_list([{{X,Y},{80,dirt,20}} || X<-lists:seq(0,64),Y<-lists:seq(0,64)]),
    ok=yonder_map:save(Path,#{width=>64,height=>64,spawn=>{10.5,10.5,0.0},corners=>Corners}),
    ok=fixture_pg:prepare(Path),{C,W}=get(fixture_pg),
    try
        %% Alternate local roots and footprint-only roots in entity-ID order.
        %% Some roots also have a local footprint and must appear only once.
        {ok,300}=epgsql:equery(C,"INSERT INTO yonder_entities"
            " (world_id,id,kind,region_x,region_y,chunk_x,chunk_y,payload,buried,deleted)"
            " SELECT $1,(2::bigint<<56)+n,2,0,0,n%2,0,decode(repeat('00',n%50+1),'hex'),n%7=0,n%11=0"
            " FROM generate_series(1,300) n",[W]),
        {ok,_}=epgsql:equery(C,"INSERT INTO yonder_object_footprints(world_id,entity_id,x,y)"
            " SELECT world_id,id,0,0 FROM yonder_entities WHERE world_id=$1 AND id%3<>0",[W]),
        {ok,_}=epgsql:equery(C,"UPDATE yonder_entities SET container_id=(2::bigint<<56)+1"
            " WHERE world_id=$1 AND id%5=0 AND NOT buried",[W]),
        {ok,1}=epgsql:equery(C,"INSERT INTO yonder_entities"
            " (world_id,id,kind,region_x,region_y,chunk_x,chunk_y,payload)"
            " VALUES($1,(1::bigint<<56)+1,1,0,0,0,0,'')",[W]),
        {ok,1}=epgsql:equery(C,"INSERT INTO yonder_object_footprints(world_id,entity_id,x,y)"
            " VALUES($1,(1::bigint<<56)+1,0,0)",[W]),
        [check(C,W,X,Y,Location,Limit,Bytes) || {X,Y}<-[{0,0},{1,0},{1,1}],
            Location<-[surface,buried],Limit<-[1,2,128],Bytes<-[1024,65536]],
        {error,revision_conflict}=yonder_pg:execute(C,{object_page,W,1,0,0,surface,999,0,128,65536}),
        io:format("PASS object paging: indexed roots and footprints, deduplication, cursors, byte limits and visibility~n")
    after fixture_pg:close() end.

check(C,W,X,Y,Location,Limit,Bytes) ->
    Where=case Location of surface->" AND container_id IS NULL AND NOT buried"; buried->" AND buried" end,
    %% The previous predicate is the semantic oracle on this small fixture.
    {ok,_,Rows}=epgsql:equery(C,"SELECT id FROM yonder_entities WHERE world_id=$1"
        " AND ((chunk_x=$2 AND chunk_y=$3) OR id IN (SELECT entity_id FROM yonder_object_footprints"
        " WHERE world_id=$1 AND x=$2 AND y=$3)) AND NOT deleted AND kind<>1"++Where++" ORDER BY id",[W,X,Y]),
    Expected=[Id || {Id}<-Rows],
    Expected=pages(C,W,X,Y,Location,Limit,Bytes,any,0).

pages(C,W,X,Y,Location,Limit,Bytes,Revision,After) ->
    {ok,#{rows:=Rows,revision:=R,next:=Next,more:=More}}=
        yonder_pg:execute(C,{object_page,W,1,X,Y,Location,Revision,After,Limit,Bytes}),
    true=length(Rows)=<Limit,
    true=lists:sum([byte_size(maps:get(payload,Row))+512 || Row<-Rows])=<Bytes-256,
    Ids=[maps:get(id,Row) || Row<-Rows],true=lists:all(fun(Id)->Id>After end,Ids),
    case More of
        false->Ids;
        true->true=Next>After,Next=lists:last(Ids),Ids++pages(C,W,X,Y,Location,Limit,Bytes,R,Next)
    end.
