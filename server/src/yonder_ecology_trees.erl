-module(yonder_ecology_trees).
-export([new/0,cell/2,put/4,advance/6,row/5,row/6,mature/2,growth_due/2]).

%% Eight bytes per tile: maturity and last seed attempt, in real UTC minutes.
%% Zero maturity means unoccupied. No neighbour entity payloads are decoded.
-define(MONTH,43200).
-define(GROWTH_STEP,57600). %% 40 real days; maturity remains 120 days.
new()-><<0:65536>>.
cell(B,I)-><<M:32/little,A:32/little>>=binary:part(B,I*8,8),{M,A}.
put(B,I,M,A)-><<H:(I*8)/binary,_:8/binary,T/binary>>=B,
    <<H/binary,M:32/little,A:32/little,T/binary>>.
mature(#{natural:=true,planted_ms:=At,stage:=Stage}=T,Now) when Stage<3,At>0,Now>=At ->
    T#{stage=>max(Stage,min(3,(Now-At) div (40*86400000)))};
mature(T,_)->T.

growth_due(M,Last)->
    Born=M-4*?MONTH,
    Stage=case Last of 0->0;_->max(0,min(2,(Last-Born) div ?GROWTH_STEP)) end,
    Born+(Stage+1)*?GROWTH_STEP.

%% Evaluate the same bounded candidate slice as groundcover. At most two
%% establishments and four tree-summary edits fit the shared 64-tile budget.
advance(P,Mask,Start,End,Now,Seed) ->
    Trees=maps:get(trees,P),Capacity=maps:get(tree_capacity,P)-maps:get(natural_trees,P),
    lists:foldl(fun(I,A)->case yonder_ecology:member(I,Mask) of
        true->attempt(I,P,Now,Seed,A);false->A end end,
        #{trees=>Trees,births=>[],maturations=>[],attempts=>[],wake=>[],due=>none,capacity=>min(2,Capacity),available_capacity=>Capacity},
        lists:seq(Start,max(Start-1,End-1))).
attempt(I,P,Now,Seed,#{trees:=Trees}=A)->
    case cell(Trees,I) of
        {16#ffffffff,_}->A; %% Occupied by a stump or a non-seeding species.
        {M,Last} when M>1,Last<M->
            %% Keep full maturity in the border summary so a juvenile cannot
            %% seed across a chunk edge. The last-event word also fences its
            %% intermediate growth events; delayed work jumps to the elapsed
            %% stage instead of replaying every missed growth event.
            Born=M-4*?MONTH,
            Due=growth_due(M,Last),
            case Now>=Due of
                false->defer(I,Due,A);
                true->case length(maps:get(attempts,A))<2 of
                    false->defer(I,Now,A);
                    true->
                        Next=case Now>=M of true->Now+?MONTH;
                            false->Born+((Now-Born) div ?GROWTH_STEP+1)*?GROWTH_STEP end,
                        defer(I,Next,A#{trees=>put(Trees,I,M,Now),
                            maturations=>[I|maps:get(maturations,A)],attempts=>[I|maps:get(attempts,A)]})
                end
            end;
        {0,Last}->border_attempt(I,Last,P,Now,Seed,A);
        {M,_} when M=<Now,map_get(available_capacity,A)=:=0->
            %% A full carrying capacity cannot admit a seedling. Mature stable
            %% interiors need no monthly job merely to rediscover that fact.
            %% Durable felling wakes this page's candidate mask; immature trees
            %% retain their maturation deadline through the branches above/below.
            A;
        {M,Last}->Due=max(M,Last+?MONTH),
            case Now>=Due of
                false->defer(I,Due,A);
                true->case length(maps:get(attempts,A))<2 of
                    false->defer(I,Now,A);
                    true->
                        Next=A#{trees=>put(Trees,I,M,Now),attempts=>[I|maps:get(attempts,A)]},
                        Target=target(I,Seed,Due),
                        defer(I,Now+?MONTH,establish(Target,I,Now,Due,P,Next))
                end
            end
    end.
border_attempt(I,Last,P,Now,_Seed,A)->
    X=I rem 32,Y=I div 32,B=maps:get(tree_borders,P,<<0:4096>>),
    Slots=[J||{Yes,J}<-[{Y=:=0,X},{X=:=31,32+Y},{Y=:=31,64+X},{X=:=0,96+Y}],Yes],
    Sources=[M||J<-Slots,<<M:32/little>><-[binary:part(B,J*4,4)],M>0,M<16#ffffffff],
    C=yonder_ecology:cell(maps:get(state,P),I),
    case Sources=:=[] orelse maps:get(available_capacity,A)=:=0 of
        true->A;
        false->Due=lists:max([lists:min(Sources),Last+?MONTH,maps:get(maintained,C)+?MONTH]),
            case Now>=Due andalso length(maps:get(attempts,A))<2 of
                false->defer(I,Due,A);
                true->Trees=yonder_ecology_trees:put(maps:get(trees,A),I,0,Now),
                    defer(I,Now+?MONTH,establish(I,I,Now,Due,P,A#{trees=>Trees,attempts=>[I|maps:get(attempts,A)]}))
            end
    end.

defer(I,Due,A)->A#{wake=>[I|maps:get(wake,A)],due=>earliest(Due,maps:get(due,A))}.
earliest(A,none)->A;
earliest(A,B)->min(A,B).
target(I,Seed,Due)->
    %% Bounded local dispersal; border parents are woken independently. The
    %% event time and generated seed make the choice stable across retries.
    {Dx,Dy}=element(1+erlang:phash2({Seed,I,Due},8),
        {{-1,-1},{0,-1},{1,-1},{-1,0},{1,0},{-1,1},{0,1},{1,1}}),
    X=I rem 32+Dx,Y=I div 32+Dy,
    case X>=0 andalso X<32 andalso Y>=0 andalso Y<32 of true->Y*32+X;false->none end.
establish(none,_,_,_,_,A)->A;
establish(_,_,_,_,_,#{capacity:=0}=A)->A;
establish(I,Parent,Now,Event,P,#{trees:=Trees,capacity:=N}=A)->
    C=yonder_ecology:cell(maps:get(state,P),I),Cover=maps:get(cover,C),
    Suitable=maps:get(use,C,0)=:=0 andalso (lists:member(Cover,[6,19,20,21]) orelse (Cover=:=8 andalso Now-maps:get(maintained,C)>=3*?MONTH))
        andalso binary:at(maps:get(baseline,P),I*8+6) band 1=/=0,
    {Occupied,_}=cell(Trees,I),
    %% The border attempt has already advanced its event word in Trees;
    %% maintenance eligibility uses the committed input, before that attempt.
    {_,Cleared}=cell(maps:get(trees,P),I),
    case Suitable andalso Occupied=:=0 andalso Now>=Cleared+?MONTH andalso
         not yonder_ecology:member(I,maps:get(protected,P)) andalso
         not yonder_ecology:member(I,maps:get(grazers,P,yonder_ecology:candidates())) of
        false->A;
        true->A#{trees=>put(Trees,I,Now+4*?MONTH,0),capacity=>N-1,available_capacity=>maps:get(available_capacity,A)-1,
            births=>[{I,Parent,Event}|maps:get(births,A)],wake=>[I|maps:get(wake,A)]}
    end.
row(Id,XY,B,Seed,Now)->row(Id,XY,B,Seed,Now,0).
row(Id,{X,Y},{I,Parent,Event},Seed,Now,Type)->
    Tx=X*32+I rem 32,Ty=Y*32+I div 32,
    Hash=erlang:phash2({Seed,X,Y,I,Parent,Event},65536),
    Tree=#{id=>Id,type=>Type,stage=>0,tile_x=>Tx,tile_y=>Ty,ox=>0.5,oy=>0.5,
        yaw=>Hash band 255,scale=>192+(Hash rem 64),quality=>25.0,damage=>0.0,
        natural=>true,planted_ms=>Now*60000},
    #{id=>Id,kind=>tree,owner_epoch=>1,container_id=>null,region_x=>Tx div 256,
        region_y=>Ty div 256,chunk_x=>X,chunk_y=>Y,payload_version=>1,
        payload=>term_to_binary(Tree,[deterministic])}.
