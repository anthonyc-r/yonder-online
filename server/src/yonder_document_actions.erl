-module(yonder_document_actions).
-export([plan/8,view/6,accessible/3,actions/3,read_page/2,describe/1,movable/1]).

read_page(14,N)->max(1,N);read_page(0,N)->max(1,N);read_page(_,_) ->1.
actions(W,P,{_,Id}) when is_integer(Id)->
    case accessible(W,P,Id) of
        {ok,I}->T=maps:get(type,I),
            case yonder_documents:is_document(T) of true->[{1120,<<"Read">>}]++case {T,yonder_player:selected_item(P)} of
                {paper,{ok,#{type:=fountain_pen}}}->[{1126,<<"Write">>}]++case maps:is_key(document,I) of false->[{1127,<<"Form contract">>}];true->[] end;
                _->[] end;false->case T of
                fountain_pen->[{1121,<<"Refill pen">>}];
                ink_bottle->[{1122,<<"Make ink">>}];
                barrel->[{1123,<<"Make paper pulp">>}];
                watering_can->[{1123,<<"Make paper pulp">>}];
                printing_press->[{1124,<<"Print document">>}];_->[] end end;
        _->[] end;
actions(_,_,_)->[].
accessible(W,P,Id)->case accessible_local(W,P,Id) of {ok,I}->{ok,I};_->yonder_trade:offered(maps:get(id,P),Id) end.
accessible_local(W,P,Id)->case yonder_player:item_by_id(P,Id) of
    {ok,I}->{ok,I};none->case maps:get(Id,maps:get(items,W,#{}),none) of
        I when is_map(I)->case yonder_context:item_in_reach(W,P,I) of true->{ok,I};false->none end;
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
        B=(yonder_economy:plan(P,RawAfter,[]))#{expansion=>true},After=maps:get(player,B),
        {Notices,RestExtra}=lists:partition(fun(E)->element(1,E)=:=notice end,Extra),
        {PressChanges,Civic}=lists:partition(fun(E)->element(1,E)=:=press end,RestExtra),
        Base=lists:foldl(fun({press,Old,New},Acc)->Acc#{expected_ground=>[{maps:get(id,Old),Old}],ground=>[{put,New}],events=>[{spawn,New}]} end,B,PressChanges),
        Progress=case PressChanges of [{press,_,#{print_job:=J}}]->[{print_progress,maps:get(press,J),maps:get(done,J),maps:get(pages,J)}];_->[] end,
        {ok,Base#{player=>After,civic=>[{documents,Effects}|Civic],
            document_action=>lists:member(Op,[5,13]),read_ground=>reads(W,P,Id,Aux,Op),
            messages=>[{inventory,After},{skills,After},{log,case Notices of [{notice,Message}]->Message;_-><<"Writing action saved.">> end},{document_saved,NewId}]++Progress}}
    catch throw:{expansion,E}->{error,E};throw:E when is_binary(E)->{error,E};error:_->{error,<<"Invalid document action or missing materials">>} end.
reads(W,P,Id,Aux,10)->reads(W,P,Id,Aux,6)++case accessible(W,P,Aux) of {ok,I}->[{Aux,I}];_->[] end;
reads(W,P,Id,_,Op) when Op=:=6;Op=:=13->case accessible(W,P,Id) of {ok,I}->[{Id,I}];_->[] end;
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
    Paper=item(P,Id),ensure(maps:get(type,Paper)=:=paper,<<"Append to loose paper only">>),Pen=pen(P,PenId),
    {Next,_}=yonder_documents:append(Page,Text,paper_quality(Paper),yonder_documents:ink_quality(Pen)),
    save_page(P,Paper,Pen,Next,count(Page),paper,lists:min([Q||{_,Q}<-maps:get(runs,Next)]),[]);
action(_,P,Op,Id,PenId,Text,Page,_) when Op=:=2;Op=:=3->
    Paper=item(P,Id),ensure(maps:get(type,Paper)=:=paper,<<"Use blank paper">>),Pen=pen(P,PenId),
    Law=yonder_civic_service:skill(P),Q=min(Law,min(ql(Paper),yonder_documents:ink_quality(Pen))),
    Parts=binary:split(Text,<<",">>,[global]),
    Terms=case {Op,Parts} of
        {2,[C,S,G]}->#{kind=>coins,copper=>binary_to_integer(C),silver=>binary_to_integer(S),gold=>binary_to_integer(G)};
        {3,[Sample,MQ,Kg]}->I=item(P,binary_to_integer(Sample)),#{kind=>item,type=>maps:get(type,I),material=>yonder_item:material(I),quality=>number(MQ),weight=>number(Kg)} end,
    Signed=yonder_documents:contract(Page,maps:get(id,P),maps:get(username,P),Q,Terms),
    Signed1=Signed#{contract=>(maps:get(contract,Signed))#{issuance_skill=>Law}},
    save_page(P,Paper,Pen,Signed1,0,trade_contract,Q,[{writing_law,Law}]);
action(_,P,4,Id,BottleId,_,_,_)->
    Pen=pen(P,Id),Bottle=item(P,BottleId),ensure(maps:get(type,Bottle)=:=ink_bottle,<<"Choose an ink bottle">>),
    {B,N}=yonder_documents:refill(Bottle,Pen),{replace(replace(P,B),N),[],[],0};
action(_,P,5,_,_,Text,_,_)->
    Ids=[binary_to_integer(V)||V<-binary:split(Text,<<",">>,[global])],
    ensure(length(Ids)>=2 andalso length(Ids)=<100 andalso length(lists:usort(Ids))=:=length(Ids),<<"Choose 2–100 distinct pages">>),
    Is=[item(P,Id)||Id<-Ids],ensure(lists:all(fun(I)->maps:get(type,I)=:=paper andalso maps:is_key(document,I) end,Is),<<"Bind written paper only">>),
    P1=yonder_expansion:consume_type(yonder_expansion:consume_type(P,leather_sheet,0.1),thread,0.02),
    Id=yonder_store_pg:next_item_id(),Q=lists:min([ql(I)||I<-Is]),
    Book=(yonder_item:new(Id,book,Q,0.12+lists:sum([yonder_item:weight(I)||I<-Is])))#{document=>#{pages=>length(Ids),characters=>lists:sum([maps:get(characters,maps:get(document,I))||I<-Is]),page_damage=>[yonder_item:damage(I)||I<-Is]}},
    Next=lists:foldl(fun(I,A)->take(A,I) end,P1,Ids),Skills=maps:get(skills,Next),
    {yonder_player:add_item(Next#{skills=>Skills#{leatherworking=>yonder_craft:tick_skill(maps:get(leatherworking,Skills,1.0))}},Book),[{bind,Id,Ids}],[],Id};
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
action(_,P,7,Id,_,_,_,_)->I=item(P,Id),ensure(yonder_documents:is_document(maps:get(type,I)),<<"Choose a document">>),{take(P,Id),[],[],0};
action(_,P,8,WaterId,_,_,_,Now)->
    Water=item(P,WaterId),{ok,_}=yonder_water:consume(Water,0.4,fun yonder_store_pg:next_item_id/0,Now),
    Q=ingredient_ql(P,fibre),_=yonder_expansion:consume_type(P,fibre,0.1),
    {Success,Factor,Trained,OutQ}=material_attempt(P,clothmaking,Q),
    {ok,C}=yonder_water:consume(Water,0.4*Factor,fun yonder_store_pg:next_item_id/0,Now),
    N=yonder_expansion:consume_type(replace(Trained,C),fibre,0.1*Factor),
    case Success of
        true->Out=yonder_item:new(yonder_store_pg:next_item_id(),paper_pulp,OutQ),{yonder_player:add_item(N,Out),[],[],0};
        false->{N,[],[{notice,<<"The attempt failed; 10% of the materials were lost.">>}],0} end;
action(_,P,9,BottleId,WaterId,_,_,Now)->
    Bottle=item(P,BottleId),ensure(maps:get(type,Bottle)=:=ink_bottle andalso maps:get(ink_ul,Bottle,0)=:=0,<<"Use an empty ink bottle">>),
    Water=item(P,WaterId),{ok,_}=yonder_water:consume(Water,0.08,fun yonder_store_pg:next_item_id/0,Now),
    Q=min(ingredient_ql(P,charcoal),ingredient_ql(P,dough)),
    _=yonder_expansion:consume_type(yonder_expansion:consume_type(P,charcoal,0.01),dough,0.01),
    {Success,Factor,Trained,OutQ}=material_attempt(P,writing,Q),
    {ok,C}=yonder_water:consume(Water,0.08*Factor,fun yonder_store_pg:next_item_id/0,Now),
    N=yonder_expansion:consume_type(yonder_expansion:consume_type(replace(Trained,C),charcoal,0.01*Factor),dough,0.01*Factor),
    case Success of
        true->{replace(N,Bottle#{ink_ul=>100000,ink_ql=>OutQ,ink_damage=>0,ink_decay_state=>none,ink_last_decay_ms=>Now}),[],[],0};
        false->{N,[],[{notice,<<"The attempt failed; 10% of the materials were lost.">>}],0} end;
action(W,P,13,Id,PressId,_,_,_)->
    {ok,RawSource}=accessible(W,P,Id),Source=aged(RawSource,P),ensure(maps:get(type,Source)=:=book,<<"Choose a bound book">>),
    Press=ground_press(W,P,PressId),ensure(not maps:is_key(print_job,Press),<<"Finish the existing print job first">>),
    D=maps:get(document,Source),N=maps:get(pages,D),Chars=maps:get(characters,D),
    Blank=[aged(I,P)||I<-lists:sublist([I||I<-maps:get(inventory,P),maps:get(type,I)=:=paper,not maps:is_key(document,I)],N)],
    ensure(length(Blank)=:=N,<<"Carry one blank sheet per page">>),
    {Inked,InkQ}=consume_ink(P,Chars),
    Bound=yonder_expansion:consume_type(yonder_expansion:consume_type(Inked,leather_sheet,0.1),thread,0.02),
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
    {ok,Press}=accessible(W,P,PressId),ensure(maps:get(type,Press)=:=printing_press,<<"Use a reachable printing press">>),
    {ok,RawSource}=accessible(W,P,Id),Source=aged(RawSource,P),Paper=item(P,binary_to_integer(Text)),
    ensure(maps:get(type,Paper)=:=paper andalso not maps:is_key(document,Paper),<<"Choose blank paper">>),
    [Bottle|_]=[B||I<-maps:get(inventory,P),maps:get(type,I)=:=ink_bottle,B<-[aged(I,P)],maps:get(ink_ul,B,0)>=count(Page)],
    D=maps:get(document,Source,#{}),{Visible,_}=yonder_documents:read(Page,maps:get(characters,D,count(Page)),page_damage(Source,1),0),
    Prefix=case maps:is_key(contract,Page) of true-> <<"REFERENCE COPY — NOT A BEARER NOTE\n"/utf8>>;false-> <<>> end,
    %% Reference text must also fit on the physical sheet.
    {Copy,N}=yonder_documents:append(yonder_documents:blank(crypto:strong_rand_bytes(16)),<<Prefix/binary,Visible/binary>>,paper_quality(Paper),yonder_documents:ink_quality(Bottle)),
    ensure(maps:get(ink_ul,Bottle)>=N,<<"Not enough ink">>),
    Out=Paper#{type=>case Prefix of <<>>->paper;_->reference_copy end,quality=>min(paper_quality(Paper),yonder_documents:ink_quality(Bottle)),document=>#{pages=>1,characters=>N,revision=>1,paper_quality=>paper_quality(Paper)}},
    {replace(replace(P,Out),Bottle#{ink_ul=>maps:get(ink_ul,Bottle)-N}),[{save,maps:get(id,Paper),0,Copy}],[],maps:get(id,Paper)}.
ingredient_ql(P,T)->case [ql(aged(I,P))||I<-maps:get(inventory,P),maps:get(type,I)=:=T] of []->throw(<<"Missing ingredient">>);Qs->lists:min(Qs) end.
number(B)->try binary_to_float(B) catch error:badarg->float(binary_to_integer(B)) end.
ensure(true,_)->ok;ensure(false,E)->throw(E).

describe(I)->
    Ink=case yonder_documents:capacity(maps:get(type,I)) of 0->[];Cap->io_lib:format(" Ink: ~.3f / ~.3f mL, QL ~.2f.",[maps:get(ink_ul,I,0)/1000,Cap/1000,float(maps:get(ink_ql,I,0))]) end,
    Coins=case yonder_documents:coin_count(I) of 0->[];N->io_lib:format(" ~B coins.",[N]) end,
    Doc=case maps:get(document,I,none) of none->[];D->io_lib:format(" ~B pages, ~B characters.",[maps:get(pages,D),maps:get(characters,D)]) end,
    [Ink,Coins,Doc].

page_damage(I,N)->
    Old=case maps:get(page_damage,maps:get(document,I,#{}),[]) of []->0;Ds->lists:nth(N,Ds) end,
    100-(100-yonder_item:damage(I))*(100-Old)/100.
ground_press(W,P,Id)->I=maps:get(Id,maps:get(items,W,#{}),#{}),
    ensure(maps:get(type,I,none)=:=printing_press andalso yonder_context:item_in_reach(W,P,I),<<"Stand within reach of a placed printing press">>),_=aged(I,P),I.
consume_ink(P,N)->
    Is=[aged(I,P)||I<-maps:get(inventory,P),maps:get(type,I)=:=ink_bottle],
    {After,Left,Q}=lists:foldl(fun(I,{A,Need,Sum})->Take=min(Need,maps:get(ink_ul,I,0)),
        {case Take of 0->A;_->replace(A,I#{ink_ul=>maps:get(ink_ul,I,0)-Take}) end,Need-Take,Sum+Take*yonder_documents:ink_quality(I)} end,{P,N,0.0},Is),
    ensure(Left=:=0,<<"Not enough bottled ink for the manuscript">>),{After,Q/max(1,N)}.

movable(Plan)->not lists:any(fun
    ({_,#{print_job:=_}=Old})->lists:member({delete,maps:get(id,Old)},maps:get(ground,Plan,[]));
    (_)->false end,maps:get(expected_ground,Plan,[])).

material_attempt(P,Skill,Q)->
    Skills=maps:get(skills,P),S=maps:get(Skill,Skills,1.0),
    Success=rand:uniform()*100=<yonder_craft:success_chance(S,5,Q),
    {Success,case Success of true->1.0;false->0.1 end,
        P#{skills=>Skills#{Skill=>yonder_craft:tick_skill(S)}},yonder_craft:roll_quality(S,Q)}.
wear_pen(P,Pen,N)->
    Wear=maps:get(writing_wear,Pen,0.0)+N/2000*maps:get(wear,yonder_metal:properties(yonder_item:material(Pen)),1.0),
    case yonder_item:apply_damage(Pen,trunc(Wear)) of
        {ok,I}->replace(P,I#{writing_wear=>Wear-trunc(Wear)});
        {scrap,I}->replace(P,I);gone->take(P,maps:get(id,Pen)) end.

%% Recheck elapsed damage when a timed action completes and when displaying an
%% offered page. The resulting material changes join the same inventory commit.
aged(I,P)->
    Pos=case maps:is_key(tile_x,I) of true->I;false->{maps:get(x,P,0.0),maps:get(y,P,0.0)} end,
    case yonder_item:settle_at(I,erlang:system_time(millisecond),Pos) of
        {ok,Current}->Current;_->throw(<<"The material has decayed">>) end.
