-module(yonder_dice).
-export([actions/3,signature/3,plan/5,describe/1,recipient_sessions/2]).

%% A roll is chosen once in the normal completion plan. Its item record and
%% command receipt commit before the world sends the transient announcement.
actions(W,P,T)->case signature(W,P,T) of {ok,_}->[{1920,<<"Roll die">>}];_->[] end.

signature(W,P,T)->try
    {Where,Root,Old,_}=current(W,P,T,erlang:system_time(millisecond)),
    {ok,{T,Where,maps:get(type,Root),location(Root),maps:get(die_roll,Old,none)}}
    catch throw:{dice,E}->{error,E} end.

plan(W,P,T,Now,Roll)->try
    {Where,Old,_,Die}=current(W,P,T,Now),
    ensure(Where=:=carried orelse Where=:=ground,<<"Choose a carried or placed die">>),
    Base=(yonder_economy:plan(P,P,[]))#{expansion=>true,read_ground=>[],now=>Now},
    case Roll of
        validate->{ok,Base#{text=><<"Ready to roll the die.">>,messages=>[]}};
        _->Name=bounded_name(maps:get(username,P)),Actor=maps:get(id,P),Value=rand:uniform(6),
            Last=#{value=>Value,roller=>Actor,name=>Name,at=>Now},
            Next=Die#{die_roll=>Last},Text=roll_text(Name,Value),
            Plan=case Where of
                carried->{ok,After}=yonder_player:replace_id(P,maps:get(id,Die),Next),Base#{player=>After};
                ground->Id=maps:get(id,Old),Expected=maps:get(Id,maps:get(stored_items,W,#{}),Old),
                    Base#{expected_ground=>[{Id,Expected}],read_ground=>[{Id,Expected}],
                        ground=>[{put,Next}],events=>[{spawn,Next}]}
            end,
            Event=#{actor=>Actor,text=>Text,origin=>origin(W,P)},
            {ok,Plan#{die_roll_event=>Event,text=>Text,
                messages=>[{inventory,maps:get(player,Plan)},{log,Text}]}}
    end
    catch throw:{dice,E}->{error,E} end.

current(W,P,{surface_item,Parent,Slot,Expected}=T,Now)->
    ensure(yonder_surface:can_examine(W,P,T),<<"That surface die changed or is out of reach">>),
    Root=maps:get(Parent,maps:get(items,W)),Fresh=settled(Root,Now),
    Old=maps:get(Slot,maps:get(surface_items,Root,#{}),none),
    Die=maps:get(Slot,maps:get(surface_items,Fresh,#{}),none),
    ensure(is_map(Die) andalso maps:get(id,Die,none)=:=Expected,<<"That surface die has changed">>),
    check_die(Die),{surface,Root,Old,Die};
current(W,P,T,Now)->
    {Where,Old}=case T of
        {inv,Id}->case yonder_player:item_by_id(P,Id) of
            {ok,I}->{carried,I};_->fail(<<"That die is no longer carried">>) end;
        {item,Id}->I=maps:get(Id,maps:get(items,W,#{}),none),
            ensure(is_map(I),<<"That die is no longer there">>),
            ensure(yonder_context:item_in_reach(W,P,I),<<"Move closer on the same floor">>),
            {ground,I};
        _->fail(<<"Choose a carried or placed die">>)
    end,
    ensure(maps:get(ship_id,Old,0)=:=0,<<"Take the die from the deck first">>),
    ensure(yonder_lock:source_allowed(W,P,Old),<<"You need a matching key">>),
    Die=settled(Old,Now),check_die(Die),{Where,Old,Old,Die}.

check_die(I)->ensure(maps:get(type,I,none)=:=carved_die andalso yonder_item:damage(I)<100,
    <<"Choose an intact carved die">>).
settled(I,Now)->case yonder_item:advance(I,Now) of
    {ok,Next}->ensure(maps:get(type,Next)=:=maps:get(type,I),<<"The item has decayed">>),Next;
    _->fail(<<"The item has decayed">>) end.
location(I)->maps:with([tile_x,tile_y,ox,oy,mine_cell,floor_z,ship_id,yaw],I).
origin(W,P)->#{x=>maps:get(x,P),y=>maps:get(y,P),
    z=>yonder_player:z(P,maps:get(corners,W,#{}),maps:get(width,W),maps:get(height,W)),
    mine_cell=>maps:get(mine_cell,P,0),ship_id=>maps:get(ship_id,P,0)}.

%% Query the router's bounded spatial index, then filter levels and sessions.
%% Keep the predicate pure so range boundaries and actor exclusion are tested.
recipient_sessions(#{actor:=Actor,origin:=#{x:=X,y:=Y,z:=Z,mine_cell:=Mine,ship_id:=Ship}},Players)->
    lists:usort([Sid||#{id:=Id,session:=Sid,x:=PX,y:=PY,z:=PZ}=P<-Players,
        Id=/=Actor,is_pid(Sid),(PX-X)*(PX-X)+(PY-Y)*(PY-Y)=<4.0,
        abs(PZ-Z)=<2.0,maps:get(mine_cell,P,0)=:=Mine,maps:get(ship_id,P,0)=:=Ship,
        not maps:get(leaving,P,false),not maps:get(pending_death,P,false),
        not maps:get(awaiting_respawn,P,false)]).

describe(#{type:=carved_die,die_roll:=#{value:=N,name:=Name,at:=At}})
  when is_integer(N),N>=1,N=<6,is_binary(Name),byte_size(Name)>0,byte_size(Name)=<32,
       is_integer(At),At>=0,At<253402300800000->
    {{Y,M,D},{H,Min,S}}=calendar:system_time_to_universal_time(At,millisecond),
    io_lib:format(" Last roll: ~s rolled ~B (~4..0B-~2..0B-~2..0B ~2..0B:~2..0B:~2..0B UTC).",
        [bounded_name(Name),N,Y,M,D,H,Min,S]);
describe(#{type:=carved_die})->" Roll die shares a result from one to six with nearby players.";
describe(_)->[].
roll_text(Name,N)->iolist_to_binary([Name," rolls the die: ",integer_to_binary(N),"."]).
bounded_name(Name)->Clean= << <<C>> || <<C>><=Name,C>=32,C=<126 >>,
    binary:part(Clean,0,min(32,byte_size(Clean))).
ensure(true,_)->ok;ensure(false,E)->fail(E).
fail(E)->throw({dice,E}).
