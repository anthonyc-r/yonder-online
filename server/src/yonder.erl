-module(yonder).

-export([material_id/1, material_from_id/1, item_type_id/1, item_type_from_id/1,
         item_material_id/1, item_material_from_id/1,
         material_name/1, item_name/1, item_material_name/1,
         ql_to_u16/1, u16_to_ql/1, encode_string/1, decode_string/1]).

material_id(grass) -> 0;
material_id(dirt) -> 1;
material_id(sand) -> 2;
material_id(peat) -> 3;
material_id(rock) -> 4;
material_id(clay) -> 5.

material_from_id(0) -> grass;
material_from_id(1) -> dirt;
material_from_id(2) -> sand;
material_from_id(3) -> peat;
material_from_id(4) -> rock;
material_from_id(5) -> clay.

item_type_id(stick) -> 0;
item_type_id(dirt) -> 1;
item_type_id(sand) -> 2;
item_type_id(peat) -> 3;
item_type_id(rock) -> 4;
item_type_id(wooden_wall) -> 5;
item_type_id(scrap) -> 6;
item_type_id(crude_knife) -> 7;
item_type_id(shaft) -> 8;
item_type_id(handle) -> 9;
item_type_id(shovel_head) -> 10;
item_type_id(shovel) -> 11;
item_type_id(blackberry) -> 12;
item_type_id(bread) -> 13;
item_type_id(cooked_meat) -> 14;
item_type_id(stew) -> 15;
item_type_id(water) -> 16;
item_type_id(corpse) -> 17;
item_type_id(skeleton) -> 18;
item_type_id(hatchet_head) -> 19;
item_type_id(hatchet) -> 20;
item_type_id(log) -> 21;
item_type_id(felled_tree) -> 22;
item_type_id(T) -> yonder_catalogue:type_id(T).

item_type_from_id(0) -> stick;
item_type_from_id(1) -> dirt;
item_type_from_id(2) -> sand;
item_type_from_id(3) -> peat;
item_type_from_id(4) -> rock;
item_type_from_id(5) -> wooden_wall;
item_type_from_id(6) -> scrap;
item_type_from_id(7) -> crude_knife;
item_type_from_id(8) -> shaft;
item_type_from_id(9) -> handle;
item_type_from_id(10) -> shovel_head;
item_type_from_id(11) -> shovel;
item_type_from_id(12) -> blackberry;
item_type_from_id(13) -> bread;
item_type_from_id(14) -> cooked_meat;
item_type_from_id(15) -> stew;
item_type_from_id(16) -> water;
item_type_from_id(17) -> corpse;
item_type_from_id(18) -> skeleton;
item_type_from_id(19) -> hatchet_head;
item_type_from_id(20) -> hatchet;
item_type_from_id(21) -> log;
item_type_from_id(22) -> felled_tree;
item_type_from_id(Id) -> yonder_catalogue:from_id(Id).

item_material_id(none) -> 255;
item_material_id(stone) -> 0;
item_material_id(iron) -> 1;
item_material_id(steel) -> 2;
item_material_id(gold) -> 3;
item_material_id(silver) -> 4;
item_material_id(pine) -> 5;
item_material_id(copper) -> 6;
item_material_id(tin) -> 7;
item_material_id(bronze) -> 8;
item_material_id(lead) -> 9;
item_material_id(_) -> 255.

item_material_from_id(0) -> stone;
item_material_from_id(1) -> iron;
item_material_from_id(2) -> steel;
item_material_from_id(3) -> gold;
item_material_from_id(4) -> silver;
item_material_from_id(5) -> pine;
item_material_from_id(6) -> copper;
item_material_from_id(7) -> tin;
item_material_from_id(8) -> bronze;
item_material_from_id(9) -> lead;
item_material_from_id(255) -> none;
item_material_from_id(_) -> none.

material_name(grass) -> <<"grass">>;
material_name(dirt) -> <<"dirt">>;
material_name(sand) -> <<"sand">>;
material_name(peat) -> <<"peat">>;
material_name(clay) -> <<"clay">>;
material_name(rock) -> <<"rock">>;
material_name(_) -> <<"ground">>.

item_name(stick) -> <<"stick">>;
item_name(dirt) -> <<"dirt">>;
item_name(sand) -> <<"sand">>;
item_name(peat) -> <<"peat">>;
item_name(rock) -> <<"rock">>;
item_name(wooden_wall) -> <<"wooden wall">>;
item_name(scrap) -> <<"scraps">>;
item_name(crude_knife) -> <<"crude knife">>;
item_name(shaft) -> <<"shaft">>;
item_name(handle) -> <<"handle">>;
item_name(shovel_head) -> <<"shovel head">>;
item_name(shovel) -> <<"shovel">>;
item_name(blackberry) -> <<"blackberries">>;
item_name(bread) -> <<"bread">>;
item_name(cooked_meat) -> <<"cooked meat">>;
item_name(stew) -> <<"stew">>;
item_name(water) -> <<"water">>;
item_name(corpse) -> <<"corpse">>;
item_name(skeleton) -> <<"skeleton">>;
item_name(hatchet_head) -> <<"hatchet head">>;
item_name(hatchet) -> <<"hatchet">>;
item_name(log) -> <<"log">>;
item_name(felled_tree) -> <<"felled tree">>;
item_name(settlement_marker) -> <<"settlement token">>;
item_name(T) when is_atom(T) -> yonder_catalogue:name(T);
item_name(_) -> <<"item">>.

item_material_name(stone) -> <<"stone">>;
item_material_name(iron) -> <<"iron">>;
item_material_name(steel) -> <<"steel">>;
item_material_name(gold) -> <<"gold">>;
item_material_name(silver) -> <<"silver">>;
item_material_name(pine) -> <<"pine">>;
item_material_name(copper) -> <<"copper">>;
item_material_name(tin) -> <<"tin">>;
item_material_name(bronze) -> <<"bronze">>;
item_material_name(lead) -> <<"lead">>;
item_material_name(_) -> <<>>.

ql_to_u16(Ql) ->
    max(100, min(10000, round(Ql * 100))).

u16_to_ql(U) ->
    U / 100.0.

encode_string(Bin) when is_binary(Bin) ->
    <<(byte_size(Bin)):16/little, Bin/binary>>;
encode_string(List) when is_list(List) ->
    encode_string(unicode:characters_to_binary(List)).

decode_string(<<Len:16/little, Rest/binary>>) when byte_size(Rest) >= Len ->
    <<S:Len/binary, Tail/binary>> = Rest,
    {S, Tail};
decode_string(_) ->
    error.
