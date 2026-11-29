-module(yonder_civic_refuge_pg).
-export([bootstrap/3,tick/4,local_world/4,spawn/3]).

-define(NO_SITE, <<"No clear full or compact refuge site: configure starter_refuge = {X,Y}">>).

bootstrap(C,W,Now)->
    {ok,_,Rows}=epgsql:equery(C,"SELECT site_id,error FROM yonder_civic_refuges WHERE world_id=$1",[W]),
    Config=application:get_env(yonder,starter_refuge,auto),
    case {Rows,Config} of
      {_,disabled}->ok;
      {[{Id,_}],_} when is_integer(Id)->
        Existing=yonder_civic_pg:required(C,W,refuge,Id),
        case yonder_simulation_interest:active(W,floor(maps:get(x,Existing)/32),floor(maps:get(y,Existing)/32)) of
          true->ensure_trader(C,W,Existing,Now);false->ok end;
      {[{null,?NO_SITE}],auto}->ok;
      _->
        {ok,_,[{Width,Height,Sx,Sy}]}=epgsql:equery(C,"SELECT w.width,w.height,i.spawn_x,i.spawn_y FROM yonder_worlds w JOIN yonder_world_imports i ON i.world_id=w.id WHERE w.id=$1",[W]),
        Candidates=case Config of {X,Y}->[{floor(X),floor(Y)}];auto->
          [{floor(Sx)+Dx,floor(Sy)+Dy}||R<-[0,32,64,96],{Dx,Dy}<-case R of 0->[{0,0}];_->[{R,0},{-R,0},{0,R},{0,-R},{R,R},{R,-R},{-R,R},{-R,-R}] end] end,
        CompactCandidates=case Config of {_,_}->Candidates;auto->
          [{floor(Sx)+Dx,floor(Sy)+Dy}||{_,Dx,Dy}<-lists:sort([{Dx*Dx+Dy*Dy,Dx,Dy}||Dx<-lists:seq(-96,96,8),Dy<-lists:seq(-96,96,8)])] end,
        Site=case find_site(C,W,Candidates,Width,Height,16) of
          none->find_site(C,W,CompactCandidates,Width,Height,8);Full->Full end,
        case Site of
          none->{ok,_}=epgsql:equery(C,"INSERT INTO yonder_civic_refuges(world_id,error) VALUES($1,$2) ON CONFLICT(world_id) DO UPDATE SET error=EXCLUDED.error",[W,?NO_SITE]),
            logger:warning("No valid full or compact starter refuge footprint; configure starter_refuge coordinates"),ok;
          {X0,Y0,Radius}->
            %% Only the chosen clear footprint becomes a real visited area.
            %% Its ecology pages must exist before construction protection and
            %% guard occupancy hooks run; rejected candidates remain virtual.
            Keys=[{Cx,Cy}||Cx<-lists:seq((X0-Radius) div 32,(X0+Radius) div 32),
                Cy<-lists:seq((Y0-Radius) div 32,(Y0+Radius) div 32)],
            ok=yonder_world_baseline:ensure_many(C,W,Keys),create(C,W,X0,Y0,Radius,Now)
        end
    end.
find_site(_,_,[],_,_,_)->none;
find_site(C,W,[{X,Y}|Rest],Width,Height,Radius)->
    In=X>=Radius andalso Y>=Radius andalso X+Radius<Width andalso Y+Radius<Height,
    Clear=In andalso yonder_civic_pg:near(C,W,settlement,{X,Y},Radius+5)=:=[] andalso yonder_civic_pg:near(C,W,tower,{X,Y},Radius)=:=[],
    Good=Clear andalso begin V=local_world(C,W,{X,Y},Radius),
      Occupied=lists:any(fun(I)->inside(maps:get(tile_x,I,-100),maps:get(tile_y,I,-100),X,Y,Radius) end,maps:values(maps:get(items,V))),
      Blocked=lists:any(fun({_,Tx,Ty})->inside(Tx,Ty,X,Y,Radius) end,maps:keys(maps:get(walls,V))),
      not Occupied andalso not Blocked andalso
      lists:all(fun({Tx,Ty})->Hs=[yonder_map:corner_height(maps:get({Cx,Cy},maps:get(corners,V)))||Cx<-[Tx,Tx+1],Cy<-[Ty,Ty+1]],
        lists:min(Hs)>=yonder_map:water_height() andalso lists:max(Hs)-lists:min(Hs)=<20 end,
        [{Tx,Ty}||Tx<-lists:seq(X-Radius+1,X+Radius-1),Ty<-lists:seq(Y-Radius+1,Y+Radius-1)]) end,
    case Good of true->{X,Y,Radius};false->find_site(C,W,Rest,Width,Height,Radius) end.
inside(Tx,Ty,X,Y,Radius)->abs(Tx-X)=<Radius andalso abs(Ty-Y)=<Radius.
new_id(C,Kind)->{ok,_,[{N}]}=epgsql:equery(C,"SELECT nextval('yonder_entity_sequence')",[]),yonder_identity:entity(Kind,N).
create(C,W,X,Y,Radius,Now)->
    TowerOffsets=case Radius of 16->[{-10,-10},{10,-10},{-10,10},{10,10}];8->[] end,
    Id=new_id(C,item),
    Fort=#{kind=>refuge,id=>Id,parent=>0,refuge=>Id,name=><<"Starter refuge">>,x=>X,y=>Y,radius=>16,
      spawn_x=>X+4.0,spawn_y=>Y*1.0,quality=>80.0,health=>100.0,active=>true,guards=>[],created=>Now,repaired=>Now,due=>Now+60000},
    Towers=[#{kind=>tower,id=>new_id(C,item),parent=>0,refuge=>Id,name=><<"Refuge watchtower">>,x=>X+Dx,y=>Y+Dy,radius=>40,
      quality=>40.0,health=>100.0,active=>true,guards=>[],created=>Now,repaired=>Now,due=>Now+60000}||{Dx,Dy}<-TowerOffsets],
    Homes=[Fort|Towers],
    Buildings=[(yonder_item:new(maps:get(id,H),watchtower,maps:get(quality,H)))#{fixed=>true,tile_x=>maps:get(x,H),tile_y=>maps:get(y,H),ox=>0.5,oy=>0.5,last_decay_ms=>Now,civic=>#{refuge=>Id}}||H<-Homes],
    Edges=case Radius of 8->[];16->[{h,Tx,Ty}||Tx<-lists:seq(X-14,X+13),Ty<-[Y-14,Y+14],abs(Tx-X)>1]++
      [{v,Tx,Ty}||Ty<-lists:seq(Y-14,Y+13),Tx<-[X-14,X+14],abs(Ty-Y)>1] end,
    Walls=[(yonder_item:new(new_id(C,item),stone_wall,80.0))#{fixed=>true,tile_x=>Tx,tile_y=>Ty,ox=>0.5,oy=>0.5,edge=>E,slot=>{edge,E},last_decay_ms=>Now,
      construction=>#{type=>stone_wall,progress=>10,required=>10,quality=>80.0,damage=>0},civic=>#{refuge=>Id}}||E={_,Tx,Ty}<-Edges],
    All=Buildings++Walls,
    Changed=yonder_pg:animal_apply(C,W,0,[{maps:get(id,I),0,0}||I<-All],[{put,yonder_animal_pg:row(I)}||I<-All]),
    _=yonder_animal_pg:publish(C,W,Changed),
    [begin Guards=[yonder_civic_guard_pg:spawn_guard(C,W,H,N,Now)||N<-lists:seq(1,yonder_civic:guard_capacity(H))],
      yonder_civic_pg:save(C,W,H#{guards=>Guards,guard_due=>Now+60000}) end||H<-Homes],
    yonder_civic_pg:save(C,W,Fort#{guards=>maps:get(guards,yonder_civic_pg:get(C,W,refuge,Id)),
      towers=>[maps:get(id,T)||T<-Towers],walls=>Walls,guard_due=>Now+60000}),
    {ok,_}=epgsql:equery(C,"INSERT INTO yonder_civic_refuges(world_id,site_id) VALUES($1,$2) ON CONFLICT(world_id) DO UPDATE SET site_id=EXCLUDED.site_id,error=NULL",[W,Id]),ensure_trader(C,W,yonder_civic_pg:required(C,W,refuge,Id),Now).
ensure_trader(C,W,R,Now)->
    Existing=maps:get(trader,R,0),
    case yonder_pg:execute(C,{get_entity,W,Existing}) of
        {ok,#{deleted:=false}}->ok;
        _->
            X=floor(maps:get(x,R)),Y=floor(maps:get(y,R)),
            V=local_world(C,W,{X,Y},12),
            Candidates=[{X+Dx,Y+Dy}||{Dx,Dy}<-[{6,2},{6,-2},{-6,2},{-6,-2},{2,6},{-2,6}]],
            Free=[{Tx,Ty}||{Tx,Ty}<-Candidates,
                yonder_map:height_at(maps:get(corners,V),Tx+0.5,Ty+0.5,maps:get(width,V),maps:get(height,V))>=0,
                lists:all(fun(I)->abs(maps:get(tile_x,I,-100)-Tx)>1 orelse abs(maps:get(tile_y,I,-100)-Ty)>1 end,maps:values(maps:get(items,V)))],
            case Free of []->logger:warning("No free trader site in starter refuge ~p",[maps:get(id,R)]);
                [{Tx,Ty}|_]->
                    Id=new_id(C,item),I=(yonder_item:new(Id,settlement_trader,100.0))#{fixed=>true,tile_x=>Tx,tile_y=>Ty,ox=>0.5,oy=>0.5,last_decay_ms=>Now,civic=>#{refuge=>maps:get(id,R)}},
                    Changes=yonder_pg:animal_apply(C,W,0,[{Id,0,0}],[{put,yonder_animal_pg:row(I)}]),
                    _=yonder_animal_pg:publish(C,W,Changes),yonder_civic_pg:save(C,W,R#{trader=>Id})
            end
    end.
tick(C,W,R,Now)->
    H=yonder_civic_guard_pg:garrison(C,W,R,Now,true),
    case {maps:get(parent,R),maps:get(parent,H)} of
      {0,Sid} when Sid>0->
        [begin T=yonder_civic_pg:required(C,W,tower,Id),case maps:get(parent,T) of
          0->yonder_civic_pg:save(C,W,T#{parent=>Sid,due=>Now,repaired=>Now}),ordinary_guards(C,W,T#{parent=>Sid});
          _->ok end end||Id<-maps:get(towers,R,[])];
      {0,0}->repair(C,W,H,Now);
      _->ok end.
ordinary_guards(C,W,H)->[begin A=maps:get(animal,I),Scale=maps:get(defence_scale,A,1.0),
    yonder_civic_guard_pg:save_item(C,W,Row,I#{animal=>A#{defence_scale=>1.0,health=>maps:get(health,A)/Scale,home_settlement=>maps:get(parent,H)}})
    end||{Row,I}<-yonder_civic_guard_pg:entities(C,W,maps:get(guards,H,[]))],ok.
repair(C,W,R,Now)->
    case yonder_simulation_interest:active(W,floor(maps:get(x,R)/32),floor(maps:get(y,R)/32)) of
        false->ok;
        true->repair_active(C,W,R,Now)
    end.
repair_active(C,W,R,Now)->
    Ts=[yonder_civic_pg:required(C,W,tower,Id)||Id<-maps:get(towers,R,[])],
    Neutral=[R|[T||T<-Ts,maps:get(parent,T)=:=0]],
    Quiet=lists:all(fun(H)->Now-maps:get(last_alarm,H,maps:get(created,H))>=1800000 andalso maps:get(captor,H,0)=:=0 end,Neutral),
    case Quiet of false->ok;true->
      [begin Id=maps:get(id,H),case yonder_civic_guard_pg:entities(C,W,[Id]) of
        [{Row,I}]->case yonder_item:damage(I)>0 of true->yonder_civic_guard_pg:save_item(C,W,Row,I#{damage=>0});false->ok end;_->ok end,
        yonder_civic_pg:save(C,W,H#{active=>true,health=>100.0,repaired=>Now}) end||H<-Neutral],
      Walls=[repair_wall(C,W,I)||I<-maps:get(walls,R,[])],
      Fresh=yonder_civic_pg:required(C,W,refuge,maps:get(id,R)),yonder_civic_pg:save(C,W,Fresh#{walls=>Walls}) end.
repair_wall(C,W,Original)->
    Id=maps:get(id,Original),case yonder_pg:execute(C,{get_entity,W,Id}) of
      {ok,#{deleted:=false}=Row}->#{item:=I}=binary_to_term(maps:get(payload,Row),[safe]),
        case maps:get(damage,maps:get(construction,I,#{}),0)>0 of true->yonder_civic_guard_pg:save_item(C,W,Row,Original);false->ok end,Original;
      {ok,_Row}->
        %% Respect later player construction on a broken wall's footprint.
        E=maps:get(edge,Original),V=local_world(C,W,{maps:get(tile_x,Original),maps:get(tile_y,Original)},1),
        case maps:is_key(E,maps:merge(maps:get(walls,V),maps:get(expansion_walls,V))) of
          false->New=Original#{id=>new_id(C,item)},Changed=yonder_pg:animal_apply(C,W,0,[{maps:get(id,New),0,0}],[{put,yonder_animal_pg:row(New)}]),
            _=yonder_animal_pg:publish(C,W,Changed),New;
          true->Original end;
      _->Original end.

%% Bounded, authoritative collision view for unobserved guard travel and refuge
%% preflight. Chunk share locks hold terrain and structural barriers stable.
local_world(C,W,{X,Y},Radius)->
    {ok,_,[{Width,Height}]}=epgsql:equery(C,"SELECT width,height FROM yonder_worlds WHERE id=$1",[W]),
    Chunks=[{Cx,Cy}||Cx<-lists:seq(max(0,floor((X-Radius)/32)),min((Width-1) div 32,floor((X+Radius)/32))),
      Cy<-lists:seq(max(0,floor((Y-Radius)/32)),min((Height-1) div 32,floor((Y+Radius)/32)))],
    Corners=lists:foldl(fun({Cx,Cy},Acc)->{ok,T}=yonder_pg_terrain:get(C,W,Cx,Cy),
      Bin=yonder_terrain:packed(T),CW=maps:get(width,T),
      maps:merge(Acc,maps:from_list([begin <<H:32/little-signed,M:8,Rock:32/little-signed>>=binary:part(Bin,N*9,9),
        {{Cx*32+N rem CW,Cy*32+N div CW},{H,yonder:material_from_id(M),Rock}} end||N<-lists:seq(0,byte_size(Bin) div 9-1)])) end,#{},Chunks),
    Ids=lists:usort(lists:append([begin Page=yonder_pg_objects:page(C,W,Cx,Cy,surface,any,0,2048,8388608),
      case maps:get(more,Page) of true->throw(civic_collision_budget);false->maps:get(ids,Page) end end||{Cx,Cy}<-Chunks])),
    %% IDs have already passed each chunk's row/byte budget under its share
    %% lock. Fetch that bounded set together: a forest otherwise costs one
    %% database round trip per tree for every candidate refuge footprint.
    {ok,_,Bodies}=epgsql:equery(C,"SELECT id,payload FROM yonder_entities WHERE world_id=$1 AND id=ANY($2::bigint[]) ORDER BY id",[W,Ids]),
    {Items,Walls}=lists:foldl(fun({Id,Payload},{Is,Ws})->Body=binary_to_term(Payload,[safe]),
      case Body of #{item:=I}->{Is#{Id=>I#{id=>Id}},Ws};#{edge:=E,type:=T,quality:=Q}->{Is,Ws#{E=>{T,Q}}};
        #{tile_x:=Tx,tile_y:=Ty}->{Is#{Id=>#{id=>Id,tile_x=>Tx,tile_y=>Ty}},Ws};_->{Is,Ws} end end,{#{},#{}},Bodies),
    AllItems=maps:merge(Items,yonder_world_baseline:unvisited_trees(C,W,Chunks)),
    Expansion=yonder_expansion:blocked_edges(AllItems),
    #{width=>Width,height=>Height,corners=>Corners,items=>AllItems,walls=>Walls,expansion_walls=>Expansion,trees=>#{},players=>#{}}.

spawn(C,W,Default)->
    {ok,_,Rows}=epgsql:equery(C,"SELECT r.payload FROM yonder_civic_refuges f JOIN yonder_civic_records r ON r.world_id=f.world_id AND r.kind=10 AND r.id=f.site_id WHERE f.world_id=$1",[W]),
    case Rows of [{B}]->R=binary_to_term(B,[safe]),{maps:get(spawn_x,R,maps:get(x,R)+4.0)*1.0,maps:get(spawn_y,R,maps:get(y,R))*1.0};_->Default end.
