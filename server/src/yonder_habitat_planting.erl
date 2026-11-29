-module(yonder_habitat_planting).
-export([actions/3,plan/7,establish/4]).

cover(reed_rhizome)->7;
cover(heather_cutting)->9;
cover(_)->none.
actions(W,P,{tile,X,Y}=T)->
 case yonder_player:selected_item(P) of
  {ok,#{type:=Type}}->case cover(Type)=/=none andalso yonder_habitat:managed(X,Y)
       andalso yonder_context:can_examine(W,P,T) of
   true->[{1435,<<"Plant groundcover">>}];false->[] end;
  _->[] end;
actions(_,_,_)->[].

plan(W,P,1435,{tile,X,Y}=T,Now,_Alloc,_Roll)->
 try
  ensure(lists:keymember(1435,1,actions(W,P,T)),<<"Activate reed rhizomes or heather cuttings on generated natural ground">>),
  {ok,I}=yonder_player:selected_item(P),Type=maps:get(type,I),
  {ok,Live}=case yonder_item:settle(I,Now) of {ok,#{type:=Type}}=R->R;_->throw({planting,<<"The planting material has deteriorated">>}) end,
  {ok,P0}=yonder_player:replace_id(P,maps:get(id,I),Live),
  Next=yonder_expansion:consume_type(P0,Type,0.2),
  Minute=Now div 60000,
  Base=yonder_economy:plan(P,Next,[{inventory,Next},{log,<<"Planted. Establishment takes 30 real days.">>}]),
  {ok,Base#{expansion=>true,now=>Now,ecology=>[{X div 32,Y div 32,
      {plant,(Y rem 32)*32+X rem 32,cover(Type)},[],Minute,Minute+43200}]}}
 catch throw:{planting,E}->{error,E};throw:{expansion,E}->{error,E} end;
plan(_,_,_,_,_,_,_)->{error,<<"Choose natural ground">>}.

%% Suitability is immutable generated data. Player planting bypasses the need
%% for an adjacent parent, but never creates a wetland on unsuitable ground.
establish(Cell,Cover,<<_Sub,_Geo,_Moisture,_Drainage,Salinity,Desired,_Flags,_Fertility>>,Now)
  when Cover=:=7;Cover=:=9 ->
 case maps:get(use,Cell,0) of 0->ok;_->throw(habitat_protected) end,
 case Desired=:=Cover andalso Salinity<128 of true->ok;false->throw(habitat_unsuitable) end,
 case maps:get(harvest_due,Cell)>Now orelse
      (maps:get(cover,Cell)=:=Cover andalso
       (maps:get(density,Cell)=:=2 orelse maps:get(harvest_due,Cell)>0)) of
  true->throw(habitat_established);false->ok end,
 Cell#{cover=>Cover,density=>0,established=>Now,maintained=>Now,suitable_since=>0,
       harvest_due=>Now+43200,event=>maps:get(event,Cell)+1}.
ensure(true,_)->ok;ensure(false,E)->throw({planting,E}).
