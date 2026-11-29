-module(yonder_motion_tests).
-include_lib("eunit/include/eunit.hrl").

footprint_ignores_unreachable_neighbour_test()->
    ?assertEqual([{8,7}],yonder_motion:resident_chunks(263.8,244.6,512,512)),
    ?assertEqual([{13,6},{13,7}],yonder_motion:resident_chunks(434.9,224.4,512,512)).

footprint_covers_terminal_sweep_and_collision_queries_test()->
    %% Exhaust page-corner positions, terminal velocity directions, adjacent
    %% tree query tiles and the corners used by bilinear height sampling.
    [begin
        Pages=yonder_motion:resident_chunks(X,Y,512,512),
        [begin TX=floor(X+DX),TY=floor(Y+DY),
            [?assert(lists:member({A div 32,B div 32},Pages)) ||
                A<-lists:seq(TX-1,TX+1),B<-lists:seq(TY-1,TY+1)]
        end || DX<-[-1.5,0.0,1.5],DY<-[-1.5,0.0,1.5]]
    end||X<-[N/4 || N<-lists:seq(112,144)],Y<-[N/4 || N<-lists:seq(112,144)]].

footprint_tiny_rectangular_and_edge_test()->
    ?assertEqual([{0,0}],yonder_motion:resident_chunks(0.5,0.5,1,1)),
    ?assertEqual([{0,0},{0,1}],yonder_motion:resident_chunks(0.1,31.9,1,65)),
    ?assertEqual([{15,0}],yonder_motion:resident_chunks(511.9,0.1,512,1)).
