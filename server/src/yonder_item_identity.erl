-module(yonder_item_identity).
-export([eligible/1,nameable/1,crafted/3,keel/2,completed/2,effective_quality/1,read/3,
         name/1,describe/1,mark/5,validate_text/2,repair_spec/1,mark_tool/1,tool_repair_skill/1]).

%% Reusable tools can be repaired directly from their own context menu.
%% Keep this separate from marking eligibility: materials and unfinished tool
%% heads are not tools, and repair need not add names or inscriptions.
tool_repair_skill(#{type:=T})->tool_repair_skill(T);
tool_repair_skill(T) when T=:=crude_knife;T=:=shovel;T=:=hatchet;T=:=pickaxe;T=:=mallet;
        T=:=rope_spindle;T=:=fire_drill;T=:=fishing_rod;T=:=paper_mould;
        T=:=fountain_pen;T=:=heather_broom;T=:=wooden_rake;T=:=oar;T=:=loom->carpentry;
tool_repair_skill(T) when T=:=crafting_knife;T=:=metal_hammer;T=:=metal_hatchet;
        T=:=metal_chisel;T=:=metal_sickle;T=:=metal_shears;T=:=metal_shovel;
        T=:=metal_pickaxe;T=:=metal_rake;T=:=metal_axe;T=:=metal_saw;
        T=:=sewing_needle;T=:=lapidary_tool;T=:=jewelers_pliers;T=:=lockpicks;
        T=:=compass;T=:=small_anvil;T=:=large_anvil->blacksmithing;
tool_repair_skill(T) when T=:=watering_can;T=:=key_mold->pottery;
tool_repair_skill(crucible)->masonry;
tool_repair_skill(_)->none.

%% Identity is attached to an object, never to a fungible material stack.
%% These material skills select inscription rules; action 1402 uses Repair.
eligible(#{type:=T})->eligible(T);
eligible(T)->repair_spec(T)=/=none.
%% Storage labels do not require adding inscription or repair recipes.
nameable(#{type:=T})->nameable(T);
nameable(T) when T=:=reed_basket;T=:=twig_basket->true;
nameable(T)->eligible(T).
repair_spec(#{vessel:=_})->{[mallet,metal_hammer],construction};
repair_spec(#{type:=T})->repair_spec(T);
repair_spec(T)->
    case yonder_equipment:spec(T) of
        #{family:=plant_clothing}->{[crafting_knife],clothmaking};
        #{family:=F} when F=:=clothing;F=:=padded;F=:=fur_clothing->{[sewing_needle],clothmaking};
        #{family:=leather}->{[sewing_needle],leatherworking};
        #{family:=_}->{[metal_hammer],blacksmithing};
        none->case lists:member(T,yonder_vessel:types()) of
            true->{[mallet,metal_hammer],construction};
            false->tool_spec(T) end
    end.
tool_spec(T) when T=:=banner;T=:=guild_standard->{[sewing_needle],clothmaking};
tool_spec(T) when T=:=trail_marker;T=:=carved_waypost->{[mallet,metal_hammer],carpentry};
tool_spec(T) when T=:=jewelry_ring;T=:=necklace;T=:=bracelet;T=:=crown;T=:=sceptre->{[jewelers_pliers],goldsmithing};
tool_spec(T) when T=:=crude_knife;T=:=shovel;T=:=hatchet;T=:=pickaxe;T=:=mallet;T=:=rope_spindle;
                  T=:=fire_drill;T=:=wooden_spear;T=:=wooden_shield;T=:=fishing_rod;
                  T=:=paper_mould;T=:=fountain_pen;T=:=wooden_rake->{[mallet],carpentry};
tool_spec(T) when T=:=crafting_knife;T=:=metal_hammer;T=:=metal_hatchet;T=:=metal_chisel;
                  T=:=metal_sickle;T=:=metal_shears;T=:=metal_shovel;T=:=metal_pickaxe;
                  T=:=metal_rake;T=:=metal_axe;T=:=metal_saw;T=:=metal_longsword;
                  T=:=sewing_needle;T=:=lapidary_tool;T=:=jewelers_pliers;T=:=lockpicks->{[metal_hammer],blacksmithing};
tool_spec(T)->case yonder_furniture:repair_spec(T) of
    none->case yonder_trail_crafts:repair_spec(T) of
        none->case yonder_hearths:repair_spec(T) of none->yonder_table_crafts:repair_spec(T);HearthSpec->HearthSpec end;
        Spec->Spec end;
    FurnitureSpec->FurnitureSpec end.
mark_tool(I)->case repair_spec(I) of
    {_,S} when S=:=clothmaking;S=:=leatherworking->sewing_needle;
    {_,S} when S=:=blacksmithing;S=:=goldsmithing->metal_chisel;
    _->crafting_knife end.

crafted(I,P,Now)->case eligible(I) of
    true->I#{identity=>#{maker=>maps:get(entity_id,P,maps:get(id,P,0)),maker_name=>maps:get(username,P),created=>Now,inscriptions=>[]}};
    false->I end.
keel(I,P)->N=crafted(I,P,0),N#{identity=>maps:remove(created,maps:get(identity,N))}.
completed(#{identity:=D}=I,Now)->case maps:is_key(created,D) of false->I#{identity=>D#{created=>Now}};true->I end;
completed(I,_)->I.

effective_quality(I)->max(0.0,min(100.0,maps:get(quality,I,1.0)*(1-yonder_item:damage(I)/100))).
%% Ranks depend only on stable object/field/character positions, never the text
%% or current condition. Repeated reads cannot accumulate additional letters.
%% Names identify the object and are always readable, regardless of condition.
read(_I,name,Text) when is_binary(Text)->Text;
read(I,Field,Text) when is_binary(Text)->
    Q=effective_quality(I),
    case Q of
        _ when Q>=70->Text;
        _ when Q=<10-><<"[illegible]">>;
        _->Cs=string:to_graphemes(unicode:characters_to_list(Text)),
            Indexed=lists:zip(lists:seq(1,length(Cs)),Cs),
            Letters=[N||{N,C}<-Indexed,is_letter(C)],
            Sorted=lists:sort([{crypto:hash(sha256,term_to_binary({maps:get(id,I),Field,N})),N}||N<-Letters]),
            Count=trunc(length(Letters)*(Q-10)/60),
            Visible=maps:from_list([{N,true}||{_,N}<-lists:sublist(Sorted,Count)]),
            unicode:characters_to_binary([case is_letter(C) andalso not maps:is_key(N,Visible) of true->16#2022;false->C end||{N,C}<-Indexed])
    end.
is_letter(C)->re:run(unicode:characters_to_binary(case is_integer(C) of true->[C];false->C end),"[\\p{L}\\p{N}]",[unicode,{capture,none}])=:=match.

name(#{identity:=_}=I)->case yonder_item:settle(I) of
    {ok,#{identity:=#{name:=N}}=Current}->read(Current,name,N);_-><<>> end;
name(_)-><<>>.
describe(#{identity:=_}=I)->case yonder_item:settle(I) of
    {ok,#{identity:=_}=Current}->describe_current(Current);_-><<>> end;
describe(I)->case eligible(I) of true-><<"\nMaker: unknown. Created: unknown.">>;false-><<>> end.
describe_current(#{identity:=D}=I)->
    Quality=effective_quality(I),Clue=if Quality>=70-><<"Clearly marked">>;Quality=<10-><<"Illegible markings">>;true-><<"Faint markings">> end,
    Maker=case maps:find(maker_name,D) of {ok,M}->read(I,maker,M);error-><<"unknown">> end,
    Date=case maps:find(created,D) of {ok,At}->read(I,created,date(At));error-><<"unknown">> end,
    Entries=[iolist_to_binary([<<"\nInscription: ">>,read(I,{inscription,N},maps:get(text,E)),
        <<" | by ">>,read(I,{author,N},maps:get(author_name,E)),<<" | ">>,read(I,{date,N},date(maps:get(at,E)))])
        || {N,E}<-lists:zip(lists:seq(1,length(maps:get(inscriptions,D,[]))),maps:get(inscriptions,D,[]))],
    iolist_to_binary([<<"\n">>,Clue,<<". Maker: ">>,Maker,<<". Created: ">>,Date,Entries]).
date(At)->yonder_climate:format_date(At).

validate_text(Op,Text) when is_binary(Text),byte_size(Text)=<640->
    Limit=case Op of name->48;inscribe->160 end,
    case unicode:characters_to_list(Text) of
        Cs when is_list(Cs)->
            case length(Cs)>0 andalso length(Cs)=<Limit andalso string:trim(Cs)=/=[] andalso
                 re:run(Text,"[\\p{Cc}\\p{Cf}\\p{Zl}\\p{Zp}]",[unicode,{capture,none}])=:=nomatch of
                true->ok;false->{error,iolist_to_binary(io_lib:format("Use 1-~B characters, without control characters or blank text",[Limit]))} end;
        _->{error,<<"Use valid UTF-8 text">>} end;
validate_text(_,_) -> {error,<<"Text is too long (maximum 640 UTF-8 bytes)">>}.
mark(I,P,Op,Text,Now)->
    case validate_text(Op,Text) of
        {error,_}=E->E;
        ok->D=maps:get(identity,I,#{inscriptions=>[]}),Es=maps:get(inscriptions,D,[]),
            case Op of
                name->{ok,I#{identity=>D#{name=>Text}}};
                inscribe when length(Es)<3->E=#{text=>Text,author=>maps:get(entity_id,P,maps:get(id,P,0)),author_name=>maps:get(username,P),at=>Now},
                    {ok,I#{identity=>D#{inscriptions=>Es++[E]}}};
                inscribe->{error,<<"All three permanent inscriptions are already used">>}
            end
    end.
