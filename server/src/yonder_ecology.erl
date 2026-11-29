-module(yonder_ecology).
-export([new/2, valid/1, cell/2, edit/3, surface/1, surface_cell/1, ready/3, overgrowth/2,
         candidates/0, candidates/1, member/2, merge/2, advance/6, advance/7, advance/8, affected/1,
         snapshot/2, delta/3, apply_packet/2, input_bytes/0,springs/1]).

%% Prototype format 1. Baseline and physical terrain are owned separately.
%% State is 24 bytes/tile, with UTC minutes (not accelerated game time).
%% An accessor decodes one cell; never materialise a 1024-element map/list.
%% All returned slices are copied when retained, avoiding hidden parent charge.
-define(TILES,1024).
-define(CELL,24).
-define(DAY,1440).
-define(MONTH,43200).

input_bytes()->?TILES*8+?TILES*?CELL+128+128+128.
springs(Baseline)->
    candidates([I||I<-lists:seq(0,1023),binary:at(Baseline,I*8+6) band 2=/=0]).
new(Cover,Now) when Cover>=0,Cover=<21,Now>0,Now<16#100000000 ->
    binary:copy(encode(#{cover=>Cover,density=>0,fertility=>0,established=>Now,
        harvest_due=>0,maintained=>Now,suitable_since=>0,event=>0}),?TILES).
valid(Bin)->is_binary(Bin) andalso byte_size(Bin)=:=?TILES*?CELL andalso valid_cells(Bin).
valid_cells(<<>>)->true;
valid_cells(<<Cover,Density,_:22/binary,Rest/binary>>)->Cover=<21 andalso Density<16 andalso Density band 3=<2 andalso valid_cells(Rest).
cell(Bin,I) when I>=0,I<?TILES ->
    <<C,D,F:16/little-signed,E:32/little,H:32/little,M:32/little,S:32/little,N:32/little>>=binary:part(Bin,I*?CELL,?CELL),
    #{cover=>C,density=>D band 3,use=>D bsr 2,fertility=>F,established=>E,harvest_due=>H,maintained=>M,suitable_since=>S,event=>N}.
encode(#{cover:=C,density:=D,fertility:=F,established:=E,harvest_due:=H,maintained:=M,suitable_since:=S,event:=N}=Cell)
  when C>=0,C=<21,D>=0,D=<2,F>=-32768,F=<32767,E>=0,E<16#100000000,
       H>=0,H<16#100000000,M>=0,M<16#100000000,S>=0,S<16#100000000,N>=0,N<16#100000000 ->
    Use=maps:get(use,Cell,0),true=Use>=0 andalso Use=<3,
    <<C,(D bor (Use bsl 2)),F:16/little-signed,E:32/little,H:32/little,M:32/little,S:32/little,N:32/little>>.
edit(Bin,I,Changes)->
    <<Head:(I*?CELL)/binary,_:?CELL/binary,Tail/binary>>=Bin,
    <<Head/binary,(encode(maps:merge(cell(Bin,I),Changes)))/binary,Tail/binary>>.
surface(Bin)-> << <<(C bor ((D band 3) bsl 5) bor (case D bsr 2 of 1->128;_->0 end))>> || <<C,D,_:22/binary>> <= Bin >>.
surface_cell(Cell)->maps:get(cover,Cell) bor (maps:get(density,Cell,0) bsl 5) bor
    case maps:get(use,Cell,0) of 1->128;_->0 end.
ready(Bin,I,Now)->maps:get(harvest_due,cell(Bin,I))=<Now.
overgrowth(Bin,I)->maps:get(density,cell(Bin,I)).
candidates()-><<0:1024>>.
candidates(Indices)->lists:foldl(fun set/2,candidates(),Indices).
member(I,Bin) when I>=0,I<?TILES -> binary:at(Bin,I div 8) band (1 bsl (I rem 8))=/=0.
set(I,Bin)->mask(I,Bin,true).
clear(I,Bin)->mask(I,Bin,false).
mask(I,Bin,On) when I>=0,I<?TILES ->
    At=I div 8,<<Head:At/binary,B,Tail/binary>>=Bin,Bit=1 bsl (I rem 8),
    V=case On of true->B bor Bit;false->B band (255 bxor Bit) end,
    <<Head/binary,V,Tail/binary>>.
merge(A,B) when byte_size(A)=:=128,byte_size(B)=:=128->
    <<AI:1024>>=A,<<BI:1024>>=B,<<(AI bor BI):1024>>.

%% Evaluate at most one candidate page, committing at most 64 changed cells.
%% Unchanged cells must not consume the mutation budget: otherwise a page of
%% stable habitat or future deadlines needs sixteen database transactions.
%% No tree/entity collection
%% is accepted here. Borders contain just 32 cover IDs per N/E/S/W side.
%% The caller supplies a current protected-tile mask under its revision fence.
%% A continuation keeps both the candidate bits and the earliest future due
%% time. Stable interiors disappear from the queue; changes wake neighbours.
advance(Baseline,State,Work,Blocked,Borders,Now)
  ->advance(Baseline,State,Work,Blocked,Borders,Now,64).
advance(Baseline,State,Work,Blocked,Borders,Now,Limit)->
    advance(Baseline,State,Work,Blocked,Borders,Now,Limit,none).
advance(Baseline,State,#{mask:=Mask,cursor:=Cursor,next_due:=Next}=Work,Blocked,Borders,Now,Limit,Canopy)
  when byte_size(Baseline)=:=8192,byte_size(State)=:=24576,byte_size(Mask)=:=128,
       byte_size(Blocked)=:=128,byte_size(Borders)=:=128,Cursor>=0,Cursor=<1024,
       is_integer(Now),Now>0,Now<16#100000000,Limit>=1,Limit=<64 ->
    Start=erlang:monotonic_time(microsecond),
    R=scan(Cursor,0,Limit,Baseline,State,Mask,Blocked,Borders,Now,Next,[],[],[],Canopy),
    yonder_metrics:observe(ecology_evaluation,erlang:monotonic_time(microsecond)-Start),
    R#{input_bytes=>input_bytes(),started_cursor=>maps:get(cursor,Work)}.
scan(I,N,Remaining,B,S,Mask,Blocked,Borders,Now,Next,Edits,Wake,Edges,Canopy) when I<1024,Remaining>0 ->
    case member(I,Mask) of
        false->scan(I+1,N,Remaining,B,S,Mask,Blocked,Borders,Now,Next,Edits,Wake,Edges,Canopy);
        true->
            Old=cell(S,I),{Desired,CanEstablish}=desired(B,I,Canopy,Now),
            Grazed=case Canopy of {_,_,Grazers}->member(I,Grazers);_->false end,
            {New,Due}=case Grazed andalso not member(I,Blocked) andalso maps:get(use,Old,0)=:=0
                 andalso lists:member(maps:get(cover,Old),[0,8,9]) of
                true->grazed(Old,Now);
                false->transition(Old,Desired,member(I,Blocked),CanEstablish orelse adjacent(S,Borders,I,Desired),Now) end,
            M=case Due of none->clear(I,Mask);_->Mask end,
            D=earliest(Next,Due),
            case New=:=Old of
                true->scan(I+1,N+1,Remaining,B,S,M,Blocked,Borders,Now,D,Edits,Wake,Edges,Canopy);
                false->
                    ChangedCover=maps:get(cover,Old)=/=maps:get(cover,New),
                    {Ns,Es}=case ChangedCover of true->neighbours(I);false->{[],[]} end,
                    scan(I+1,N+1,Remaining-1,B,edit(S,I,New),M,Blocked,Borders,Now,D,[{I,New}|Edits],Ns++Wake,Es++Edges,Canopy)
            end
    end;
scan(I,N,_Remaining,_B,S,Mask,_Blocked,_Borders,Now,Next,Edits,Wake,Edges,_Canopy)->
    M=merge(Mask,candidates(Wake)),
    %% Woken cells may lie before the cursor. Finish the bounded sweep, then
    %% revisit them immediately instead of losing them or advancing a full day.
    Future=case Wake of []->Next;_->earliest(Next,Now) end,
    {Cursor,Due,Following}=case I>=1024 of
        true->{0,Future,none};false->{I,Now,Future} end,
    #{state=>S,mask=>M,cursor=>Cursor,due=>Due,next_due=>Following,
      edits=>lists:reverse(Edits),edges=>lists:usort(Edges),evaluated=>N}.
%% Canopy comes from the already bounded tree/border summaries. This does not
%% query or materialise neighbouring entities. Trees must reach stage two before
%% shading the ground; felling starts the same sustained 30-day transition.
desired(B,I,none,_)->{binary:at(B,I*8+5),false};
desired(B,I,{Trees,Border,_},Now)->desired(B,I,{Trees,Border},Now);
desired(B,I,{Trees,Border},Now)->
    Baseline=binary:at(B,I*8+5),
    case binary:at(B,I*8+6) band 1=/=0 andalso lists:member(Baseline,[6,8,18]) of
        false->{Baseline,false};
        true->Shade=canopy(Trees,Border,I,Now),
            case {Baseline,Shade} of
                {8,true}->{6,true};
                {8,false}->{8,false};
                {_,true}->{Baseline,true};
                {_,false}->{0,true}
            end
    end.
canopy(Trees,Border,I,Now)->
    X=I rem 32,Y=I div 32,
    Cells=[I]++[J||{Yes,J}<-[{Y>0,I-32},{X<31,I+1},{Y<31,I+32},{X>0,I-1}],Yes],
    Edges=[J||{Yes,J}<-[{Y=:=0,X},{X=:=31,32+Y},{Y=:=31,64+X},{X=:=0,96+Y}],Yes],
    Ms=[element(1,yonder_ecology_trees:cell(Trees,J))||J<-Cells]++
       [M||J<-Edges,<<M:32/little>><-[binary:part(Border,J*4,4)]],
    lists:any(fun(M)->M>0 andalso M<16#ffffffff andalso M=<Now+57600 end,Ms).

grazed(Cell,Now)->
    Next=Cell#{maintained=>Now,suitable_since=>0},
    Young=maps:get(cover,Cell)=:=9 andalso maps:get(density,Cell)<2,
    {case Young of true->Next#{density=>0,harvest_due=>max(maps:get(harvest_due,Cell),Now+7*?DAY)};
        false->Next end,Now+7*?DAY}.

transition(#{use:=Use}=Cell,_,true,_,_) when Use>0->{Cell#{suitable_since=>0},none};
transition(#{use:=3}=Cell,_,_,_,_)->{Cell,none};
transition(#{use:=1}=Cell,_,_,_,Now)->
    Density=yonder_road:growth(Cell,Now),
    {Cell#{density=>Density},case Density of 2->none;_->maps:get(maintained,Cell)+(Density+1)*?MONTH end};
transition(#{use:=2}=Cell,Desired,_,_,Now)->
    Maintained=maps:get(maintained,Cell),Age=max(0,Now-Maintained),
    case Age of
        N when N>=3*?MONTH->{Cell#{cover=>Desired,use=>0,density=>0,established=>Now,suitable_since=>0},none};
        N when N>=2*?MONTH->{Cell#{density=>2},Maintained+3*?MONTH};
        N when N>=?MONTH->{Cell#{density=>1},Maintained+2*?MONTH};
        _->{Cell,Maintained+?MONTH}
    end;
transition(Cell,Desired,Blocked,Adjacent,Now)->
    Harvest=maps:get(harvest_due,Cell),
    {Recovered,RecoveryDue}=case {Harvest>0,Harvest=<Now} of
        {true,true}->Cover=maps:get(cover,Cell),
            {Cell#{harvest_due=>0,density=>case Cover of 7->2;9->2;_->maps:get(density,Cell) end},none};
        {true,false}->
            Cover=maps:get(cover,Cell),Half=maps:get(maintained,Cell)+(Harvest-maps:get(maintained,Cell)) div 2,
            case (Cover=:=7 orelse Cover=:=9) andalso maps:get(density,Cell)=:=0 of
                true when Now>=Half->{Cell#{density=>1},Harvest};
                true->{Cell,Half};false->{Cell,Harvest} end;
        _->{Cell,none} end,
    {Next,Due}=succession(Recovered,Desired,Blocked,Adjacent,Now),
    {Next,earliest(Due,RecoveryDue)}.
succession(Cell,_,true,_,_)->{Cell#{suitable_since=>0},none};
succession(#{cover:=C}=Cell,C,_,_,_)->{Cell#{suitable_since=>0},none};
succession(Cell,Desired,_,Adjacent,Now) when Desired=:=0;Desired=:=6;Desired=:=7;Desired=:=8;Desired=:=9;Desired=:=18 ->
    case Adjacent of
        false->{Cell#{suitable_since=>0},none};
        true->case maps:get(suitable_since,Cell) of
            0->{Cell#{suitable_since=>Now},Now+?MONTH};
            Since when Now>=Since+?MONTH ->
                {Cell#{cover=>Desired,established=>Now,suitable_since=>0,
                       event=>maps:get(event,Cell)+1},none};
            Since->{Cell,Since+?MONTH}
        end
    end;
succession(Cell,_,_,_,_)->{Cell#{suitable_since=>0},none}.
earliest(none,B)->B;
earliest(A,none)->A;
earliest(A,B)->min(A,B).
adjacent(S,Border,I,C)->
    X=I rem 32,Y=I div 32,
    lists:any(fun(V)->V=:=C end,[
        case Y of 0->binary:at(Border,X);_->cover(S,I-32) end,
        case X of 31->binary:at(Border,32+Y);_->cover(S,I+1) end,
        case Y of 31->binary:at(Border,64+X);_->cover(S,I+32) end,
        case X of 0->binary:at(Border,96+Y);_->cover(S,I-1) end]).
cover(S,I)->binary:at(S,I*?CELL).
affected(Indices)->
    lists:foldl(fun(I,{Cells,Edges})->{Ns,Es}=neighbours(I),
        {lists:usort([I|Ns++Cells]),lists:usort(Es++Edges)} end,{[],[]},Indices).
neighbours(I)->
    X=I rem 32,Y=I div 32,
    { [J || {In,J} <- [{Y>0,I-32},{X<31,I+1},{Y<31,I+32},{X>0,I-1}],In],
      [E || {Cross,E} <- [{Y=:=0,{north,X}},{X=:=31,{east,Y}},{Y=:=31,{south,X}},{X=:=0,{west,Y}}],Cross]}.

%% Codec is independent of height/collision snapshots. Deltas carry an exact
%% base revision; a gap requests one bounded surface snapshot, never terrain.
snapshot(Revision,State) when Revision>0,byte_size(State)=:=24576 ->
    <<1,0,Revision:64/little,(surface(State))/binary>>.
delta(Revision,Next,Edits) when Revision>0,Next=:=Revision+1,length(Edits)=<64 ->
    Body=iolist_to_binary([<<I:16/little,(surface_cell(C)):8>> || {I,C}<-Edits]),
    <<1,1,Revision:64/little,Next:64/little,(length(Edits)):8,Body/binary>>.
apply_packet({Current,_},<<1,0,R:64/little,_/binary>>) when R<Current -> {error,stale_snapshot};
apply_packet(Current,<<1,0,R:64/little,S:1024/binary,"SP",_Springs:128/binary>>)->
    apply_packet(Current,<<1,0,R:64/little,S/binary>>);
apply_packet(_,<<1,0,R:64/little,S:1024/binary>>) when R>0 ->
    case valid_surface(S) of true->{ok,{R,binary:copy(S)}};false->{error,invalid_packet} end;
apply_packet({R,S},<<1,1,R:64/little,N:64/little,Count,Body/binary>>)
  when N=:=R+1,Count=<64,byte_size(Body)=:=Count*3,byte_size(S)=:=1024 ->
    Entries=[{I,C} || <<I:16/little,C>> <= Body],
    case lists:all(fun({I,C})->I<1024 andalso valid_surface_cell(C) end,Entries)
         andalso length(lists:usort([I||{I,_}<-Entries]))=:=Count of
        false->{error,invalid_packet};
        true->{ok,{N,lists:foldl(fun({I,C},A)-><<H:I/binary,_,T/binary>>=A,<<H/binary,C,T/binary>> end,S,Entries)}}
    end;
apply_packet(_,<<1,1,_/binary>>)->{error,snapshot_required};
apply_packet(_,_)->{error,invalid_packet}.
valid_surface(S)->lists:all(fun valid_surface_cell/1,binary_to_list(S)).
valid_surface_cell(C)->C band 31=<21 andalso (C bsr 5) band 3=<2 andalso
    (C band 128=:=0 orelse lists:member(C band 31,[1,4,10,13])).
