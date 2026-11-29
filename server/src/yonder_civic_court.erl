-module(yonder_civic_court).
-export([actions/3,plan/8,plan/9,view/3,validate_site_pg/7,table/1,backfill/3]).

%% The table supplies a place to convene; each docket is its own fixed world
%% item. Moving or destroying furniture must never move or delete legal votes.
table(#{type:=T,tile_x:=_,tile_y:=_}=I)->
    lists:member(T,[table,rough_table,trestle_table]) andalso not maps:is_key(vessel,I)
        andalso maps:get(mine_cell,I,0)=:=0 andalso yonder_item:damage(I)<100;
table(_)->false.

actions(W,P,{item,Id})->
    case maps:get(Id,maps:get(items,W,#{}),none) of
        I when is_map(I)->
            case maps:get(mine_cell,P,0)=:=0 andalso yonder_context:item_in_reach(W,P,I) of
                false->[];
                true->
                    Tool=case yonder_player:selected_item(P) of {ok,S}->maps:get(type,S);_->hand end,
                    case {maps:get(type,I),Tool} of
                        {court_docket,fountain_pen}->[{2237,<<"Read docket">>},{2220,<<"Support">>},{2239,<<"Oppose">>}];
                        {court_docket,_}->[{2237,<<"Read docket">>}];
                        {_,gavel}->case table(I) of true->[{2219,<<"Hold court">>}];false->[] end;
                        _->[]
                    end
            end;
        _->[]
    end;
actions(_,_,_)->[].

plan(W,P,A,T,Arg,Aux,Text,Now)->plan(W,P,A,T,Arg,Aux,Text,Now,fun yonder_store_pg:next_item_id/0).
plan(W,P,A,T,Arg,Aux,Text,Now,Alloc)->
    try
        ensure(yonder_civic_service:ready(),<<"Civic records are loading; please try again shortly">>),
        ensure(lists:keymember(A,1,actions(W,P,T)),<<"Activate the appropriate tool and move within reach of the court">>),
        {item,Id}=T,I=maps:get(Id,maps:get(items,W)),
        Base=(yonder_economy:plan(P,P,[]))#{expansion=>true,read_ground=>[{Id,I}]},
        case A of
            2219->file(W,P,I,Arg,Aux,Text,Now,Alloc,Base);
            2220->vote(P,I,Arg,Now,Base);
            2239->vote(P,I,0,Now,Base);
            _->throw(<<"Choose Hold court, Support or Oppose">>)
        end
    catch throw:E when is_binary(E)->{error,E};throw:E->{error,atom_to_binary(E)};
        error:_->{error,<<"The court or selected item is no longer available">>} end.

file(_W,P,Table,Type,Subject,Text,Now,Alloc,Base)->
    ensure(is_integer(Type) andalso Type>=0 andalso Type=<4 andalso is_integer(Subject) andalso Subject>0,
        <<"Choose a proceeding and its subject">>),
    ensure(is_binary(Text) andalso byte_size(Text)=<192,<<"The proposal is too long">>),
    _=lawful(P,Now),Tool=selected(P,gavel,Now),
    Paper=case [I||I<-maps:get(inventory,P),maps:get(type,I)=:=paper,
        not maps:is_key(document,I),yonder_item:damage(I)<100] of
        [First|_]->First;
        []->throw(yonder_craft:material_error(paper,0.005,0.0))
    end,
    {ok,_,After}=yonder_player:take_id(P,maps:get(id,Paper)),
    Id=Alloc(),TableId=maps:get(id,Table),X=maps:get(tile_x,Table),Y=maps:get(tile_y,Table),
    Docket=(yonder_item:new(Id,court_docket,maps:get(quality,Paper)))#{fixed=>true,
        tile_x=>X,tile_y=>Y,ox=>0.75,oy=>0.75,last_decay_ms=>Now,
        civic=>#{court=>Id,table=>TableId},label=><<"Court docket">>},
    Assets=#{docket=>Id,table=>TableId,x=>X,y=>Y,tool=>maps:get(id,Tool),paper=>maps:get(id,Paper)},
    {ok,Base#{player=>After,expected_ground=>[{Id,absent}],ground=>[{put,Docket}],events=>[{spawn,Docket}],
        civic=>[{command,19,Subject,Type,Text,position(P),Assets}],
        messages=>[{inventory,After},{log,<<"The court is open for 72 hours. Read its docket here; activate a pen to support or oppose.">>}]}}.

vote(P,I,Yes,Now,Base)->
    ensure(Yes=:=0 orelse Yes=:=1,<<"Choose Support or Oppose">>),
    Id=maps:get(court,maps:get(civic,I,#{}),0),R=yonder_civic_service:get(court,Id),
    ensure(is_map(R),<<"This docket's court record is unavailable">>),
    ensure(maps:get(status,R)=:=open andalso Now<maps:get(closes,R),<<"This court has closed">>),
    A=maps:get(id,P),_=lawful(P,Now),
    ensure(A=/=maps:get(lawkeeper,R) andalso not (maps:get(case_type,R)=:=pardon_player andalso A=:=maps:get(parent,R)),
        <<"The presiding lawkeeper and a pardon applicant cannot vote on their own proceeding">>),
    Pen=selected(P,fountain_pen,Now),Spent=yonder_documents:spend(Pen,1),
    {ok,After}=yonder_player:replace_id(P,maps:get(id,Pen),Spent),
    Assets=#{docket=>maps:get(id,I),table=>maps:get(table,maps:get(civic,I)),
        x=>maps:get(tile_x,I),y=>maps:get(tile_y,I),tool=>maps:get(id,Pen)},
    {ok,Base#{player=>After,civic=>[{command,20,Id,Yes,<<>>,position(P),Assets}],
        messages=>[{inventory,After},{log,case Yes of 1-><<"Your support is recorded on the docket.">>;0-><<"Your opposition is recorded on the docket.">> end}]}}.

lawful(P,Now)->
    Me=yonder_civic_service:get(person,maps:get(id,P)),
    ensure(is_map(Me),<<"Only lawful, established residents can take part in court">>),
    S=yonder_civic_service:get(settlement,maps:get(parent,Me,0)),
    ensure(yonder_civic:active(Me,Now) andalso not yonder_civic:outlaw(Me)
        andalso (S=:=none orelse not yonder_civic:outlaw(S)),
        <<"Only lawful, established residents can take part in court">>),Me.
selected(P,Type,Now)->
    case yonder_player:selected_item(P) of
        {ok,#{type:=Type}=I}->case yonder_item:settle(I,Now) of
            {ok,#{type:=Type}=Settled}->Settled;
            _->throw(<<"The selected tool has decayed">>) end;
        _->throw(<<"Activate the appropriate court tool">>) end.
position(P)->{floor(maps:get(x,P)),floor(maps:get(y,P))}.

view(W,P,{item,Id})->view(W,P,Id);
view(W,P,Id) when is_integer(Id)->
    try
        I=maps:get(Id,maps:get(items,W,#{}),#{}),
        ensure(maps:get(type,I,none)=:=court_docket andalso yonder_context:item_in_reach(W,P,I),<<"Move within reach of the docket">>),
        R=yonder_civic_service:get(court,maps:get(court,maps:get(civic,I))),
        ensure(is_map(R),<<"This docket's court record is unavailable">>),
        Proposal=maps:get(proposal,R,#{}),
        Details=iolist_to_binary(io_lib:format("Lawkeeper: ~s\nSubject: ~s\nSupport: ~B / ~B witnesses | Oppose: ~B\nCommunity electorate: ~B\nCloses: ~s | ~s\nYour vote: ~s\n~s\nActivate a pen and use Support or Oppose on this docket.",
            [person_name(maps:get(lawkeeper,R)),subject_name(R),
             length([ok||{_,1}<-maps:to_list(maps:get(ballots,R))]),maps:get(required,R),
             length([ok||{_,0}<-maps:to_list(maps:get(ballots,R))]),length(maps:get(eligible,R)),
             yonder_climate:format_datetime(maps:get(closes,R)),atom_to_binary(maps:get(status,R)),
             case maps:get(maps:get(id,P),maps:get(ballots,R),none) of 1-><<"Support">>;0-><<"Oppose">>;_-><<"Not recorded">> end,proposal(Proposal)])),
        {civic_state,<<"Court docket">>,[{5,maps:get(id,R),maps:get(parent,R),maps:get(tile_x,I)*1.0,
            maps:get(tile_y,I)*1.0,0.0,0,label(maps:get(case_type,R)),Details,#{}}]}
    catch throw:E->{error,E};error:_->{error,<<"This docket is no longer available">>} end;
view(_,_,_)->{error,<<"Choose a nearby court docket">>}.
person_name(Id)->case yonder_civic_service:get(person,Id) of #{name:=N}->N;_->integer_to_binary(Id) end.
subject_name(#{case_type:=Type,parent:=Id})->
    Kind=case Type of pardon_player->person;expel->person;identity->kingdom;_->settlement end,
    case yonder_civic_service:get(Kind,Id) of #{name:=Name}->Name;_->integer_to_binary(Id) end.
proposal(#{name:=Name})-><<"Proposed name: ",Name/binary>>;
proposal(#{candidate:=Id})-><<"Proposed successor: ",(person_name(Id))/binary>>;
proposal(_)-><<>>.
label(pardon_player)-><<"Pardon a person">>;
label(pardon_settlement)-><<"Pardon a settlement">>;
label(replace_leader)-><<"Leadership challenge">>;
label(expel)-><<"Expulsion proceeding">>;
label(identity)-><<"Kingdom naming proceeding">>.

%% Called under the civic lock, while read_ground and inventory entity locks
%% remain held. The filing docket is inserted later in this same transaction.
validate_site_pg(C,W,A,19,_Subject,Pos,Assets)->
    TableId=maps:get(table,Assets,0),I=ground_pg(C,W,TableId),
    ensure(table(I),court_table_required),anchor(I,Pos,Assets),
    Tool=held_pg(C,W,A,maps:get(tool,Assets,0)),ensure(maps:get(type,Tool)=:=gavel,gavel_required),
    Paper=held_pg(C,W,A,maps:get(paper,Assets,0)),
    ensure(maps:get(type,Paper)=:=paper andalso not maps:is_key(document,Paper),blank_paper_required),
    ensure(yonder_identity:kind(maps:get(docket,Assets,0))=:=item,invalid_docket),ok;
validate_site_pg(C,W,A,20,Id,Pos,Assets)->
    Docket=maps:get(docket,Assets,0),I=ground_pg(C,W,Docket),
    ensure(maps:get(type,I)=:=court_docket andalso maps:get(court,maps:get(civic,I,#{}),0)=:=Id,court_docket_required),
    anchor(I,Pos,Assets),R=yonder_civic_pg:required(C,W,court,Id),
    ensure(maps:get(docket,R,0)=:=Docket andalso maps:get(table,R,0)=:=maps:get(table,maps:get(civic,I)),invalid_docket),
    Tool=held_pg(C,W,A,maps:get(tool,Assets,0)),ensure(maps:get(type,Tool)=:=fountain_pen,pen_required),
    _=yonder_documents:spend(Tool,1),ok.
anchor(I,{Px,Py},Assets)->
    X=maps:get(tile_x,I),Y=maps:get(tile_y,I),
    ensure(X=:=maps:get(x,Assets,none) andalso Y=:=maps:get(y,Assets,none)
        andalso max(abs(X-Px),abs(Y-Py))=<1,court_out_of_reach).
ground_pg(C,W,Id)->
    case epgsql:equery(C,"SELECT payload FROM yonder_entities WHERE world_id=$1 AND id=$2 AND kind=2 AND container_id IS NULL AND NOT deleted",[W,Id]) of
        {ok,_,[{B}]}->#{item:=I}=yonder_expansion_storage:decode(B),I;
        _->throw(court_site_missing) end.
held_pg(C,W,A,Id)->
    case epgsql:equery(C,"SELECT payload FROM yonder_entities WHERE world_id=$1 AND id=$2 AND kind=2 AND container_id=$3 AND NOT deleted",[W,Id,A]) of
        {ok,_,[{B}]}->#{item:=I}=yonder_expansion_storage:decode(B),I;
        _->throw(court_tool_missing) end.

%% Legacy proceedings used a plain sequence ID and no world object. Recover a
%% bounded page per civic worker pass; the legal record remains the source of
%% truth, so restart/retry cannot create a second committed docket. Cycling the
%% cursor also retries records after a transaction rolls back later in work/4.
backfill(C,W,Now)->
    Key={?MODULE,legacy_cursor,W},After=case get(Key) of undefined->0;N->N end,
    {ok,_,Rows}=epgsql:equery(C,"SELECT payload FROM yonder_civic_records WHERE world_id=$1 AND kind=5"
        " AND id>$2 AND id<$3 ORDER BY id LIMIT 16",[W,After,1 bsl 56]),
    Records=[binary_to_term(B,[safe])||{B}<-Rows],
    [recover(C,W,R,Now)||R<-Records,maps:get(status,R,closed)=:=open,
        maps:get(closes,R,0)>Now,not maps:is_key(docket,R)],
    put(Key,case length(Records) of 16->maps:get(id,lists:last(Records));_->0 end),ok.
recover(C,W,R,Now)->
    {X,Y}=legacy_position(C,W,R),
    {ok,_,[{Serial}]}=epgsql:equery(C,"SELECT nextval('yonder_entity_sequence')",[]),
    Id=yonder_identity:entity(item,Serial),
    I=(yonder_item:new(Id,court_docket,100.0))#{fixed=>true,tile_x=>X,tile_y=>Y,
        ox=>0.75,oy=>0.75,last_decay_ms=>Now,label=><<"Court docket">>,
        civic=>#{court=>maps:get(id,R),table=>0}},
    ok=yonder_world_baseline:ensure_many(C,W,[{X div 32,Y div 32}]),
    Changed=yonder_pg:animal_apply(C,W,0,[{Id,0,0}],[{put,yonder_animal_pg:row(I)}]),
    _=yonder_animal_pg:publish(C,W,Changed),
    yonder_civic_pg:save(C,W,R#{docket=>Id,table=>0,x=>X,y=>Y,legacy_docket=>true}).
legacy_position(C,W,R)->
    Law=yonder_civic_pg:get(C,W,person,maps:get(lawkeeper,R)),
    Home=case Law of none->none;_->yonder_civic_pg:get(C,W,settlement,maps:get(parent,Law,0)) end,
    Site=case Home of none->legacy_subject_site(C,W,R);_->Home end,
    case Site of
        none->{ok,_,[{X,Y}]}=epgsql:equery(C,"SELECT spawn_x,spawn_y FROM yonder_world_imports WHERE world_id=$1",[W]),{floor(X),floor(Y)};
        _->Marker=maps:get(marker,Site,0),
            case epgsql:equery(C,"SELECT payload FROM yonder_entities WHERE world_id=$1 AND id=$2 AND container_id IS NULL AND NOT deleted",[W,Marker]) of
                {ok,_,[{B}]}->#{item:=I}=yonder_expansion_storage:decode(B),{maps:get(tile_x,I),maps:get(tile_y,I)};
                _->{floor(maps:get(x,Site)),floor(maps:get(y,Site))} end
    end.
legacy_subject_site(C,W,#{case_type:=Type,parent:=Id}) when Type=:=pardon_settlement;Type=:=replace_leader->
    yonder_civic_pg:get(C,W,settlement,Id);
legacy_subject_site(C,W,#{case_type:=identity,parent:=Id})->
    case yonder_civic_pg:get(C,W,kingdom,Id) of none->none;K->yonder_civic_pg:get(C,W,settlement,maps:get(capital,K,0)) end;
legacy_subject_site(C,W,#{parent:=Id})->
    case yonder_civic_pg:get(C,W,person,Id) of none->none;P->yonder_civic_pg:get(C,W,settlement,maps:get(parent,P,0)) end.
ensure(true,_)->ok;ensure(false,E)->throw(E).
