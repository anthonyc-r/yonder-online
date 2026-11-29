-module(yonder_civic_context_pg).
-export([validate/7,announcement/5,guard_settlement/5]).

%% The planner proves physical reach and locks the actor, activated item and
%% anchor. Recheck political links here because offices, capitals and control
%% can change between opening a context form and committing its action.
validate(_C,_W,_A,_Op,_Target,_Arg,#{context_action:=_}=Assets) when not is_map_key(anchor,Assets)->throw(civic_anchor_required);
validate(C,W,A,Op,Target,Arg,#{context_action:=Action,anchor:=Anchor}=Assets)->
    ensure(Op=:=operation(Action),invalid_civic_context),
    P=yonder_civic_pg:person(C,W,A,maps:get(now,Assets)),
    validate_anchor(C,W,A,P,Anchor),
    Sid=maps:get(settlement,Anchor,0),
    case Action of
        2205->ensure(Target=:=Sid,wrong_settlement_token);
        Act when Act=:=2206;Act=:=2210;Act=:=2238;Act=:=2229->
            S=required(C,W,settlement,Sid),ensure(maps:get(parent,P)=:=Sid andalso maps:get(leader,S)=:=A,settlement_leader_required);
        2209->S=required(C,W,settlement,Sid),K=required(C,W,kingdom,Target),
            ensure(maps:get(capital,K)=:=Sid andalso maps:get(parent,S)=:=Target,capital_changed),
            ensure(maps:get(presented_settlement,Assets)=:=maps:get(parent,P),membership_changed),
            require_writ(C,W,A,maps:get(context_tool,Assets),maps:get(parent,P));
        Act when Act=:=2211;Act=:=2212;Act=:=2227;Act=:=2228->
            S=required(C,W,settlement,Sid),K=required(C,W,kingdom,Target),
            ensure(maps:get(capital,K)=:=Sid andalso maps:get(parent,S)=:=Target,capital_changed);
        2233->ensure(maps:get(settlement,Assets)=:=maps:get(parent,P),membership_changed),
            require_writ(C,W,A,maps:get(context_tool,Assets),maps:get(parent,P));
        2232->S=required(C,W,settlement,Target),
            ensure(maps:get(parent,P)=:=Target andalso floor(maps:get(x,S))=:=maps:get(x,Anchor)
                andalso floor(maps:get(y,S))=:=maps:get(y,Anchor),original_token_site_required);
        2214->ensure(Arg=:=maps:get(context_tool,Assets),activated_goods_changed);
        _->ok
    end,ok;
%% Internal plans and migration fixtures retain their existing command API;
%% the network only exposes contextual mutations.
validate(_,_,_,_,_,_,_)->ok.

operation(2238)->8;operation(2239)->20;operation(2240)->29;
operation(A)->A-2200.
validate_anchor(C,W,A,P,#{kind:=inventory,id:=Id,settlement:=Sid})->
    require_writ(C,W,A,Id,Sid),ensure(maps:get(parent,P)=:=Sid,membership_changed);
validate_anchor(_C,_W,A,_P,#{kind:=self,id:=Id})->ensure(A=:=Id,not_your_character);
validate_anchor(_C,_W,_A,_P,#{kind:=tile})->ok;
validate_anchor(C,W,_A,_P,#{kind:=Kind,id:=Id,x:=X,y:=Y}=Anchor)->
    I=ground(C,W,Id),ensure(maps:get(tile_x,I)=:=X andalso maps:get(tile_y,I)=:=Y,civic_site_moved),
    case Kind of
        token->S=required(C,W,settlement,maps:get(settlement,Anchor)),
            ensure(maps:get(type,I)=:=settlement_marker andalso maps:get(marker,S,maps:get(id,S))=:=Id
                andalso not maps:get(dissolved,S,false),settlement_token_changed);
        facility->case maps:get(record_kind,Anchor) of
            trader->ensure(maps:get(type,I)=:=settlement_trader,invalid_trader);
            RecordKind->R=required(C,W,RecordKind,Id),
                ensure(maps:get(parent,R,0)=:=maps:get(settlement,Anchor,0),facility_allegiance_changed)
            end;
        refuge->R=required(C,W,refuge,Id),ensure(maps:get(parent,R,0)=:=maps:get(settlement,Anchor),refuge_control_changed)
    end.
require_writ(C,W,A,Id,Sid)->
    I=held(C,W,A,Id),ensure(maps:get(type,I)=:=settlement_writ andalso
        maps:get(settlement,maps:get(civic,I,#{}),0)=:=Sid andalso Sid>0,matching_writ_required).
required(C,W,K,Id)->yonder_civic_pg:required(C,W,K,Id).
ground(C,W,Id)->
    case yonder_pg:execute(C,{get_entity,W,Id}) of
        {ok,#{deleted:=false,container_id:=null,payload:=B}}->#{item:=I}=yonder_expansion_storage:decode(B),I;
        _->throw(civic_site_missing) end.
held(C,W,A,Id)->
    case yonder_pg:execute(C,{get_entity,W,Id}) of
        {ok,#{deleted:=false,container_id:=A,payload:=B}}->#{item:=I}=yonder_expansion_storage:decode(B),I;
        _->throw(civic_item_missing) end.

announcement(C,W,A,Text,#{announcement_document:=Id,announcement_revision:=Revision})->
    I=held(C,W,A,Id),ensure(maps:get(type,I)=:=paper,written_paper_required),
    D=maps:get(document,I),ensure(maps:get(revision,D,1)=:=Revision,announcement_changed),
    {ok,Page}=yonder_documents_pg:read(C,W,Id,1),
    ensure(maps:get(revision,Page)=:=Revision,announcement_changed),
    Canonical=maps:get(text,Page),ensure(Text=:=<<>> andalso byte_size(Canonical)>0 andalso byte_size(Canonical)=<192,announcement_too_long),
    {Readable,_}=yonder_documents:read(Page,maps:get(characters,D),yonder_item:damage(I),A),
    ensure(Readable=:=Canonical,announcement_not_readable),Canonical;
announcement(_,_,_,Text,_)->Text.

guard_settlement(C,W,Actor,Target,#{settlement:=Sid,anchor:=Anchor})->
    S=required(C,W,settlement,Sid),P=yonder_civic_pg:person(C,W,Actor,0),
    ensure(maps:get(parent,P)=:=Sid,guard_membership_required),
    case maps:get(kind,Anchor) of
        token->ensure(maps:get(marker,S,maps:get(id,S))=:=Target,settlement_token_changed);
        refuge->R=required(C,W,refuge,Target),
            ensure(maps:get(parent,R)=:=Sid andalso maps:get(id,maps:get(guard_post,S,#{}),0)=:=Target,guard_post_changed)
    end,S;
guard_settlement(C,W,_Actor,Target,_)->
    M=required(C,W,market,Target),ensure(maps:get(active,M,true),unfinished_facility),required(C,W,settlement,maps:get(parent,M)).
ensure(true,_)->ok;ensure(false,E)->throw(E).
