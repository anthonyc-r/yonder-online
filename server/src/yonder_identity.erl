-module(yonder_identity).
-export([entity/2, kind/1, serial/1]).

%% Stable durable identity. Protocol 19 transports all bits; the temporary live
%% Mnesia backend still uses connection-local players until storage cutover.
entity(Kind, Serial) when is_integer(Serial), Serial > 0, Serial < (1 bsl 56) ->
    (tag(Kind) bsl 56) bor Serial.
kind(Id) when is_integer(Id), Id > 0 -> name(Id bsr 56).
serial(Id) -> Id band ((1 bsl 56)-1).
tag(player) -> 1;
tag(item) -> 2;
tag(wall) -> 3;
tag(tree) -> 4;
tag(animal) -> 5.
name(1) -> player;
name(2) -> item;
name(3) -> wall;
name(4) -> tree;
name(5) -> animal.
