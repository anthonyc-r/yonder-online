-module(yonder_decay).
-export([claims/1,elapsed/3,elapsed_at/3,age/4,structures/2,structural/1,quality_factor/1]).

%% Claim history survives dissolution, so lazy/offline aging splits elapsed
%% time at founding and dissolution instead of applying today's rate backwards.
claims(#{tile_x:=X,tile_y:=Y}=I)->claims({X+maps:get(ox,I,0.5),Y+maps:get(oy,I,0.5)});
claims({X,Y})->[S||S<-yonder_civic_service:near(settlement,{X,Y},0),yonder_civic:inside(S,X,Y)];
claims(_)->[].
elapsed_at(Pos,From,To)->elapsed(claims(Pos),From,To).
elapsed(_,From,To) when To=<From->0;
elapsed(Claims,From,To)->
    Spans=lists:sort([{max(From,maps:get(created,S,From)),min(To,ends(S,To))}||S<-Claims]),
    Protected=covered(Spans,From,0),
    (To-From)-Protected*0.75.
ends(#{dissolved:=true}=S,To)->maps:get(dissolved_at,S,maps:get(upkeep_until,S,To)+yonder_settlement_upkeep:grace_ms());
ends(_,To)->To.
covered([],_,N)->N;
covered([{A,B}|Rest],End,N) when B>A,B>End->covered(Rest,B,N+B-max(A,End));
covered([_|Rest],End,N)->covered(Rest,End,N).

%% Retain sub-point damage across frequent settlement. Visible integer rounding
%% must not make items immortal. External damage/repair invalidates the residue.
age(I,Now,_T,carried)->
    I#{last_decay_ms=>max(yonder_item:last_decay_ms(I),Now)};
age(I,Now,T,Claims)->
    Last=maps:get(last_decay_ms,I,Now),D=yonder_item:damage(I),
    Exact=case maps:get(decay_state,I,none) of {D,V}->V;_->D*1.0 end,
    Type=yonder_item:intended_type(I),
    Primitive=yonder_primitive:is_type(Type) orelse yonder_trap:primitive(Type) orelse Type=:=trap_pit_site,
    %% Settlement upkeep cannot turn cheap temporary camps into permanent clutter.
    Protection=case Primitive of true->[];false->Claims end,
    Epoch=case Primitive of true->0;false->persistent_term:get({?MODULE,quality_epoch},infinity) end,
    Dt=case Last>0 of
        false->0;
        true when Epoch=:=infinity->elapsed(Protection,Last,Now);
        true->elapsed(Protection,Last,min(Now,Epoch))+
            elapsed(Protection,max(Last,Epoch),Now)/quality_factor(yonder_primitive:quality(Type,maps:get(quality,I,50.0))) end,
    case T>0 andalso Dt>0 of
        false->I#{last_decay_ms=>max(Last,Now)};
        true->A=math:exp(3.0)-1.0,U=math:log(1.0+max(0.0,min(100.0,Exact))/100*A)/3,
            Value=min(100.0,100*(math:exp(3*min(1.0,U+Dt/T))-1)/A),
            Visible=min(100,round(Value)),
            I#{damage=>Visible,decay_state=>{Visible,Value},last_decay_ms=>Now}
    end.

%% Civic facilities retain their separate upkeep/repair mechanics. Player-built
%% walls and house sections use their item type's ordinary decay lifetime.
structural(#{civic:=_})->false;
structural(#{type:=building_plan})->true;
structural(#{construction:=_})->true;
structural(_)->false.
structures(I,Now)->
    case structural(I) of false->I;true->structure(I,Now) end.
structure(#{type:=building_plan}=I,Now)->
    Sections=maps:map(fun(E,S)->N=section(S,edge_position(E),Now),case yonder_item:damage(N)>=100 of
        true->yonder_expansion:collapsed_section(N);false->N end end,maps:get(sections,I,#{})),
    Roofs=maps:filtermap(fun({X,Y},S)->N=section(S,{X+0.5,Y+0.5},Now),case yonder_item:damage(N)>=100 of true->false;false->{true,N} end end,maps:get(roofs,I,#{})),
    Next=I#{sections=>Sections,roofs=>Roofs},
    case yonder_primitive:empty_house(Next) of true->Next#{damage=>100};false->Next end;
structure(#{construction:=S}=I,Now)->
    Pos=case maps:find(edge,I) of {ok,E}->edge_position(E);error->I end,
    N=section(S,Pos,Now),
    case yonder_item:damage(N)>=100 of true->I#{construction=>N,damage=>100};false->I#{construction=>N} end.
section(#{type:=boundary_frame}=S,_,_)->S;
section(S,Pos,Now)->age(S,Now,yonder_item:decay_ms(maps:get(type,S)),claims(Pos)).
edge_position({h,X,Y})->{X+0.5,Y};
edge_position({v,X,Y})->{X,Y+0.5}.

quality_factor(Q)->0.25+1.5*max(1.0,min(100.0,Q))/100.
