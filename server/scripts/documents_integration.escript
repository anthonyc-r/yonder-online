#!/usr/bin/env escript
%%! +S 2:2
-mode(compile).
main([Directory,Layout])->
    Root=filename:dirname(filename:dirname(filename:absname(escript:script_name()))),
    [code:add_patha(P)||P<-filelib:wildcard(filename:join(Root,"_build/default/lib/*/ebin"))],
    {ok,fixture_pg,Code}=compile:file(filename:join(Root,"scripts/fixture_pg.erl"),[binary,report_errors]),
    {module,fixture_pg}=code:load_binary(fixture_pg,"fixture_pg.erl",Code),
    ok=application:load(yonder),{ok,_}=application:ensure_all_started(crypto),
    application:set_env(yonder,port,0),application:set_env(yonder,starter_refuge,disabled),application:set_env(yonder,animals,#{spawn_budget=>0}),
    X=case Layout of "local"->10.75;_->255.75 end,
    Path=filename:join(Directory,"fixture.ymap"),
    Corners=maps:from_list([{{Tx,Ty},{80,grass,20}}||Tx<-lists:seq(0,512),Ty<-lists:seq(0,32)]),
    ok=yonder_map:save(Path,#{width=>512,height=>32,spawn=>{X,10.5,0.0},corners=>Corners}),
    ok=fixture_pg:prepare(Path),
    Paper=yonder_item:new(fixture_pg:next_item_id(),paper,50.0),
    Pen=(yonder_item:new(fixture_pg:next_item_id(),fountain_pen,50.0))#{ink_ul=>2000,ink_ql=>50.0},
    Second=yonder_item:new(fixture_pg:next_item_id(),paper,50.0),
    Third=yonder_item:new(fixture_pg:next_item_id(),paper,50.0),
    Blanks=[yonder_item:new(fixture_pg:next_item_id(),paper,50.0)||_<-lists:seq(1,4)],
    Bottle=(yonder_item:new(fixture_pg:next_item_id(),ink_bottle,50.0))#{ink_ul=>100000,ink_ql=>50.0},
    Leather=yonder_item:new(fixture_pg:next_item_id(),leather_sheet,50.0,0.4),
    Thread=yonder_item:new(fixture_pg:next_item_id(),thread,50.0,0.1),
    Can=(yonder_item:new(fixture_pg:next_item_id(),barrel,50.0))#{contents=>[yonder_item:new(fixture_pg:next_item_id(),water,100.0,2.0)]},
    Fibre=yonder_item:new(fixture_pg:next_item_id(),fibre,50.0,1.0),
    Coal=yonder_item:new(fixture_pg:next_item_id(),charcoal,50.0,0.1),
    Dough=yonder_item:new(fixture_pg:next_item_id(),dough,50.0,0.1),
    EmptyBottle=yonder_item:new(fixture_pg:next_item_id(),ink_bottle,50.0),
    CopyBlank=yonder_item:new(fixture_pg:next_item_id(),paper,50.0),
    Press=(yonder_item:new(fixture_pg:next_item_id(),printing_press,50.0))#{tile_x=>floor(X),tile_y=>10,ox=>0.5,oy=>0.5},
    ok=fixture_pg:save_ground_item(Press),
    Coins=(yonder_item:new(fixture_pg:next_item_id(),gold_coin,100.0,0.1))#{coins=>10},
    ok=fixture_pg:save_player((yonder_player:new(<<"scribe">>,{X,10.5}))#{inventory=>[Paper,Pen,Second,Third,Bottle,Leather,Thread,Can,Fibre,Coal,Dough,EmptyBottle]++Blanks++[CopyBlank],selected=>1}),
    ok=fixture_pg:save_player((yonder_player:new(<<"reader">>,{X+0.5,10.5}))#{inventory=>[Coins]}),
    migration_check(),
    {ok,Sup}=yonder_sup:start_link(),unlink(Sup),put(supervisor,Sup),S1=spawn(fun wait/0),S2=spawn(fun wait/0),
    try
        {ok,A,_,_,_,_,_,_}=yonder_world:join(S1,<<"scribe">>),
        {ok,B,_,_,_,_,_,_}=yonder_world:join(S2,<<"reader">>),
        OA0=yonder_router:player(A),OB0=yonder_router:player(B),
        %% Pour out the pen, try water, and restore ink through the same inventory action.
        PenId=maps:get(id,Pen),EmptyBottleId=maps:get(id,EmptyBottle),CanId=maps:get(id,Can),
        {ok,_}=gen_server:call(OA0,{pour_fluid,A,PenId,EmptyBottleId,ink}),
        {ok,_}=gen_server:call(OA0,{pour_fluid,A,CanId,PenId,water}),
        {error,_}=gen_server:call(OA0,{pour_fluid,A,EmptyBottleId,PenId,ink}),
        {error,_}=gen_server:call(OA0,{document,A,1,maps:get(id,Paper),PenId,<<"Water cannot write">>}),
        {ok,_}=gen_server:call(OA0,{pour_fluid,A,PenId,CanId,water}),
        {ok,_}=gen_server:call(OA0,{pour_fluid,A,EmptyBottleId,PenId,ink}),
        {ok,FluidP}=fixture_pg:load_player(<<"scribe">>),
        {ok,FluidPen}=yonder_player:item_by_id(FluidP,PenId),2000=yonder_fluids:volume(FluidPen),
        {ok,FluidCan}=yonder_player:item_by_id(FluidP,CanId),2000000=yonder_fluids:volume(FluidCan),
        {ok,[]}=gen_server:call(OA0,{trade,A,0,B,0,0,0}),
        [{A,#{trade:=FluidTrade}}]=ets:lookup(yonder_trade,A),FluidTid=maps:get(id,FluidTrade),
        {ok,[]}=gen_server:call(OA0,{trade,A,1,FluidTid,1,PenId,0}),
        {error,_}=gen_server:call(OA0,{pour_fluid,A,PenId,EmptyBottleId,ink}),
        {ok,[]}=gen_server:call(OA0,{trade,A,5,FluidTid,2,0,0}),
        until(fun()->ets:lookup(yonder_trade,A)=:=[] end),
        {ok,Start}=gen_server:call(OA0,{document,A,1,maps:get(id,Paper),maps:get(id,Pen),<<"Hello, holder.">>}),
        true=lists:keymember(action_started,1,Start),OA0!{action_complete,A,1},
        until(fun()->{ok,P}=fixture_pg:load_player(<<"scribe">>),lists:any(fun(I)->maps:is_key(document,I) end,maps:get(inventory,P)) end),
        {ok,[{document_view,_,1,1,14,_,0,<<"Hello, holder.">>,<<>>}]}=gen_server:call(OA0,{document,A,0,maps:get(id,Paper),1,<<>>}),
        {ok,P1}=fixture_pg:load_player(<<"scribe">>),{ok,UsedPen}=yonder_player:item_by_id(P1,maps:get(id,Pen)),1986=maps:get(ink_ul,UsedPen),
        {ok,[]}=gen_server:call(OA0,{trade,A,0,B,0,0,0}),
        [{A,#{trade:=T0}}]=ets:lookup(yonder_trade,A),Tid=maps:get(id,T0),
        {ok,[]}=gen_server:call(OA0,{trade,A,1,Tid,1,maps:get(id,Paper),0}),
        {ok,[]}=gen_server:call(OB0,{trade,B,1,Tid,2,maps:get(id,Coins),3}),
        {error,_}=gen_server:call(OA0,{trade,A,4,Tid,3,0,0}),
        {ok,[]}=gen_server:call(OA0,{trade,A,3,Tid,3,0,0}),
        {ok,[]}=gen_server:call(OB0,{trade,B,3,Tid,3,0,0}),
        {error,_}=gen_server:call(OA0,{trade,A,2,Tid,3,maps:get(id,Paper),0}),
        {ok,[]}=gen_server:call(OA0,{trade,A,4,Tid,3,0,0}),
        {OA,OB}=complete_trade(Layout,OA0,OB0,A,B,Tid,S1,S2),
        until(fun()->ets:lookup(yonder_trade,A)=:=[] end),
        {ok,PA}=fixture_pg:load_player(<<"scribe">>),{ok,PB}=fixture_pg:load_player(<<"reader">>),
        none=yonder_player:item_by_id(PA,maps:get(id,Paper)),{ok,_}=yonder_player:item_by_id(PB,maps:get(id,Paper)),
        3=lists:sum([yonder_documents:coin_count(I)||I<-maps:get(inventory,PA)]),
        7=lists:sum([yonder_documents:coin_count(I)||I<-maps:get(inventory,PB)]),
        {ok,[{document_view,_,1,1,14,_,0,<<"Hello, holder.">>,<<>>}]}=gen_server:call(OB,{document,B,0,maps:get(id,Paper),1,<<>>}),
        {error,_}=gen_server:call(OA,{document,A,0,maps:get(id,Paper),1,<<>>}),
        {C,W}=get(fixture_pg),{ok,_,[{1}]}=epgsql:equery(C,"SELECT count(*) FROM yonder_document_pages WHERE world_id=$1",[W]),
        write(OA,A,Second,Pen,<<"First bound page">>),write(OA,A,Third,Pen,<<"Second bound page">>),
        %% Actual activated-item context actions create the binding and insert pages.
        craft_binding(OA,A,Thread,Leather,1),craft_binding(OA,A,Thread,Leather,2),
        [Binding|_]=items(book_binding),BindingId=maps:get(id,Binding),
        activate(OA,A,BindingId),
        context(OA,A,1128,maps:get(id,Third),fun()->bound_pages(BindingId)=:=1 end),
        context(OA,A,1128,maps:get(id,Second),fun()->bound_pages(BindingId)=:=2 end),
        context(OA,A,1129,BindingId,fun()->length(books())=:=1 end),
        [Book]=books(),BookId=maps:get(id,Book),PressId=maps:get(id,Press),
        {ok,[{document_view,_,1,2,_,_,0,<<"Second bound page">>,_}]}=gen_server:call(OA,{document,A,0,BookId,1,<<>>}),
        {ok,[{document_view,_,2,2,_,_,0,<<"First bound page">>,_}]}=gen_server:call(OA,{document,A,0,BookId,2,<<>>}),
        activate(OA,A,BookId),
        timed(OA,A,13,BookId,PressId,<<>>,fun()->print_progress(OA,A,PressId)=:={0,2} end),
        timed(OA,A,14,PressId,1,<<>>,fun()->print_progress(OA,A,PressId)=:={1,2} end),
        1=length(books()),
        %% Stop all live owners between pages; only the completed source exists.
        Stop=monitor(process,Sup),exit(Sup,shutdown),receive {'DOWN',Stop,process,Sup,_}->ok after 5000->error(stop_timeout) end,
        {ok,Sup2}=yonder_sup:start_link(),unlink(Sup2),put(supervisor,Sup2),
        {ok,A,_,_,_,_,_,_}=yonder_world:join(S1,<<"scribe">>),NA=yonder_router:player(A),
        {1,2}=print_progress(NA,A,PressId),
        timed(NA,A,14,PressId,2,<<>>,fun()->length(books())=:=2 end),
        [Copy]=[I||I<-books(),maps:get(id,I)=/=BookId],
        {ok,[{document_view,_,1,2,_,_,0,<<"Second bound page">>,_}]}=gen_server:call(NA,{document,A,0,maps:get(id,Copy),1,<<>>}),
        {ok,_,[{0}]}=epgsql:equery(C,"SELECT count(*) FROM yonder_print_source WHERE world_id=$1",[W]),
        {ok,NowPlayer}=fixture_pg:load_player(<<"scribe">>),
        [Note,ForgePaper]=[I||I<-maps:get(inventory,NowPlayer),maps:get(type,I)=:=paper,maps:get(id,I)=/=maps:get(id,CopyBlank)],NoteId=maps:get(id,Note),
        activate(NA,A,maps:get(id,Pen)),
        {ok,BeforeReject}=fixture_pg:load_player(<<"scribe">>),{ok,PenBeforeReject}=yonder_player:item_by_id(BeforeReject,maps:get(id,Pen)),
        {error,LimitsError}=gen_server:call(NA,{document,A,2,NoteId,maps:get(id,Pen),<<"0,0,1">>}),
        {_,_}=binary:match(LimitsError,<<"Lawkeeper limit this contract to QL 1.00">>),
        {_,_}=binary:match(LimitsError,<<"100 copper, 1 silver or 0 gold">>),
        {ok,AfterReject}=fixture_pg:load_player(<<"scribe">>),{ok,PenAfterReject}=yonder_player:item_by_id(AfterReject,maps:get(id,Pen)),
        true=maps:get(ink_ul,PenBeforeReject)=:=maps:get(ink_ul,PenAfterReject),false=has_document(NoteId),
        {ok,[{document_view,_,_,_,_,1.0,1,Preview,<<"0:0,1,0">>}]}=gen_server:call(NA,{document,A,11,NoteId,maps:get(id,Pen),<<"0,1,0">>}),
        {_,_}=binary:match(Preview,<<"Maximum allowance">>),
        timed(NA,A,2,NoteId,maps:get(id,Pen),<<"0,1,0">>,fun()->has_type(NoteId,trade_contract) end),
        {ok,Contract}=yonder_documents_pg:read(C,W,NoteId,1),#{issuer:=A,quality:=1.0}=maps:get(contract,Contract),
        until(fun()->yonder_civic_service:skill(#{id=>A})>1.0 end),
        {error,_}=gen_server:call(NA,{document,A,1,NoteId,maps:get(id,Pen),<<"altered">>}),
        BeforeAlignment=maps:get(alignment,yonder_civic_service:get(person,A)),
        timed(NA,A,6,NoteId,maps:get(id,ForgePaper),<<>>,fun()->has_type(maps:get(id,ForgePaper),trade_contract) end),
        until(fun()->maps:get(alignment,yonder_civic_service:get(person,A))=:=BeforeAlignment-5 end),
        {ok,Forged}=yonder_documents_pg:read(C,W,maps:get(id,ForgePaper),1),
        {ok,Forged}=yonder_documents_pg:read(C,W,maps:get(id,ForgePaper),1),
        {LegalText,<<>>}=yonder_documents:read(Forged,100,0,B),LegalText=maps:get(text,Contract),
        {ok,Entity}=yonder_pg:execute(C,{get_entity,W,maps:get(id,ForgePaper)}),
        PublicItem=maps:get(item,binary_to_term(maps:get(payload,Entity),[safe])),
        false=maps:is_key(contract,PublicItem),false=maps:is_key(text,PublicItem),
        timed(NA,A,17,BookId,maps:get(id,CopyBlank),<<"2">>,fun()->has_document(maps:get(id,CopyBlank)) end),
        {ok,[{document_view,_,1,1,_,_,0,<<"First bound page">>,_}]}=gen_server:call(NA,{document,A,0,maps:get(id,CopyBlank),1,<<>>}),
        %% Standard context-menu material crafting consumes finite carried water.
        material_until(NA,A,1123,Can,Fibre,fun()->items(paper_pulp)=/=[] end,20),
        material_until(NA,A,1122,Can,Coal,fun()->{ok,P}=fixture_pg:load_player(<<"scribe">>),{ok,I}=yonder_player:item_by_id(P,maps:get(id,EmptyBottle)),maps:get(ink_ul,I,0)=:=100000 end,20),
        {ok,Maker}=fixture_pg:load_player(<<"scribe">>),{ok,Wet}=yonder_player:item_by_id(Maker,maps:get(id,Can)),true=yonder_water:volume(Wet)<1.53,
        %% Old note ownership remains correct after restart; no exchange repeats.
        {ok,Again}=fixture_pg:load_player(<<"reader">>),{ok,_}=yonder_player:item_by_id(Again,maps:get(id,Paper)),
        7=lists:sum([yonder_documents:coin_count(I)||I<-maps:get(inventory,Again)]),
        %% Exercise the exact dedicated SQL exchange's receipt and stale-lock paths.
        %% With owners stopped, there is no live cache for this test to bypass.
        Stop2=monitor(process,Sup2),exit(Sup2,shutdown),receive {'DOWN',Stop2,process,Sup2,_}->ok after 5000->error(stop_timeout) end,
        sql_recovery(C,W,maps:get(id,Copy)),
        io:format("PASS documents and trade ~s~n",[Layout])
    after exit(S1,kill),exit(S2,kill),exit(get(supervisor),shutdown) end.
wait()->receive _->wait() end.
until(F)->until(F,200).
until(_,0)->error(timeout);
until(F,N)->case F() of true->ok;false->timer:sleep(20),until(F,N-1) end.

write(O,A,Paper,Pen,Text)->activate(O,A,maps:get(id,Pen)),timed(O,A,1,maps:get(id,Paper),maps:get(id,Pen),Text,fun()->has_document(maps:get(id,Paper)) end).
has_document(Id)->{ok,P}=fixture_pg:load_player(<<"scribe">>),case yonder_player:item_by_id(P,Id) of {ok,I}->maps:is_key(document,I);_->false end.
has_type(Id,T)->{ok,P}=fixture_pg:load_player(<<"scribe">>),case yonder_player:item_by_id(P,Id) of {ok,#{type:=T}}->true;_->false end.
books()->{ok,P}=fixture_pg:load_player(<<"scribe">>),[I||I<-maps:get(inventory,P),maps:get(type,I)=:=book].
print_progress(O,A,Id)->case gen_server:call(O,{document,A,15,Id,1,<<>>}) of {ok,[{print_progress,_,D,N}]}->{D,N};_->none end.
timed(O,A,Op,Id,Aux,Text,Done)->
    {ok,Messages}=gen_server:call(O,{document,A,Op,Id,Aux,Text}),
    {player_condition,P}=lists:keyfind(player_condition,1,Messages),
    O!{action_complete,A,maps:get(action_seq,P)},until(Done).

sql_recovery(C,W,BookId)->
    {ok,A0}=fixture_pg:load_player(<<"scribe">>),{ok,B0}=fixture_pg:load_player(<<"reader">>),
    A=A0#{id=>maps:get(entity_id,A0)},B=B0#{id=>maps:get(entity_id,B0)},
    {ok,Book}=yonder_player:item_by_id(A,BookId),
    T=#{sides=>#{maps:get(id,A)=>#{offer=>[{BookId,Book,0}]},maps:get(id,B)=>#{offer=>[]}}},
    {AN,BN}=yonder_trade:exchange(A,B,T,fun()->fixture_pg:allocate(item) end),
    Plan=(yonder_economy:plan(A,AN,[]))#{trade_exchange=>yonder_economy:plan(B,BN,[]),trade_id=>999},
    {ok,_,Ids}=epgsql:equery(C,"SELECT id FROM yonder_entities WHERE world_id=$1 ORDER BY id",[W]),
    Rows=maps:from_list([begin {ok,R}=yonder_pg:execute(C,{get_entity,W,Id}),{Id,R} end||{Id}<-Ids]),
    Op=yonder_commands:uuid(crypto:strong_rand_bytes(16)),Hash=crypto:hash(sha256,term_to_binary(Plan)),
    {ok,Q}=yonder_trade_pg:request(W,1,Op,Hash,Plan,Rows,#{}),
    {ok,Receipt,committed}=yonder_pg:execute(C,Q),
    {ok,Receipt,replayed}=yonder_pg:execute(C,Q),
    Stale=setelement(4,Q,yonder_commands:uuid(crypto:strong_rand_bytes(16))),
    {error,_}=yonder_pg:execute(C,Stale),
    {ok,PA}=fixture_pg:load_player(<<"scribe">>),{ok,PB}=fixture_pg:load_player(<<"reader">>),
    none=yonder_player:item_by_id(PA,BookId),{ok,_}=yonder_player:item_by_id(PB,BookId),
    1=length([I||I<-maps:get(inventory,PB),maps:get(id,I)=:=BookId]).

%% A populated disposable world at schema 21 upgrades without rewriting item
%% histories. Re-running migrations must preserve the activation epoch.
migration_check()->
    {C,W}=get(fixture_pg),
    Query="SELECT id,revision,owner_epoch,payload FROM yonder_entities WHERE world_id=$1 ORDER BY id",
    {ok,_,Before}=epgsql:equery(C,Query,[W]),
    Columns="id,kind,revision,owner_epoch,region_x,region_y,chunk_x,chunk_y,container_id,payload_version,payload,deleted",
    {ok,_,Entities}=epgsql:equery(C,"SELECT "++Columns++" FROM yonder_entities WHERE world_id=$1 ORDER BY id",[W]),
    %% Build a genuine schema-21 database. Removing only version 22 from a
    %% current schema leaves a migration-history hole once later versions exist.
    {ok,_,_}=epgsql:squery(C,"CREATE DATABASE yonder_migration_fixture TEMPLATE template0"),
    try
        {ok,Legacy}=epgsql:connect((yonder_db_config:connection())#{database=>"yonder_migration_fixture"}),
        try
            ok=epgsql:with_transaction(Legacy,fun(_)->
                Files=lists:sort(filelib:wildcard(filename:join([code:priv_dir(yonder),"sql","*.sql"]))),
                [begin
                    {ok,Sql}=file:read_file(File),
                    Results=epgsql:squery(Legacy,Sql),
                    true=lists:all(fun(R)->element(1,R)=:=ok end,case is_list(Results) of true->Results;false->[Results] end),
                    {ok,1}=epgsql:equery(Legacy,"INSERT INTO yonder_schema(version,checksum) VALUES($1,$2)",[Version,crypto:hash(sha256,Sql)])
                end||File<-Files,Version<-[list_to_integer(hd(string:split(filename:basename(File),"_")))],Version=<21],
                {ok,1}=epgsql:equery(Legacy,"INSERT INTO yonder_worlds(id,name,width,height,map_sha256) VALUES($1,'migration',512,32,$2)",[W,<<0:256>>]),
                [begin {ok,1}=epgsql:equery(Legacy,"INSERT INTO yonder_entities(world_id,"++Columns++") VALUES($1,$2,$3,$4,$5,$6,$7,$8,$9,$10,$11,$12,$13)",[W|tuple_to_list(Row)]) end||Row<-Entities],ok
            end,#{ensure_committed=>true,reraise=>true}),
            {ok,_,Before}=epgsql:equery(Legacy,Query,[W]),
            Start=erlang:system_time(millisecond),ok=yonder_pg:migrate(Legacy),
            {ok,At}=yonder_pg:execute(Legacy,quality_decay_epoch),true=At>=Start,
            {ok,_,Before}=epgsql:equery(Legacy,Query,[W]),ok=yonder_pg:migrate(Legacy),
            {ok,At}=yonder_pg:execute(Legacy,quality_decay_epoch),ok=yonder_pg:ready(Legacy)
        after epgsql:close(Legacy) end
    after {ok,_,_}=epgsql:squery(C,"DROP DATABASE yonder_migration_fixture") end,
    {ok,_,Before}=epgsql:equery(C,Query,[W]),ok.

complete_trade("border-recovery",OA,OB,A,B,Tid,S1,S2)->
    Pool=whereis(yonder_db_pool),Monitor=monitor(process,OB),ok=sys:suspend(Pool),
    spawn(fun()->gen_server:call(OB,{trade,B,4,Tid,3,0,0}) end),
    until(fun()->maps:get(pending,gen_server:call(OB,commit_status))>0 end),
    ok=sys:suspend(OB),ok=sys:resume(Pool),
    try sys:replace_state(OB,fun lose_trade_reply/1)
    after ok=sys:resume(OB) end,
    receive {'DOWN',Monitor,process,OB,storage_replay_requires_reload}->ok after 5000->error(trade_recovery_timeout) end,
    until(fun()->not is_process_alive(OA) andalso ets:lookup(yonder_trade,A)=:=[] andalso is_pid(whereis(yonder_world)) end),
    {ok,A,_,_,_,_,_,_}=yonder_world:join(S1,<<"scribe">>),
    {ok,B,_,_,_,_,_,_}=yonder_world:join(S2,<<"reader">>),
    {yonder_router:player(A),yonder_router:player(B)};
complete_trade(_,OA,OB,_,B,Tid,_,_)->{ok,[]}=gen_server:call(OB,{trade,B,4,Tid,3,0,0}),{OA,OB}.
lose_trade_reply(State)->
    receive
        {yonder_db,Ref,{ok,Receipt0,committed}}=Message->
            Receipt=case Receipt0 of {R,_}->R;R->R end,
            case maps:get(action,binary_to_term(Receipt,[safe])) of
                player_trade->{noreply,Next}=yonder_world:handle_info({yonder_db,Ref,{error,outcome_unknown}},State),Next;
                _->{noreply,Next}=yonder_world:handle_info(Message,State),lose_trade_reply(Next) end;
        {trade_exchange,_,_,_,_}=Message->{noreply,Next}=yonder_world:handle_info(Message,State),lose_trade_reply(Next)
    after 5000->error(missing_trade_commit) end.

items(Type)->{ok,P}=fixture_pg:load_player(<<"scribe">>),[I||I<-maps:get(inventory,P),maps:get(type,I)=:=Type].
bound_pages(Id)->{ok,P}=fixture_pg:load_player(<<"scribe">>),{ok,I}=yonder_player:item_by_id(P,Id),maps:get(pages,maps:get(document,I,#{}),0).
activate(O,A,Id)->
    {ok,P}=fixture_pg:load_player(<<"scribe">>),
    case yonder_player:selected_item(P) of {ok,#{id:=Id}}->ok;_->
        [Slot]=[N||{I,N}<-lists:zip(maps:get(inventory,P),lists:seq(0,length(maps:get(inventory,P))-1)),maps:get(id,I)=:=Id],
        {ok,_}=gen_server:call(O,{select,A,Slot}),ok end.
context(O,A,Act,Id,Done)->
    {ok,Messages}=gen_server:call(O,{context_act,A,Act,{6,0,0,0,Id}}),
    {player_condition,P}=lists:keyfind(player_condition,1,Messages),
    O!{action_complete,A,maps:get(action_seq,P)},until(Done).
craft_binding(O,A,Thread,Leather,N)->craft_binding(O,A,Thread,Leather,N,30).
craft_binding(_,_,_,_,_,0)->error(binding_craft_failed);
craft_binding(O,A,Thread,Leather,N,Left)->case length(items(book_binding))>=N of true->ok;false->
    activate(O,A,maps:get(id,Thread)),{ok,P}=fixture_pg:load_player(<<"scribe">>),
    {ok,Old}=yonder_player:item_by_id(P,maps:get(id,Thread)),
    context(O,A,1208,maps:get(id,Leather),fun()->{ok,New}=fixture_pg:load_player(<<"scribe">>),{ok,T}=yonder_player:item_by_id(New,maps:get(id,Thread)),yonder_item:weight(T)<yonder_item:weight(Old) end),
    craft_binding(O,A,Thread,Leather,N,Left-1) end.
material_until(_,_,_,_,_,_,0)->error(material_craft_failed);
material_until(O,A,Action,Can,Ingredient,Done,N)->case Done() of true->ok;false->
    activate(O,A,maps:get(id,Can)),{ok,P}=fixture_pg:load_player(<<"scribe">>),{ok,Old}=yonder_player:item_by_id(P,maps:get(id,Can)),
    context(O,A,Action,maps:get(id,Ingredient),fun()->{ok,New}=fixture_pg:load_player(<<"scribe">>),{ok,C}=yonder_player:item_by_id(New,maps:get(id,Can)),yonder_water:volume(C)<yonder_water:volume(Old) end),
    material_until(O,A,Action,Can,Ingredient,Done,N-1) end.
