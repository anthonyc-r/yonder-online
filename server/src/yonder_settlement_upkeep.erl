-module(yonder_settlement_upkeep).
-export([period_ms/0,grace_ms/0,settle/3,tick/4,dissolve/4]).

period_ms()->30*86400000.
grace_ms()->7*86400000.

%% A purchased writ includes the first month from founding. Old settlements get
%% a full month on first adoption; they must never inherit retrospective debt.
settle(#{dissolved:=true}=S,Coins,_Now)->{S,Coins};
settle(S,Coins,Now)->
    Due=maps:get(upkeep_until,S,Now+period_ms()),
    {Next,Remaining}=renew(S#{upkeep_until=>Due},Coins,Now),
    {Next#{upkeep_balance=>lists:sum([yonder_civic_actions:coins(I)||I<-Remaining])},Remaining}.
renew(#{upkeep_until:=Due}=S,Coins,Now) when Now<Due->{S,Coins};
renew(#{upkeep_until:=Due}=S,Coins,Now)->
    %% Late deposits cannot retroactively rescue an already expired claim.
    case debit(Coins,Due+grace_ms(),[]) of
        none->{S#{dissolved=>Now>=Due+grace_ms()},Coins};
        Rest->renew(S#{upkeep_until=>Due+period_ms(),dissolved=>false},Rest,Now)
    end.
debit([],_,_)->none;
debit([I|Rest],Deadline,Before)->
    N=yonder_civic_actions:coins(I),
    case N>0 andalso maps:get(fund,I,normal)=:=normal andalso maps:get(upkeep_deposited_at,I,0)=<Deadline of
        false->debit(Rest,Deadline,[I|Before]);
        true->lists:reverse(Before)++case N of 1->Rest;_->[I#{coins=>N-1,weight=>(N-1)*yonder_civic:cfg(coin_kg)}|Rest] end
    end.

tick(C,W,S,Now)->
    Marker=maps:get(marker,S,maps:get(id,S)),
    %% Player deposits hold the token and then request the civic lock. Never
    %% block behind those rows while holding the civic lock in background work.
    nowait(C,W,[Marker]),
    case yonder_pg:execute(C,{get_entity,W,Marker}) of
        {ok,#{deleted:=false}=Row}->
            {ok,Rows}=yonder_pg:execute(C,{container_page,W,Marker,maps:get(revision,Row),0,61}),
            case length(Rows)=<60 of true->ok;false->throw(upkeep_container_budget) end,
            Coins0=[begin #{item:=I}=binary_to_term(maps:get(payload,R),[safe]),I#{id=>maps:get(id,R)} end||R<-Rows],
            Coins=yonder_transfer_pg:ordered_contents(maps:get(payload,Row),Coins0),
            {Next,Remaining}=settle(S,Coins,Now),
            case Coins=:=Remaining of true->ok;false->
                nowait(C,W,[maps:get(id,R)||R<-Rows]),
                Index=maps:from_list([{maps:get(id,I),I}||I<-Remaining]),
                Writes=lists:filtermap(fun(R)->Id=maps:get(id,R),case maps:find(Id,Index) of
                    error->{true,{delete,Id}};
                    {ok,I}->Payload=yonder_transfer_pg:item_payload(I),case Payload=:=maps:get(payload,R) of true->false;false->{true,{put,R#{payload=>Payload}}} end
                end end,Rows),
                #{item:=Token}=binary_to_term(maps:get(payload,Row),[safe]),
                TokenRow=Row#{payload=>yonder_transfer_pg:item_payload(Token#{id=>Marker,contents=>Remaining})},
                Changes=yonder_pg:animal_apply(C,W,0,[yonder_animal_pg:lock(R)||R<-[Row|Rows]],[{put,TokenRow}|Writes]),
                _=yonder_animal_pg:publish(C,W,Changes)
            end,Next;
        _->element(1,settle(S,[],Now))
    end.
nowait(_,_,[])->ok;
nowait(C,W,Ids)->
    case epgsql:equery(C,"SELECT id FROM yonder_entities WHERE world_id=$1 AND id=ANY($2::bigint[]) ORDER BY id FOR UPDATE NOWAIT",[W,Ids]) of
        {ok,_,_}->ok;_->throw(revision_conflict)
    end.

dissolve(C,W,S,Now)->
    Sid=maps:get(id,S),
    [yonder_civic_pg:save(C,W,P#{parent=>0,joined=>Now})||P<-yonder_civic_pg:children(C,W,person,Sid)],
    Refuges=yonder_civic_pg:children(C,W,refuge,Sid),
    [yonder_civic_pg:save(C,W,R#{parent=>0,due=>Now})||R<-Refuges],
    [begin Retired=yonder_civic_guard_pg:revoke(C,W,T,Now),
        Released=case lists:any(fun(R)->maps:get(id,R)=:=maps:get(refuge,T,0) end,Refuges) of
            true->Retired#{parent=>0,active=>true,repaired=>Now};false->Retired#{active=>false} end,
        yonder_civic_pg:save(C,W,Released#{due=>Now})
    end||T<-yonder_civic_pg:children(C,W,tower,Sid)],
    case yonder_civic_pg:get(C,W,kingdom,maps:get(parent,S,0)) of none->ok;K->yonder_civic_pg:save(C,W,K#{due=>Now}) end,
    Gone=(yonder_civic_guard_pg:revoke(C,W,S,Now))#{dissolved=>true,dissolved_at=>min(Now,maps:get(upkeep_until,S,Now)+grace_ms()),active=>false,parent=>0,leader=>0,population=>0,due=>9223372036854775807},
    yonder_civic_pg:save(C,W,Gone),
    yonder_civic_pg:event(C,W,0,term_to_binary({upkeep_dissolution,Sid}),Sid,settlement_dissolved,0,#{at=>Now}),Gone.
