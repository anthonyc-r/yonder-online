-module(yonder_proto).

-export([
    decode_frames/1,
    decode_frames/2,
    encode/1,
    encode_many/1,
    encode_client/1,
    encode_corner_list/1,
    protocol_version/0, durable_command/1
]).

-define(MAX_PAYLOAD, 1048576).
-define(PROTO, 74).

-define(C_HANDSHAKE, 1).
-define(C_LOGIN, 2).
-define(C_MOVE, 3).
-define(C_FORAGE, 4).
-define(C_CRAFT, 5).
-define(C_DROP, 6).
-define(C_PLACE, 7).
-define(C_DIG, 8).
-define(C_SELECT, 9).
-define(C_CHAT, 10).
-define(C_CONTEXT_QUERY, 11).
-define(C_CONTEXT_ACT, 12).

-define(S_HANDSHAKE_OK, 100).
-define(S_LOGIN_OK, 101).
-define(S_LOGIN_FAIL, 102).
-define(S_SNAPSHOT, 103).
-define(S_JOINED, 104).
-define(S_LEFT, 105).
-define(S_MOVED, 106).
-define(S_CORNERS, 107).
-define(S_ITEM_SPAWN, 108).
-define(S_ITEM_REMOVE, 109).
-define(S_WALL, 110).
-define(S_INV, 111).
-define(S_SKILLS, 112).
-define(S_LOG, 113).
-define(S_ERROR, 114).
-define(S_CHAT, 115).
-define(S_CONTEXT_MENU, 116).
-define(S_CHUNK, 117).
-define(S_CHUNK_UNLOAD, 118).
-define(S_ACTION_STARTED, 119).
-define(S_ACTION_DONE, 120).
-define(S_DISTANT, 121).
-define(S_CLIMATE, 122).
-define(S_TREE_SPAWN, 123).
-define(S_TREE_UPDATE, 124).
-define(S_TREE_REMOVE, 125).
-define(S_CONDITION, 126).
-define(S_RESPAWN, 127).
-define(S_CONTAINER, 128).
-define(S_CONTAINER_CLOSED, 129).

protocol_version() -> ?PROTO.

decode_frames(Buf) -> decode_frames(Buf, infinity).
decode_frames(Buf, Limit) when Limit =:= infinity; is_integer(Limit), Limit > 0 ->
    decode_frames(Buf, [], Limit).
decode_frames(Buf, Acc, 0) -> {ok, lists:reverse(Acc), Buf};
decode_frames(Buf, Acc, _) when byte_size(Buf) < 4 ->
    {ok, lists:reverse(Acc), Buf};
decode_frames(<<Len:32/little, _/binary>>, _, _) when Len > ?MAX_PAYLOAD ->
    {error, too_large};
decode_frames(<<Len:32/little, _/binary>>, _, _) when Len < 2 ->
    {error, bad_frame};
decode_frames(<<Len:32/little, Rest/binary>> = Buf, Acc, _) when byte_size(Rest) < Len ->
    {ok, lists:reverse(Acc), Buf};
decode_frames(<<Len:32/little, Payload:Len/binary, Tail/binary>>, Acc, Limit) ->
    case decode_msg(Payload) of
        {ok, Msg} ->
            Next = case Limit of infinity -> infinity; _ -> Limit-1 end,
            decode_frames(Tail, [Msg|Acc], Next);
        error -> {error, bad_msg}
    end.

decode_msg(<<164:16/little,Id:8,Actor:64/little,Target:64/little,X:32/little-float,Y:32/little-float,Z:32/little-float,Rest/binary>>) when Id>=1,Id=<16,Actor>0,Target>0,Actor=/=Target->
    case yonder:decode_string(Rest) of {Text,<<>>} when byte_size(Text)>0,byte_size(Text)=<160->{ok,{emote,Id,Actor,Target,X,Y,Z,Text}};_->error end;
decode_msg(<<27:16/little,A:16/little,K:8,X:16/little,Y:16/little,E:8,Id:64/little,
             Arg:64/little,Aux:64/little,Rest/binary>>) when A>=2200,A=<2240,K=/=12,K=/=13 ->
    case yonder:decode_string(Rest) of
        {Text,<<>>} when byte_size(Text)=<512->{ok,{civic_context,A,{K,X,Y,E,Id},Arg,Aux,Text}};
        _->error end;
decode_msg(<<26:16/little,Source:64/little,Target:64/little,Count:16/little,Rows/binary>>)
  when Source=/=Target,Count>0,Count=<60,byte_size(Rows)=:=Count*8 ->
    Ids=[Id||<<Id:64/little>><=Rows],
    case lists:all(fun(Id)->Id>0 end,Ids) andalso length(lists:usort(Ids))=:=Count of
        true->{ok,{container_transfer,Source,Target,Ids}};false->error end;
decode_msg(<<25:16/little,X:16/little,Y:16/little>>)->{ok,{environment_recover,X,Y}};
decode_msg(<<24:16/little,X:16/little,Y:16/little>>)->{ok,{ecology_recover,X,Y}};
decode_msg(<<158:16/little,X:16/little,Y:16/little,Packet/binary>>) when byte_size(Packet)=<1164 ->
    {ok,{ecology,X,Y,Packet}};
decode_msg(<<23:16/little,Op:8,Id:64/little,Tool:64/little,Rest/binary>>) when Op=<1 ->
    case yonder:decode_string(Rest) of {Text,<<>>} when byte_size(Text)=<640->{ok,{identity,1400+Op,Id,Tool,Text}};_->error end;
decode_msg(<<22:16/little,Op:8,Cid:64/little,Id:64/little>>) when Op=<2 ->
    {ok,{container_command,Op,Cid,Id}};
decode_msg(<<21:16/little,Source:64/little,Target:64/little,Type:16/little>>) ->
    case yonder:item_type_from_id(Type) of T when T=:=water;T=:=ink->{ok,{pour_fluid,Source,Target,T}};_->error end;
decode_msg(<<20:16/little,Op:8,Tid:64/little,Rev:32/little,Id:64/little,Qty:32/little>>) when Op=<5 -> {ok,{trade,Op,Tid,Rev,Id,Qty}};
decode_msg(<<19:16/little,Op:8,Id:64/little,Aux:64/little,Rest/binary>>) when Op=<18 ->
    case yonder:decode_string(Rest) of {Text,<<>>} when byte_size(Text)=<8192->{ok,{document,Op,Id,Aux,Text}};_->error end;
decode_msg(<<18:16/little,0:8>>) -> {ok,respawn};
decode_msg(<<18:16/little,1:8>>) -> {ok,{respawn,body}};
decode_msg(<<146:16/little,Seconds:32/little,Available:8,Rest/binary>>) when Seconds=<86400,Available=<1 ->
    case yonder:decode_string(Rest) of
        {Reason,R1}->case yonder:decode_string(R1) of
            {Tip,R2}->case yonder:decode_string(R2) of
                {Unavailable,<<>>}->{ok,{player_died,Seconds,Available=:=1,Reason,Tip,Unavailable}};
                _->error end;
            _->error end;
        _->error end;
decode_msg(<<17:16/little,Op:8,Target:64/little,Arg:64/little,Rest/binary>>) when Op=<34,Op=/=21,Op=/=23 ->
    case yonder:decode_string(Rest) of {Text,<<>>} when byte_size(Text)=<192->{ok,{civic,Op,Target,Arg,Text}};_->error end;
decode_msg(<<144:16/little,Mode:8,Speed:32/little-float,Slow:32/little-float,Walk:32/little-float,Exit:32/little-float,Climb:32/little-float,Exhausted:32/little-float>>) when Mode=<3 ->
    {ok,{locomotion,lists:nth(Mode+1,[walking,climbing,falling,diving]),Speed,Slow,Walk,Exit,Climb,Exhausted}};
decode_msg(<<142:16/little,Kind:8,Actor:64/little,Life:64/little,Seq:32/little,Target:64/little,Phase:8,Stance:8,Ms:32/little,Main:64/little,Off:64/little>>) when Kind=<1,Phase=<7,Stance=<2 ->
    {ok,{combat_state,Kind,Actor,Life,Seq,Target,Phase,Stance,Ms,Main,Off}};
decode_msg(<<143:16/little,Actor:64/little,Seq:32/little,Target:64/little,Hit:32/little-float,Broken:8>>) when Broken=<1 ->
    {ok,{combat_outcome,Actor,Seq,Target,Hit,Broken=:=1}};
decode_msg(<<16:16/little,Op:8,Seq:32/little,Target:64/little>>) when Op=<18 -> {ok,{combat,Op,Seq,Target}};
decode_msg(<<14:16/little,Id:16/binary,Revision:64/little,Payload/binary>>) when byte_size(Payload)=<8250 ->
    case decode_msg(Payload) of
        {ok,Inner}->case durable_command(Inner) of true->{ok,{command,Id,Revision,Inner}}; false->error end;
        _->error
    end;
decode_msg(<<15:16/little,Op:8,Id:64/little,Mate:64/little,Rest/binary>>) when Op=:=1;Op=:=2 ->
    case yonder:decode_string(Rest) of
        {Name,<<>>} when byte_size(Name)=<48->{ok,{animal_command,Op,Id,Mate,Name}};
        _->error end;
decode_msg(<<?C_HANDSHAKE:16/little, Ver:16/little>>) ->
    {ok, {handshake, Ver}};
decode_msg(<<?C_LOGIN:16/little, Rest/binary>>) ->
    case yonder:decode_string(Rest) of
        {User, Rest2} ->
            case yonder:decode_string(Rest2) of
                {Pass, _} -> {ok, {login, User, Pass}};
                error -> error
            end;
        error ->
            error
    end;
decode_msg(<<?C_MOVE:16/little, Seq:32/little, Yaw:32/little-float, Fwd:8/signed, Strafe:8/signed, Vertical:8/signed>>) ->
    {ok, {move_intent, Seq, Yaw, Fwd, Strafe, Vertical}};
decode_msg(<<13:16/little, Nonce:64/little>>) -> {ok, {probe, Nonce}};
decode_msg(<<130:16/little, Seq:32/little, X:32/little-float, Y:32/little-float,
             Z:32/little-float, Yaw:32/little-float>>) ->
    {ok, {input_ack, Seq, X, Y, Z, Yaw}};
decode_msg(<<131:16/little, Nonce:64/little>>) -> {ok, {probe_reply, Nonce}};
decode_msg(<<133:16/little,Revision:64/little>>) -> {ok,{command_revision,Revision}};
decode_msg(<<134:16/little,Id:16/binary,Status:8,Revision:64/little>>) when Status=<3 -> {ok,{command_result,Id,Status,Revision}};
decode_msg(<<132:16/little,Count:16/little,Rows/binary>>)
        when Count > 0, Count =< 256, byte_size(Rows) =:= Count*24 ->
    {ok,{pose_batch,[{Id,X,Y,Z,Yaw} || <<Id:64/little,X:32/little-float,Y:32/little-float,
        Z:32/little-float,Yaw:32/little-float>> <= Rows]}};
decode_msg(<<?C_FORAGE:16/little>>) ->
    {ok, forage};
decode_msg(<<?C_CRAFT:16/little>>) ->
    {ok, craft_wall};
decode_msg(<<?C_DROP:16/little>>) ->
    {ok, drop_selected};
decode_msg(<<?C_DROP:16/little,Count:16/little,Rows/binary>>)
  when Count>0,Count=<60,byte_size(Rows)=:=Count*8 ->
    {ok,{drop_items,[Id||<<Id:64/little>><=Rows]}};
decode_msg(<<28:16/little,Count:16/little,Rows/binary>>)
  when Count>0,Count=<60,byte_size(Rows)=:=Count*8 ->
    {ok,{drop_pile,[Id||<<Id:64/little>><=Rows]}};
decode_msg(<<?C_PLACE:16/little, Kind:8, X:16/little, Y:16/little>>) ->
    Edge = case Kind of
        0 -> {h, X, Y};
        1 -> {v, X, Y};
        _ -> undefined
    end,
    case Edge of
        undefined -> error;
        _ -> {ok, {place_wall, Edge}}
    end;
decode_msg(<<?C_DIG:16/little>>) ->
    {ok, dig};
decode_msg(<<?C_SELECT:16/little, Slot:8>>) ->
    {ok, {select_item, Slot}};
decode_msg(<<?C_CHAT:16/little, Rest/binary>>) ->
    case yonder:decode_string(Rest) of
        {Text, _} -> {ok, {chat, Text}};
        error -> error
    end;
decode_msg(<<?C_CONTEXT_QUERY:16/little,Token:32/little,13:8,0:16,0:16,0,
             Id:64/little,Child:64/little>>) when Id>0,Child>0 ->
    {ok,{context_query,Token,{13,0,0,0,Id,Child}}};
decode_msg(<<?C_CONTEXT_ACT:16/little,Act:16/little,13:8,0:16,0:16,0,
             Id:64/little,Child:64/little>>) when Id>0,Child>0 ->
    {ok,{context_act,Act,{13,0,0,0,Id,Child}}};
decode_msg(<<?C_CONTEXT_QUERY:16/little,Token:32/little,12:8,Slot:16/little,0:16/little,
             0:8,Id:64/little,Child:64/little>>) when Slot<8,Child>0 ->
    {ok,{context_query,Token,{12,Slot,0,0,Id,Child}}};
decode_msg(<<?C_CONTEXT_ACT:16/little,Act:16/little,12:8,Slot:16/little,0:16/little,
             0:8,Id:64/little,Child:64/little>>) when Slot<8,Child>0 ->
    {ok,{context_act,Act,{12,Slot,0,0,Id,Child}}};
decode_msg(<<?C_CONTEXT_QUERY:16/little, Token:32/little, Kind:8, X:16/little, Y:16/little,
             Edge:8, Id:64/little>>) when Kind=/=12,Kind=/=13 ->
    {ok, {context_query, Token, {Kind, X, Y, Edge, Id}}};
decode_msg(<<?C_CONTEXT_ACT:16/little, Act:16/little, Kind:8, X:16/little, Y:16/little,
             Edge:8, Id:64/little>>) when Kind=/=12,Kind=/=13 ->
    {ok, {context_act, Act, {Kind, X, Y, Edge, Id}}};
decode_msg(<<?S_SNAPSHOT:16/little, Rest/binary>>) ->
    decode_snapshot(Rest);
decode_msg(<<137:16/little,Epoch:64/little,Rest/binary>>)->
    case decode_chunk(Rest) of {ok,{chunk_data,Chunk}}->{ok,{chunk_begin,Epoch,Chunk}}; _->error end;
decode_msg(<<138:16/little,Epoch:64/little,Offset:32/little,Last:8,X:16/little,Y:16/little,Rest/binary>>)->
    case decode_chunk(<<X:16/little,Y:16/little,0:16,0:16,0:32,0:8,0:2048,Rest/binary>>) of
        {ok,{chunk_data,Chunk}}->{ok,{object_page,Epoch,Offset,Last,maps:without([tw,th,corners,habitat],Chunk)}}; _->error end;
decode_msg(<<?S_CHUNK:16/little, Rest/binary>>) ->
    decode_chunk(Rest);
decode_msg(<<?S_CHUNK_UNLOAD:16/little, Cx:16/little, Cy:16/little>>) ->
    {ok, {chunk_unload, Cx, Cy}};
decode_msg(<<?S_DISTANT:16/little, Rest/binary>>) ->
    decode_distant(Rest);
decode_msg(<<?S_CLIMATE:16/little, Rest/binary>>) ->
    decode_climate(Rest);
decode_msg(<<?S_TREE_SPAWN:16/little, Rest/binary>>) ->
    case take_tree(Rest) of
        {Tree, _} -> {ok, {tree_spawned, Tree}};
        error -> error
    end;
decode_msg(<<?S_TREE_UPDATE:16/little, Rest/binary>>) ->
    case take_tree(Rest) of
        {Tree, _} -> {ok, {tree_updated, Tree}};
        error -> error
    end;
decode_msg(<<?S_TREE_REMOVE:16/little, Id:64/little>>) ->
    {ok, {tree_removed, Id}};
decode_msg(<<?S_CONDITION:16/little, Rest/binary>>) ->
    decode_condition(Rest);
decode_msg(<<?S_RESPAWN:16/little, X:32/little-float, Y:32/little-float,
             Z:32/little-float, Yaw:32/little-float>>) ->
    {ok, {player_respawned, X, Y, Z, Yaw}};
decode_msg(<<?S_CONTAINER:16/little, Rest/binary>>) ->
    decode_container(Rest);
decode_msg(<<?S_CONTAINER_CLOSED:16/little, Id:64/little>>) ->
    {ok, {container_closed, Id}};
decode_msg(<<148:16/little,A:16/little,Id:64/little,T:16/little,X:32/little-float,Y:32/little-float,Yaw:32/little-float>>) when A>=800,A=<804,T=:=A-800+187->
    {ok,{vessel_preview,A,Id,T,X,Y,Yaw}};
decode_msg(<<149:16/little,Id:64/little,Done:8,Rest/binary>>) when Done=<1->
    case yonder:decode_string(Rest) of {Text,<<>>}->{ok,{vessel_construction,Id,Done,Text}};_->error end;
decode_msg(<<147:16/little,Id:64/little,T:16/little,X:32/little-float,Y:32/little-float,
    Yaw:32/little-float,Speed:32/little-float,Throttle:32/little-float,Flags:8,Damage:8,Helm:64/little,N:8,
    Rows:(N*20)/binary,WindX:32/little-float,WindY:32/little-float,Kg:32/little-float,Capacity:32/little-float,
    People:8,Animals:8,Berths:8>>) when T>=187,T=<191,N=<24,Flags=<7,Damage=<100,People=<24,N=<People,Animals=<Berths,Berths=<8->
    {ok,{vessel_state,#{id=>Id,type=>T,x=>X,y=>Y,yaw=>Yaw,speed=>Speed,throttle=>Throttle,
        flags=>Flags,damage=>Damage,helm=>Helm,passengers=>
            [#{id=>Pid,x=>LX,y=>LY,z=>LZ}||<<Pid:64/little,LX:32/little-float,LY:32/little-float,LZ:32/little-float>><=Rows],
        wind=>#{x=>WindX,y=>WindY},cargo_kg=>Kg,capacity_kg=>Capacity,people=>People,animals=>Animals,berths=>Berths}}};
decode_msg(<<150:16/little,Body/binary>>) when byte_size(Body)>=185, binary_part(Body,byte_size(Body)-10,2)=:=<<77,84>> ->
    N=byte_size(Body)-10,<<Base:N/binary,77,84,Mount:64/little>>=Body,
    case decode_msg(<<150:16/little,Base/binary>>) of
        {ok,{equipment,Id,Life,Rev,Rows,As,Cart}} when Mount=:=0;Mount bsr 56=:=5,Cart=:=0 ->
            {ok,{equipment,Id,Life,Rev,Rows,As,Cart,Mount}};_->error end;
decode_msg(<<150:16/little,Body/binary>>) when byte_size(Body)>=175, binary_part(Body,byte_size(Body)-10,2)=:=<<67,84>> ->
    N=byte_size(Body)-10,<<Base:N/binary,67,84,Cart:64/little>>=Body,
    case decode_msg(<<150:16/little,Base/binary>>) of
        {ok,{equipment,Id,Life,Rev,Rows,As}}->{ok,{equipment,Id,Life,Rev,Rows,As,Cart}};_->error end;
decode_msg(<<150:16/little,Id:64/little,Life:64/little,Revision:64/little,Rows:140/binary,N:8,Extra/binary>>) when N=<24->
    {AccessoryBytes,Dyes}=split_equipment_dyes(Extra),
    case {decode_msg(<<150:16/little,Id:64/little,Life:64/little,Revision:64/little,Rows/binary>>),decode_accessories(N,AccessoryBytes,[]),Dyes} of
        {{ok,{equipment,Id,Life,Revision,Values}},{ok,As},Cs} when is_list(Cs)->
            {ok,{equipment,Id,Life,Revision,apply_equipment_dyes(Values,Cs),As}};
        _->error end;
decode_msg(<<150:16/little,Id:64/little,Life:64/little,Revision:64/little,Rows:140/binary>>)->
    Parsed=[{I,T,M,Q,D}||<<I:64/little,T:16/little,M:8,Q:16/little,D:8>><=Rows],
    Indexed=lists:zip(lists:seq(0,9),Parsed),
    Valid=lists:all(fun({Slot,{I,T,M,Q,D}})->case I of
        0->T=:=65535 andalso M=:=255 andalso Q=:=0 andalso D=:=0;
        _->((T>=242 andalso T<292 andalso (T-242) rem 10=:=Slot) orelse
            (T>=371 andalso T<391 andalso (T-371) rem 10=:=Slot)) andalso Q=<10000 andalso D=<100 end end,Indexed),
    case Valid of false->error;true->
        Values=[case I of 0->{S,none};_->{S,#{id=>I,type=>yonder:item_type_from_id(T),material=>yonder:item_material_from_id(M),quality=>yonder:u16_to_ql(Q),damage=>D}} end||{S,{I,T,M,Q,D}}<-lists:zip(yonder_equipment:slots(),Parsed)],
        {ok,{equipment,Id,Life,Revision,Values}} end;
decode_msg(<<151:16/little,Kg:32/little-float,Low:32/little-float,High:32/little-float,Speed:32/little-float>>) when Kg>=0,Low>0,High>Low,Speed>=0,Speed=<1->
    {ok,{burden_state,#{kg=>Kg,comfortable=>Low,maximum=>High,speed=>Speed}}};
decode_msg(_) ->
    error.

encode_many(Msgs) ->
    [encode(M) || M <- Msgs].

encode({equipment,Id,Life,Revision,Rows,Accessories,Cart,Mount})->
    <<_:32/little,_:16/little,Body/binary>>=encode({equipment,Id,Life,Revision,Rows,Accessories,Cart}),
    pack(150,<<Body/binary,77,84,Mount:64/little>>);
encode({equipment,Id,Life,Revision,Rows,Accessories,Cart})->
    <<_:32/little,_:16/little,Body/binary>>=encode({equipment,Id,Life,Revision,Rows,Accessories}),
    pack(150,<<Body/binary,67,84,Cart:64/little>>);
encode({equipment,Id,Life,Revision,Rows,Accessories})->
    <<_:32/little,_:16/little,Body/binary>>=encode({equipment,Id,Life,Revision,Rows}),
    Extra=iolist_to_binary([<<Zone:8,(maps:get(id,I)):64/little,(yonder:item_type_id(maps:get(type,I))):16/little,
        (yonder:item_material_id(yonder_item:material(I))):8,(yonder:ql_to_u16(maps:get(quality,I))):16/little,
        (yonder_item:damage(I)):8,(yonder_goldsmithing:encode_detail(I))/binary>>||{Zone,I}<-Accessories]),
    pack(150,<<Body/binary,(length(Accessories)):8,Extra/binary,(encode_equipment_dyes(Rows))/binary>>);
encode({equipment,Id,Life,Revision,Rows})->
    Data=iolist_to_binary([case I of none-><<0:64,65535:16/little,255,0:16,0>>;
        _-><<(maps:get(id,I)):64/little,(yonder:item_type_id(maps:get(type,I))):16/little,
            (yonder:item_material_id(yonder_item:material(I))):8,(yonder:ql_to_u16(maps:get(quality,I))):16/little,(yonder_item:damage(I)):8>> end||{_,I}<-Rows]),
    pack(150,<<Id:64/little,Life:64/little,Revision:64/little,Data/binary>>);
encode({burden,P})->encode({burden_state,yonder_strength:load(P)});
encode({burden_state,B})->
    pack(151,<<(float(maps:get(kg,B))):32/little-float,(float(maps:get(comfortable,B))):32/little-float,
        (float(maps:get(maximum,B))):32/little-float,(float(maps:get(speed,B))):32/little-float>>);
encode({ecology,X,Y,Packet}) when byte_size(Packet)=<1164 ->pack(158,<<X:16/little,Y:16/little,Packet/binary>>);
encode({locomotion,Mode,Speed,Slow,Walk,Exit,Climb,Exhausted}) ->
    M=case Mode of walking->0;climbing->1;falling->2;diving->3 end,
    pack(144,<<M:8,Speed:32/little-float,Slow:32/little-float,Walk:32/little-float,Exit:32/little-float,Climb:32/little-float,Exhausted:32/little-float>>);
encode({combat_state,Kind,Actor,Life,Seq,Target,Phase,Stance,Ms,Main,Off})->
    pack(142,<<Kind:8,Actor:64/little,Life:64/little,Seq:32/little,Target:64/little,
        Phase:8,Stance:8,Ms:32/little,Main:64/little,Off:64/little>>);
encode({combat_outcome,Actor,Seq,Target,Hit,Broken})->
    pack(143,<<Actor:64/little,Seq:32/little,Target:64/little,Hit:32/little-float,(case Broken of true->1;_->0 end):8>>);
encode({animal_info,Id,Own,Text,Mates})->pack(141,<<Id:64/little,(case Own of true->1;false->0 end):8,
    (yonder:encode_string(Text))/binary,(length(Mates)):8,
    (iolist_to_binary([<<Mid:64/little,(yonder:encode_string(Label))/binary>>||{Mid,Label}<-Mates]))/binary>>);
encode({command_scope,World,Generation})->pack(135,<<(yonder:encode_string(World))/binary,Generation:64/little>>);
encode({command_revision,Revision}) -> pack(133,<<Revision:64/little>>);
encode({command_result,Id,Status,Revision}) -> pack(134,<<Id:16/binary,Status:8,Revision:64/little>>);
encode({pose_batch,Poses}) when length(Poses) > 0, length(Poses) =< 256 ->
    encode({packed_poses,<< <<Id:64/little,X:32/little-float,Y:32/little-float,
        Z:32/little-float,Yaw:32/little-float>> || {Id,X,Y,Z,Yaw} <- Poses >>});
encode({packed_poses,Rows}) when is_binary(Rows),byte_size(Rows)>0,
        byte_size(Rows) rem 24 =:= 0, byte_size(Rows) =< 256*24 ->
    pack(132,<<(byte_size(Rows) div 24):16/little,Rows/binary>>);
encode({input_ack, Seq, X, Y, Z, Yaw}) ->
    pack(130, <<Seq:32/little, X:32/little-float, Y:32/little-float,
                Z:32/little-float, Yaw:32/little-float>>);
encode({probe_reply, Nonce}) -> pack(131, <<Nonce:64/little>>);
encode({handshake_ok, Ver}) ->
    pack(?S_HANDSHAKE_OK, <<Ver:16/little>>);
encode({login_ok, Id, X, Y, Z, Yaw}) ->
    pack(?S_LOGIN_OK, <<Id:64/little, X:32/little-float, Y:32/little-float,
                        Z:32/little-float, Yaw:32/little-float>>);
encode({login_fail, Reason}) ->
    pack(?S_LOGIN_FAIL, yonder:encode_string(Reason));
encode({zone_snapshot, Snap}) ->
    pack(?S_SNAPSHOT, encode_snapshot(Snap));
encode({chunk_begin,Epoch,Chunk})->pack(137,<<Epoch:64/little,(encode_chunk(Chunk))/binary>>);
encode({object_page,Epoch,Offset,Last,#{x:=X,y:=Y,walls:=Walls,items:=Items,trees:=Trees}})->
    true=length(Walls)+length(Items)+length(Trees)=<64,
    pack(138,<<Epoch:64/little,Offset:32/little,Last:8,X:16/little,Y:16/little,
        (length(Walls)):16/little,(encode_walls(Walls))/binary,
        (length(Items)):16/little,(encode_items(Items))/binary,(length(Trees)):16/little,(encode_trees(Trees))/binary>>);
encode({chunk_data, Chunk}) ->
    pack(?S_CHUNK, encode_chunk(Chunk));
encode({chunk_unload, Cx, Cy}) ->
    pack(?S_CHUNK_UNLOAD, <<Cx:16/little, Cy:16/little>>);
encode({chunk_unload, {Cx, Cy}}) ->
    pack(?S_CHUNK_UNLOAD, <<Cx:16/little, Cy:16/little>>);
encode({distant_page,#{revision:=Revision,stride:=Stride,sx:=Sx,sy:=Sy,offset:=Offset,count:=N,corners:=Corners,occupancy:=Occ}}) ->
    true=N>0 andalso N=<1024 andalso byte_size(Corners)=:=N*5 andalso byte_size(Occ)=:=N,
    pack(136,<<Revision:64/little,Stride:16/little,Sx:16/little,Sy:16/little,Offset:32/little,N:16/little,Corners/binary,Occ/binary>>);
encode({distant_terrain, Grid}) ->
    pack(?S_DISTANT, encode_distant(Grid));
encode({vessel_preview,Action,{inv,Id},#{type:=T,vessel:=V}})->
    pack(148,<<Action:16/little,Id:64/little,(yonder:item_type_id(T)):16/little,
        (maps:get(x,V)):32/little-float,(maps:get(y,V)):32/little-float,(maps:get(yaw,V)):32/little-float>>);
encode({vessel_construction,#{id:=Id,vessel:=V}=I})->
    pack(149,<<Id:64/little,(case maps:get(launched,V) of true->1;false->0 end):8,
        (yonder:encode_string(yonder_vessel:describe(I)))/binary>>);
encode({vessel_state,#{id:=Id,type:=T,vessel:=V}=I}) ->
    Ps=maps:get(passengers,V),
    Rows= << <<Pid:64/little,(maps:get(x,A)):32/little-float,(maps:get(y,A)):32/little-float,(maps:get(z,A)):32/little-float>> || {Pid,A}<-lists:sort(maps:to_list(Ps)) >>,
    Flags=(case maps:get(anchored,V) of true->1;false->0 end) bor (case maps:get(mode,V) of rowing->2;sailing->0 end) bor (case maps:get(launched,V) of true->4;false->0 end),
    pack(147,<<Id:64/little,(yonder:item_type_id(T)):16/little,(maps:get(x,V)):32/little-float,(maps:get(y,V)):32/little-float,
        (maps:get(yaw,V)):32/little-float,(maps:get(speed,V)):32/little-float,(maps:get(throttle,V)):32/little-float,
        Flags:8,(yonder_item:damage(I)):8,(maps:get(helm,V)):64/little,(map_size(Ps)):8,Rows/binary,
        (maps:get(x,maps:get(wind,V,#{x=>1.0,y=>0.0}))):32/little-float,
        (maps:get(y,maps:get(wind,V,#{x=>1.0,y=>0.0}))):32/little-float,
        (yonder_vessel:cargo_weight(I)):32/little-float,
        (maps:get(kg,yonder_vessel:spec(T))):32/little-float,
        (maps:get(people,yonder_vessel:spec(T))):8,(map_size(maps:get(animals,V))):8,
        (maps:get(animals,yonder_vessel:spec(T))):8>>);
encode({environment_delta,X,Y,Base,R,B}) when byte_size(B)=<2048->
    pack(160,<<X:16/little,Y:16/little,Base:64/little,R:64/little,B/binary>>);
encode({environment,X,Y,R,B}) when byte_size(B)=:=6144->
    pack(159,<<X:16/little,Y:16/little,R:64/little,B/binary>>);
encode({climate, Clim}) ->
    pack(?S_CLIMATE, encode_climate(Clim));
encode({tree_spawned, Tree}) ->
    pack(?S_TREE_SPAWN, encode_tree(Tree));
encode({tree_updated, Tree}) ->
    pack(?S_TREE_UPDATE, encode_tree(Tree));
encode({tree_removed, Id}) ->
    pack(?S_TREE_REMOVE, <<Id:64/little>>);
encode({player_joined, Id, X, Y, Z, Yaw, Name}) ->
    pack(?S_JOINED, <<Id:64/little, X:32/little-float, Y:32/little-float,
                      Z:32/little-float, Yaw:32/little-float,
                      (yonder:encode_string(Name))/binary>>);
encode({player_left, Id}) ->
    pack(?S_LEFT, <<Id:64/little>>);
encode({player_moved, Id, X, Y, Z, Yaw}) ->
    pack(?S_MOVED, <<Id:64/little, X:32/little-float, Y:32/little-float,
                     Z:32/little-float, Yaw:32/little-float>>);
encode({corners_updated, Corners}) ->
    Count = length(Corners),
    Body = << <<Cx:16/little, Cy:16/little, H:32/little-signed, (yonder:material_id(M)):8>>
              || {Cx, Cy, H, M} <- Corners >>,
    pack(?S_CORNERS, <<Count:16/little, Body/binary>>);
encode({emote,Id,Actor,Target,X,Y,Z,Text})->
    pack(164,<<Id:8,Actor:64/little,Target:64/little,X:32/little-float,Y:32/little-float,Z:32/little-float,(yonder:encode_string(Text))/binary>>);
encode(trap_alarm)->pack(162,<<>>);
encode({player_posture,Actor,Life,Revision,Mode,Support,Slot,Height,Yaw})->
    pack(163,<<Actor:64/little,Life:64/little,Revision:64/little,Mode:8,Support:64/little,Slot:8,Height:32/little-float,Yaw:32/little-float>>);
encode({trap_discovered,Id})->pack(161,<<Id:64/little>>);
encode({item_spawned, #{id := Id, tile_x := Tx, tile_y := Ty, ox := Ox, oy := Oy} = Original}) ->
    Item=yonder_trap:public(Original),T=maps:get(type,Item),Q=maps:get(quality,Item),
    Death = case maps:get(death_spawn, Item, false) of true -> 1; _ -> 0 end,
    pack(?S_ITEM_SPAWN, <<Id:64/little, (yonder:item_type_id(T)):16/little,
                          (yonder:item_material_id(yonder_item:material(Item))):8,
                          (yonder:ql_to_u16(Q)):16/little, (yonder_item:damage(Item)):8,
                          (yonder_item:kg_to_u32(yonder_item:weight(Item))):32/little,
                          Tx:16/little, Ty:16/little,
                          Ox:32/little-float, Oy:32/little-float, Death:8, (encode_render(Original))/binary>>);
encode({item_removed, Id}) ->
    pack(?S_ITEM_REMOVE, <<Id:64/little>>);
encode({wall_removed,{A,X,Y}}) -> pack(139,<<(case A of h->0;v->1 end):8,X:16/little,Y:16/little>>);
encode({wall_placed, {KindAtom, X, Y}, Type, Q}) ->
    Kind = case KindAtom of h -> 0; v -> 1 end,
    pack(?S_WALL, <<Kind:8, X:16/little, Y:16/little, (yonder:item_type_id(Type)):16/little,
                    (yonder:ql_to_u16(Q)):16/little>>);
encode({inventory, Player}) ->
    pack(?S_INV, encode_inventory(Player));
encode({Kind,Count,Capacity}) when Kind=:=action_queued; Kind=:=action_queue ->
    pack(140,<<Count:8,Capacity:8>>);
encode({skills, #{skills := Skills}=Player}) ->
    All=Skills#{lawkeeper=>yonder_civic_service:skill(Player)},
    %% Truncate skill snapshots so 9.995 never announces level 10 early.
    pack(?S_SKILLS, << <<(max(100,min(10000,floor(maps:get(S,All,1.0)*100)))):16/little>> || S<-yonder_catalogue:skills() >>);
encode({lock_edges,Edges})->
    iolist_to_binary(lock_edge_pages(Edges,1));
encode({log, Text}) ->
    pack(?S_LOG, yonder:encode_string(Text));
encode({error, Text}) ->
    pack(?S_ERROR, yonder:encode_string(Text));
encode({chat, Name, Text}) ->
    pack(?S_CHAT, <<(yonder:encode_string(Name))/binary, (yonder:encode_string(Text))/binary>>);
encode({context_menu, Token, Acts}) ->
    Body = lists:foldl(
        fun({Id, Label}, Acc) ->
            <<Acc/binary, Id:16/little, (yonder_expansion:group(Id)):8,
              (yonder:encode_string(Label))/binary>>
        end,
        <<>>,
        Acts
    ),
    pack(?S_CONTEXT_MENU, <<Token:32/little, (length(Acts)):8, Body/binary>>);
encode({action_started, Act, DurationMs, Label}) ->
    pack(?S_ACTION_STARTED, <<Act:16/little, DurationMs:32/little, (yonder:encode_string(Label))/binary>>);
encode({action_done, Act, Status}) ->
    pack(?S_ACTION_DONE, <<Act:16/little, Status:8>>);
encode({player_condition, #{stamina := _} = Cond}) ->
    pack(?S_CONDITION, encode_condition(Cond));
encode({player_condition, Player}) when is_map(Player) ->
    pack(?S_CONDITION, encode_condition(maps:get(condition, Player, yonder_condition:new())));
encode({player_died,Seconds,Available,Reason,Tip,Unavailable}) ->
    Flag=case Available of true->1;false->0 end,
    pack(146,<<Seconds:32/little,Flag:8,(yonder:encode_string(Reason))/binary,
        (yonder:encode_string(Tip))/binary,(yonder:encode_string(Unavailable))/binary>>);
encode({player_respawned, X, Y, Z, Yaw}) ->
    pack(?S_RESPAWN, <<X:32/little-float, Y:32/little-float,
                       Z:32/little-float, Yaw:32/little-float>>);
encode({container, Id, Label, Items}) ->
    pack(?S_CONTAINER, encode_container(Id, Label, Items));
encode({print_progress,Id,Done,Pages})->pack(156,<<Id:64/little,Done:16/little,Pages:16/little>>);
encode({trade_closed,Text})->pack(155,yonder:encode_string(Text));
encode({trade_state,Tid,Rev,Phase,Name,Own,Other})->
    Flag=case Phase of preparing->1;_->0 end,
    pack(154,<<Tid:64/little,Rev:32/little,Flag:8,(yonder:encode_string(Name))/binary,
        (trade_side(Own))/binary,(trade_side(Other))/binary>>);
encode({document_view,Id,N,Count,Chars,Q,Mode,Text,Clue})->pack(152,<<Id:64/little,N:16/little,Count:16/little,Chars:32/little,(round(Q*100)):16/little,Mode:8,(yonder:encode_string(Text))/binary,(yonder:encode_string(Clue))/binary>>);
encode({document_saved,Id})->pack(153,<<Id:64/little>>);
encode({civic_state,Summary,Rows})->encode({civic_context_state,0,{0,0,0,0,0},Summary,Rows});
encode({civic_context_state,A,{K,X,Y,E,Id},Summary,Rows})->
    Body=iolist_to_binary([civic_row(Row)||Row<-Rows]),
    pack(145,<<A:16/little,K:8,X:16/little,Y:16/little,E:8,Id:64/little,
        (yonder:encode_string(Summary))/binary,(length(Rows)):16/little,Body/binary>>);
encode({container_closed, Id}) ->
    pack(?S_CONTAINER_CLOSED, <<Id:64/little>>).

encode_client({ecology_recover,X,Y})->pack(24,<<X:16/little,Y:16/little>>);
encode_client(respawn) -> pack(18,<<0:8>>);
encode_client({respawn,body}) -> pack(18,<<1:8>>);
encode_client({command,Id,Revision,Inner}) ->
    <<_:32/little,Payload/binary>>=encode_client_raw(Inner),
    true=durable_command(Inner),pack(14,<<Id:16/binary,Revision:64/little,Payload/binary>>);
encode_client(Msg) ->
    case durable_command(Msg) of
        true->encode_client({command,crypto:strong_rand_bytes(16),0,Msg});
        false->encode_client_raw(Msg)
    end.
durable_command(Msg) when Msg=:=forage; Msg=:=craft_wall; Msg=:=drop_selected; Msg=:=dig -> true;
durable_command({drop_items,_})->true;
durable_command({drop_pile,_})->true;
durable_command({container_transfer,_,_,_})->true;
durable_command({trade,4,_,_,_,_})->true;
durable_command({container_command,Op,_,_}) when Op>0->true;
durable_command({pour_fluid,_,_,_})->true;
durable_command({identity,_,_,_,_})->true;
durable_command({document,Op,_,_,_}) when Op>0,Op=<10;Op=:=13;Op=:=14;Op>=16,Op=<18->true;
durable_command({combat,Op,_,_}) when Op>=7->true;
durable_command({animal_command,_,_,_,_})->true;
durable_command({civic_context,A,_,_,_,_})->not lists:member(A,[2200,2235,2236,2237]);
durable_command({civic,Op,_,_,_}) when Op>0,Op=/=24->true;
durable_command({place_wall,_})->true;
durable_command({select_item,_})->true;
durable_command({context_act,Act,_}) when Act>=1960,Act=<1975->false;
durable_command({context_act,Act,_}) when Act>1->true;
durable_command(_)->false.

encode_client_raw({civic_context,A,{K,X,Y,E,Id},Arg,Aux,Text})->
    pack(27,<<A:16/little,K:8,X:16/little,Y:16/little,E:8,Id:64/little,
        Arg:64/little,Aux:64/little,(yonder:encode_string(Text))/binary>>);
encode_client_raw({container_transfer,Source,Target,Ids}) when length(Ids)>0,length(Ids)=<60 ->
    pack(26,<<Source:64/little,Target:64/little,(length(Ids)):16/little,
        (<< <<Id:64/little>> || Id<-Ids >>)/binary>>);
encode_client_raw({container_command,Op,Cid,Id})->pack(22,<<Op:8,Cid:64/little,Id:64/little>>);
encode_client_raw({pour_fluid,Source,Target,Type})->pack(21,<<Source:64/little,Target:64/little,(yonder:item_type_id(Type)):16/little>>);
encode_client_raw({trade,Op,Tid,Rev,Id,Qty})->pack(20,<<Op:8,Tid:64/little,Rev:32/little,Id:64/little,Qty:32/little>>);
encode_client_raw({identity,A,Id,Tool,Text})->pack(23,<<(A-1400):8,Id:64/little,Tool:64/little,(yonder:encode_string(Text))/binary>>);
encode_client_raw({document,Op,Id,Aux,Text})->pack(19,<<Op:8,Id:64/little,Aux:64/little,(yonder:encode_string(Text))/binary>>);
encode_client_raw({civic,Op,Target,Arg,Text})->pack(17,<<Op:8,Target:64/little,Arg:64/little,(yonder:encode_string(Text))/binary>>);
encode_client_raw({combat,Op,Seq,Target})->pack(16,<<Op:8,Seq:32/little,Target:64/little>>);
encode_client_raw({animal_command,Op,Id,Mate,Name})->pack(15,<<Op:8,Id:64/little,Mate:64/little,(yonder:encode_string(Name))/binary>>);
encode_client_raw({handshake, Ver}) ->
    pack(?C_HANDSHAKE, <<Ver:16/little>>);
encode_client_raw({login, User, Pass}) ->
    pack(?C_LOGIN, <<(yonder:encode_string(User))/binary, (yonder:encode_string(Pass))/binary>>);
encode_client_raw({probe, Nonce}) -> pack(13, <<Nonce:64/little>>);
encode_client_raw({move_intent, Seq, Yaw, Fwd, Strafe, Vertical}) ->
    pack(?C_MOVE, <<Seq:32/little, Yaw:32/little-float, Fwd:8/signed, Strafe:8/signed, Vertical:8/signed>>);
encode_client_raw({move_intent, Seq, Yaw, Fwd, Strafe}) ->
    encode_client_raw({move_intent,Seq,Yaw,Fwd,Strafe,0});
encode_client_raw(forage) ->
    pack(?C_FORAGE, <<>>);
encode_client_raw(craft_wall) ->
    pack(?C_CRAFT, <<>>);
encode_client_raw(drop_selected) ->
    pack(?C_DROP, <<>>);
encode_client_raw({drop_items,Ids}) when length(Ids)>0,length(Ids)=<60 ->
    pack(?C_DROP,<<(length(Ids)):16/little,(<< <<Id:64/little>> || Id<-Ids >>)/binary>>);
encode_client_raw({drop_pile,Ids}) when length(Ids)>0,length(Ids)=<60 ->
    pack(28,<<(length(Ids)):16/little,(<< <<Id:64/little>> || Id<-Ids >>)/binary>>);
encode_client_raw({place_wall, {KindAtom, X, Y}}) ->
    Kind = case KindAtom of h -> 0; v -> 1 end,
    pack(?C_PLACE, <<Kind:8, X:16/little, Y:16/little>>);
encode_client_raw(dig) ->
    pack(?C_DIG, <<>>);
encode_client_raw({select_item, Slot}) ->
    pack(?C_SELECT, <<Slot:8>>);
encode_client_raw({chat, Text}) ->
    pack(?C_CHAT, yonder:encode_string(Text));
encode_client_raw({context_query,Token,{13,0,0,0,Id,Child}}) ->
    pack(?C_CONTEXT_QUERY,<<Token:32/little,13,0:16,0:16,0,Id:64/little,Child:64/little>>);
encode_client_raw({context_act,Act,{13,0,0,0,Id,Child}}) ->
    pack(?C_CONTEXT_ACT,<<Act:16/little,13,0:16,0:16,0,Id:64/little,Child:64/little>>);
encode_client_raw({context_query,Token,{12,Slot,0,0,Id,Child}}) ->
    pack(?C_CONTEXT_QUERY,<<Token:32/little,12:8,Slot:16/little,0:16/little,0:8,Id:64/little,Child:64/little>>);
encode_client_raw({context_act,Act,{12,Slot,0,0,Id,Child}}) ->
    pack(?C_CONTEXT_ACT,<<Act:16/little,12:8,Slot:16/little,0:16/little,0:8,Id:64/little,Child:64/little>>);
encode_client_raw({context_query, Token, {Kind, X, Y, Edge, Id}}) ->
    pack(?C_CONTEXT_QUERY, <<Token:32/little, Kind:8, X:16/little, Y:16/little, Edge:8, Id:64/little>>);
encode_client_raw({context_act, Act, {Kind, X, Y, Edge, Id}}) ->
    pack(?C_CONTEXT_ACT, <<Act:16/little, Kind:8, X:16/little, Y:16/little, Edge:8, Id:64/little>>).

%% Keep each reliable overlay page small, including a reset for empty sets.
lock_edge_pages(Edges,Reset)->
    {Page,Rest}=lists:split(min(1024,length(Edges)),Edges),
    Frame=pack(157,<<Reset:8,(length(Page)):16/little, << <<(case A of h->0;v->1 end):8,X:16/little,Y:16/little>> || {A,X,Y}<-Page >>/binary>>),
    [Frame|case Rest of []->[];_->lock_edge_pages(Rest,0) end].

pack(Id, Payload) ->
    Body = <<Id:16/little, Payload/binary>>,
    <<(byte_size(Body)):32/little, Body/binary>>.

encode_snapshot(#{width := W, height := H, chunk_size := CS,
                  water_height := Water, players := Players}) ->
    PlayerBin = encode_players(Players),
    <<W:16/little, H:16/little, CS:16/little, Water:32/little-signed,
      (length(Players)):16/little, PlayerBin/binary>>.

encode_chunk(#{x := Cx, y := Cy, tw := Tw, th := Th,
               corners := Corners, walls := Walls, items := Items} = Chunk) ->
    Trees = maps:get(trees, Chunk, []),
    CornerBin = encode_corner_list(Corners),
    true = byte_size(CornerBin) =:= (Tw+1)*(Th+1)*5,
    WallBin = encode_walls(Walls),
    ItemBin = encode_items(Items),
    TreeBin = encode_trees(Trees),
    Habitat=maps:get(habitat,Chunk,<<0:2048>>),true=byte_size(Habitat)=:=256,
    <<Cx:16/little, Cy:16/little, Tw:16/little, Th:16/little, CornerBin/binary,Habitat/binary,
      (length(Walls)):16/little, WallBin/binary,
      (length(Items)):16/little, ItemBin/binary,
      (length(Trees)):16/little, TreeBin/binary>>.

encode_distant(#{stride := Stride, sx := Sx, sy := Sy, corners := Corners} = Grid) ->
    Occ = maps:get(tree_occupancy, Grid, lists:duplicate(Sx * Sy, 0)),
    OccBin = << <<C:8>> || C <- Occ >>,
    <<Stride:16/little, Sx:16/little, Sy:16/little,
      (encode_corner_list(Corners))/binary, OccBin/binary>>.

encode_climate(#{time_of_day_ms := Tod, day_length_ms := Day,
                 calendar_day := Cal, systems := Systems}=Climate) ->
    Count = min(16, length(Systems)),
    Body = encode_systems(lists:sublist(Systems, Count), <<>>),
    <<Tod:32/little, Day:32/little, Cal:32/little, (maps:get(world_height,Climate,1)):32/little, (float(maps:get(temperature_override,Climate,-1.0))):32/little-float, Count:8, Body/binary>>.

encode_systems([], Acc) ->
    Acc;
encode_systems([#{kind := K, intensity := I, x := X, y := Y,
                  radius := R, vx := Vx, vy := Vy} | Rest], Acc) ->
    encode_systems(Rest, <<Acc/binary, (yonder_climate:kind_id(K)):8, I:8,
                           X:32/little-float, Y:32/little-float,
                           R:32/little-float, Vx:32/little-float,
                           Vy:32/little-float>>).

encode_corner_list(Corners) when is_binary(Corners) -> Corners;
encode_corner_list(Corners) ->
    << <<Ht:32/little-signed, (yonder:material_id(Mat)):8>> || {Ht, Mat} <- Corners >>.

encode_walls(WallList) ->
    lists:foldl(
        fun({{KindAtom, X, Y}, {Type, Q}}, Acc) ->
            Kind = case KindAtom of h -> 0; v -> 1 end,
            <<Acc/binary, Kind:8, X:16/little, Y:16/little,
              (yonder:item_type_id(Type)):16/little, (yonder:ql_to_u16(Q)):16/little>>
        end,
        <<>>,
        WallList
    ).

encode_items(ItemList) ->
    lists:foldl(
        fun(#{id := Id, tile_x := Tx, tile_y := Ty,
              ox := Ox, oy := Oy} = Original, Acc) ->
            Item=yonder_trap:public(Original),T=maps:get(type,Item),Q=maps:get(quality,Item),
            <<Acc/binary, Id:64/little, (yonder:item_type_id(T)):16/little,
              (yonder:item_material_id(yonder_item:material(Item))):8,
              (yonder:ql_to_u16(Q)):16/little, (yonder_item:damage(Item)):8,
              (yonder_item:kg_to_u32(yonder_item:weight(Item))):32/little,
              Tx:16/little, Ty:16/little,
              Ox:32/little-float, Oy:32/little-float, (encode_render(Original))/binary>>
        end,
        <<>>,
        ItemList
    ).

encode_players(Players) ->
    lists:foldl(
        fun(#{id := Id, name := Name, x := X, y := Y, z := Z, yaw := Yaw}, Acc) ->
            <<Acc/binary, Id:64/little, X:32/little-float, Y:32/little-float,
              Z:32/little-float, Yaw:32/little-float, (yonder:encode_string(Name))/binary>>
        end,
        <<>>,
        Players
    ).

decode_snapshot(<<W:16/little, H:16/little, CS:16/little, Water:32/little-signed,
                  NP:16/little, Rest/binary>>) ->
    case decode_players(NP, Rest, []) of
        {Players, _} ->
            {ok, {zone_snapshot, #{
                width => W, height => H, chunk_size => CS,
                water_height => Water,
                players => lists:reverse(Players)
            }}};
        error ->
            error
    end;
decode_snapshot(_) ->
    error.

decode_chunk(<<Cx:16/little, Cy:16/little, Tw:16/little, Th:16/little, Rest/binary>>) ->
    NCorners = (Tw + 1) * (Th + 1),
    case take_corners(NCorners, Rest, []) of
        {Corners, <<Habitat:256/binary,NW:16/little, Rest2/binary>>} ->
            case take_walls(NW, Rest2, []) of
                {Walls, <<NI:16/little, Rest3/binary>>} ->
                    case take_items(NI, Rest3, []) of
                        {Items, <<NT:16/little, Rest4/binary>>} ->
                            case take_trees(NT, Rest4, []) of
                                {Trees, _} ->
                                    {ok, {chunk_data, #{
                                        x => Cx, y => Cy, tw => Tw, th => Th,
                                        corners => lists:reverse(Corners),habitat=>Habitat,
                                        walls => lists:reverse(Walls),
                                        items => lists:reverse(Items),
                                        trees => lists:reverse(Trees)
                                    }}};
                                error -> error
                            end;
                        error -> error
                    end;
                error -> error
            end;
        _ ->
            error
    end;
decode_chunk(_) ->
    error.

decode_distant(<<Stride:16/little, Sx:16/little, Sy:16/little, Rest/binary>>)
  when Sx > 0, Sy > 0 ->
    case take_corners(Sx * Sy, Rest, []) of
        {Corners, OccRest} ->
            case take_occupancy(Sx * Sy, OccRest, []) of
                {Occ, _} ->
                    {ok, {distant_terrain, #{
                        stride => Stride,
                        sx => Sx,
                        sy => Sy,
                        corners => lists:reverse(Corners),
                        tree_occupancy => lists:reverse(Occ)
                    }}};
                error ->
                    error
            end;
        error ->
            error
    end;
decode_distant(_) ->
    error.

decode_climate(<<Tod:32/little, Day:32/little, Cal:32/little, Height:32/little, Temp:32/little-float, Count:8, Rest/binary>>)
  when Count =< 16 ->
    case take_systems(Count, Rest, []) of
        {Systems, _} ->
            {ok, {climate, #{
                time_of_day_ms => Tod,
                day_length_ms => Day,
                calendar_day => Cal, world_height=>Height, temperature_override=>Temp,
                systems => lists:reverse(Systems)
            }}};
        error ->
            error
    end;
decode_climate(_) ->
    error.

take_systems(0, Rest, Acc) ->
    {Acc, Rest};
take_systems(N, <<Kind:8, I:8, X:32/little-float, Y:32/little-float,
                  R:32/little-float, Vx:32/little-float, Vy:32/little-float,
                  Rest/binary>>, Acc) ->
    case yonder_climate:kind_from_id(Kind) of
        undefined ->
            take_systems(N - 1, Rest, Acc);
        K ->
            take_systems(N - 1, Rest, [#{
                kind => K,
                intensity => I,
                x => X,
                y => Y,
                radius => R,
                vx => Vx,
                vy => Vy
            } | Acc])
    end;
take_systems(_, _, _) ->
    error.

take_corners(0, Rest, Acc) ->
    {Acc, Rest};
take_corners(N, <<Ht:32/little-signed, MatId:8, Rest/binary>>, Acc) ->
    take_corners(N - 1, Rest, [{Ht, yonder:material_from_id(MatId)} | Acc]);
take_corners(_, _, _) ->
    error.

take_walls(0, Rest, Acc) ->
    {Acc, Rest};
take_walls(N, <<Kind:8, X:16/little, Y:16/little, Type:16/little, Q:16/little, Rest/binary>>, Acc) ->
    Edge = case Kind of
        0 -> {h, X, Y};
        1 -> {v, X, Y};
        _ -> undefined
    end,
    case Edge of
        undefined -> error;
        _ ->
            take_walls(N - 1, Rest, [
                {Edge, {yonder:item_type_from_id(Type), yonder:u16_to_ql(Q)}} | Acc
            ])
    end;
take_walls(_, _, _) ->
    error.

take_items(0, Rest, Acc) ->
    {Acc, Rest};
take_items(N, <<Id:64/little,T:16/little,Mat:8,Q:16/little,Dmg:8,Wg:32/little,
                Tx:16/little,Ty:16/little,Ox:32/little-float,Oy:32/little-float,
                Cell:64/little,Z:32/little-float,_Light:32/little,Flag:8,Tail/binary>>,Acc) when Flag=<1 ->
    Size=case Flag of 0->0;1->22 end,
    case Tail of
        <<_Mine:Size/binary,8192:16/little,PileCount:32/little,Rest/binary>> when PileCount>3,Flag=:=0 ->
            I=#{id=>Id,type=>yonder:item_type_from_id(T),quality=>yonder:u16_to_ql(Q),
                damage=>Dmg,weight=>yonder_item:u32_to_kg(Wg),tile_x=>Tx,tile_y=>Ty,
                ox=>Ox,oy=>Oy,mine_cell=>Cell,floor_z=>Z,pile_count=>PileCount},
            take_items(N-1,Rest,[I|Acc]);
        <<_Mine:Size/binary,Count:16/little,Data/binary>> when (Count band 16383)=<1536 ->
            NParts=Count band 16383,
            case skip_render_parts(NParts,Data) of {ok,Names}->
                Decoded=case Count band 32768 of 0->{<<>>,Names};_->yonder:decode_string(Names) end,
                case Decoded of
                    {Name,Rest}->I0=#{id=>Id,type=>yonder:item_type_from_id(T),material=>yonder:item_material_from_id(Mat),
                        quality=>yonder:u16_to_ql(Q),damage=>Dmg,weight=>yonder_item:u32_to_kg(Wg),tile_x=>Tx,tile_y=>Ty,ox=>Ox,oy=>Oy},
                        I=case Name of <<>>->I0;_->I0#{display_name=>Name} end,
                        take_items(N-1,Rest,[case Cell of 0->I;_->I#{mine_cell=>Cell,floor_z=>Z} end|Acc]);
                    _->error end;
                _->error end;
        _->error
    end;
take_items(_,_,_)->error.

skip_render_parts(0,Rest)->{ok,Rest};
skip_render_parts(N,<<_Body:42/binary,13,0:16,0:16,0,
                      Child:64/little,_Light:32/little,Rest/binary>>) when N>0,Child>0 ->
    skip_render_parts(N-1,Rest);
skip_render_parts(N,<<_Body:42/binary,12,Slot:16/little,0:16/little,0,
                      Child:64/little,_Light:32/little,Rest/binary>>) when N>0,Slot<8,Child>0 ->
    skip_render_parts(N-1,Rest);
skip_render_parts(N,<<_Body:42/binary,Kind,_Target:5/binary,Rest/binary>>) when N>0,Kind=/=12,Kind=/=13 ->
    skip_render_parts(N-1,Rest);
skip_render_parts(_,_) -> error.

encode_tree(#{id := Id, type := Type, stage := Stage, tile_x := Tx, tile_y := Ty,
              ox := Ox, oy := Oy, yaw := Yaw, scale := Scale}) ->
    <<Id:64/little, Type:8, Stage:8, Tx:16/little, Ty:16/little,
      Ox:32/little-float, Oy:32/little-float, Yaw:8, Scale:8>>.

encode_trees(Trees) ->
    lists:foldl(fun(T, Acc) -> <<Acc/binary, (encode_tree(T))/binary>> end, <<>>, Trees).

take_tree(<<Id:64/little, Type:8, Stage:8, Tx:16/little, Ty:16/little,
            Ox:32/little-float, Oy:32/little-float, Yaw:8, Scale:8, Rest/binary>>) ->
    {#{
        id => Id,
        type => Type,
        stage => Stage,
        tile_x => Tx,
        tile_y => Ty,
        ox => Ox,
        oy => Oy,
        yaw => Yaw,
        scale => Scale
    }, Rest};
take_tree(_) ->
    error.

take_trees(0, Rest, Acc) ->
    {Acc, Rest};
take_trees(N, Rest, Acc) ->
    case take_tree(Rest) of
        {Tree, Rest1} -> take_trees(N - 1, Rest1, [Tree | Acc]);
        error -> error
    end.

take_occupancy(0, Rest, Acc) ->
    {Acc, Rest};
take_occupancy(N, <<C:8, Rest/binary>>, Acc) ->
    take_occupancy(N - 1, Rest, [C | Acc]);
take_occupancy(_, _, _) ->
    error.

decode_players(0, Rest, Acc) ->
    {Acc, Rest};
decode_players(N, <<Id:64/little, X:32/little-float, Y:32/little-float,
                    Z:32/little-float, Yaw:32/little-float, Rest/binary>>, Acc) ->
    case yonder:decode_string(Rest) of
        {Name, Rest2} ->
            decode_players(N - 1, Rest2, [
                #{id => Id, x => X, y => Y, z => Z, yaw => Yaw, name => Name} | Acc
            ]);
        error ->
            error
    end;
decode_players(_, _, _) ->
    error.

encode_inventory(#{inventory := Inv, selected := Sel}=Player) ->
    SelB = case Sel of
        none -> 255;
        I when is_integer(I) -> I
    end,
    Body = lists:foldl(
        fun(#{id := Id, type := T, quality := Q} = Item, Acc) ->
            <<Acc/binary, Id:64/little, (yonder:item_type_id(T)):16/little,
              (yonder:item_material_id(yonder_item:material(Item))):8,
              (yonder:ql_to_u16(Q)):16/little, (yonder_item:damage(Item)):8,
              (yonder_item:kg_to_u32(yonder_item:weight(Item))):32/little>>
        end,
        <<>>,
        Inv
    ),
    {Container,Water}=case maps:get(selected_water,Player,none) of {Cid,Wid}->{Cid,Wid};_-> {0,0} end,
    Heat=encode_item_heat(Inv),
    <<SelB:8, (length(Inv)):16/little, Body/binary,(yonder_mining:light_ms(Player,erlang:system_time(millisecond))):32/little,
      Container:64/little,Water:64/little,Heat/binary>>.

encode_container(Id, Label, Items) ->
    Body = lists:foldl(
        fun(#{id := Iid, type := T, quality := Q} = Item, Acc) ->
            <<Acc/binary, Iid:64/little, (yonder:item_type_id(T)):16/little,
              (yonder:item_material_id(yonder_item:material(Item))):8,
              (yonder:ql_to_u16(Q)):16/little, (yonder_item:damage(Item)):8,
              (yonder_item:kg_to_u32(yonder_item:weight(Item))):32/little,
              (maps:get(fluid_ul,Item,case T of water->yonder_fluids:volume(Item);ink->yonder_fluids:volume(Item);_->0 end)):32/little>>
        end,
        <<>>,
        Items
    ),
    Heat=encode_item_heat(Items),
    <<Id:64/little, (yonder:encode_string(Label))/binary,
      (length(Items)):16/little, Body/binary,Heat/binary>>.

%% Optional trailer preserves the existing item rows and old client readers.
%% Use settled temperatures so container view comparisons detect heat changes.
encode_equipment_dyes(Rows)->
    Cs=[case I of none->0;_->maps:get(dye,I,0) end||{_,I}<-Rows],
    case lists:any(fun(C)->C>0 end,Cs) of true-><<68,89,(list_to_binary(Cs))/binary>>;false-><<>> end.
split_equipment_dyes(Extra) when byte_size(Extra)>=12->
    N=byte_size(Extra)-12,
    case Extra of
        <<As:N/binary,68,89,Cs:10/binary>>->case lists:all(fun(C)->C=<3 end,binary_to_list(Cs)) of
            true->{As,binary_to_list(Cs)};false->{As,error} end;
        _->{Extra,lists:duplicate(10,0)} end;
split_equipment_dyes(Extra)->{Extra,lists:duplicate(10,0)}.
apply_equipment_dyes(Values,Cs)->
    [case {I,C} of {none,_}->{S,none};{_,0}->{S,I};_->{S,I#{dye=>C}} end||{{S,I},C}<-lists:zip(Values,Cs)].

encode_item_heat(Items) ->
    Temps=[maps:get(render_temperature,I,maps:get(temperature,I,20.0)) || I<-Items],
    Dyed=lists:any(fun(I)->maps:get(dye,I,0)>0 end,Items),
    Identity=Dyed orelse lists:any(fun has_item_name/1,Items),
    Gems=Identity orelse lists:any(fun(I)->map_size(yonder_goldsmithing:detail(I))>0 end,Items),
    case Gems orelse lists:any(fun(T)->T>20.0 end,Temps) of
        false-><<>>;
        true->Heat=iolist_to_binary([begin
            Mat=yonder_item:material(I),
            Working=case lists:member(Mat,yonder_metal:metals()) of
                true->round(maps:get(working,yonder_metal:properties(Mat)));false->0 end,
            <<(f32(T)):32/little-float,Working:16/little>> end || {I,T}<-lists:zip(Items,Temps)]),
            Names=case Identity of false-><<>>;true-><<73,68,(iolist_to_binary([yonder:encode_string(yonder_item:display_name(I))||I<-Items]))/binary>> end,
            Dyes=case Dyed of true-><<68,89,(list_to_binary([maps:get(dye,I,0)||I<-Items]))/binary>>;false-><<>> end,
            case Gems of false->Heat;true-><<Heat/binary,71,83,(iolist_to_binary([yonder_goldsmithing:encode_detail(I)||I<-Items]))/binary,Names/binary,Dyes/binary>> end
    end.

has_item_name(I)->maps:is_key(identity,I) orelse maps:get(type,I,none)=:=unfinished_craft.

decode_gold_rows([],<<>>,Acc)->lists:reverse(Acc);
decode_gold_rows([],<<73,68,Names/binary>>,Acc)->decode_identity_names(lists:reverse(Acc),Names,[]);
decode_gold_rows([I|Is],Bin,Acc)->case yonder_goldsmithing:decode_detail(Bin) of
    {Detail,Tail}->decode_gold_rows(Is,Tail,[maps:merge(I,Detail)|Acc]);_->error end;
decode_gold_rows(_,_,_)->error.
decode_identity_names([],<<>>,Acc)->lists:reverse(Acc);
decode_identity_names([],<<68,89,Dyes/binary>>,Acc) when byte_size(Dyes)=:=length(Acc)->
    case lists:all(fun(C)->C=<3 end,binary_to_list(Dyes)) of
        true->[case C of 0->I;_->I#{dye=>C} end||{I,C}<-lists:zip(lists:reverse(Acc),binary_to_list(Dyes))];
        false->error end;
decode_identity_names([I|Is],Bin,Acc)->case yonder:decode_string(Bin) of
    {Name,Rest}->decode_identity_names(Is,Rest,[I#{display_name=>Name}|Acc]);_->error end;
decode_identity_names(_,_,_)->error.
decode_accessories(0,<<>>,Acc)->{ok,lists:reverse(Acc)};
decode_accessories(N,<<Z:8,Id:64/little,T:16/little,M:8,Q:16/little,D:8,Bin/binary>>,Acc) when N>0,Z=<7,Id>0,Q=<10000,D<100->
    case yonder_goldsmithing:decode_detail(Bin) of {Detail,Tail}->
        I=maps:merge(#{id=>Id,type=>yonder:item_type_from_id(T),material=>yonder:item_material_from_id(M),quality=>Q/100,damage=>D},Detail),
        decode_accessories(N-1,Tail,[{Z,I}|Acc]);_->error end;
decode_accessories(_,_,_)->error.

decode_container(<<Id:64/little, Rest/binary>>) ->
    case yonder:decode_string(Rest) of
        {Label, <<Count:16/little, Rows/binary>>} ->
            case take_container_rows(Count, Rows, []) of
                {Items, Heat} -> case decode_item_heat(lists:reverse(Items),Heat) of
                    error->error;
                    Decoded->{ok,{container,Id,Label,Decoded}}
                end;
                error -> error
            end;
        _ ->
            error
    end;
decode_container(_) ->
    error.

decode_item_heat(Items,<<>>) -> Items;
decode_item_heat(Items,Heat) when byte_size(Heat)>length(Items)*6 ->
    Len=length(Items)*6,
    case Heat of <<Temps:Len/binary,71,83,Details/binary>>->
        case decode_item_heat_rows(Items,Temps,[]) of error->error;Heated->decode_gold_rows(Heated,Details,[]) end;
        _->error end;
decode_item_heat(Items,Heat) when byte_size(Heat)=:=length(Items)*6 ->
    decode_item_heat_rows(Items,Heat,[]);
decode_item_heat(_,_) -> error.
decode_item_heat_rows([],<<>>,Acc)->lists:reverse(Acc);
decode_item_heat_rows([I|Items],<<T:32/little-float,W:16/little,Rest/binary>>,Acc) when T>=20.0,T=<65535.0 ->
    decode_item_heat_rows(Items,Rest,[I#{render_temperature=>T,working_temperature=>W}|Acc]);
decode_item_heat_rows(_,_,_)->error.

take_container_rows(0,Rest,Acc)->{Acc,Rest};
take_container_rows(N,<<Row:18/binary,UL:32/little,Rest/binary>>,Acc) when N>0->
    {[Item],<<>>}=take_inv_rows(1,Row,[]),
    Decoded=case UL of 0->Item;_->Item#{fluid_ul=>UL,weight=>UL/1000000} end,
    take_container_rows(N-1,Rest,[Decoded|Acc]);
take_container_rows(_,_,_)->error.

take_inv_rows(0, Rest, Acc) ->
    {Acc, Rest};
take_inv_rows(N, <<Iid:64/little, T:16/little, Mat:8, Q:16/little, Dmg:8, Wg:32/little, Rest/binary>>, Acc)
  when N > 0 ->
    take_inv_rows(N - 1, Rest, [#{
        id => Iid,
        type => yonder:item_type_from_id(T),
        material => yonder:item_material_from_id(Mat),
        quality => yonder:u16_to_ql(Q),
        damage => Dmg,
        weight => yonder_item:u32_to_kg(Wg)
    } | Acc]);
take_inv_rows(_, _, _) ->
    error.

encode_condition(C) ->
    Stam = f32(maps:get(stamina, C, 100.0)),
    Hunger = f32(maps:get(hunger, C, 0.0)),
    Thirst = f32(maps:get(thirst, C, 0.0)),
    Mal = f32(maps:get(malnutrition, C, 0.0)),
    Temp = f32(maps:get(temperature, C, 50.0)),
    Parts = maps:get(body_parts, C, #{}),
    PartBin = << << (encode_part_wounds(maps:get(P, Parts, [])))/binary >>
                 || P <- yonder_condition:body_parts() >>,
    <<Stam:32/little-float, Hunger:32/little-float, Thirst:32/little-float,
      Mal:32/little-float, Temp:32/little-float, (yonder_condition:effective_max_health(C)):32/little-float, PartBin/binary, (max(0,min(6000,maps:get(trap_slow_until,C,0)-erlang:system_time(millisecond)))):32/little>>.

encode_part_wounds(N) when is_number(N), N > 0 ->
    encode_part_wounds([#{type => wound, damage => N}]);
encode_part_wounds(Wounds) when is_list(Wounds) ->
    Ws = lists:sublist(Wounds, 255),
    Body = << << (yonder_condition:wound_type_id(maps:get(type, W, wound))):8,
                 (f32(maps:get(damage, W, 0.0))):32/little-float >>
              || W <- Ws >>,
    <<(length(Ws)):8, Body/binary>>;
encode_part_wounds(_) ->
    <<0:8>>.

decode_condition(<<Stam:32/little-float, Hunger:32/little-float, Thirst:32/little-float,
                   Mal:32/little-float, Temp:32/little-float, MaxHealth:32/little-float, Rest/binary>>) ->
    case decode_parts(yonder_condition:body_parts(), Rest, []) of
        {ok, Parts, <<Slow:32/little>>} when Slow=<6000 ->
            {ok, {player_condition, #{
                stamina => Stam,
                hunger => Hunger,
                thirst => Thirst,
                malnutrition => Mal,
                temperature => Temp, max_health=>MaxHealth,trap_slow_remaining_ms=>Slow,
                body_parts => maps:from_list(Parts)
            }}};
        _ ->
            error
    end;
decode_condition(_) ->
    error.

decode_parts([], Rest, Acc) ->
    {ok, lists:reverse(Acc), Rest};
decode_parts([P | Ps], <<Count:8, Rest/binary>>, Acc) ->
    case decode_wounds(Count, Rest, []) of
        {ok, Ws, Rest1} ->
            decode_parts(Ps, Rest1, [{P, lists:reverse(Ws)} | Acc]);
        error ->
            error
    end;
decode_parts(_, _, _) ->
    error.

decode_wounds(0, Rest, Acc) ->
    {ok, Acc, Rest};
decode_wounds(N, <<Type:8, Dmg:32/little-float, Rest/binary>>, Acc) when N > 0 ->
    decode_wounds(N - 1, Rest, [
        #{type => yonder_condition:wound_type_from_id(Type), damage => Dmg} | Acc
    ]);
decode_wounds(_, _, _) ->
    error.

f32(V) when is_integer(V) -> float(V);
f32(V) when is_float(V) -> V;
f32(_) -> 0.0.

%% Summary flag + count replaces all member/render details for closed piles.
encode_render(#{pile_count:=N,mine_cell:=Cell,floor_z:=Z}) ->
    <<Cell:64/little,Z:32/little-float,0:32/little,0,8192:16/little,N:32/little>>;
encode_render(Item) ->
    Now=erlang:system_time(millisecond),
    Parts=case yonder:item_type_id(maps:get(type,Item))>=22 of true->yonder_expansion:render(Item,Now);false->[] end,
    Surface=yonder_surface:render_entries(Item,Now),
    Deck=yonder_vessel_deck:render_entries(Item,Now),
    Ordinary=lists:sublist(Parts,length(Parts)-length(Surface)-length(Deck)),
    Named=has_item_name(Item),Name=case Named of true->yonder:encode_string(yonder_item:display_name(Item));false-><<>> end,
    Count=length(Parts) bor case Named of true->32768;false->0 end
        bor case yonder_pile:eligible(Item) of true->16384;false->0 end,
    Encoded=[encode_render_part(Part,render_target(Item,element(1,Part),element(2,Part),element(4,Part)))||Part<-Ordinary]++
        [encode_render_part(Part,<<13,0:16,0:16,0,Child:64/little,Ms:32/little>>)||{Part,Child,Ms}<-Deck]++
        [encode_render_part(Part,<<12,Slot:16/little,0:16/little,0,Child:64/little,Ms:32/little>>)||{Part,Slot,Child,Ms}<-Surface],
    <<(encode_location(Item))/binary,Count:16/little,(iolist_to_binary(Encoded))/binary,Name/binary>>.

encode_render_part({T,X,Y,Z,Sx,Sy,Sz,Yaw,R,G,B},Target)->
    <<(yonder:item_type_id(T)):16/little,
       (float(X)):32/little-float,(float(Y)):32/little-float,(float(Z)):32/little-float,
       (float(Sx)):32/little-float,(float(Sy)):32/little-float,(float(Sz)):32/little-float,
       (float(Yaw)):32/little-float,(float(R)):32/little-float,(float(G)):32/little-float,(float(B)):32/little-float,
       Target/binary>>.

encode_location(Item) ->
    Cell=maps:get(mine_cell,Item,0),Z=float(maps:get(floor_z,Item,0.0)),
    Mine=case Item of
        #{mining:=_}->V=yonder_mining:visual(Item,erlang:system_time(millisecond)),
            Mask=lists:foldl(fun(D,A)->A bor (1 bsl D) end,0,maps:keys(maps:get(links,V))),
            Flags=boolbit(maps:get(entrance,V),1) bor boolbit(maps:get(supported,V),2) bor boolbit(maps:get(worn,V),4) bor boolbit(maps:get(warning,V),8),
            Status=case maps:get(status,V) of solid->0;open->1;rubble->2 end,
            <<1,(float(maps:get(floor,V))):32/little-float,(float(maps:get(rise,V))):32/little-float,
                (maps:get(dir,V)):8,Status:8,Mask:8,Flags:8,(yonder:item_type_id(maps:get(mineral,V))):16/little,
                (iolist_to_binary([<<(yonder:item_type_id(maps:get(D,maps:get(faces,V),rock))):16/little>>||D<-lists:seq(0,3)]))/binary>>;
        _-><<0>> end,
    <<Cell:64/little,Z:32/little-float,(yonder_mining:light_ms(Item,erlang:system_time(millisecond))):32/little,Mine/binary>>.
boolbit(true,N)->N;boolbit(false,_)->0.

render_target(#{animal:=_},_,_,_)-> <<11,0:16,0:16,0>>;
render_target(#{tiles:=_}=I,T,DX,DY) ->
    Metres=yonder_map:tile_metres(),
    X=maps:get(tile_x,I)+0.5+DX/Metres,Y=maps:get(tile_y,I)+0.5+DY/Metres,
    case lists:member(T,[building_plan,wooden_roof,stone_roof,brush_roof]) of
        true-><<1,(trunc(X)):16/little,(trunc(Y)):16/little,0>>;
        false->case yonder_expansion:open_section_edge(I,T,DX,DY) of
            {Axis,EX,EY}-><<2,EX:16/little,EY:16/little,(case Axis of h->0;v->1 end):8>>;
            none->case abs(X-round(X))<0.01 of
                true-><<2,(round(X)):16/little,(trunc(Y)):16/little,1>>;
                false-><<2,(trunc(X)):16/little,(round(Y)):16/little,0>> end end
    end;
render_target(#{edge:={A,X,Y}},_,_,_) -> <<2,X:16/little,Y:16/little,(case A of h->0;v->1 end):8>>;
render_target(#{crop:=_},_,_,_) -> <<4,0:16,0:16,0>>;
render_target(#{slot:={surface,{X,Y}}},_,_,_) -> <<1,X:16/little,Y:16/little,0>>;
render_target(_,_,_,_) -> <<4,0:16,0:16,0>>.

civic_row({K,Id,P,X,Y,R,F,L,D})->civic_row({K,Id,P,X,Y,R,F,L,D,#{}});
civic_row({K,Id,P,X,Y,R,F,L,D,V})->
    <<K:8,Id:64/little,P:64/little,X:32/little-float,Y:32/little-float,R:32/little-float,F:8,
      (yonder:encode_string(L))/binary,(yonder:encode_string(D))/binary,
      (maps:get(quality,V,0.0)):32/little-float,(maps:get(capacity,V,0)):8,(maps:get(home,V,0)):8,
      (maps:get(deployed,V,0)):8,(maps:get(incoming,V,0)):8,(maps:get(alarm_until,V,0)):64/little,
      (maps:get(paid_until,V,0)):64/little,(maps:get(guard_id,V,0)):64/little>>.

trade_side(S)->
    Offer=maps:get(offer,S),F=case maps:get(final,S) of true->1;false->0 end,A=case maps:get(accepted,S) of true->1;false->0 end,
    Items=iolist_to_binary([begin
        Available=yonder_documents:coin_count(I),Count=case N of 0->Available;_->N end,
        Named=has_item_name(I) orelse maps:get(dye,I,0)>0,D=yonder_item:damage(I) bor case Named of true->128;false->0 end,
        Name=case Named of true->yonder:encode_string(yonder_item:display_name(I));false-><<>> end,
        <<Id:64/little,(yonder:item_type_id(maps:get(type,I))):16/little,(yonder:ql_to_u16(maps:get(quality,I))):16/little,
          D:8,(yonder_item:kg_to_u32(case N>0 of true->N*0.01;false->yonder_item:weight(I) end)):32/little,Count:32/little,(yonder:item_material_id(yonder_item:material(I))):8,(yonder_goldsmithing:encode_detail(I))/binary,Name/binary>>
    end||{Id,I,N}<-Offer]),
    <<F:8,A:8,(length(Offer)):8,Items/binary>>.
