-module(yonder_craft_project).
-export([start/8,plan/6,actions/3,duration/3,signature/3,validate_signature/4,describe/1,preview_chance/4]).

%% The project is an inert item. Its bill, contribution schedule and recipe are
%% saved with it, so a catalogue rebalance cannot change work already begun.
-define(CONTINUE,2160).
-define(EPS,0.000001).

start(W,P,R,T,Now,Alloc,Roll,Base) ->
    ensure(element(1,T)=:=inv,<<"Take the material into your inventory first">>),
    Active=selected(P),Clicked=target(W,P,T),
    {Tool,Material}=inputs(R,Active,Clicked),
    ensure(fits(R,Tool,Material),<<"Wrong tool or material">>),
    _=live(Tool,Now),_=live(Material,Now),
    Tools=required_tools(P,R,Now),
    #{version:=1,bundles:=[First|Rest]}=maps:get(staged,R),
    ensure(Rest=/=[],<<"This recipe has no unfinished stage">>),
    Requirements=requirements(R,Tool,Material),
    Product=maps:get(product,R),
    Project=#{version=>1,product=>Product,recipe=>maps:remove(staged,R),
        bundles=>[First|Rest],requirements=>Requirements,mass=>0.0,quality_mass=>0.0,
        total_mass=>total_mass([First|Rest],Requirements),revision=>0},
    {Consumed,Mass,MaterialQ}=reserve(P,First,Requirements,
        [maps:get(id,Active),maps:get(id,Clicked)],Now),
    Success=roll(chance(P,R,MaterialQ),Roll),
    After=after_attempt(P,Consumed,Tools,R,Success,Roll,false),
    case Success of
        false->Base#{player=>After,text=><<"The attempt failed; the materials were damaged.">>};
        true->
            Q=contribution_quality(P,R,MaterialQ,Roll),
            Raw=yonder_item:new(Alloc(),Product,Q,Mass,output_material(R,Tool,Material)),
            Identity=yonder_item_identity:crafted(yonder_dye:inherit(Raw,Material),P,Now),
            Marked=case maps:find(identity,Identity) of
                {ok,D}->Identity#{identity=>maps:remove(created,D)};error->Identity end,
            Next=Marked#{type=>unfinished_craft,last_decay_ms=>Now,
                craft_project=>Project#{bundles=>Rest,mass=>Mass,quality_mass=>Q*Mass,revision=>1}},
            Base#{player=>yonder_player:add_item(After,Next),text=><<"You begin an unfinished item.">>}
    end.

plan(W,P,T,Now,_Alloc,Roll) ->
    try
        {Old,I,Active,Index,Bundle}=continuation(W,P,T,Now),
        Project=maps:get(craft_project,I),R=maps:get(recipe,Project),
        Tools=required_tools(P,R,Now),
        {Consumed,Mass,MaterialQ}=reserve(P,Bundle,maps:get(requirements,Project),
            [maps:get(id,Active)],Now),
        Success=roll(chance(P,R,MaterialQ),Roll),
        Remaining=remove_nth(Index,maps:get(bundles,Project)),
        After=after_attempt(P,Consumed,Tools,R,Success,Roll,true),
        Reads=case T of {item,ReadId}->[{ReadId,maps:get(ReadId,maps:get(stored_items,W,#{}),Old)}];_->[] end,
        Base=(yonder_economy:plan(P,After,[]))#{expansion=>true,read_ground=>Reads,now=>Now},
        Result=case Success of
            false->Base#{text=><<"The attempt failed; the materials were damaged.">>};
            true->
                Total=rounded(maps:get(mass,Project)+Mass),
                QM=maps:get(quality_mass,Project)+Mass*contribution_quality(P,R,MaterialQ,Roll),
                Updated=I#{weight=>Total,quality=>QM/Total,
                    craft_project=>Project#{bundles=>Remaining,mass=>Total,quality_mass=>QM,
                        revision=>maps:get(revision,Project)+1}},
                Out=case Remaining of []->complete(Updated,Now);_->Updated end,
                put_target(W,T,Old,Out,Base#{text=>case Remaining of
                    []-><<"The item is complete.">>;_-><<"You continue the unfinished item.">> end})
        end,
        Final=maps:get(player,Result),
        {ok,Result#{messages=>[{inventory,Final},{skills,Final},{log,maps:get(text,Result)}]}}
    catch throw:{expansion,E}->{error,E} end.

actions(W,P,T) ->
    try
        {_,I,Active,_,Bundle}=continuation(W,P,T,erlang:system_time(millisecond)),
        Project=maps:get(craft_project,I),R=maps:get(recipe,Project),
        %% Menus reveal possible work before the whole current bundle is held.
        %% A successful reservation gives an exact preview; otherwise use the
        %% activated material's effective QL until the missing supplies arrive.
        Q=try reserve(P,Bundle,maps:get(requirements,Project),[maps:get(id,Active)],
                erlang:system_time(millisecond)) of {_,_,Value}->Value
            catch throw:{expansion,_}->yonder_craft:effective_ql(Active) end,
        [{?CONTINUE,iolist_to_binary(io_lib:format("Continue  ~B%",[round(chance(P,R,Q))]))}]
    catch throw:{expansion,_}->[] end.

preview_chance(W,P,R,T)->
    Active=selected(P),Clicked=target(W,P,T),{Tool,Material}=inputs(R,Active,Clicked),
    [First|_]=maps:get(bundles,maps:get(staged,R)),Requirements=requirements(R,Tool,Material),
    Q=try reserve(P,First,Requirements,[maps:get(id,Active),maps:get(id,Clicked)],erlang:system_time(millisecond)) of
        {_,_,Value}->Value
    catch throw:{expansion,_}->yonder_craft:effective_ql(Material) end,
    chance(P,R,Q).

%% Base milliseconds only: the common action starter applies stamina once.
duration(W,P,T) ->
    try I=target(W,P,T),#{recipe:=R}=maps:get(craft_project,I),maps:get(duration_ms,R)
    catch _:_ -> 20000 end.

signature(W,P,T) ->
    try
        Now=erlang:system_time(millisecond),
        {_,I,Active,Index,Bundle}=continuation(W,P,T,Now),
        Project=maps:get(craft_project,I),_=required_tools(P,maps:get(recipe,Project),Now),
        _=reserve(P,Bundle,maps:get(requirements,Project),[maps:get(id,Active)],Now),
        {ok,#{id=>maps:get(id,I),project=>Project,selected=>maps:get(id,Active),index=>Index,
            location=>maps:with([tile_x,tile_y,ox,oy,mine_cell,floor_z,ship_id],I)}}
    catch throw:{expansion,E}->{error,E} end.

validate_signature(W,P,T,Expected) ->
    case signature(W,P,T) of
        {ok,Expected}->ok;
        {ok,_}->{error,<<"The unfinished item or activated material changed">>};
        Error->Error
    end.

continuation(W,P,T,Now) ->
    ensure(element(1,T)=:=inv orelse element(1,T)=:=item,
        <<"Take the unfinished item out of storage first">>),
    ensure(yonder_context:can_examine(W,P,T),<<"Move within reach of the unfinished item">>),
    Old=target(W,P,T),I=live(Old,Now),
    ensure(maps:get(type,I)=:=unfinished_craft andalso maps:is_key(craft_project,I),
        <<"Choose an unfinished item">>),
    ensure(yonder_lock:source_allowed(W,P,I),<<"You need a matching key">>),
    Project=maps:get(craft_project,I),
    ensure(maps:get(version,Project,0)=:=1,<<"This unfinished item uses an unsupported recipe version">>),
    Active=live(selected(P),Now),
    ensure(maps:get(id,Active)=/=maps:get(id,I),<<"Activate a material the unfinished item needs">>),
    Requirements=maps:get(requirements,Project),
    Matches=[{N,B}||{N,B}<-lists:zip(lists:seq(1,length(maps:get(bundles,Project))),maps:get(bundles,Project)),
        lists:any(fun({Type,_})->matches(Active,maps:get(Type,Requirements)) end,B)],
    ensure(Matches=/=[],<<"Activate a material the unfinished item needs">>),
    %% An alternative material can occur both in an early binding bundle and
    %% in a later finishing bundle. Prefer work the player can actually supply,
    %% then retain the first match to give a useful shortage if none is ready.
    {Index,Bundle}=ready_bundle(Matches,hd(Matches),P,Requirements,Active,Now),
    {Old,I,Active,Index,Bundle}.

ready_bundle([],Fallback,_,_,_,_)->Fallback;
ready_bundle([{_,Bundle}=Match|Rest],Fallback,P,Requirements,Active,Now)->
    try _=reserve(P,Bundle,Requirements,[maps:get(id,Active)],Now),Match
    catch throw:{expansion,_}->ready_bundle(Rest,Fallback,P,Requirements,Active,Now) end.

target(_,P,{inv,Id})->case yonder_player:item_by_id(P,Id) of
    {ok,I}->I;_->fail(<<"No such item">>) end;
target(W,_,{item,Id})->case maps:find(Id,maps:get(items,W,#{})) of
    {ok,I}->I;_->fail(<<"No such item">>) end;
target(_,_,_)->fail(<<"Choose an inventory or ground item">>).
selected(P)->case yonder_player:selected_item(P) of
    {ok,I}->I;_->fail(<<"Activate a tool or material first">>) end.
live(I,Now)->case yonder_item:settle(I,Now) of
    {ok,N}->ensure(maps:get(type,N)=:=maps:get(type,I) andalso yonder_item:damage(N)<100,
        <<"The tool, material or unfinished item has decayed">>),N;
    _->fail(<<"The tool, material or unfinished item has decayed">>) end.

inputs(R,A,B)->case fits(R,A,B) orelse not maps:is_key(tool_kg,R) of true->{A,B};false->{B,A} end.
fits(R,A,B)->
    tool_matches(maps:get(tool,R),maps:get(type,A)) andalso
    material_matches(maps:get(material,R),maps:get(type,B)) andalso
    maps:get(id,A)=/=maps:get(id,B) andalso
    (not maps:is_key(tool_kg,R) orelse not yonder_item:is_container(A)).
tool_matches(crude_knife,crafting_knife)->true;
tool_matches(mallet,metal_hammer)->true;
tool_matches(T,T)->true;
tool_matches(_,_) ->false.
material_matches(stick,shaft)->true;
material_matches(T,T)->true;
material_matches(_,_) ->false.

required_tools(P,R,Now)->
    Main=case maps:is_key(tool_kg,R) of true->[];false->[maps:get(tool,R)] end,
    Inv=maps:get(inventory,P),
    Ordered=case yonder_player:selected_item(P) of {ok,Active}->[Active|[I||I<-Inv,maps:get(id,I)=/=maps:get(id,Active)]];_->Inv end,
    lists:usort([begin
        Found=[I||I<-Ordered,tool_matches(T,maps:get(type,I)),intact(I,Now)],
        ensure(Found=/=[],iolist_to_binary([<<"Carry an intact ">>,yonder:item_name(T)])),
        hd(Found)
    end||T<-lists:usort(Main++maps:get(tools,R,[])),T=/=hand]).
intact(I,Now)->try _=live(I,Now),true catch throw:{expansion,_}->false end.

requirements(R,Tool,Material)->
    Bundles=maps:get(bundles,maps:get(staged,R)),
    Types=lists:usort([T||B<-Bundles,{T,_}<-B]),
    Main=maps:get(material,R),ConsumedTool=case maps:is_key(tool_kg,R) of true->maps:get(tool,R);false->none end,
    maps:from_list([{T,begin
        Alternatives=maps:get(T,maps:get(extra_alternatives,R,#{}),case T of stick->[stick,shaft];_->[T] end),
        Source=case T of Main->Material;ConsumedTool->Tool;_->none end,
        %% Preserve the old effective bill, including its two density factors
        %% for inherited prepared-metal primary inputs. This is not a rebalance.
        Density=case Source of
            none->case lists:member(T,[small_nail,large_nail,metal_hook]) of true->component;false->ordinary end;
            _->D=component_density(Source),
                Mult=case T=:=Main andalso maps:get(inherit_material,R,false) of true->D;false->1.0 end,
                {fixed,D*Mult}
        end,
        Fixed=case Source of none->false;_->lists:member(yonder_item:material(Source),yonder_metal:metals()) end,
        #{types=>Alternatives,material=>case Fixed of true->yonder_item:material(Source);false->any end,
          dye=>case Source=/=none andalso yonder_dye:dyeable(maps:get(product,R)) of true->maps:get(dye,Source,0);false->any end,
          density=>Density}
    end}||T<-Types]).
component_density(I)->case lists:member(yonder_item:material(I),yonder_metal:metals()) of
    true->maps:get(density,yonder_metal:properties(yonder_item:material(I)));false->1.0 end.
factor(I,Spec)->case maps:get(density,Spec,ordinary) of
    ordinary->1.0;component->component_density(I);{fixed,D}->D end.
matches(I,Spec)->
    lists:member(maps:get(type,I),maps:get(types,Spec)) andalso not yonder_item:is_container(I) andalso
    (maps:get(material,Spec,any)=:=any orelse yonder_item:material(I)=:=maps:get(material,Spec)) andalso
    (maps:get(dye,Spec,any)=:=any orelse maps:get(dye,I,0)=:=maps:get(dye,Spec)).

reserve(P,Bundle,Requirements,Preferred,Now)->
    {After,Mass,QM}=lists:foldl(fun({Type,Need},{Current,Total,Weighted})->
        Spec=maps:get(Type,Requirements),
        Inv=maps:get(inventory,Current),
        Ordered=lists:flatmap(fun(Id)->[I||I<-Inv,maps:get(id,I)=:=Id] end,unique(Preferred))++
            [I||I<-Inv,not lists:member(maps:get(id,I),Preferred)],
        Items=[live(I,Now)||I<-Ordered,matches(I,Spec),intact(I,Now)],
        Have=lists:sum([yonder_item:body_weight(I)/factor(I,Spec)||I<-Items]),
        Name=ingredient_name(Type,Spec),
        ensure(Have+?EPS>=Need,shortage(Name,Need,Have,Spec)),
        {Next,Left,Added,QAdded}=lists:foldl(fun(I,{Acc,Remaining,M,Q})->
            Take=min(Remaining,yonder_item:body_weight(I)/factor(I,Spec)),
            Actual=min(yonder_item:body_weight(I),rounded(Take*factor(I,Spec))),
            case Actual>0 of
                true->{consume(Acc,I,Actual),max(0.0,Remaining-Take),M+Actual,Q+Actual*yonder_craft:effective_ql(I)};
                false->{Acc,Remaining,M,Q}
            end
        end,{Current,Need,0.0,0.0},Items),
        ensure(Left<?EPS,shortage(Name,Need,Need-Left,Spec)),
        {Next,Total+Added,Weighted+QAdded}
    end,{P,0.0,0.0},Bundle),
    ensure(Mass>0,<<"This contribution has no material">>),
    {After,rounded(Mass),QM/Mass}.
consume(P,I,Take)->
    Id=maps:get(id,I),Left=rounded(yonder_item:body_weight(I)-Take),
    case Left<0.0000005 of
        true->{ok,_,Next}=yonder_player:take_id(P,Id),Next;
        false->{ok,Next}=yonder_player:replace_id(P,Id,I#{weight=>Left}),Next
    end.
shortage(Name,Need,Have,Spec)->
    D=display_factor(Spec),yonder_craft:material_error(Name,Need*D,Have*D,<<"kg">>).
display_factor(Spec)->case maps:get(density,Spec,ordinary) of {fixed,D}->D;_->1.0 end.

after_attempt(P,Consumed,Tools,R,Success,Roll,Mind)->
    Used=case Success of true->Consumed;false->yonder_expansion:damage_attempted_materials(P,Consumed) end,
    Worn=lists:foldl(fun(I,Acc)->yonder_expansion:wear(Acc,I) end,Used,Tools),
    case Roll of validate->Worn;_->
        Skill=maps:get(skill,R),Skills=maps:get(skills,Worn),
        Trained=Worn#{skills=>Skills#{Skill=>yonder_craft:tick_skill(Skill,maps:get(Skill,Skills,1.0))}},
        case Mind of true->yonder_mind:gain(Trained);false->Trained end
    end.
chance(P,R,Q)->
    C=yonder_craft:success_chance(maps:get(maps:get(skill,R),maps:get(skills,P),1.0),maps:get(difficulty,R),Q),
    Product=maps:get(product,R),
    max(maps:get(min_chance,R,0.0),yonder_trap:craft_chance(Product,yonder_primitive:chance(Product,C))).
contribution_quality(P,R,Q,Roll)->
    Skill=maps:get(maps:get(skill,R),maps:get(skills,P),1.0),
    Rolled=case Roll of validate->min(Skill,Q);_->yonder_craft:roll_quality(Skill,Q) end,
    min(maps:get(quality_cap,R,100.0),yonder_primitive:quality(maps:get(product,R),Rolled)).
roll(_,validate)->true;roll(_,success)->true;roll(_,fail)->false;
roll(Chance,roll)->rand:uniform()*100=<Chance.

output_material(R,Tool,Material)->case maps:get(inherit_material,R,false) of
    true->yonder_item:material(Material);
    false->case maps:is_key(tool_kg,R) of true->yonder_item:material(Tool);false->yonder_item:default_material(maps:get(product,R)) end
end.
complete(I,Now)->
    #{product:=Product,recipe:=R}=maps:get(craft_project,I),
    Ready=maps:remove(craft_project,I#{type=>Product,weight=>maps:get(output_kg,R,yonder_item:body_weight(I))}),
    Out=yonder_hearths:crafted(yonder_item_identity:completed(Ready,Now),Now),
    case lists:member(Product,yonder_trap:types()) of true->Out#{trap_unit_kg=>yonder_item:weight(Out)};false->Out end.
put_target(_W,{inv,Id},_Old,Next,Plan)->
    {ok,P}=yonder_player:replace_id(maps:get(player,Plan),Id,Next),Plan#{player=>P};
put_target(W,{item,Id},Old,Next,Plan)->
    Expected=maps:get(Id,maps:get(stored_items,W,#{}),Old),
    Plan#{expected_ground=>[{Id,Expected}],ground=>[{put,Next}],events=>[{spawn,Next}]}.
remove_nth(N,List)->{A,[_|B]}=lists:split(N-1,List),A++B.
unique(List)->lists:foldl(fun(I,Acc)->case lists:member(I,Acc) of true->Acc;false->Acc++[I] end end,[],List).
rounded(N)->round(N*1000000)/1000000.
total_mass(Bundles,Requirements)->lists:sum([Kg*case maps:get(density,maps:get(T,Requirements)) of
    {fixed,D}->D;_->1.0 end||B<-Bundles,{T,Kg}<-B]).

describe(#{type:=unfinished_craft,craft_project:=#{bundles:=Bundles}=Project})->
    Totals=lists:foldl(fun({T,K},M)->M#{T=>maps:get(T,M,0.0)+K} end,#{},lists:append(Bundles)),
    Order=lists:foldl(fun({T,_},Acc)->case lists:member(T,Acc) of true->Acc;false->Acc++[T] end end,[],lists:append(Bundles)),
    Requirements=maps:get(requirements,Project,#{}),
    Parts=[amount(T,rounded(maps:get(T,Totals)),maps:get(T,Requirements,#{types=>[T]}))||T<-Order],
    case Parts of []-><<>>;_->iolist_to_binary([<<" Needs ">>,join_words(Parts),<<" to complete.">>]) end;
describe(_)-><<>>.
amount(Type,Kg,Spec)->
    Unit=case Type of plank->2.0;brick->20.0;small_nail->0.02;large_nail->0.05;trap_peg->0.2;_->0 end,
    Count=case Unit of 0->0;_->round(Kg/Unit) end,
    Name=ingredient_name(Type,Spec),
    case Count>0 andalso abs(Kg-Count*Unit)<?EPS andalso length(maps:get(types,Spec,[Type]))=:=1 of
        true->io_lib:format("~B ~s~s",[Count,Name,case Count of 1->"";_->"s" end]);
        false->Actual=rounded(Kg*display_factor(Spec)),case Actual>=1.0 of
            true->[number(Actual),<<" kg of ">>,Name];false->[number(Actual*1000),<<" g of ">>,Name] end
    end.
ingredient_name(Type,Spec)->
    Types=maps:get(types,Spec,[Type]),
    Name=iolist_to_binary(lists:join(<<" or ">>,[yonder:item_name(T)||T<-Types])),
    case maps:get(material,Spec,any) of any->Name;none->Name;Mat->
        case yonder:item_material_name(Mat) of <<>>->Name;M-> <<M/binary," ",Name/binary>> end end.
number(N)->case abs(N-round(N))<0.000001 of true->integer_to_binary(round(N));false->float_to_binary(N,[{decimals,6},compact]) end.
join_words([One])->One;
join_words([One,Two])->[One,<<" and ">>,Two];
join_words([H|T])->[H,<<", ">>,join_words(T)].
ensure(true,_)->ok;ensure(false,E)->fail(E).
fail(E)->throw({expansion,E}).
