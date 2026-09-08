-module(yonder_metal).
-export([properties/1, metals/0, temperature/2, stamp/3, merge/3, effectiveness/1, working/2]).
%% Density is relative to iron. Soft metals are easier to heat and less useful as
%% cutting/impact tools; every metal remains eligible for every metal recipe.
metals() -> [iron,steel,copper,tin,bronze,silver,gold,lead].
properties(iron) -> #{density=>1.0,working=>700.0,smelting=>1200.0,effectiveness=>1.0,wear=>1.0};
properties(steel) -> #{density=>1.0,working=>850.0,smelting=>1400.0,effectiveness=>1.3,wear=>0.7};
properties(copper) -> #{density=>1.14,working=>500.0,smelting=>1085.0,effectiveness=>0.65,wear=>1.6};
properties(tin) -> #{density=>0.93,working=>150.0,smelting=>232.0,effectiveness=>0.3,wear=>2.5};
properties(bronze) -> #{density=>1.12,working=>550.0,smelting=>950.0,effectiveness=>0.9,wear=>1.2};
properties(silver) -> #{density=>1.33,working=>500.0,smelting=>962.0,effectiveness=>0.5,wear=>2.0};
properties(gold) -> #{density=>2.45,working=>550.0,smelting=>1064.0,effectiveness=>0.35,wear=>2.3};
properties(lead) -> #{density=>1.44,working=>200.0,smelting=>328.0,effectiveness=>0.2,wear=>3.0};
properties(_) -> properties(iron).
effectiveness(I) -> case lists:member(yonder_item:material(I),metals()) of true -> maps:get(effectiveness,properties(yonder_item:material(I))); false -> 1.0 end.
temperature(I,Now) ->
    Start=maps:get(heat_at,I,Now), T=maps:get(temperature,I,20.0),
    max(20.0,T-(T-20.0)*max(0,Now-Start)/600000).
stamp(I,T,Now) -> I#{temperature=>max(20.0,T),heat_at=>Now}.
working(I,Now) -> temperature(I,Now)>=maps:get(working,properties(yonder_item:material(I))).
merge(A,B,Now) -> (temperature(A,Now)*yonder_item:weight(A)+temperature(B,Now)*yonder_item:weight(B))/(yonder_item:weight(A)+yonder_item:weight(B)).
