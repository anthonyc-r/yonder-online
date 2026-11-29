-module(yonder_apparel).
-export([actions/3,label/1,plan/7,evolve/2,describe/2]).
-define(HOUR,3600000).
label(1100)-><<"Gather tanning bark">>;
label(1101)-><<"Start tanning (hide, bark and water)">>;
label(1102)-><<"Collect processed leather">>;
label(1103)-><<"Hang leather to dry">>;
label(1104)-><<"Rotate mirror">>.
selected(P)->case yonder_player:selected_item(P) of {ok,I}->I;_->#{type=>hand,id=>none,quality=>1.0} end.
object(W,{item,Id})->maps:get(Id,maps:get(items,W,#{}),#{});
object(W,{tree,Id})->maps:get(Id,maps:get(trees,W,#{}),#{});
object(_,_) -> #{}.
actions(W,P,T)->actions(W,P,T,erlang:system_time(millisecond)).
actions(W,P,T,Now)->
    case yonder_context:can_examine(W,P,T) of false->[];true->
        O=object(W,T),I=selected(P),
        As=case {T,O} of
            {{tree,_},#{stage:=Stage}} when Stage<4->case maps:get(type,I)=:=crafting_knife andalso Now-maps:get(bark_at,O,0)>=?HOUR of true->[1100];false->[] end;
            {{item,_},#{apparel_batch:=B}}->case Now>=maps:get(due,B) of true->[1102];false->[] end;
            {{item,_},#{type:=tanning_vat}}->[1101];
            {{item,_},#{type:=drying_rack}}->[1103];
            {{item,_},#{type:=Mirror}} when Mirror=:=standing_mirror;Mirror=:=ornate_mirror->[1104];_->[] end,
        [{A,label(A)}||A<-As]
    end.
plan(W,P,A,T,Now,Alloc,Roll)->
    try
        ensure(lists:keymember(A,1,actions(W,P,T,Now)),<<"That action is not available">>),
        Old=object(W,T),B=(yonder_economy:plan(P,P,[]))#{expansion=>true,read_ground=>[],now=>Now},
        Result=work(W,P,A,T,Old,Now,Alloc,Roll,B),Next=maps:get(player,Result),
        {ok,Result#{messages=>[{inventory,Next},{skills,Next},{log,maps:get(text,Result,<<"Work complete.">>)}]}}
    catch throw:{apparel,E}->{error,E};throw:{expansion,E}->{error,E} end.
ensure(true,_)->ok;ensure(false,E)->throw({apparel,E}).
train(P,validate)->P;
train(P,_)->S=maps:get(skills,P),P#{skills=>S#{leatherworking=>yonder_craft:tick_skill(maps:get(leatherworking,S,1.0))}}.
success(_,_,validate)->true;
success(_,_,success)->true;
success(_,_,fail)->false;
success(P,Material,roll)->rand:uniform()*100=<yonder_craft:success_chance(maps:get(leatherworking,maps:get(skills,P),1.0),15,Material).
quality(P,Material,validate)->min(maps:get(leatherworking,maps:get(skills,P),1.0),Material);
quality(P,Material,_)->yonder_craft:roll_quality(maps:get(leatherworking,maps:get(skills,P),1.0),Material).
put(B,Old,New)->Id=maps:get(id,Old),B#{expected_ground=>[{Id,Old}|maps:get(expected_ground,B)],ground=>[{put,New}|maps:get(ground,B)],events=>[{spawn,New}|maps:get(events,B)]}.
work(_,P,1100,_,Tree,Now,Alloc,Roll,B)->
    Tool=selected(P),Q=quality(P,yonder_craft:effective_ql(Tool),Roll),
    Next=train(yonder_expansion:wear(P,Tool),Roll),BarkPlan=maps:remove(expansion,B),
    case success(P,yonder_craft:effective_ql(Tool),Roll) of
        false->BarkPlan#{player=>Next,text=><<"You fail to gather usable bark.">>};
        true->New=(yonder_item:new(Alloc(),tanning_bark,Q,0.2))#{last_decay_ms=>Now},
            BarkPlan#{player=>yonder_player:add_item(Next,New),trees=>[{Tree,Tree#{bark_at=>Now}}]}
    end;
work(_,_P,1104,_,Old,_,_,_,B)->put(B,Old,Old#{mirror_yaw=>math:fmod(maps:get(mirror_yaw,Old,0.0)+math:pi()/4,2*math:pi())});
work(_,P,1102,_,Old,Now,Alloc,_,B)->
    Batch=maps:get(apparel_batch,Old),ensure(Now>=maps:get(due,Batch),<<"The batch is not ready">>),
    Product=maps:get(product,Batch),Q=maps:get(quality,Batch),
    New=(yonder_item:new(Alloc(),Product,Q,maps:get(kg,Batch)))#{last_decay_ms=>Now},
    put(B#{player=>yonder_player:add_item(P,New)},Old,maps:remove(apparel_batch,Old));
work(_W,P,A,_,Old,Now,Alloc,Roll,B) when A=:=1101;A=:=1103->
    I=selected(P),Type=case A of 1101->scraped_hide;1103->wet_leather end,
    ensure(maps:get(type,I)=:=Type,<<"Activate a prepared hide or wet leather">>),
    ensure(not maps:is_key(apparel_batch,Old),<<"A batch is already processing">>),
    ensure(yonder_item:damage(Old)<100 andalso yonder_item:damage(I)<100,<<"The material or station is damaged">>),
    Kg=min(10.0,yonder_item:weight(I)),
    %% Inputs are consumed atomically at admission. Their quality and resulting
    %% batch outcome are persisted, so completion cannot reroll after restart.
    {P1,Solids,Sum,Mass}=case A of
        1101->{BarkP,BarkQ}=consume_quality(P,tanning_bark,Kg*0.2),
            {WaterP,WaterQ}=consume_water(BarkP,Kg,Alloc,Now),
            {WaterP,BarkP,BarkQ+WaterQ,Kg*1.2};
        _->{P,P,0.0,0.0} end,
    Material=(Kg*yonder_craft:effective_ql(I)+Sum)/(Kg+Mass),
    Seed=erlang:phash2({maps:get(id,Old),Now,maps:get(id,I)}),
    Cap=min(Material,maps:get(leatherworking,maps:get(skills,P),1.0)),
    Q=case Roll of validate->Cap;_->max(1.0,Cap*(0.7+0.3*yonder_combat:roll(Seed,quality))) end,
    Success=success(P,Material,Roll),
    P2=case Success of true->consume(P1,I,Kg);false->
        Damaged=yonder_expansion:damage_attempted_materials(P,consume(Solids,I,Kg)),
        case A of 1101->{Wet,_}=consume_water(Damaged,Kg,Alloc,Now,fail),Wet;_->Damaged end end,
    Batch=#{started=>Now,input_quality=>Material,input_kg=>Kg,due=>Now+case A of 1101->6*?HOUR;_->2*?HOUR end,
        product=>case A of 1101->wet_leather;_->leather_sheet end,kg=>Kg,quality=>Q,
        skill=>maps:get(leatherworking,maps:get(skills,P),1.0),seed=>Seed},
    Next=train(P2,Roll),
    case Success of true->put(B#{player=>Next},Old,Old#{apparel_batch=>Batch});
        false->B#{player=>Next,text=><<"The attempt failed; the materials were damaged.">>} end.
consume(P,I,Kg)->
    Left=yonder_item:body_weight(I)-Kg,
    case Left<yonder_item:min_weight(I) of true->{ok,_,N}=yonder_player:take_id(P,maps:get(id,I)),N;
        false->{ok,N}=yonder_player:replace_id(P,maps:get(id,I),I#{weight=>Left}),N end.
consume_quality(P,Type,Kg)->
    {Next,Remaining,Q}=lists:foldl(fun(I,{Acc,Need,Sum})->
        case maps:get(type,I)=:=Type andalso Need>0 andalso yonder_item:damage(I)<100 of
            true->Take=min(Need,yonder_item:weight(I)),{consume(Acc,I,Take),Need-Take,Sum+Take*yonder_craft:effective_ql(I)};
            false->{Acc,Need,Sum} end
    end,{P,Kg,0.0},maps:get(inventory,P)),
    ensure(Remaining<0.000001,yonder_craft:material_error(Type,Kg,Kg-Remaining)),{Next,Q}.
consume_water(P,Kg,Alloc,Now)->consume_water(P,Kg,Alloc,Now,success).
consume_water(P,Kg,Alloc,Now,Outcome)->
    {Next,Remaining,Q}=lists:foldl(fun(I,{Acc,Need,Sum})->
        case Need>0 andalso yonder_water:volume(I)>0 of
            false->{Acc,Need,Sum};true->Take=min(Need,yonder_water:volume(I)),
                {Weighted,_}=lists:foldl(fun(W,{Total,Left})->
                    N=case maps:get(type,W)=:=water of true->min(Left,yonder_item:weight(W));false->0.0 end,
                    {Total+N*yonder_craft:effective_ql(W),Left-N} end,{0.0,Take},yonder_item:contents(I)),
                Ql=case yonder_item:contents(I) of []->100.0;_->Weighted/Take end,
                {ok,Container}=case Outcome of success->yonder_water:consume(I,Take,Alloc,Now);fail->yonder_water:damage_attempted(I,Take,Alloc,Now) end,
                {ok,P1}=yonder_player:replace_id(Acc,maps:get(id,I),Container),
                {P1,Need-Take,Sum+Take*Ql} end
    end,{P,Kg,0.0},maps:get(inventory,P)),
    ensure(Remaining<0.000001,yonder_craft:material_error(water,Kg,Kg-Remaining)),{Next,Q}.
evolve(#{apparel_batch:=B}=I,Now)->
    case Now>=maps:get(due,B) of true->I#{apparel_batch=>B#{ready=>true}};false->I end.
describe(#{apparel_batch:=B},Now)->iolist_to_binary(io_lib:format(" Leather batch: ~B minutes remaining.",[max(0,ceil((maps:get(due,B)-Now)/60000))]));
describe(_,_) -> <<>>.
