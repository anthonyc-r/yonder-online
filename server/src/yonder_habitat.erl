-module(yonder_habitat).
-export([surface/3,forage/2,forageable/1,recovery/1,attach/5,harvest/3,environment/1,environment_cell/2,spring/3,geology/2,managed/2]).
-export([regional_forage/3]).
-define(DAY,1440).

%% The same resident surface byte used by footing; no ecology advancement or IO.
surface(W,X,Y)->
    C=maps:get(corners,W),Physical=yonder_map:face_material(C,X,Y),
    case Physical of
        rock->rock;limestone_outcrop->limestone_outcrop;slate_outcrop->slate_outcrop;
        _->Key={X div 32,Y div 32},Index=(Y rem 32)*32+X rem 32,
            case maps:get(field_action,W,none) of
                #{chunk:=Key,index:=Index,cell:=#{cover:=Cover}}->yonder:material_from_id(Cover);
                _->case yonder_ecology_cache:peek(Key) of
                    {_,S}->yonder:material_from_id(binary:at(S,Index) band 31);
                    _->Physical end
            end
    end.
forageable(T)->lists:member(T,[forest_floor,reed_beds,wildflower_meadow,heather_moor,
    gravel,mudflat,salt_crust,spring_ground,scree,fertile_silt,mossy_ground,tundra,desert,rainforest]).
recovery(reed_beds)->7*?DAY;
recovery(heather_moor)->7*?DAY;
recovery(_)->?DAY.
forage(T,N) when N>=1,N=<100 ->
    case T of
        tundra->choose(N,[cloudberries,moss,stick,fibre]);
        desert->choose(N,[dates,palm_fibre,rock,stick]);
        rainforest->choose(N,[tropical_fruit,kapok_fibre,vines,stick]);
        forest_floor->choose(N,[mushroom,pine_nuts,stick,leaf_mould,fibre]);
        reed_beds->choose(N,[reeds,reeds,reeds,reed_rhizome]);
        wildflower_meadow->choose(N,[flower,culinary_herbs,garden_seed,woad,weld,madder,fibre]);
        heather_moor->choose(N,[heather,heather,heather,heather_cutting]);
        gravel->choose(N,[rock,flint]);
        mudflat->choose(N,[worms,shellfish]);
        salt_crust->salt;
        spring_ground->choose(N,[moss,culinary_herbs]);
        scree->rock;
        fertile_silt->choose(N,[wheat_seed,barley_seed,flax_seed,hemp_seed]);
        mossy_ground->choose(N,[mushroom,moss]);
        _->empty
    end.
choose(N,List)->lists:nth(1+(N-1) rem length(List),List).
regional_forage(T,X,Y) when T=:=woad;T=:=weld;T=:=madder->
    lists:nth(1+erlang:phash2({X div 128,Y div 128},3),[woad,weld,madder]);
regional_forage(T,_,_)->T.

%% No preflight full-page read. The foreground transaction resolves only this
%% tile under the same locks/revision fence as succession, with the item output.
attach(Plan,X,Y,Surface,NowMs)->
    case managed(X,Y) of
        false->Plan;
        true->Now=NowMs div 60000,I=(Y rem 32)*32+X rem 32,
            Plan#{ecology=>[{X div 32,Y div 32,{harvest,I,yonder:material_id(Surface)},[],Now,Now+recovery(Surface)}]}
    end.
harvest(#{use:=Use},_,_) when Use>0->throw(habitat_changed);
%% Exposed physical rock takes precedence over ecological cover. Loose-stone
%% gathering shares the durable recovery clock without cutting the cover or
%% depleting soil fertility beneath that rock.
harvest(#{harvest_due:=Due}=Cell,4,Now) when Due=<Now->
    Cell#{harvest_due=>Now+?DAY,maintained=>Now};
harvest(_,4,_)->throw(habitat_exhausted);
harvest(#{cover:=Cover,harvest_due:=Due}=Cell,Cover,Now) when Due=<Now ->
    Surface=yonder:material_from_id(Cover),
    Cell#{harvest_due=>Now+recovery(Surface),maintained=>Now,
          density=>case Cover of 7->0;9->0;_->maps:get(density,Cell) end,
          fertility=>max(-255,maps:get(fertility,Cell)-2)};
harvest(#{cover:=Cover},Cover,_)->throw(habitat_exhausted);
harvest(_,_,_)->throw(habitat_changed).

%% One immutable byte per tile for gameplay that only needs substrate/geology/springs.
%% Climate/fertility remain in storage for bounded action/background evaluations.
environment(Baseline) when byte_size(Baseline)=:=8192 ->
 << <<(Sub bor ((case Geo of 12->1;13->2;_->0 end) bsl 3) bor ((Flags band 2) bsl 4))>>
    || <<Sub,Geo,_Moisture,_Drainage,_Salt,_Suit,Flags,_Fertility>><=Baseline >>.
environment_cell(Bin,I)->
 Flags=binary:at(Bin,I),
 #{substrate=>yonder:material_from_id(Flags band 7),
   geology=>element(1+((Flags bsr 3) band 3),{rock,limestone_outcrop,slate_outcrop,rock}),
   spring=>Flags band 32=/=0}.
spring(_W,X,Y)->case yonder_ecology_cache:environment(X,Y) of #{spring:=B}->B;_->false end.
geology(X,Y)->case yonder_ecology_cache:environment(X,Y) of #{geology:=T}->T;_->rock end.

managed(X,Y)->Key={X div 32,Y div 32},case yonder_ecology_cache:peek(Key) of
    none->false;pending->yonder_ecology_cache:watched(Key);{_,_}->true end.
