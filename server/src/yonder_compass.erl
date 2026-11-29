-module(yonder_compass).
-export([describe/2]).

describe(#{type:=compass},Player) ->
    case maps:get(moving,Player,false) orelse yonder_locomotion:mode(Player)=/=walking of
        true -> <<"\nStand still to let the compass needle settle.">>;
        false ->
            %% Forward is {sin(yaw),cos(yaw)}: +Y is north, +X is east.
            Octant=round(maps:get(yaw,Player,0.0)/(math:pi()/4)),
            Direction=lists:nth(1+((Octant rem 8)+8) rem 8,
                [<<"north">>,<<"northeast">>,<<"east">>,<<"southeast">>,
                 <<"south">>,<<"southwest">>,<<"west">>,<<"northwest">>]),
            <<"\nThe compass needle settles. You are facing ",Direction/binary,".">>
    end;
describe(_,_) -> <<>>.
