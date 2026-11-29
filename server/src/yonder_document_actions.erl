-module(yonder_document_actions).
-export([plan/8,view/6,accessible/3,actions/3,read_page/2,describe/1,movable/1,context_request/4,duration/3]).

read_page(17,<<>>)->1;read_page(17,B)->try binary_to_integer(B) catch _:_ ->0 end;
read_page(14,N)->max(1,N);read_page(0,N)->max(1,N);read_page(_,_) ->1.
%% Context actions follow activated item + target. No crafting dashboard.
actions(W,P,{_,Id}=Target) when is_integer(Id)->
    case accessible(W,P,Id) of
        {ok,I}->T=maps:get(type,I),S=active(W,P),ST=maps:get(type,S,none),
            Read=case yonder_documents:is_document(T) andalso (T=/=book_binding orelse maps:is_key(document,I)) of true->[{1120,<<"Read">>}];false->[] end,
            Write=case {T,ST} of {paper,fountain_pen}->[{1126,<<"Write">>}]++case maps:is_key(document,I) of false->[{1127,<<"Form contract">>}];true->[] end;_->[] end,
            Copy=case ST=:=fountain_pen andalso lists:member(T,[paper,trade_contract,reference_copy,book]) andalso maps:is_key(document,I) of true->[{1130,<<"Copy">>}];false->[] end,
            Print=case T=:=printing_press of true->case maps:is_key(print_job,I) of true->[{1145,<<"Resume printing">>}];false->case yonder_documents:is_document(ST) andalso maps:is_key(document,S) of true->[{1124,<<"Print">>}];false->[] end end;false->[] end,
            Pair=[{A,L}||{A,L}<-[{1121,<<"Refill">>},{1122,<<"Ink">>},{1123,<<"Paper pulp">>},{1128,<<"Bind">>}],context_request(W,P,A,Target)=/=none],
            Finish=case T=:=book_binding andalso maps:is_key(document,I) of true->[{1129,<<"Finish binding">>}];false->[] end,
            Coins=case yonder_documents:coin_count(I)>1 of true->[{1148,<<"Split coins">>}];false->[] end,
            Read++Write++Copy++Print++Pair++Finish++Coins;
        _->[] end;
actions(_,_,_)->[].
active(W,P)->case yonder_water:selected(W,P) of {ok,_,C,Water}->Water#{water_container=>maps:get(id,C)};_->case yonder_player:selected_item(P) of {ok,I}->I;_->#{type=>hand,id=>0} end end.
kind(I)->case yonder_water:volume(I)>0 of true->water;false->maps:get(type,I) end.
context_request(W,P,A,{_,Id})->
    case accessible(W,P,Id) of
        {ok,T}->S=active(W,P),
            case {A,kind(S),kind(T)} of
                {1121,fountain_pen,ink_bottle}->{4,maps:get(id,S),Id};
                {1121,ink_bottle,fountain_pen}->{4,Id,maps:get(id,S)};
                {1123,water,fibre}->{8,maps:get(id,S),Id};
                {1123,fibre,water}->{8,Id,maps:get(id,S)};
                {1122,water,charcoal}->{9,Id,maps:get(id,S)};
                {1122,charcoal,water}->{9,maps:get(id,S),Id};
                {1128,book_binding,paper}->{5,maps:get(id,S),Id};
                {1128,paper,book_binding}->{5,Id,maps:get(id,S)};
                {1129,_,book_binding}->{18,Id,0};
                _->none end;
        _->none end;
context_request(_,_,_,_)->none.

duration(Op,P,Text)->
    Skill=case Op of 5->leatherworking;18->leatherworking;8->clothmaking;_->writing end,
    S=maps:get(Skill,maps:get(skills,P),1.0),
    Q=case yonder_player:selected_item(P) of {ok,#{type:=fountain_pen}=Pen}->ql(Pen);_->1.0 end,
    Base=case Op of 4->2000;16->0;_->max(15000,byte_size(Text)*10) end,
    round(max(0,Base/(1+(S+Q-2)/100))*yonder_condition:stamina_duration_scale(P)).
accessible(W,P,Id)->case accessible_local(W,P,Id) of {ok,I}->{ok,I};_->yonder_trade:offered(maps:get(id,P),Id) end.
accessible_local(W,P,Id)->case yonder_player:item_by_id(P,Id) of
    {ok,I}->{ok,I};none->case maps:get(Id,maps:get(items,W,#{}),none) of
        I when is_map(I)->case yonder_lock:source_allowed(W,P,I) andalso yonder_context:item_in_reach(W,P,I) of true->{ok,I};false->none end;
        _->Cid=maps:get(open_container,P,none),case yonder_water:source(W,P,Cid) of
            {ok,_,C}->case yonder_item:content_by_id(C,Id) of {ok,I}->{ok,I};_->none end;_->none end end end.
view(W,P,Id,N,Page,Mode)->
    {ok,Stored}=accessible(W,P,Id),I=aged(Stored,P),ensure(yonder_documents:is_document(maps:get(type,I)),<<"Choose a document">>),
    D=maps:get(document,I,#{}),Count=maps:get(pages,D,1),ensure(N>=1 andalso N=<Count,<<"No such page">>),
    {Text,Clue}=yonder_documents:read(Page,maps:get(characters,D,0),page_damage(I,N),maps:get(id,P)),
    Shown=case Mode of 1->L=yonder_documents:limits(maps:get(quality,I)),
        iolist_to_binary([Text,io_lib:format("\n\nMaximum allowance: ~B copper / ~B silver / ~B gold; mixed metals share one allowance. Item promise: ~.3f kg at QL ~.2f.",
            [maps:get(copper,L),maps:get(silver,L),maps:get(gold,L),float(maps:get(weight,L)),float(maps:get(quality,L))])]);_->Text end,
    {document_view,Id,N,Count,maps:get(characters,D,0),maps:get(quality,I),Mode,Shown,Clue}.
plan(W,P,Op,Id,Aux,Text,Page,Now)->
    try
        {RawAfter,Effects,Extra,NewId}=action(W,P,Op,Id,Aux,Text,Page,Now),
        B=(yonder_economy:plan(P,RawAfter,[]))#{expansion=>true},
        {Notices,RestExtra}=lists:partition(fun(E)->element(1,E)=:=notice end,Extra),
        {WaterChanges,OtherExtra}=lists:partition(fun(E)->element(1,E)=:=water end,RestExtra),
        {PressChanges,Civic}=lists:partition(fun(E)->element(1,E)=:=press end,OtherExtra),
        Base0=lists:foldl(fun({press,Old,New},Acc)->Acc#{expected_ground=>[{maps:get(id,Old),Old}],ground=>[{put,New}],events=>[{spawn,New}]} end,B,PressChanges),
        Base=lists:foldl(fun({water,Where,Old,New},Acc)->yonder_water:update_source(W,Acc,Where,Old,New) end,Base0,WaterChanges),
        Final=maps:get(player,Base),
        Progress=case PressChanges of [{press,_,#{print_job:=J}}]->[{print_progress,maps:get(press,J),maps:get(done,J),maps:get(pages,J)}];_->[] end,
        {ok,Base#{player=>Final,civic=>[{documents,Effects}|Civic],
            document_action=>lists:member(Op,[5,13]),read_ground=>reads(W,P,Id,Aux,Op),
            messages=>[{inventory,Final},{skills,Final},{log,case Notices of [{notice,Message}]->Message;_-><<"Work complete.">> end},{document_saved,NewId}]++Progress}}
    catch throw:{expansion,E}->{error,E};throw:E when is_binary(E)->{error,E};error:_->{error,<<"Invalid document action">>} end.
reads(W,P,Id,Aux,10)->reads(W,P,Id,Aux,6)++case accessible(W,P,Aux) of {ok,I}->[{Aux,I}];_->[] end;
reads(W,P,Id,_,Op) when Op=:=6;Op=:=13;Op=:=17->case accessible(W,P,Id) of {ok,I}->[{Id,I}];_->[] end;
reads(_,_,_,_,_)->[].
item(P,Id)->case yonder_player:item_by_id(P,Id) of {ok,I}->aged(I,P);_->throw(<<"Take the item into your inventory first">>) end.
replace(P,I)->{ok,N}=yonder_player:replace_id(P,maps:get(id,I),I),N.
take(P,Id)->{ok,_,N}=yonder_player:take_id(P,Id),N.
pen(P,Id)->I=item(P,Id),ensure(maps:get(type,I)=:=fountain_pen,<<"Choose a fountain pen">>),I.
selected_pen(P)->case yonder_player:selected_item(P) of {ok,#{type:=fountain_pen}=I}->aged(I,P);_->throw(<<"Activate a fountain pen">>) end.
ql(I)->yonder_craft:effective_ql(I).
paper_quality(I)->maps:get(paper_quality,maps:get(document,I,#{}),maps:get(quality,I)).
count(Page)->length(unicode:characters_to_list(maps:get(text,Page))).
save_page(P,Paper,Pen,Page,Old,Type,Q,Extra)->
    N=count(Page),Used=N-Old,Spent=yonder_documents:spend(Pen,Used),
    Meta=#{pages=>1,characters=>N,revision=>maps:get(revision,Page)},
    Doc=case Type of paper->Meta#{paper_quality=>paper_quality(Paper)};_->Meta end,
    Out=Paper#{type=>Type,quality=>Q,document=>Doc},
    Next=wear_pen(yonder_documents:train(replace(replace(P,Out),Spent),Used),Spent,Used),
    {Next,[{save,maps:get(id,Paper),maps:get(revision,Page)-1,Page}],Extra,maps:get(id,Paper)}.
action(_,P,1,Id,PenId,Text,Page,_)->
    Paper=item(P,Id),ensure(maps:get(type,Paper)=:=paper,<<"Append to loose paper only">>),Pen=pen(P,PenId),ensure(maps:get(id,selected_pen(P))=:=PenId,<<"Activate this pen first">>),
    {Next,_}=yonder_documents:append(Page,Text,paper_quality(Paper),yonder_documents:ink_quality(Pen)),
    save_page(P,Paper,Pen,Next,count(Page),paper,lists:min([Q||{_,Q}<-maps:get(runs,Next)]),[]);
action(_,P,Op,Id,PenId,Text,Page,_) when Op=:=2;Op=:=3->
    Paper=item(P,Id),ensure(maps:get(type,Paper)=:=paper,<<"Use blank paper">>),Pen=pen(P,PenId),ensure(maps:get(id,selected_pen(P))=:=PenId,<<"Activate this pen first">>),
    Law=yonder_civic_service:skill(P),Q=min(Law,min(ql(Paper),yonder_documents:ink_quality(Pen))),
    Parts=binary:split(Text,<<",">>,[global]),
    Terms=case {Op,Parts} of
        {2,[C,S,G]}->#{kind=>coins,copper=>binary_to_integer(C),silver=>binary_to_integer(S),gold=>binary_to_integer(G)};
        {3,[Sample,MQ,Kg]}->I=item(P,binary_to_integer(Sample)),#{kind=>item,type=>maps:get(type,I),material=>yonder_item:material(I),quality=>number(MQ),weight=>number(Kg)} end,
    Signed=yonder_documents:contract(Page,maps:get(id,P),maps:get(username,P),Q,Terms),
    Signed1=Signed#{contract=>(maps:get(contract,Signed))#{issuance_skill=>Law}},
    save_page(P,Paper,Pen,Signed1,0,trade_contract,Q,[{writing_law,Law}]);
action(W,P,4,Id,BottleId,_,_,_)->
    require_pair(W,P,1121,4,Id,BottleId),
    Pen=pen(P,Id),Bottle=item(P,BottleId),ensure(maps:get(type,Bottle)=:=ink_bottle,<<"Choose an ink bottle">>),
    {B,N}=yonder_documents:refill(Bottle,Pen),{replace(replace(P,B),N),[],[],0};
action(W,P,5,Id,PaperId,_,_,_)->
    require_pair(W,P,1128,5,Id,PaperId),
    Binding=item(P,Id),Paper=item(P,PaperId),
    ensure(maps:get(type,Binding)=:=book_binding,<<"Choose an unfinished book binding">>),
    ensure(maps:get(type,Paper)=:=paper andalso maps:is_key(document,Paper),<<"Bind written paper only">>),
    D=maps:get(document,Binding,#{pages=>0,characters=>0,page_damage=>[]}),N=maps:get(pages,D),
    ensure(N<100,<<"A binding holds at most 100 pages">>),
    %% Store page condition relative to the binding's current condition, so
    %% inserting a page into an older binding does not retroactively age it.
    OldDamage=maps:get(page_damage,D,[]),Damage=yonder_item:damage(Binding),
    Relative=100-(100-yonder_item:damage(Paper))*100/max(0.001,100-Damage),
    Out=Binding#{quality=>min(ql(Binding),ql(Paper)),weight=>maps:get(weight,Binding)+yonder_item:weight(Paper),
        document=>D#{pages=>N+1,characters=>maps:get(characters,D)+maps:get(characters,maps:get(document,Paper)),page_damage=>OldDamage++[Relative]}},
    Next=replace(take(P,PaperId),Out),Skills=maps:get(skills,Next),
    {Next#{skills=>Skills#{leatherworking=>yonder_craft:tick_skill(maps:get(leatherworking,Skills,1.0))}},[{bind_page,Id,PaperId,N+1}],[],0};
action(_,P,18,Id,_,_,_,_)->
    Binding=item(P,Id),ensure(maps:get(type,Binding)=:=book_binding andalso maps:is_key(document,Binding),<<"Bind at least one written page first">>),
    {replace(P,Binding#{type=>book}),[],[],Id};
action(_,P,6,Id,PaperId,_,Page,_)->
    Source=item(P,Id),ensure(maps:get(type,Source)=:=trade_contract,<<"Choose a signed IOU">>),
    {Visible,_}=yonder_documents:read(Page,count(Page),yonder_item:damage(Source),0),ensure(Visible=:=maps:get(text,Page),<<"The source must be fully readable">>),
    Paper=item(P,PaperId),ensure(maps:get(type,Paper)=:=paper andalso not maps:is_key(document,Paper),<<"Choose blank paper">>),
    Pen=selected_pen(P),Q=maps:get(quality,maps:get(contract,Page)),
    ensure(ql(Paper)>=Q andalso yonder_documents:ink_quality(Pen)>=Q,<<"Paper and ink must match the source's issuance quality">>),
    Copy=yonder_documents:forge(Page,crypto:strong_rand_bytes(16),maps:get(writing,maps:get(skills,P),1.0),rand:uniform(),rand:uniform(3)),
    save_page(P,Paper,Pen,Copy,0,trade_contract,Q,[{offence,maps:get(id,P),forgery,Id,{maps:get(x,P),maps:get(y,P)}}]);
action(_,P,16,Id,N,_,_,_)->
    I=item(P,Id),Total=yonder_documents:coin_count(I),ensure(N>0 andalso N<Total,<<"Choose fewer coins than the full stack">>),
    New=I#{id=>yonder_store_pg:next_item_id(),coins=>N,weight=>N*0.01},
    {yonder_player:add_item(replace(P,I#{coins=>Total-N,weight=>(Total-N)*0.01}),New),[],[],0};
action(_,_,7,_,_,_,_,_)->throw(<<"Burn documents in a campfire, furnace or oven">>);
action(W,P,8,WaterId,FibreId,_,_,Now)->
    require_pair(W,P,1123,8,WaterId,FibreId),
    {Where,Water}=water_source(W,P,WaterId),Fibre=item(P,FibreId),ensure(maps:get(type,Fibre)=:=fibre,<<"Choose fibre">>),
    UsedWater=consume_water(Water,0.4,Now),Consumed=consume_item(P,Fibre,0.1),
    {Success,Trained,OutQ}=material_attempt(P,clothmaking,min(ql(Fibre),water_ql(Water))),
    {N,C}=case Success of
        true->{Consumed#{skills=>maps:get(skills,Trained)},UsedWater};
        false->{ok,DamagedWater}=yonder_water:damage_attempted(Water,0.4,fun yonder_store_pg:next_item_id/0,Now),
            {yonder_expansion:damage_attempted_materials(Trained,Consumed),DamagedWater} end,
    Extra=[{water,Where,Water,C}],
    case Success of
        true->Out=yonder_item:new(yonder_store_pg:next_item_id(),paper_pulp,OutQ),{yonder_player:add_item(N,Out),[],Extra,0};
        false->{N,[],[{notice,<<"The attempt failed; the materials were damaged.">>}|Extra],0} end;
action(W,P,9,CharcoalId,WaterId,_,_,Now)->
    require_pair(W,P,1122,9,CharcoalId,WaterId),
    Bottle=case [I||I<-maps:get(inventory,P),maps:get(type,I)=:=ink_bottle,yonder_fluids:volume(I)=:=0,yonder_item:contents(I)=:=[]] of [B|_]->aged(B,P);_->throw(<<"Carry an empty ink bottle">>) end,
    Charcoal=item(P,CharcoalId),ensure(maps:get(type,Charcoal)=:=charcoal,<<"Choose charcoal">>),
    {Where,Water}=water_source(W,P,WaterId),UsedWater=consume_water(Water,0.08,Now),
    Consumed=yonder_expansion:consume_type(consume_item(P,Charcoal,0.01),dough,0.01),
    Q=lists:min([ql(Charcoal),ingredient_ql(P,dough),water_ql(Water)]),
    {Success,Trained,OutQ}=material_attempt(P,writing,Q),
    {N,C}=case Success of
        true->{Consumed#{skills=>maps:get(skills,Trained)},UsedWater};
        false->{ok,DamagedWater}=yonder_water:damage_attempted(Water,0.08,fun yonder_store_pg:next_item_id/0,Now),
            {yonder_expansion:damage_attempted_materials(Trained,Consumed),DamagedWater} end,
    Extra=[{water,Where,Water,C}],
    case Success of
        true->{replace(N,Bottle#{ink_ul=>100000,ink_ql=>OutQ,ink_damage=>0,ink_decay_state=>none,ink_last_decay_ms=>Now}),[],Extra,0};
        false->{N,[],[{notice,<<"The attempt failed; the materials were damaged.">>}|Extra],0} end;
action(W,P,17,Id,PaperId,Text,Page,Now)->
    {ok,Source}=accessible(W,P,Id),N=read_page(17,Text),
    ensure(N>=1 andalso N=<maps:get(pages,maps:get(document,Source,#{}),1),<<"No such page">>),
    case maps:get(type,Source) of
        trade_contract->action(W,P,6,Id,PaperId,<<>>,Page,Now);
        T->ensure(lists:member(T,[paper,reference_copy,book]),<<"Choose a written document">>),
            Paper=item(P,PaperId),ensure(maps:get(type,Paper)=:=paper andalso not maps:is_key(document,Paper),<<"Choose blank paper">>),
            Pen=selected_pen(P),D=maps:get(document,Source,#{}),
            {Visible,_}=yonder_documents:read(Page,maps:get(characters,D,count(Page)),page_damage(aged(Source,P),N),0),
            {Copy,_}=yonder_documents:append(yonder_documents:blank(PaperId),Visible,paper_quality(Paper),yonder_documents:ink_quality(Pen)),
            save_page(P,Paper,Pen,Copy,0,case T of reference_copy->reference_copy;_->paper end,min(ql(Paper),yonder_documents:ink_quality(Pen)),[])
    end;
action(W,P,13,Id,PressId,_,_,_)->
    ensure(maps:get(id,active(W,P),0)=:=Id,<<"Activate the source document">>),
    {ok,RawSource}=accessible(W,P,Id),Source=aged(RawSource,P),ensure(maps:get(type,Source)=:=book,<<"Choose a bound book">>),
    Press=ground_press(W,P,PressId),ensure(not maps:is_key(print_job,Press),<<"Finish the existing print job first">>),
    D=maps:get(document,Source),N=maps:get(pages,D),Chars=maps:get(characters,D),
    Blank=[aged(I,P)||I<-lists:sublist([I||I<-maps:get(inventory,P),maps:get(type,I)=:=paper,not maps:is_key(document,I)],N)],
    ensure(length(Blank)=:=N,<<"Carry one blank sheet per page">>),
    {Inked,InkQ}=consume_ink(P,Chars),
    Binding=case [I||I<-maps:get(inventory,Inked),maps:get(type,I)=:=book_binding,not maps:is_key(document,I)] of [B|_]->B;_->throw(<<"Carry an empty book binding">>) end,
    Bound=take(Inked,maps:get(id,Binding)),
    Next=lists:foldl(fun(I,A)->take(A,maps:get(id,I)) end,Bound,Blank),
    Job=#{owner=>maps:get(id,P),press=>PressId,pages=>N,done=>0,characters=>Chars,
        source_damage=>[page_damage(Source,K)||K<-lists:seq(1,N)],
        blanks=>[maps:get(id,I)||I<-Blank],quality=>lists:min([ql(I)||I<-Blank]),ink_ql=>InkQ,
        weight=>0.12+lists:sum([yonder_item:weight(I)||I<-Blank])},
    {Next,[{start_print,PressId,Id,N}],[{press,Press,Press#{print_job=>Job}}],0};
action(W,P,14,PressId,N,_,Page,_)->
    Press=ground_press(W,P,PressId),Job=maps:get(print_job,Press),
    ensure(maps:get(owner,Job)=:=maps:get(id,P) andalso N=:=maps:get(done,Job)+1,<<"Resume your next unfinished print page">>),
    {Visible,_}=yonder_documents:read(Page,maps:get(characters,Job),lists:nth(N,maps:get(source_damage,Job)),0),
    {Copy,_}=yonder_documents:append(yonder_documents:blank(lists:nth(N,maps:get(blanks,Job))),Visible,maps:get(quality,Job),maps:get(ink_ql,Job)),
    Effect={print_page,lists:nth(N,maps:get(blanks,Job)),Copy},
    case N=:=maps:get(pages,Job) of
        false->{P,[Effect],[{press,Press,Press#{print_job=>Job#{done=>N}}}],0};
        true->Out=yonder_store_pg:next_item_id(),Book=(yonder_item:new(Out,book,maps:get(quality,Job),maps:get(weight,Job)))#{document=>#{pages=>N,characters=>maps:get(characters,Job)}},
            {yonder_player:add_item(P,Book),[Effect,{finish_print,PressId,Out,maps:get(blanks,Job)}],[{press,Press,maps:remove(print_job,Press)}],Out}
    end;
action(W,P,10,Id,PressId,Text,Page,_)->
    ensure(maps:get(id,active(W,P),0)=:=Id,<<"Activate the source document">>),
    {ok,Press}=accessible(W,P,PressId),ensure(maps:get(type,Press)=:=printing_press,<<"Use a reachable printing press">>),
    {ok,RawSource}=accessible(W,P,Id),Source=aged(RawSource,P),Paper=item(P,binary_to_integer(Text)),
    ensure(maps:get(type,Paper)=:=paper andalso not maps:is_key(document,Paper),<<"Choose blank paper">>),
    D=maps:get(document,Source,#{}),{Visible,_}=yonder_documents:read(Page,maps:get(characters,D,count(Page)),page_damage(Source,1),0),
    Prefix=case maps:is_key(contract,Page) of true-> <<"REFERENCE COPY — NOT A BEARER NOTE\n"/utf8>>;false-> <<>> end,
    Required=length(unicode:characters_to_list(<<Prefix/binary,Visible/binary>>)),
    Bottles=[aged(I,P)||I<-maps:get(inventory,P),maps:get(type,I)=:=ink_bottle],
    Bottle=case [B||B<-Bottles,maps:get(ink_ul,B,0)>=Required] of
        [Enough|_]->Enough;
        []->throw(yonder_craft:material_error(<<"ink in one bottle">>,Required/1000,lists:max([0|[maps:get(ink_ul,B,0)||B<-Bottles]])/1000,<<"mL">>)) end,
    %% Reference text must also fit on the physical sheet.
    {Copy,N}=yonder_documents:append(yonder_documents:blank(crypto:strong_rand_bytes(16)),<<Prefix/binary,Visible/binary>>,paper_quality(Paper),yonder_documents:ink_quality(Bottle)),
    ensure(maps:get(ink_ul,Bottle)>=N,yonder_craft:material_error(<<"ink">>,N/1000,maps:get(ink_ul,Bottle,0)/1000,<<"mL">>)),
    Out=Paper#{type=>case Prefix of <<>>->paper;_->reference_copy end,quality=>min(paper_quality(Paper),yonder_documents:ink_quality(Bottle)),document=>#{pages=>1,characters=>N,revision=>1,paper_quality=>paper_quality(Paper)}},
    {replace(replace(P,Out),Bottle#{ink_ul=>maps:get(ink_ul,Bottle)-N}),[{save,maps:get(id,Paper),0,Copy}],[],maps:get(id,Paper)}.
ingredient_ql(P,T)->case [ql(aged(I,P))||I<-maps:get(inventory,P),maps:get(type,I)=:=T] of []->throw(iolist_to_binary([<<"Missing ingredient: ">>,yonder:item_name(T)]));Qs->lists:min(Qs) end.
number(B)->try binary_to_float(B) catch error:badarg->float(binary_to_integer(B)) end.
ensure(true,_)->ok;ensure(false,E)->throw(E).

describe(I)->
    Coins=case yonder_documents:coin_count(I) of 0->[];N->io_lib:format(" ~B coins.",[N]) end,
    Doc=case maps:get(document,I,none) of none->[];D->io_lib:format(" ~B pages, ~B characters.",[maps:get(pages,D),maps:get(characters,D)]) end,
    [Coins,Doc].

page_damage(I,N)->
    Old=case maps:get(page_damage,maps:get(document,I,#{}),[]) of []->0;Ds->lists:nth(N,Ds) end,
    100-(100-yonder_item:damage(I))*(100-Old)/100.
ground_press(W,P,Id)->I=maps:get(Id,maps:get(items,W,#{}),#{}),
    ensure(maps:get(type,I,none)=:=printing_press andalso yonder_context:item_in_reach(W,P,I),<<"Stand within reach of a placed printing press">>),_=aged(I,P),I.
consume_ink(P,N)->
    Is=[aged(I,P)||I<-maps:get(inventory,P),maps:get(type,I)=:=ink_bottle],
    {After,Left,Q}=lists:foldl(fun(I,{A,Need,Sum})->Take=min(Need,maps:get(ink_ul,I,0)),
        {case Take of 0->A;_->replace(A,I#{ink_ul=>maps:get(ink_ul,I,0)-Take}) end,Need-Take,Sum+Take*yonder_documents:ink_quality(I)} end,{P,N,0.0},Is),
    ensure(Left=:=0,yonder_craft:material_error(<<"bottled ink">>,N/1000,(N-Left)/1000,<<"mL">>)),{After,Q/max(1,N)}.

movable(Plan)->not lists:any(fun
    ({_,#{print_job:=_}=Old})->lists:member({delete,maps:get(id,Old)},maps:get(ground,Plan,[]));
    (_)->false end,maps:get(expected_ground,Plan,[])).

material_attempt(P,Skill,Q)->
    Skills=maps:get(skills,P),S=maps:get(Skill,Skills,1.0),
    Success=rand:uniform()*100=<yonder_craft:success_chance(S,5,Q),
    {Success,P#{skills=>Skills#{Skill=>yonder_craft:tick_skill(S)}},yonder_craft:roll_quality(S,Q)}.
wear_pen(P,Pen,N)->
    Wear=maps:get(writing_wear,Pen,0.0)+yonder_item:wear_amount(Pen,N/2000),
    case yonder_item:apply_damage(maps:remove(writing_wear,Pen),Wear) of
        {ok,I}->replace(P,I);
        {scrap,I}->replace(P,I);gone->take(P,maps:get(id,Pen)) end.

%% Recheck elapsed damage when a timed action completes and when displaying an
%% offered page. The resulting material changes join the same inventory commit.
aged(I,_P)->
    case yonder_item:settle(I) of
        {ok,Current}->Current;_->throw(<<"The material has decayed">>) end.

water_source(W,P,Id)->
    case yonder_water:selected(W,P) of
        {ok,Where,C,#{id:=Id}}->{Where,C};
        _->water_target(W,P,Id) end.
water_target(W,P,Id)->
    case yonder_water:source(W,P,Id) of
        {ok,Where,C}->ensure(yonder_water:volume(C)>0,<<"Choose water in a container">>),{Where,C};
        _->Cid=maps:get(open_container,P,none),
            case yonder_water:source(W,P,Cid) of
                {ok,Where,C}->ensure(case yonder_item:content_by_id(C,Id) of {ok,#{type:=water}}->true;_->false end,<<"Choose accessible water">>),{Where,C};
                _->throw(<<"Choose accessible water">>) end end.
water_ql(C)->case [ql(W)||#{type:=water}=W<-yonder_item:contents(C)] of []->100.0;Qs->lists:min(Qs) end.
consume_item(P,I,Kg)->
    Left=yonder_item:weight(I)-Kg,ensure(Left>=-0.000001,yonder_craft:material_error(I,Kg,yonder_item:weight(I))),
    case Left<yonder_item:min_weight(I) of true->take(P,maps:get(id,I));false->replace(P,I#{weight=>Left}) end.

require_pair(W,P,A,Op,Id,Aux)->
    Expected={Op,Id,Aux},
    ensure(context_request(W,P,A,{inv,Aux})=:=Expected orelse context_request(W,P,A,{inv,Id})=:=Expected,<<"Activate one of the matching materials first">>).

consume_water(Water,Litres,Now)->
    case yonder_water:consume(Water,Litres,fun yonder_store_pg:next_item_id/0,Now) of
        {ok,Next}->Next;{error,Message}->throw(Message) end.
